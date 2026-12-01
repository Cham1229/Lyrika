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
    case track(MusicTrack, PlaybackState)

    fileprivate var observedAt: Date {
        switch self {
        case let .idle(observedAt), let .unavailable(observedAt): return observedAt
        case let .track(_, playback): return playback.observedAt
        }
    }
}

public struct PlaybackRound: Hashable, Sendable {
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
    }

    public let kind: Kind
    public let source: PlaybackSource
    public let generation: UInt64
    public let trackKey: String
    public let timestampMilliseconds: Double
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
    public fileprivate(set) var generation: UInt64 = 0
    public fileprivate(set) var revision: UInt64 = 0

    public init() {}

    public func currentLine(at date: Date) -> LyricsLine? {
        guard case let .timeline(timeline) = lyrics,
              let position = playback?.extrapolatedPosition(at: date) else { return nil }
        return timeline.currentLine(at: position)
    }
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
    private var sourceTask: Task<Void, Never>?
    private var lookupTask: Task<Void, Never>?
    private var didStartOnlineLookup = false
    private var didRenderFullscreen = false
    private let lookup: LyricsLookup?
    private let now: @Sendable () -> Date
    private let log: @Sendable (PlaybackTimingEvent) -> Void

    public init(
        source: PlaybackSource = .appleMusic, lookup: LyricsLookup? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        log: @escaping @Sendable (PlaybackTimingEvent) -> Void = { _ in }
    ) {
        connection = PlaybackConnection(source: source, transportGeneration: 0)
        self.lookup = lookup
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

    public func receive(_ observation: PlaybackObservation, from connection: PlaybackConnection) {
        guard connection == self.connection else { return }
        let observedAt = observation.observedAt
        guard observedAt.timeIntervalSince1970.isFinite,
              lastObservationAt.map({ observedAt >= $0 }) ?? true else { return }
        if case let .track(track, _) = observation, track.platform != connection.source.platform { return }
        lastObservationAt = observedAt

        switch observation {
        case .unavailable:
            return
        case .idle:
            setIdle()
        case let .track(track, playback):
            if playback.status == .idle || playback.status == .stopped {
                setIdle()
                break
            }
            let sample = playback.constrained(to: track.duration)
            if projection.round?.trackKey != track.dedupKey {
                playbackGeneration += 1
                let round = PlaybackRound(
                    generation: playbackGeneration, trackKey: track.dedupKey, connectionID: connection.id
                )
                emit(.trackConfirmed, for: round, at: observedAt)
                clearLyrics(withdrawal: projection.round == nil ? nil : round)
                projection.round = round
                projection.playback = sample
                startLookup(for: track, round: round)
            } else if projection.playback?.approximateEqual(to: sample) != true || projection.track != track {
                projection.playback = sample
            }
            projection.phase = .active
            projection.track = track
        }
        publish()
    }

    public func applyLyrics(_ result: LyricPresentation, for round: PlaybackRound) {
        guard projection.round == round, projection.lyrics == .loading else { return }
        switch result {
        case .loading:
            return
        case let .timeline(timeline) where timeline.isSynced:
            projection.lyrics = result
            emit(.timelineReady, for: round)
        case .timeline, .noMatch:
            projection.lyrics = .noMatch
            emit(.noMatch, for: round)
        case .plain:
            projection.lyrics = result
        case .instrumental:
            projection.lyrics = result
            emit(.instrumental, for: round)
        case .failed:
            projection.lyrics = result
            emit(.lookupFailed, for: round)
        }
        publish()
    }

    public func recordFullscreenRender(
        _ line: LyricsLine, for round: PlaybackRound, evaluatedAt: Date, renderedAt: Date = Date()
    ) {
        guard projection.round == round, !didRenderFullscreen,
              projection.currentLine(at: evaluatedAt) == line else { return }
        didRenderFullscreen = true
        emit(.fullscreenRendered, for: round, at: renderedAt)
    }

    private func startLookup(for track: MusicTrack, round: PlaybackRound) {
        guard let lookup else { return }
        lookupTask = Task { [weak self] in
            guard !Task.isCancelled, await self?.beginLookup(for: round) == true else { return }
            let result = await lookup(track) { [weak self] in
                await self?.recordOnlineLookup(for: round)
            }
            await self?.applyLyrics(result, for: round)
        }
    }

    private func beginLookup(for round: PlaybackRound) -> Bool {
        guard projection.round == round, projection.lyrics == .loading else { return false }
        emit(.lookupStarted, for: round)
        return true
    }

    private func recordOnlineLookup(for round: PlaybackRound) {
        guard projection.round == round, projection.lyrics == .loading, !didStartOnlineLookup else { return }
        didStartOnlineLookup = true
        emit(.onlineLookupStarted, for: round)
    }

    private func clearLyrics(withdrawal: PlaybackRound?) {
        lookupTask?.cancel()
        lookupTask = nil
        projection.lyrics = .loading
        didStartOnlineLookup = false
        didRenderFullscreen = false
        if let withdrawal { emit(.lyricsWithdrawn, for: withdrawal) }
    }

    private func emit(_ kind: PlaybackTimingEvent.Kind, for round: PlaybackRound, at date: Date? = nil) {
        log(PlaybackTimingEvent(
            kind: kind, source: connection.source, generation: round.generation, trackKey: round.trackKey,
            timestampMilliseconds: ((date ?? now()).timeIntervalSince1970 * 1_000).rounded()
        ))
    }

    private func setIdle() {
        if projection.phase != .idle { playbackGeneration += 1 }
        clearLyrics(withdrawal: projection.round)
        projection = PlaybackProjection()
        projection.phase = .idle
    }

    private func publish() {
        projectionRevision += 1
        projection.generation = playbackGeneration
        projection.revision = projectionRevision
        for continuation in subscribers.values {
            continuation.yield(projection)
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}
