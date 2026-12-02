#if os(iOS)
import ActivityKit
import Combine
import LyricsEngineKit
import MediaPlayer
import MusicKit
import Observation
import UIKit

@MainActor
@Observable
public final class AppleMusicPlayback {
    public enum Command { case previous, togglePlayback, next }

    private enum PlaybackError: LocalizedError {
        case unavailable

        var errorDescription: String? { "当前无法控制或同步 Apple Music。" }
    }

    private let coordinator: PlaybackCoordinator
    private let authorizationReturned: @MainActor (Bool) -> Void
    public private(set) var authorization = MusicAuthorization.currentStatus
    public private(set) var activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
    public private(set) var requestingAuthorization = false
    public private(set) var waitingForEntry = false
    public private(set) var runningCommand = false
    public private(set) var commandFailed = false
    public private(set) var ratingsUnavailable = false
    private var cachedTrack: ResolvedTrack?
    @ObservationIgnored private var signals: AsyncStream<PlaybackSampleSource>.Continuation?

    private struct ResolvedTrack {
        let entry: AppleMusicTrackSnapshot
        let libraryAccess: Bool
        let track: LyricsEngineKit.MusicTrack
        let localArtwork: UIImage?
    }

    public init(coordinator: PlaybackCoordinator, authorizationReturned: @escaping @MainActor (Bool) -> Void = { _ in }) {
        self.coordinator = coordinator
        self.authorizationReturned = authorizationReturned
    }

    public var isAuthorized: Bool { authorization == .authorized }

    public func requestAuthorization() async {
        guard authorization == .notDetermined, !requestingAuthorization else { return }
        requestingAuthorization = true
        let status = await MusicAuthorization.request()
        authorizationReturned(status == .authorized)
        requestingAuthorization = false
        refreshPermissions()
    }

    public func refreshPermissions() {
        let status = MusicAuthorization.currentStatus
        if status != authorization {
            authorization = status
            ratingsUnavailable = false
        }
        activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        signals?.yield(.musicKitState)
    }

    public func sampleForegroundProgress() async {
        // Queue/state notifications don't deliver periodic playbackTime samples or every seek.
        while !Task.isCancelled {
            signals?.yield(.musicKitState)
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
        }
    }

    public func observe() async {
        let connection = await coordinator.connection
        guard connection.source == .appleMusic, !Task.isCancelled else { return }
        if !isAuthorized {
            clearEntry()
            if await coordinator.projection.track != nil {
                await coordinator.receive(.idle(observedAt: Date()), from: connection)
            }
            return
        }

        let player = SystemMusicPlayer.shared
        let (events, continuation) = AsyncStream.makeStream(
            of: PlaybackSampleSource.self, bufferingPolicy: .bufferingNewest(1)
        )
        signals = continuation
        let queueChanges = player.queue.objectWillChange.sink { _ in continuation.yield(.musicKitQueue) }
        let stateChanges = player.state.objectWillChange.sink { _ in continuation.yield(.musicKitState) }
        defer {
            queueChanges.cancel()
            stateChanges.cancel()
            continuation.finish()
        }

        continuation.yield(.musicKitQueue)
        // Consume after objectWillChange returns so the sample reflects the new value.
        for await source in events {
            guard !Task.isCancelled else { return }
            guard MusicAuthorization.currentStatus == .authorized else {
                refreshPermissions()
                clearEntry()
                await coordinator.receive(.idle(observedAt: Date()), from: connection)
                return
            }
            await coordinator.receive(sample(player: player, source: source), from: connection)
        }
    }

    public func resample() async throws {
        let connection = await coordinator.connection
        guard connection.source == .appleMusic, MusicAuthorization.currentStatus == .authorized else {
            throw PlaybackError.unavailable
        }
        try Task.checkCancellation()
        let observation = sample(player: .shared, source: .intentRefresh)
        await coordinator.receive(observation, from: connection)
    }

    public func isCurrent(_ track: LyricsEngineKit.MusicTrack) -> Bool {
        isAuthorized && !waitingForEntry && cachedTrack?.track == track
    }

    public func localArtwork(for track: LyricsEngineKit.MusicTrack) -> UIImage? {
        guard isAuthorized, MPMediaLibrary.authorizationStatus() == .authorized,
              isCurrent(track) else { return nil }
        return cachedTrack?.localArtwork
    }

    public func run(_ command: Command, for track: LyricsEngineKit.MusicTrack) async {
        try? await runControl(command, for: track)
    }

    public func runControl(_ command: Command, for track: LyricsEngineKit.MusicTrack) async throws {
        guard (await coordinator.connection).source == .appleMusic,
              MusicAuthorization.currentStatus == .authorized, isCurrent(track), !runningCommand else {
            throw PlaybackError.unavailable
        }
        let player = SystemMusicPlayer.shared
        guard player.queue.currentEntry?.id == track.ephemeralID,
              player.state.playbackStatus != .stopped else { throw PlaybackError.unavailable }

        try Task.checkCancellation()
        runningCommand = true
        commandFailed = false
        defer {
            runningCommand = false
            signals?.yield(.musicKitState)
        }
        do {
            switch command {
            case .previous:
                try await player.skipToPreviousEntry()
            case .togglePlayback:
                switch player.state.playbackStatus {
                case .playing: player.pause()
                case .paused: try await player.play()
                default: throw PlaybackError.unavailable
                }
            case .next:
                try await player.skipToNextEntry()
            }
        } catch {
            commandFailed = isCurrent(track)
            throw error
        }
    }

