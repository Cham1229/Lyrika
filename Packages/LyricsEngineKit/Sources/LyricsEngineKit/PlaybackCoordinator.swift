import Foundation

public enum PlaybackSource: String, Sendable {
    case appleMusic, spotifyAppRemote, spotifyWeb

    public var platform: MusicPlatform {
        self == .appleMusic ? .appleMusic : .spotify
    }
}

public struct PlaybackConnection: Equatable, Sendable {
    public let source: PlaybackSource
    public let transportGeneration: UInt64
    fileprivate let id = UUID()
}

public enum PlaybackObservation: Sendable {
    case unavailable(observedAt: Date)
    case idle(observedAt: Date)
    case reconnecting(observedAt: Date)
    case track(MusicTrack, PlaybackState)

    fileprivate var observedAt: Date {
        switch self {
        case let .idle(observedAt), let .unavailable(observedAt), let .reconnecting(observedAt): return observedAt
        case let .track(_, playback): return playback.observedAt
        }
    }
}

public struct PlaybackRound: Hashable, Sendable {
    public let id = UUID()
    public let generation: UInt64
    public let trackKey: String
    fileprivate let connectionID: UUID
}

public enum LyricPresentation: Codable, Equatable, Sendable {
    case loading
    case timeline(Lyrics)
    case plain(Lyrics)
    case noMatch
    case instrumental
    case failed
}

public struct PlaybackTimingEvent: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case trackConfirmed, lyricsWithdrawn, lookupStarted, onlineLookupStarted
        case timelineReady, fullscreenRendered, noMatch, instrumental, lookupFailed
        case providerResult, providerCircuitOpen, reconnectRecovered
    }

    public let kind: Kind
    public let source: PlaybackSource
    public let generation: UInt64
    public let trackKey: String
    public let timestampMilliseconds: Double
    public let monotonicMilliseconds: Double
    public let position: TimeInterval?
    public let detail: [String: String]
}

public struct PlaybackProjection: Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case coldSyncing
        case idle
        case active
    }

    public fileprivate(set) var phase: Phase = .coldSyncing
    public fileprivate(set) var track: MusicTrack?
    public fileprivate(set) var playback: PlaybackState?
    public fileprivate(set) var round: PlaybackRound?
    public fileprivate(set) var lyrics: LyricPresentation = .loading
    public fileprivate(set) var trackOffsetSeconds: TimeInterval = 0
    public fileprivate(set) var globalDelayMS = 0
    public fileprivate(set) var hasLocalLyrics = false
    public fileprivate(set) var isMarkedInstrumental = false
    public fileprivate(set) var fuzzyMatch = false
    public fileprivate(set) var isReconnecting = false
    public fileprivate(set) var isPendingSync = false
    public fileprivate(set) var lastConfirmedAt: Date?
    public fileprivate(set) var generation: UInt64 = 0
    public fileprivate(set) var revision: UInt64 = 0

    public init() {}

    public func currentLine(at date: Date) -> LyricsLine? {
        guard case let .timeline(timeline) = lyrics,
              let position = effectiveLyricPosition(at: date) else { return nil }
        return timeline.currentLine(at: position)
    }

    public func effectiveLyricPosition(at date: Date) -> TimeInterval? {
        guard let position = playback?.extrapolatedPosition(at: date) else { return nil }
        if case let .timeline(timeline) = lyrics {
            return timeline.effectivePosition(position, trackOffsetSeconds: trackOffsetSeconds, globalDelayMS: globalDelayMS)
        }
        return position + trackOffsetSeconds + Double(globalDelayMS) / 1_000
    }
}

public enum ManualLyricsError: Error, Equatable, Sendable {
    case trackChanged, unavailable, invalidLyrics, markedInstrumental
}

