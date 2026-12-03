import Foundation

public struct ManualLyricsCandidate: Identifiable, Hashable, Sendable {
    public let candidate: LyricsCandidate
    public let matchScore: Double
    fileprivate let query: LyricsSearchQuery

    public var id: String { "\(candidate.provider.rawValue):\(candidate.serviceToken)" }
    var trackKey: String { query.track.dedupKey }
}

/// Runs online searches and retains source health across playback rounds.
public actor LyricsSearchEngine {
    struct Diagnostic: Sendable {
        let kind: PlaybackTimingEvent.Kind
        let provider: LyricProviderID
        let outcome: String
    }

    private let providers: [any LyricsProviderProtocol]
    private let repository: ConfigRepository
    private let now: @Sendable () -> Date
    private let circuitSkipped: @Sendable (LyricProviderID) -> Void
    private var breakers: [LyricProviderID: SourceCircuitBreaker] = [:]
    private var configuredCustomHTTPProvider: CustomHTTPProvider?

    /// Builds the standard provider set. Tests and alternate hosts can replace the HTTP transport.
    public init(
        repository: ConfigRepository, httpClient: (any HTTPClientProtocol)? = nil,
        circuitSkipped: @escaping @Sendable (LyricProviderID) -> Void = { _ in }
    ) {
        let standardClient = httpClient ?? URLSessionHTTPClient()
        self.init(
            providers: [
                AMLLLyricsProvider(httpClient: standardClient),
                NetEaseLyricsProvider(httpClient: standardClient),
                QQMusicLyricsProvider(httpClient: standardClient),
                KugouLyricsProvider(httpClient: httpClient),
                LRCLIBProvider(httpClient: httpClient),
            ],
            repository: repository,
            circuitSkipped: circuitSkipped
        )
    }

    public init(
        providers: [any LyricsProviderProtocol], repository: ConfigRepository,
        now: @escaping @Sendable () -> Date = { Date() },
        circuitSkipped: @escaping @Sendable (LyricProviderID) -> Void = { _ in }
    ) {
        var seen: Set<LyricProviderID> = []
        self.providers = providers.filter { seen.insert($0.id).inserted }
        self.repository = repository
        self.now = now
        self.circuitSkipped = circuitSkipped
    }

    /// Pass the current main-app custom provider on each lookup so saved settings take effect.
    public func lookup(
        _ track: MusicTrack, fuzzyMatch: Bool = false,
        customHTTPProvider: CustomHTTPProvider? = nil,
        onlineRequestStarted: @Sendable () async -> Void = {}
    ) async -> LyricPresentation {
        await lookup(track, fuzzyMatch: fuzzyMatch, customHTTPProvider: customHTTPProvider,
                     onlineRequestStarted: onlineRequestStarted, diagnostic: { _ in })
    }

    func lookup(
        _ track: MusicTrack, fuzzyMatch: Bool,
        customHTTPProvider: CustomHTTPProvider?, onlineRequestStarted: @Sendable () async -> Void,
        diagnostic: @Sendable (Diagnostic) -> Void
    ) async -> LyricPresentation {
        guard !Task.isCancelled else { return .noMatch }
        // Failure history belongs to the endpoint and credentials that produced it.
        if !CustomHTTPProvider.hasSameConfiguration(customHTTPProvider, configuredCustomHTTPProvider) {
            configuredCustomHTTPProvider = customHTTPProvider
            breakers.removeValue(forKey: .customHTTP)
        }
        let config = repository.snapshot()
        let sources = providers(including: customHTTPProvider).compactMap { SearchSource(provider: $0, track: track, config: config) }
        guard !sources.isEmpty else { return .noMatch }
        let queries = LyricsSearchQuery.variants(for: track, aliases: config.singerAliases, fuzzyMatch: fuzzyMatch)
        let scorer = LyricsQualityScorer(queries: queries, policy: config.scoring)

        let (events, output) = AsyncStream<SearchEvent>.makeStream()
        var active: [LyricProviderID: ActiveSource] = [:]
        var hardTimer: Task<Void, Never>?
        var graceTimer: Task<Void, Never>?
        defer {
            output.finish()
            hardTimer?.cancel()
            graceTimer?.cancel()
            for (id, source) in active {
                source.cancel()
                breakers[id]?.cancel(source.permit)
            }
        }

        // Logging may suspend. Acquire permits after that suspension so a cancelled
        // playback round never holds a half-open source while it waits on the coordinator.
        let available = sources.filter { canStart($0) }
        guard !available.isEmpty else { return .failed }
        await onlineRequestStarted()
        guard !Task.isCancelled else { return .noMatch }
        let clock = ContinuousClock()
        let start = clock.now
        let hardDeadline = start + .milliseconds(config.orchestration.hardTimeoutMS)
        hardTimer = timer(at: hardDeadline, send: .deadline, to: output)
        for source in available {
            let id = source.provider.id
            if id == .customHTTP,
               !CustomHTTPProvider.hasSameConfiguration(customHTTPProvider, configuredCustomHTTPProvider) { continue }
            guard let permit = breakers[id, default: SourceCircuitBreaker()].begin(at: now()) else {
                circuitSkipped(id)
                continue
            }
            let deadline = start + .milliseconds(source.timeoutMS)
            // These tasks deliberately have explicit lifetimes. A provider ignoring
            // cancellation must not delay returning an adopted result or a deadline.
            let work = Task {
                await source.run(queries: queries, scorer: scorer, config: config, deadline: deadline,
                                 hardDeadline: hardDeadline, output: output)
            }
            let timeout = deadline <= hardDeadline
                ? timer(at: deadline, send: .finished(id, .failed(countsTowardBreaker: true)), to: output) : nil
            active[id] = ActiveSource(permit: permit, work: work, timeout: timeout)
        }
        guard !active.isEmpty else { return .failed }

        var best: SearchMatch?
        var anyHealthy = false
        var anyFailure = false
        var instrumental = false
        eventLoop: for await event in events {
            guard !Task.isCancelled else { return .noMatch }
            switch event {
            case let .match(id, match):
                guard let source = active[id] else { continue }
                let timed = match.lyrics.isSynced
                diagnostic(Diagnostic(kind: .providerResult, provider: id, outcome: timed ? "timeline" : "plain"))
                if best.map({ match.outranks($0) }) ?? true { best = match }
                if timed && (match.direct
                    || (graceTimer == nil && match.canAdoptImmediately(config.orchestration))) {
                    breakers[id]?.end(source.permit, outcome: .healthy, at: now(), policy: config.circuitBreaker)
                    return .timeline(match.lyrics)
                }
                if timed && graceTimer == nil {
                    if config.orchestration.graceWindowMS == 0 { break eventLoop }
                    let graceDeadline = clock.now + .milliseconds(config.orchestration.graceWindowMS)
                    graceTimer = timer(at: graceDeadline, send: .deadline, to: output)
                }
            case let .finished(id, outcome):
                guard let source = active.removeValue(forKey: id) else { continue }
                source.cancel()
                let opened = breakers[id]?.end(source.permit, outcome: outcome, at: now(), policy: config.circuitBreaker) == true
                let status: String
                switch outcome {
                case .healthy:
                    anyHealthy = true
                    status = "finished"
                case .instrumental:
                    instrumental = true
                    status = "instrumental"
                case .failed:
                    anyFailure = true
                    status = "failed"
                case .cancelled: status = "cancelled"
                }
                diagnostic(Diagnostic(kind: .providerResult, provider: id, outcome: status))
                if opened { diagnostic(Diagnostic(kind: .providerCircuitOpen, provider: id, outcome: status)) }
                if active.isEmpty { break eventLoop }
            case .deadline:
                anyFailure = true
                break eventLoop
            }
        }
        guard !Task.isCancelled else { return .noMatch }
        if let best {
            if let source = active[best.source] {
                breakers[best.source]?.end(source.permit, outcome: .healthy, at: now(), policy: config.circuitBreaker)
            }
            return best.lyrics.isSynced ? .timeline(best.lyrics) : .plain(best.lyrics)
        }
        if instrumental { return .instrumental }
        return anyFailure && !anyHealthy ? .failed : .noMatch
    }

    private func canStart(_ source: SearchSource) -> Bool {
        let id = source.provider.id
        if breakers[id]?.isAvailable(at: now()) != false { return true }
        circuitSkipped(id)
        return false
    }

    public func manualCandidates(
        for track: MusicTrack, title: String, artist: String, fuzzyMatch: Bool,
        customHTTPProvider: CustomHTTPProvider? = nil
    ) async throws -> [ManualLyricsCandidate] {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return [] }
        let config = repository.snapshot()
        let normalize = LyricsQualityScorer.normalized
        let includeDirect = normalize(title) == normalize(track.title) && normalize(artist) == normalize(track.artist)
        let sources = providers(including: customHTTPProvider).compactMap { provider -> SearchSource? in
            guard includeDirect || provider.id != .amllTTML else { return nil }
            return SearchSource(provider: provider, track: track, config: config)
        }
        guard !sources.isEmpty else { throw ManualLyricsError.unavailable }
        let queries = LyricsSearchQuery.variants(
            for: track, aliases: config.singerAliases, fuzzyMatch: fuzzyMatch, title: title, artist: artist
        )
        let (events, output) = AsyncStream<ManualSearchEvent>.makeStream()
        let start = ContinuousClock.now
        let deadline = start + .milliseconds(config.orchestration.hardTimeoutMS)
        let timeout = Task {
            do {
                try await ContinuousClock().sleep(until: deadline)
                output.yield(.deadline)
            } catch {}
        }
        let tasks = sources.map { source in
            Task {
                let budget = SourceSearchBudget(
                    sourceDeadline: min(deadline, start + .milliseconds(source.timeoutMS)), hardDeadline: deadline
                )
                do {
                    let candidates = try await source.manualCandidates(queries: queries, config: config, budget: budget)
                    output.yield(.completed(candidates))
                } catch {
                    output.yield(.failed)
                }
            }
        }
        defer {
            output.finish()
            timeout.cancel()
            tasks.forEach { $0.cancel() }
        }
        var completed = 0
        var anyHealthy = false
        var results: [ManualLyricsCandidate] = []
        search: for await event in events {
            try Task.checkCancellation()
            switch event {
            case let .completed(candidates):
                anyHealthy = true
                results += candidates
            case .failed: break
            case .deadline: break search
            }
            completed += 1
            if completed == sources.count { break }
        }
        try Task.checkCancellation()
        guard anyHealthy else { throw ManualLyricsError.unavailable }
        return results.sorted(by: ManualLyricsCandidate.ranksBefore)
    }

    private func providers(including customProvider: CustomHTTPProvider?) -> [any LyricsProviderProtocol] {
        guard let customProvider else { return providers }
        return providers.filter { $0.id != .customHTTP } + [customProvider]
    }

    public func lyrics(for choice: ManualLyricsCandidate) async throws -> Lyrics {
        if let inlineLyrics = choice.candidate.inlineLyrics { return inlineLyrics }
        return try await fetchSelection(choice.candidate.provider, token: choice.candidate.serviceToken, query: choice.query)
    }

    func restoreManualSelection(_ selection: ManualLyricSelection, for track: MusicTrack, fuzzyMatch: Bool) async -> LyricPresentation {
        do {
            let query = LyricsSearchQuery(track: track, title: track.title, artist: track.artist, fuzzyMatch: fuzzyMatch)
            return try await fetchSelection(selection.provider, token: selection.serviceToken, query: query).presentation
        } catch LyricsProviderError.notFound {
            return .noMatch
        } catch LyricsProviderError.instrumental {
            return .instrumental
        } catch {
            return .failed
        }
    }

    private func fetchSelection(_ id: LyricProviderID, token: String, query: LyricsSearchQuery) async throws -> Lyrics {
        try Task.checkCancellation()
        let config = repository.snapshot()
        guard let provider = providers.first(where: { $0.id == id }),
              let source = SearchSource(provider: provider, track: query.track, config: config) else {
            throw LyricsProviderError.notFound
        }
        let timeout = Double(min(source.timeoutMS, config.orchestration.hardTimeoutMS)) / 1_000
        let lyrics: Lyrics
        if id == .amllTTML {
            guard token == query.track.stableKey?.rawExternalIDForAMLL,
                  let direct = try await provider.lookupDirect(track: query.track, config: config, timeout: timeout) else {
                throw LyricsProviderError.notFound
            }
            lyrics = direct
        } else {
            lyrics = try await provider.fetchLyrics(token: token, query: query, config: config, timeout: timeout)
        }
        try Task.checkCancellation()
        guard lyrics.hasVisibleText else { throw LyricsProviderError.invalidResponse }
        return lyrics
    }
}