    public func favoriteStatus(for track: LyricsEngineKit.MusicTrack) async -> Bool? {
        guard MusicAuthorization.currentStatus == .authorized, !ratingsUnavailable,
              let rating = AppleMusicRating(track: track) else { return nil }
        do {
            return try await rating.isFavorite()
        } catch {
            handleRatingError(error)
            return nil
        }
    }

    public func setFavorite(_ favorite: Bool, for track: LyricsEngineKit.MusicTrack) async -> Bool? {
        guard MusicAuthorization.currentStatus == .authorized, !ratingsUnavailable,
              isCurrent(track), SystemMusicPlayer.shared.queue.currentEntry?.id == track.ephemeralID,
              let rating = AppleMusicRating(track: track) else { return nil }
        do {
            try await rating.setFavorite(favorite)
            return favorite
        } catch {
            handleRatingError(error)
            return nil
        }
    }

    private func handleRatingError(_ error: Error) {
        guard !Task.isCancelled else { return }
        if error is MusicTokenRequestError {
            ratingsUnavailable = true
        } else if let error = error as? MusicDataRequest.Error, [401, 403].contains(error.status) {
            ratingsUnavailable = true
        }
    }

    private func sample(player: SystemMusicPlayer, source: PlaybackSampleSource) -> PlaybackObservation {
        let status = player.state.playbackStatus
        let entry = player.queue.currentEntry
        let position = player.playbackTime
        let rate = Double(player.state.playbackRate)
        let now = Date()

        if status == .stopped {
            clearEntry()
            return .idle(observedAt: now)
        }
        guard let entry else {
            waitingForEntry = true
            return .unavailable(observedAt: now)
        }

        let snapshot = Self.snapshot(of: entry)
        let libraryAccess = MPMediaLibrary.authorizationStatus() == .authorized
        let resolved: ResolvedTrack
        if let cachedTrack, cachedTrack.entry == snapshot, cachedTrack.libraryAccess == libraryAccess {
            resolved = cachedTrack
        } else {
            if cachedTrack?.track.ephemeralID != snapshot.entryID { commandFailed = false }
            let (item, artwork) = libraryAccess ? Self.libraryFallback(for: snapshot) : (nil, nil)
            resolved = ResolvedTrack(
                entry: snapshot, libraryAccess: libraryAccess,
                track: snapshot.resolve(libraryItem: item), localArtwork: artwork
            )
            cachedTrack = resolved
        }
        waitingForEntry = false
        let playbackStatus: LyricsEngineKit.PlaybackStatus
        switch status {
        case .playing: playbackStatus = .playing
        case .paused: playbackStatus = .paused
        case .stopped: playbackStatus = .stopped
        case .interrupted, .seekingForward, .seekingBackward: playbackStatus = .interrupted
        @unknown default: playbackStatus = .interrupted
        }
        return .track(resolved.track, PlaybackState(
            status: playbackStatus, rawPosition: position, duration: resolved.track.duration,
            playbackRate: rate, observedAt: now, source: source
        ))
    }

    private func clearEntry() {
        waitingForEntry = false
        cachedTrack = nil
        commandFailed = false
    }

    private static func snapshot(of entry: MusicKit.MusicPlayer.Queue.Entry) -> AppleMusicTrackSnapshot {
        let artworkURL = entry.artwork?.url(width: 160, height: 160)
        switch entry.item {
        case let .song(song):
            return AppleMusicTrackSnapshot(
                entryID: entry.id, item: .song(song.id.rawValue), title: song.title, artist: song.artistName,
                album: song.albumTitle, duration: song.duration, isrc: song.isrc,
                artworkURL: artworkURL ?? song.artwork?.url(width: 160, height: 160)
            )
        case let .musicVideo(video):
            return AppleMusicTrackSnapshot(
                entryID: entry.id, item: .musicVideo(video.id.rawValue), title: video.title, artist: video.artistName,
                album: video.albumTitle, duration: video.duration, isrc: video.isrc,
                artworkURL: artworkURL ?? video.artwork?.url(width: 160, height: 160)
            )
        default:
            let song = entry.transientItem as? Song
            return AppleMusicTrackSnapshot(
                entryID: entry.id, title: entry.title, artist: song?.artistName ?? entry.subtitle ?? "",
                album: song?.albumTitle, duration: song?.duration, isrc: song?.isrc, artworkURL: artworkURL
            )
        }
    }

    private static func libraryFallback(
        for entry: AppleMusicTrackSnapshot
    ) -> (AppleMusicTrackSnapshot.LibraryItem?, UIImage?) {
        guard entry.item == nil || entry.artworkURL == nil,
              !entry.title.isEmpty, !entry.artist.isEmpty else { return (nil, nil) }
        if case .musicVideo = entry.item { return (nil, nil) }
        let query = MPMediaQuery.songs()
        query.addFilterPredicate(MPMediaPropertyPredicate(
            value: entry.title, forProperty: MPMediaItemPropertyTitle, comparisonType: .equalTo
        ))
        query.addFilterPredicate(MPMediaPropertyPredicate(
            value: entry.artist, forProperty: MPMediaItemPropertyArtist, comparisonType: .equalTo
        ))
        let items = query.items ?? []
        let match = entry.libraryMatch(in: items.map { item in
            let storeID = item.playbackStoreID
            return AppleMusicTrackSnapshot.LibraryItem(
                persistentID: item.persistentID, title: item.title, artist: item.artist, album: item.albumTitle,
                duration: item.playbackDuration, catalogID: storeID.isEmpty || storeID == "0" ? nil : storeID
            )
        })
        guard let match else { return (nil, nil) }
        let artwork = entry.artworkURL == nil
            ? items.first { $0.persistentID == match.persistentID }?.artwork?.image(at: CGSize(width: 160, height: 160))
            : nil
        return (match, artwork)
    }
}
#endif