public actor PlaybackCoordinator {
    /// The loader starts with local/cache lookup and reports its first online request, if needed.
    public typealias LyricsLookup = @Sendable (
        _ track: MusicTrack, _ onlineRequestStarted: @escaping @Sendable () async -> Void
    ) async -> LyricPresentation

    public private(set) var connection: PlaybackConnection
    public private(set) var projection = PlaybackProjection()
    private var subscribers: [UUID: AsyncStream<PlaybackProjection>.Continuation] = [:]
    private var playbackGeneration: UInt64 = 0
    private var projectionRevision: UInt64 = 0
    private var lastObservationAt: Date?
    private var lastObservationSequence: UInt64?
    private var sourceTask: Task<Void, Never>?
    private var lookupTask: Task<Void, Never>?
    private var lookupID: UUID?
    private var pendingChoiceID: UUID?
    private var autoCacheRevision: UInt64 = 0
    private var didStartOnlineLookup = false
    private var didRenderFullscreen = false
    private var trackOverride = UserTrackOverride(trackKey: nil)
    private var fuzzyMatch: Bool
    private var globalDelayMS: Int
    private var carPlayDelayOverrideMS: Int?
    private var sourceLyrics: LyricPresentation = .loading
    private var lyricsDisplayOptions: LyricsDisplayOptions
    private let lyricsTextEnhancer: LyricsTextEnhancer
    private var generatedTranslations: (input: LyricsTranslationInput, lines: [Int: String])?
    private var storage: LyricsPlaybackStorage?
    private let searchEngine: LyricsSearchEngine?
    private let customHTTPProvider: @Sendable () -> CustomHTTPProvider?
    private let persistFuzzyMatch: @Sendable (Bool) -> Void
    private let persistGlobalDelayMS: @Sendable (Int) -> Void
    private let lookup: LyricsLookup?
    private let now: @Sendable () -> Date
    private let log: @Sendable (PlaybackTimingEvent) -> Void

    public init(
        source: PlaybackSource = .appleMusic, lookup: LyricsLookup? = nil,
        lyricsDirectory: URL? = nil, sharedLyricsDirectory: URL? = nil,
        fuzzyMatch: Bool = false, globalDelayMS: Int = 0, searchEngine: LyricsSearchEngine? = nil,
        customHTTPProvider: @escaping @Sendable () -> CustomHTTPProvider? = { nil },
        persistFuzzyMatch: @escaping @Sendable (Bool) -> Void = { _ in },
        persistGlobalDelayMS: @escaping @Sendable (Int) -> Void = { _ in },
        lyricsDisplayOptions: LyricsDisplayOptions = .init(),
        lyricsTextEnhancer: LyricsTextEnhancer = .init(),
        now: @escaping @Sendable () -> Date = { Date() },
        log: @escaping @Sendable (PlaybackTimingEvent) -> Void = { _ in }
    ) {
        connection = PlaybackConnection(source: source, transportGeneration: 0)
        self.lookup = lookup
        self.fuzzyMatch = fuzzyMatch
        projection.fuzzyMatch = fuzzyMatch
        let delay = min(max(globalDelayMS, -5_000), 5_000)
        self.globalDelayMS = delay
        projection.globalDelayMS = delay
        storage = lyricsDirectory.map { LyricsPlaybackStorage(directory: $0, sharedLyricsDirectory: sharedLyricsDirectory) }
        self.searchEngine = searchEngine
        self.customHTTPProvider = customHTTPProvider
        self.persistFuzzyMatch = persistFuzzyMatch
        self.persistGlobalDelayMS = persistGlobalDelayMS
        self.lyricsDisplayOptions = lyricsDisplayOptions
        self.lyricsTextEnhancer = lyricsTextEnhancer
        self.now = now
        self.log = log
    }

    deinit {
        sourceTask?.cancel()
        lookupTask?.cancel()
    }

    public func projections() -> AsyncStream<PlaybackProjection> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: PlaybackProjection.self, bufferingPolicy: .bufferingNewest(1)
        )
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        subscribers[id] = continuation
        continuation.yield(projection)
        return stream
    }

    /// Waits for lyric selection started by a playback sample, within the caller's budget.
    /// A track or source change invalidates the request.
    public func waitForLyrics(in round: PlaybackRound, timeout: Duration) async throws -> PlaybackProjection? {
        try Task.checkCancellation()
        guard projection.round == round else { return nil }
        guard projection.lyrics == .loading else { return projection }
        let updates = projections()
        let ready = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await update in updates {
                    guard update.round == round else { return false }
                    if update.lyrics != .loading { return true }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
        try Task.checkCancellation()
        guard ready, projection.round == round, projection.lyrics != .loading else { return nil }
        return projection
    }

    /// Replaces the connection even when reopening the same transport. A stream adapter
    /// should release its listener or polling task in its continuation's onTermination.
    @discardableResult
    public func selectSource(
        _ source: PlaybackSource,
        observe: (@Sendable () -> AsyncStream<PlaybackObservation>)? = nil
    ) -> PlaybackConnection {
        playbackGeneration += 1
        let connection = PlaybackConnection(source: source, transportGeneration: self.connection.transportGeneration + 1)
        clearLyrics(withdrawal: projection.round)
        self.connection = connection
        sourceTask?.cancel()
        sourceTask = nil
        lastObservationAt = nil
        lastObservationSequence = nil
        trackOverride = UserTrackOverride(trackKey: nil)
        projection = PlaybackProjection()
        publish()
        if let observe {
            sourceTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                for await observation in observe() {
                    guard !Task.isCancelled else { return }
                    await self?.receive(observation, from: connection)
                }
            }
        }
        return connection
    }

    /// Transports with overlapping reads can provide a connection-local sequence
    /// assigned before each request, independently of the playback position's anchor.
    public func receive(
        _ observation: PlaybackObservation, from connection: PlaybackConnection, sequence: UInt64? = nil
    ) {
        guard connection == self.connection else { return }
        let observedAt = observation.observedAt
        guard observedAt.timeIntervalSince1970.isFinite,
              lastObservationAt.map({ observedAt >= $0 }) ?? true else { return }
        if case let .track(track, _) = observation, track.platform != connection.source.platform { return }
        if let sequence {
            guard lastObservationSequence.map({ sequence > $0 }) ?? true else { return }
            lastObservationSequence = sequence
        }
        lastObservationAt = observedAt

        switch observation {
        case .unavailable:
            guard connection.source == .appleMusic, projection.track != nil,
                  !projection.isPendingSync else { return }
            freezePlayback(at: observedAt)
            projection.isPendingSync = true
        case .idle:
            setIdle()
        case .reconnecting:
            guard !projection.isReconnecting else { return }
            freezePlayback(at: observedAt)
            projection.isReconnecting = true
        case let .track(track, playback):
            if playback.status == .idle || playback.status == .stopped {
                setIdle()
                break
            }
            let sample = playback.constrained(to: track.duration)
            projection.lastConfirmedAt = observedAt
            let recovered = projection.isReconnecting
            projection.phase = .active
            let changedTrack = projection.track != track
            projection.track = track
            if projection.round?.trackKey != track.dedupKey {
                playbackGeneration += 1
                let round = PlaybackRound(
                    generation: playbackGeneration, trackKey: track.dedupKey, connectionID: connection.id
                )
                projection.playback = sample
                emit(.trackConfirmed, for: round, detail: ["source": sample.source.rawValue])
                clearLyrics(withdrawal: projection.round == nil ? nil : round)
                projection.round = round
                trackOverride = (try? track.stableKey.flatMap { try storage?.trackOverride(for: $0) })
                    ?? UserTrackOverride(trackKey: track.stableKey)
                reloadLyrics(for: track, round: round)
            } else if projection.isReconnecting || projection.isPendingSync
                || projection.playback?.approximateEqual(to: sample) != true || changedTrack {
                projection.playback = sample
            }
            projection.isReconnecting = false
            projection.isPendingSync = false
            if recovered, let round = projection.round {
                emit(.reconnectRecovered, for: round, detail: ["source": sample.source.rawValue])
            }
        }
        publish()
    }

    private func freezePlayback(at date: Date) {
        guard let playback = projection.playback, playback.isPlaying else { return }
        projection.playback = PlaybackState(
            status: .interrupted, rawPosition: playback.extrapolatedPosition(at: date),
            duration: projection.track?.duration, playbackRate: playback.playbackRate,
            observedAt: date, source: playback.source
        )
    }

    public func applyLyrics(_ result: LyricPresentation, for round: PlaybackRound) {
        guard projection.round == round, projection.lyrics == .loading,
              !trackOverride.isPureMusic, trackOverride.manualSelection == nil else { return }
        presentLyrics(result, for: round)
        publish()
    }

    public func selectManualLyrics(
        _ lyrics: Lyrics, provider: LyricProviderID, serviceToken: String, for round: PlaybackRound
    ) throws {
        guard projection.round == round else { throw ManualLyricsError.trackChanged }
        guard !trackOverride.isPureMusic else { throw ManualLyricsError.markedInstrumental }
        guard lyrics.hasVisibleText, !serviceToken.isEmpty else { throw ManualLyricsError.invalidLyrics }
        try updateTrackOverride(for: round) {
            $0.manualSelection = ManualLyricSelection(
                provider: provider, serviceToken: serviceToken, cachedLyricsSnapshot: lyrics, selectedAt: now()
            )
            $0.localFileName = nil
            $0.localSourceName = nil
        }
        pendingChoiceID = nil
        clearLyrics(withdrawal: nil)
        presentLyrics(lyrics.presentation, for: round)
        publish()
    }

    public func searchManualLyrics(title: String, artist: String, for round: PlaybackRound) async throws -> [ManualLyricsCandidate] {
        guard projection.round == round, let track = projection.track else { throw ManualLyricsError.trackChanged }
        guard !trackOverride.isPureMusic else { throw ManualLyricsError.markedInstrumental }
        guard let searchEngine else { throw ManualLyricsError.unavailable }
        let mode = fuzzyMatch
        let results = try await searchEngine.manualCandidates(
            for: track, title: title, artist: artist, fuzzyMatch: mode, customHTTPProvider: customHTTPProvider()
        )
        guard projection.round == round else { throw ManualLyricsError.trackChanged }
        guard !trackOverride.isPureMusic else { throw ManualLyricsError.markedInstrumental }
        guard fuzzyMatch == mode else { throw CancellationError() }
        return results
    }

    public func selectManualLyrics(_ choice: ManualLyricsCandidate, for round: PlaybackRound) async throws {
        guard projection.round == round, choice.trackKey == round.trackKey else { throw ManualLyricsError.trackChanged }
        guard !trackOverride.isPureMusic else { throw ManualLyricsError.markedInstrumental }
        guard let searchEngine else { throw ManualLyricsError.unavailable }
        let id = UUID()
        pendingChoiceID = id
        defer { if pendingChoiceID == id { pendingChoiceID = nil } }
        let lyrics = try await searchEngine.lyrics(for: choice)
        try Task.checkCancellation()
        guard projection.round == round else { throw ManualLyricsError.trackChanged }
        guard pendingChoiceID == id else { throw CancellationError() }
        try selectManualLyrics(lyrics, provider: choice.candidate.provider, serviceToken: choice.candidate.serviceToken, for: round)
    }

    public func setTrackOffset(_ seconds: TimeInterval, for round: PlaybackRound) throws {
        guard seconds.isFinite else { throw ManualLyricsError.invalidLyrics }
        try updateTrackOverride(for: round) { $0.trackOffsetSeconds = seconds }
        publish()
    }

    public func adjustTrackOffset(by seconds: TimeInterval, for round: PlaybackRound) throws {
        try setTrackOffset(trackOverride.trackOffsetSeconds + seconds, for: round)
    }

    public func setGlobalDelayMS(_ milliseconds: Int) {
        let delay = min(max(milliseconds, -5_000), 5_000)
        guard delay != globalDelayMS else { return }
        globalDelayMS = delay
        persistGlobalDelayMS(delay)
        publish()
    }

    public func setCarPlayDelayOverrideMS(_ milliseconds: Int?) {
        let delay = milliseconds.map { min(max($0, -5_000), 5_000) }
        guard delay != carPlayDelayOverrideMS else { return }
        carPlayDelayOverrideMS = delay
        publish()
    }

    public func setLyricsDisplayOptions(_ options: LyricsDisplayOptions) {
        guard options != lyricsDisplayOptions else { return }
        if options.translationLanguage != lyricsDisplayOptions.translationLanguage {
            generatedTranslations = nil
        }
        lyricsDisplayOptions = options
        updateLyricsDisplay()
        publish()
    }

    public var translationInput: LyricsTranslationInput? {
        guard let round = projection.round, let language = lyricsDisplayOptions.translationLanguage else { return nil }
        switch sourceLyrics {
        case let .timeline(lyrics), let .plain(lyrics):
            return LyricsTranslationInput(round: round, lyrics: lyrics, language: language)
        default:
            return nil
        }
    }

    public func applyTranslations(_ translations: [Int: String], for input: LyricsTranslationInput) {
        guard input == translationInput else { return }
        let eligible = input.requests
        generatedTranslations = (input, translations.filter { eligible[$0.key] != nil })
        updateLyricsDisplay()
        publish()
    }

    public func setInstrumental(_ marked: Bool, for round: PlaybackRound) throws {
        guard projection.round == round, let track = projection.track else { throw ManualLyricsError.trackChanged }
        guard trackOverride.isPureMusic != marked else { return }
        try updateTrackOverride(for: round) { $0.isPureMusic = marked }
        pendingChoiceID = nil
        clearLyrics(withdrawal: nil)
        reloadLyrics(for: track, round: round)
        publish()
    }

    public func importLocalLyrics(_ data: Data, named fileName: String, for round: PlaybackRound) throws {
        guard projection.round == round else { throw ManualLyricsError.trackChanged }
        guard let storage else { throw ManualLyricsError.unavailable }
        let (savedName, lyrics) = try storage.importLyrics(data, named: fileName)
        try updateTrackOverride(for: round) {
            $0.localFileName = savedName
            $0.localSourceName = (fileName as NSString).lastPathComponent
            $0.trackOffsetSeconds = 0
            $0.isPureMusic = false
        }
        applyLocalLyrics(lyrics, for: round)
    }

    public func refreshLocalLyrics(for round: PlaybackRound) throws {
        guard projection.round == round else { throw ManualLyricsError.trackChanged }
        guard !trackOverride.isPureMusic else { throw ManualLyricsError.markedInstrumental }
        guard let fileName = trackOverride.localFileName,
              let lyrics = try storage?.refreshLocalLyrics(named: fileName, sourceName: trackOverride.localSourceName)
        else { throw ManualLyricsError.unavailable }
        applyLocalLyrics(lyrics, for: round)
    }

    public func exportCurrentLyrics(for round: PlaybackRound) throws -> Data {
        guard projection.round == round else { throw ManualLyricsError.trackChanged }
        guard case let .timeline(lyrics) = sourceLyrics, lyrics.hasVisibleText else {
            throw ManualLyricsError.invalidLyrics
        }
        return try LRCExporter.encode(lyrics, trackOffsetSeconds: trackOverride.trackOffsetSeconds)
    }

    private func applyLocalLyrics(_ lyrics: Lyrics, for round: PlaybackRound) {
        pendingChoiceID = nil
        clearLyrics(withdrawal: nil)
        presentLyrics(lyrics.presentation, for: round)
        publish()
    }

    /// The app calls this only after the user confirms the cache action.
    public func clearAutomaticCache() throws {
        try storage?.clearAutomaticCache()
        autoCacheRevision += 1
    }

    public func setFuzzyMatch(_ enabled: Bool) throws {
        guard fuzzyMatch != enabled else { return }
        try clearAutomaticCache()
        fuzzyMatch = enabled
        persistFuzzyMatch(enabled)
        if let track = projection.track, let round = projection.round {
            clearLyrics(withdrawal: nil)
            reloadLyrics(for: track, round: round)
        }
        publish()
    }

    private func updateTrackOverride(for round: PlaybackRound, _ update: (inout UserTrackOverride) -> Void) throws {
        guard projection.round == round else { throw ManualLyricsError.trackChanged }
        var updated = trackOverride
        update(&updated)
        updated.updatedAt = now()
        if updated.trackKey != nil { try storage?.save(updated) }
        trackOverride = updated
    }

    private func reloadLyrics(for track: MusicTrack, round: PlaybackRound) {
        if trackOverride.isPureMusic {
            presentLyrics(.instrumental, for: round)
        } else if let fileName = trackOverride.localFileName, let lyrics = try? storage?.localLyrics(named: fileName) {
            presentLyrics(lyrics.presentation, for: round)
        } else if let selection = trackOverride.manualSelection {
            if let lyrics = selection.cachedLyricsSnapshot, lyrics.hasVisibleText {
                presentLyrics(lyrics.presentation, for: round)
            } else {
                startLookup(for: track, round: round, selection: selection)
            }
        } else if let key = track.stableKey, let cached = storage?.cachedLyrics(for: key, fuzzyMatch: fuzzyMatch) {
            presentLyrics(cached, for: round)
        } else {
            startLookup(for: track, round: round)
        }
    }

    private func presentLyrics(_ result: LyricPresentation, for round: PlaybackRound) {
        switch result {
        case .loading:
            return
        case let .timeline(timeline) where timeline.isSynced:
            sourceLyrics = result
            emit(.timelineReady, for: round)
        case .timeline, .noMatch:
            sourceLyrics = .noMatch
            emit(.noMatch, for: round)
        case .plain:
            sourceLyrics = result
        case .instrumental:
            sourceLyrics = result
            emit(.instrumental, for: round)
        case .failed:
            sourceLyrics = result
            emit(.lookupFailed, for: round)
        }
        if generatedTranslations?.input != translationInput { generatedTranslations = nil }
        updateLyricsDisplay()
    }

    private func updateLyricsDisplay() {
        let translations = generatedTranslations?.lines ?? [:]
        switch sourceLyrics {
        case let .timeline(lyrics):
            projection.lyrics = .timeline(lyricsTextEnhancer.display(
                lyrics, options: lyricsDisplayOptions, translations: translations
            ))
        case let .plain(lyrics):
            projection.lyrics = .plain(lyricsTextEnhancer.display(
                lyrics, options: lyricsDisplayOptions, translations: translations
            ))
        default:
            projection.lyrics = sourceLyrics
        }
    }

    public func recordFullscreenRender(
        _ line: LyricsLine, for round: PlaybackRound, evaluatedAt: Date, renderedAt: Date = Date(),
        monotonicMilliseconds: Double = ProcessInfo.processInfo.systemUptime * 1_000
    ) {
        guard projection.round == round, !didRenderFullscreen,
              projection.currentLine(at: evaluatedAt) == line else { return }
        didRenderFullscreen = true
        emit(.fullscreenRendered, for: round, at: renderedAt, monotonicMilliseconds: monotonicMilliseconds)
    }

    private func startLookup(for track: MusicTrack, round: PlaybackRound, selection: ManualLyricSelection? = nil) {
        let searchEngine = searchEngine
        let lookup = lookup
        guard lookup != nil || searchEngine != nil else {
            if selection != nil { presentLyrics(.noMatch, for: round) }
            return
        }
        let id = UUID()
        let cacheRevision = autoCacheRevision
        let fuzzyMatch = fuzzyMatch
        let customHTTPProvider = customHTTPProvider
        let source = connection.source
        let log = log
        let now = now
        let playback = projection.playback
        lookupID = id
        lookupTask = Task { [weak self] in
            guard !Task.isCancelled, await self?.beginLookup(for: round, id: id) == true else { return }
            let started: @Sendable () async -> Void = { [weak self] in
                await self?.recordOnlineLookup(for: round, id: id)
            }
            let result: LyricPresentation
            if let selection {
                if let searchEngine {
                    await started()
                    result = await searchEngine.restoreManualSelection(selection, for: track, fuzzyMatch: fuzzyMatch)
                } else {
                    result = .noMatch
                }
            } else if let lookup {
                result = await lookup(track, started)
            } else if let searchEngine {
                result = await searchEngine.lookup(
                    track, fuzzyMatch: fuzzyMatch, customHTTPProvider: customHTTPProvider(), onlineRequestStarted: started,
                    diagnostic: { diagnostic in
                        let date = now()
                        log(PlaybackTimingEvent(
                            kind: diagnostic.kind, source: source, generation: round.generation, trackKey: round.trackKey,
                            timestampMilliseconds: (date.timeIntervalSince1970 * 1_000).rounded(),
                            monotonicMilliseconds: ProcessInfo.processInfo.systemUptime * 1_000,
                            position: playback?.extrapolatedPosition(at: date),
                            detail: ["provider": diagnostic.provider.rawValue, "outcome": diagnostic.outcome]
                        ))
                    }
                )
            } else {
                result = .failed
            }
            await self?.finishLookup(result, for: round, id: id, cacheRevision: cacheRevision, selection: selection)
        }
    }

    private func beginLookup(for round: PlaybackRound, id: UUID) -> Bool {
        guard lookupID == id, projection.round == round, projection.lyrics == .loading else { return false }
        emit(.lookupStarted, for: round)
        return true
    }

    private func recordOnlineLookup(for round: PlaybackRound, id: UUID) {
        guard lookupID == id, projection.round == round, projection.lyrics == .loading, !didStartOnlineLookup else { return }
        didStartOnlineLookup = true
        emit(.onlineLookupStarted, for: round)
    }

    private func finishLookup(
        _ result: LyricPresentation, for round: PlaybackRound, id: UUID, cacheRevision: UInt64,
        selection: ManualLyricSelection?
    ) {
        guard lookupID == id, projection.round == round else { return }
        lookupID = nil
        lookupTask = nil
        if let selection {
            switch result {
            case let .timeline(lyrics), let .plain(lyrics):
                try? updateTrackOverride(for: round) {
                    $0.manualSelection = ManualLyricSelection(
                        provider: selection.provider, serviceToken: selection.serviceToken,
                        cachedLyricsSnapshot: lyrics, selectedAt: selection.selectedAt
                    )
                }
            default: break
            }
        } else if cacheRevision == autoCacheRevision, let key = projection.track?.stableKey {
            try? storage?.cache(result, for: key, fuzzyMatch: fuzzyMatch)
        }
        guard projection.lyrics == .loading else { return }
        presentLyrics(result, for: round)
        publish()
    }

    private func clearLyrics(withdrawal: PlaybackRound?) {
        lookupTask?.cancel()
        lookupTask = nil
        lookupID = nil
        sourceLyrics = .loading
        projection.lyrics = .loading
        didStartOnlineLookup = false
        didRenderFullscreen = false
        if let withdrawal {
            generatedTranslations = nil
            emit(.lyricsWithdrawn, for: withdrawal)
        }
    }

    private func emit(
        _ kind: PlaybackTimingEvent.Kind, for round: PlaybackRound, at date: Date? = nil,
        monotonicMilliseconds: Double = ProcessInfo.processInfo.systemUptime * 1_000, detail: [String: String] = [:]
    ) {
        let wall = date ?? now()
        log(PlaybackTimingEvent(
            kind: kind, source: connection.source, generation: round.generation, trackKey: round.trackKey,
            timestampMilliseconds: (wall.timeIntervalSince1970 * 1_000).rounded(),
            monotonicMilliseconds: monotonicMilliseconds, position: projection.playback?.extrapolatedPosition(at: wall),
            detail: detail
        ))
    }

    private func setIdle() {
        if projection.phase != .idle { playbackGeneration += 1 }
        clearLyrics(withdrawal: projection.round)
        trackOverride = UserTrackOverride(trackKey: nil)
        projection = PlaybackProjection()
        projection.phase = .idle
    }

    private func publish() {
        projectionRevision += 1
        projection.generation = playbackGeneration
        projection.revision = projectionRevision
        projection.trackOffsetSeconds = projection.round == nil ? 0 : trackOverride.trackOffsetSeconds
        projection.globalDelayMS = carPlayDelayOverrideMS ?? globalDelayMS
        projection.hasLocalLyrics = projection.round != nil && trackOverride.localFileName != nil
        projection.isMarkedInstrumental = projection.round != nil && trackOverride.isPureMusic
        projection.fuzzyMatch = fuzzyMatch
        for continuation in subscribers.values {
            continuation.yield(projection)
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}

extension Lyrics {
    public func effectivePosition(
        _ playbackPosition: TimeInterval, trackOffsetSeconds: TimeInterval, globalDelayMS: Int = 0
    ) -> TimeInterval {
        playbackPosition + trackOffsetSeconds + Double(globalDelayMS) / 1_000 + Double(lrcOffsetMS) / 1_000
    }

    var hasVisibleText: Bool {
        lines.contains { !$0.isFilteredOut && $0.text.contains { !$0.isWhitespace } }
    }

    var presentation: LyricPresentation { isSynced ? .timeline(self) : .plain(self) }
}