private enum ManualSearchEvent: Sendable {
    case completed([ManualLyricsCandidate]), failed, deadline
}

private extension ManualLyricsCandidate {
    static func ranksBefore(_ left: Self, _ right: Self) -> Bool {
        if left.matchScore != right.matchScore { return left.matchScore > right.matchScore }
        return left.id < right.id
    }
}

private struct ActiveSource {
    let permit: SourceCircuitBreaker.Permit
    let work: Task<Void, Never>
    let timeout: Task<Void, Never>?

    func cancel() {
        work.cancel()
        timeout?.cancel()
    }
}

private enum SearchEvent: Sendable {
    case match(LyricProviderID, SearchMatch)
    case finished(LyricProviderID, SourceSearchOutcome)
    case deadline
}

private func timer(
    at deadline: ContinuousClock.Instant, send event: SearchEvent, to output: AsyncStream<SearchEvent>.Continuation
) -> Task<Void, Never> {
    Task {
        do {
            try await ContinuousClock().sleep(until: deadline)
            output.yield(event)
        } catch {}
    }
}

private struct SearchMatch: Sendable {
    let lyrics: Lyrics
    let metadataScore: Double
    let qualityScore: Double
    let priority: Int
    let source: LyricProviderID
    let direct: Bool

    func outranks(_ other: Self) -> Bool {
        if lyrics.isSynced != other.lyrics.isSynced { return lyrics.isSynced }
        if qualityScore != other.qualityScore { return qualityScore > other.qualityScore }
        if priority != other.priority { return priority < other.priority }
        return source.rawValue < other.source.rawValue
    }

