import Foundation

/// Runs online searches and retains source health across playback rounds.
public actor LyricsSearchEngine {
    private let providers: [any LyricsProviderProtocol]
    private let repository: ConfigRepository
    private let now: @Sendable () -> Date
    private let circuitSkipped: @Sendable (LyricProviderID) -> Void
    private var breakers: [LyricProviderID: SourceCircuitBreaker] = [:]
    private var configuredCustomHTTPProvider: CustomHTTPProvider?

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
        guard !Task.isCancelled else { return .noMatch }
        // Failure history belongs to the endpoint and credentials that produced it.
        if !CustomHTTPProvider.hasSameConfiguration(customHTTPProvider, configuredCustomHTTPProvider) {
            configuredCustomHTTPProvider = customHTTPProvider
            breakers.removeValue(forKey: .customHTTP)
        }
        let config = repository.snapshot()
        let providers = customHTTPProvider.map { configured in
            self.providers.filter { $0.id != .customHTTP } + [configured]
        } ?? self.providers
        let sources = providers.compactMap { SearchSource(provider: $0, track: track, config: config) }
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
                breakers[id]?.end(source.permit, outcome: outcome, at: now(), policy: config.circuitBreaker)
                switch outcome {
                case .healthy: anyHealthy = true
                case .instrumental: instrumental = true
                case .failed: anyFailure = true
                case .cancelled: break
                }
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
        let budget = SourceSearchBudget(sourceDeadline: sourceDeadline, hardDeadline: hardDeadline)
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

    private func search(
        queries: [LyricsSearchQuery], scorer: LyricsQualityScorer, config: LyricsRemoteConfig,
        budget: SourceSearchBudget, emit: (Lyrics, Double) throws -> Void
    ) async -> SourceSearchOutcome {
        // One v1 request already carries the original names and their aliases.
        let ordered = provider.id == .customHTTP ? Array(queries.prefix(1))
            : preferAliasedQuery ? Array(queries.dropFirst()) + queries.prefix(1) : queries
        var fetched: Set<String> = []
        var foundLyrics = false
        var outcome = SourceSearchOutcome.healthy
        for query in ordered {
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