    func canAdoptImmediately(_ policy: LyricsRemoteConfig.Orchestration) -> Bool {
        metadataScore >= policy.earlyAcceptMinScore
            && (!policy.requireWordAndTransForInstantWin
                || (lyrics.metadata.hasWordByWord && lyrics.metadata.hasTranslation))
    }
}

private struct SearchSource: Sendable {
    let provider: any LyricsProviderProtocol
    let timeoutMS: Int
    private let priority: Int
    private let preferAliasedQuery: Bool
    private let maxCandidates: Int
    private let direct: Bool

    init?(provider: any LyricsProviderProtocol, track: MusicTrack, config: LyricsRemoteConfig) {
        self.provider = provider
        direct = provider.id == .amllTTML
        if direct {
            guard config.amll.enabled, config.amll.timeoutMS > 0,
                  track.stableKey?.rawExternalIDForAMLL != nil else { return nil }
            timeoutMS = config.amll.timeoutMS
            priority = Int.min
            preferAliasedQuery = false
            maxCandidates = 1
        } else {
            let policy = provider.id == .customHTTP ? config.customHTTPPolicy
                : config.providers.first { $0.id == provider.id.rawValue }
            guard provider.id != .localFile, let policy,
                  policy.enabled, policy.timeoutMS > 0, policy.maxCandidates > 0 else { return nil }
            timeoutMS = provider.id == .customHTTP ? min(policy.timeoutMS, CustomHTTPProvider.timeoutMS) : policy.timeoutMS
            priority = policy.priority
            preferAliasedQuery = policy.preferAliasedQuery
            maxCandidates = policy.maxCandidates
        }
    }

    func run(
        queries: [LyricsSearchQuery], scorer: LyricsQualityScorer, config: LyricsRemoteConfig,
        deadline sourceDeadline: ContinuousClock.Instant, hardDeadline: ContinuousClock.Instant,
        output: AsyncStream<SearchEvent>.Continuation
    ) async {
        let budget = SourceSearchBudget(
            sourceDeadline: direct ? min(sourceDeadline, hardDeadline) : sourceDeadline,
            hardDeadline: hardDeadline
        )
        func emit(_ lyrics: Lyrics, score: Double) throws {
            _ = try budget.remainingTime()
            guard lyrics.lines.contains(where: { !$0.isFilteredOut && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  !direct || lyrics.isSynced else { throw LyricsProviderError.invalidResponse }
            guard lyrics.isSynced || config.featureFlags.enablePlainLyricsFallback else { return }
            output.yield(.match(provider.id, SearchMatch(
                lyrics: lyrics, metadataScore: score, qualityScore: direct ? 1.25 : scorer.quality(lyrics, match: score),
                priority: priority, source: provider.id, direct: direct
            )))
        }

        let outcome: SourceSearchOutcome
        if direct, let track = queries.first?.track {
            do {
                if let lyrics = try await provider.lookupDirect(
                    track: track, config: config, timeout: budget.remainingTime()
                ) {
                    try emit(lyrics, score: 1)
                }
                outcome = .healthy
            } catch {
                outcome = SourceSearchOutcome(error)
            }
        } else {
            outcome = await search(queries: queries, scorer: scorer, config: config, budget: budget, emit: emit)
        }
        guard !Task.isCancelled else { return }
        let finishedAt = ContinuousClock().now
        if finishedAt >= sourceDeadline, sourceDeadline <= hardDeadline {
            output.yield(.finished(provider.id, .failed(countsTowardBreaker: true)))
        } else if finishedAt < hardDeadline {
            output.yield(.finished(provider.id, outcome))
        }
    }

    func manualCandidates(
        queries: [LyricsSearchQuery], config: LyricsRemoteConfig, budget: SourceSearchBudget
    ) async throws -> [ManualLyricsCandidate] {
        guard let original = queries.first else { return [] }
        if direct {
            guard let token = original.track.stableKey?.rawExternalIDForAMLL,
                  let lyrics = try await provider.lookupDirect(track: original.track, config: config, timeout: budget.remainingTime()),
                  lyrics.hasVisibleText else { return [] }
            let candidate = LyricsCandidate(provider: provider.id, serviceToken: token, title: original.title,
                                            artist: original.artist, duration: original.track.duration, inlineLyrics: lyrics)
            return [ManualLyricsCandidate(candidate: candidate, matchScore: 1, query: original)]
        }

        let scorer = LyricsQualityScorer(queries: queries, policy: config.scoring)
        var results: [String: ManualLyricsCandidate] = [:]
        var successfulQuery = false
        var lastError: Error?
        for query in orderedQueries(queries) {
            do {
                let candidates = try await provider.searchForSelection(query: query, config: config, timeout: budget.remainingTime())
                successfulQuery = true
                for candidate in candidates where candidate.provider == provider.id && !candidate.serviceToken.isEmpty {
                    guard results[candidate.serviceToken] == nil,
                          candidate.inlineLyrics?.hasVisibleText != false,
                          let score = scorer.match(candidate, enforceThresholds: false) else { continue }
                    results[candidate.serviceToken] = ManualLyricsCandidate(candidate: candidate, matchScore: score, query: query)
                }
            } catch LyricsProviderError.notFound {
                successfulQuery = true
            } catch LyricsProviderError.instrumental {
                successfulQuery = true
            } catch {
                lastError = error
            }
        }
        try Task.checkCancellation()
        if !successfulQuery, let lastError { throw lastError }
        return Array(results.values.sorted(by: ManualLyricsCandidate.ranksBefore).prefix(maxCandidates))
    }

    private func search(
        queries: [LyricsSearchQuery], scorer: LyricsQualityScorer, config: LyricsRemoteConfig,
        budget: SourceSearchBudget, emit: (Lyrics, Double) throws -> Void
    ) async -> SourceSearchOutcome {
        var fetched: Set<String> = []
        var foundLyrics = false
        var outcome = SourceSearchOutcome.healthy
        for query in orderedQueries(queries) {
            do {
                let candidates = try await provider.search(
                    query: query, config: config, timeout: budget.remainingTime()
                )
                let ranked = candidates.prefix(maxCandidates).compactMap { candidate -> (LyricsCandidate, Double)? in
                    guard candidate.provider == provider.id, let score = scorer.match(candidate) else { return nil }
                    return (candidate, score)
                }.sorted { left, right in
                    let leftQuality = left.0.inlineLyrics.map { scorer.quality($0, match: left.1) } ?? left.1
                    let rightQuality = right.0.inlineLyrics.map { scorer.quality($0, match: right.1) } ?? right.1
                    return leftQuality > rightQuality
                }
                for (candidate, score) in ranked {
                    do {
                        if let lyrics = candidate.inlineLyrics {
                            try emit(lyrics, score)
                        } else {
                            guard !fetched.contains(candidate.serviceToken) else { continue }
                            let lyrics = try await provider.fetchLyrics(
                                token: candidate.serviceToken, query: query, config: config,
                                timeout: budget.remainingTime()
                            )
                            fetched.insert(candidate.serviceToken)
                            try emit(lyrics, score)
                        }
                        foundLyrics = true
                    } catch {
                        outcome = outcome.combining(SourceSearchOutcome(error))
                    }
                }
            } catch {
                outcome = outcome.combining(SourceSearchOutcome(error))
            }
        }
        return foundLyrics ? .healthy : outcome
    }

    private func orderedQueries(_ queries: [LyricsSearchQuery]) -> [LyricsSearchQuery] {
        // One custom HTTP request carries both the original names and aliases.
        if provider.id == .customHTTP { return Array(queries.prefix(1)) }
        if preferAliasedQuery { return Array(queries.dropFirst()) + queries.prefix(1) }
        return queries
    }
}

private struct SourceSearchBudget {
    let sourceDeadline: ContinuousClock.Instant
    let hardDeadline: ContinuousClock.Instant

    func remainingTime() throws -> TimeInterval {
        try Task.checkCancellation()
        let now = ContinuousClock().now
        guard now < hardDeadline else { throw CancellationError() }
        let remaining = now.duration(to: sourceDeadline).components
        let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
        guard seconds > 0 else { throw LyricsProviderError.timedOut }
        return seconds
    }
}
