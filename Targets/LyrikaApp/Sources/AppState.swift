import Foundation
import Observation
import LyricsEngineKit
import LyrikaAppleMusic
import LyrikaPlatformKit
import LyrikaSpotifyAppRemote
import LyrikaSpotifyWeb
import MusicKit

@MainActor
@Observable
final class AppState {
    let coordinator: PlaybackCoordinator
    let acceptanceLogger: AcceptanceLogger
    private let settings: LyrikaSettingsStore
    private let snapshotPublication: PlaybackSnapshotPublication
    private let appleMusic: AppleMusicPlayback
    private let spotifyQuick: SpotifyAppRemotePlayback
    private let spotifyWeb: SpotifyWebPlayback
    private(set) var playback = PlaybackProjection()
    private(set) var selectedSource: PlaybackSource
    private(set) var isSwitchingSource = false
    private(set) var openedLyricsFile: LocalLyricsFile?
    var lyricsFileOpenProblem: LyricsActionProblem?
    private(set) var isBindingOpenedLyricsFile = false
    private let actions = AppActionQueue()
    private var lyricsFileOpenID: UUID?
    @ObservationIgnored lazy var surfaces = PlaybackSurfaces(state: self)
    @ObservationIgnored private var appleObservation: Task<Void, Never>?
    @ObservationIgnored private var startup: Task<Void, Never>?
    var lyricsReportingEnabled = false
    @ObservationIgnored private var refreshLiveActivity: (@MainActor (Bool?, Bool?) async throws -> Void)?
    @ObservationIgnored private var toggleLiveActivity: (@MainActor (ActionType) async throws -> Void)?
    @ObservationIgnored private var showFloatingLyrics: (@MainActor (ActionType, OpenPlayerType?) async throws -> Void)?
    @ObservationIgnored private var queryFloatingLyrics: (@MainActor () -> Bool)?

    init(coordinator: PlaybackCoordinator, acceptanceLogger: AcceptanceLogger, initialSource: PlaybackSource? = nil) {
        let settings = LyrikaSettingsStore(defaults: LyrikaSettingsStore.current.defaults, legacyDefaults: .standard)
        self.settings = settings
        self.coordinator = coordinator
        self.acceptanceLogger = acceptanceLogger
        let appleMusic = AppleMusicPlayback(coordinator: coordinator) { authorized in
            acceptanceLogger.record("auth_return", source: .appleMusic, detail: ["authorized": String(authorized)])
        }
        self.appleMusic = appleMusic
        let spotifyQuick = SpotifyAppRemotePlayback(coordinator: coordinator, transport: SpotifyAppRemoteTransport())
        self.spotifyQuick = spotifyQuick
        snapshotPublication = PlaybackSnapshotPublication(coordinator: coordinator) { [weak appleMusic] track in
            appleMusic?.localArtwork(for: track)
        } spotifyArtwork: { [weak spotifyQuick] round in
            try await spotifyQuick?.artworkJPEG(for: round)
        }
        spotifyWeb = SpotifyWebPlayback(coordinator: coordinator) {
            acceptanceLogger.record("auth_return", source: .spotifyWeb)
        }
        selectedSource = initialSource ?? settings.selectedSource
        snapshotPublication.artworkDidChange = { [weak self] in
            guard let self else { return }
            surfaces.receive(playback)
        }
    }

    deinit {
        appleObservation?.cancel()
    }

    func startPlayback() async {
        if let startup {
            await startup.value
            return
        }
        let task = Task { await activate(selectedSource) }
        startup = task
        await task.value
    }

    func selectPlaybackSource(_ source: PlaybackSource) async {
        try? await actions.run { [self] in
            await startPlayback()
            try Task.checkCancellation()
            guard selectedSource != source else { return }
            snapshotPublication.setWidgetPremiumNotice(false)
            await activate(source)
        }
    }

    func refreshAppleMusicObservation() {
        guard startup != nil, selectedSource == .appleMusic, !isSwitchingSource else { return }
        startAppleObservation()
    }

    var displayedTrack: LyricsEngineKit.MusicTrack? {
        guard !isSwitchingSource, playback.phase == .active,
              let track = playback.track, track.platform == selectedSource.platform else { return nil }
        if selectedSource == .appleMusic && !appleMusic.isCurrent(track) { return nil }
        return track
    }

    var appleMusicStatus: (
        authorization: MusicAuthorization.Status, isAuthorized: Bool, requestingAuthorization: Bool,
        waitingForEntry: Bool, runningCommand: Bool, commandFailed: Bool, ratingsUnavailable: Bool
    ) {
        (appleMusic.authorization, appleMusic.isAuthorized, appleMusic.requestingAuthorization,
         appleMusic.waitingForEntry, appleMusic.runningCommand, appleMusic.commandFailed, appleMusic.ratingsUnavailable)
    }

    var spotifyQuickStatus: (availability: SpotifyAppRemoteAvailability, status: SpotifyAppRemotePlayback.Status) {
        (spotifyQuick.availability, spotifyQuick.status)
    }

    var spotifyWebStatus: (
        clientID: String?, isAuthorizing: Bool, isSendingControl: Bool, requiresPremium: Bool,
        settingsMessage: String?, statusMessage: String?
    ) {
        (spotifyWeb.clientID, spotifyWeb.isAuthorizing, spotifyWeb.isSendingControl, spotifyWeb.requiresPremium,
         spotifyWeb.settingsMessage, spotifyWeb.statusMessage)
    }

    func sampleAppleMusicForegroundProgress() async {
        await appleMusic.sampleForegroundProgress()
    }

    func setPhoneCallActive(_ active: Bool) {
        spotifyWeb.setPhoneCallActive(active)
    }

    func requestAppleMusicAuthorization() async {
        await appleMusic.requestAuthorization()
    }

    func retrySpotifyQuickMode() {
        spotifyQuick.retry()
    }

    func loadSpotifyWebConnection() async {
        await spotifyWeb.loadConnection()
    }

    func authorizeSpotifyWeb(clientID: String) async {
        guard await spotifyWeb.authorize(clientID: clientID) else { return }
        // An authorization already saved by the session must start its own observation.
        let activation = actions.enqueue { [self] in
            await startPlayback()
            snapshotPublication.setWidgetPremiumNotice(false)
            await activate(.spotifyWeb)
        }
        _ = await activation.result
    }

    func disconnectSpotifyWeb() async {
        try? await actions.run { [self] in await spotifyWeb.disconnect() }
    }

    func appleMusicFavoriteStatus(for track: LyricsEngineKit.MusicTrack) async -> Bool? {
        await appleMusic.favoriteStatus(for: track)
    }

    func setAppleMusicFavorite(_ isFavorite: Bool, for track: LyricsEngineKit.MusicTrack) async -> Bool? {
        await appleMusic.setFavorite(isFavorite, for: track)
    }

    func spotifyWebFavoriteStatus(for track: LyricsEngineKit.MusicTrack) async throws -> Bool {
        try await spotifyWeb.isSaved(track)
    }

    func setSpotifyWebFavorite(_ isFavorite: Bool, for track: LyricsEngineKit.MusicTrack) async throws {
        try await spotifyWeb.setSaved(isFavorite, track: track)
    }

    func setSceneActive(_ active: Bool) {
        surfaces.liveActivity.setSceneActive(active)
        spotifyQuick.setSceneActive(active)
        spotifyWeb.setSceneActive(active)
        if active {
            appleMusic.refreshPermissions()
            surfaces.requestResample(reason: "foreground")
        }
    }

    private func activate(_ source: PlaybackSource) async {
        guard !isSwitchingSource else { return }
        isSwitchingSource = true
        defer { isSwitchingSource = false }

        appleObservation?.cancel()
        await appleObservation?.value
        appleObservation = nil
        spotifyQuick.stop()
        spotifyWeb.stop()
        playback = PlaybackProjection()
        surfaces.receive(playback)
        selectedSource = source
        settings.selectedSource = source

        switch source {
        case .appleMusic:
            await coordinator.selectSource(.appleMusic)
            startAppleObservation()
        case .spotifyAppRemote:
            let connection = await coordinator.selectSource(.spotifyAppRemote)
            spotifyQuick.start(connection: connection)
        case .spotifyWeb:
            await spotifyWeb.start()
        }
    }

    private func startAppleObservation() {
        let previous = appleObservation
        previous?.cancel()
        appleObservation = Task { [appleMusic] in
            await previous?.value
            guard !Task.isCancelled else { return }
            await appleMusic.observe()
        }
    }

    func observePlayback() async {
        for await projection in await coordinator.projections() {
            guard !Task.isCancelled else { return }
            playback = projection
            surfaces.receive(projection)
        }
    }

    func artwork(for projection: PlaybackProjection) -> PlaybackCover? {
        snapshotPublication.artwork(for: projection)
    }

    func openLyricsFile(_ url: URL) async {
        let id = UUID()
        lyricsFileOpenID = id
        openedLyricsFile = nil
        lyricsFileOpenProblem = nil
        do {
            let file = try await LocalLyricsFile.read(url)
            guard lyricsFileOpenID == id else { return }
            openedLyricsFile = file
        } catch {
            guard lyricsFileOpenID == id else { return }
            lyricsFileOpenProblem = LyricsActionProblem(String(localized: "无法打开歌词文件"), error)
        }
    }

    func dismissOpenedLyricsFile() {
        openedLyricsFile = nil
    }

    func importLyricsFile(_ url: URL, for round: PlaybackRound) async throws {
        let file = try await LocalLyricsFile.read(url)
        try await file.bind(to: round, in: coordinator)
    }

    func bindOpenedLyricsFile(for round: PlaybackRound) async {
        guard let file = openedLyricsFile, !isBindingOpenedLyricsFile else { return }
        isBindingOpenedLyricsFile = true
        defer { isBindingOpenedLyricsFile = false }
        do {
            try await file.bind(to: round, in: coordinator)
            guard openedLyricsFile?.id == file.id else { return }
            openedLyricsFile = nil
            lyricsFileOpenProblem = .localLyricsApplied
        } catch {
            guard openedLyricsFile?.id == file.id else { return }
            lyricsFileOpenProblem = LyricsActionProblem(String(localized: "无法导入歌词"), error)
        }
    }

    func reportFullscreenLine(_ line: LyricsLine, round: PlaybackRound, evaluatedAt: Date) {
        let renderedAt = Date()
        let monoMS = ProcessInfo.processInfo.systemUptime * 1_000
        Task {
            await coordinator.recordFullscreenRender(
                line, for: round, evaluatedAt: evaluatedAt, renderedAt: renderedAt, monotonicMilliseconds: monoMS
            )
        }
    }
}

@MainActor
extension AppState {
    func installLiveActivityActions(
        refresh: @escaping @MainActor (Bool?, Bool?) async throws -> Void,
        toggle: @escaping @MainActor (ActionType) async throws -> Void
    ) {
        refreshLiveActivity = refresh
        toggleLiveActivity = toggle
    }

    func installFloatingLyricsActions(
        show: @escaping @MainActor (ActionType, OpenPlayerType?) async throws -> Void,
        isActive: @escaping @MainActor () -> Bool
    ) {
        showFloatingLyrics = show
        queryFloatingLyrics = isActive
    }

    func floatingLyricsIsActive() async throws -> Bool {
        try await actions.run { [self] in
            guard let queryFloatingLyrics else { throw PlaybackIntentError.unavailableFloatingLyrics }
            return queryFloatingLyrics()
        }
    }

    func performIntent(_ command: IntentCommand) async throws {
        try await actions.run { [self] in
            switch command {
            case .widgetRefresh, .music(.refresh, fromLiveActivity: false):
                var projection = try await resample()
                guard projection.phase != .coldSyncing else { throw PlaybackIntentError.unavailablePlayback }
                if let round = projection.round, projection.lyrics == .loading {
                    guard let completed = try await coordinator.waitForLyrics(in: round, timeout: .seconds(3)) else {
                        throw PlaybackIntentError.lyricsRefreshIncomplete
                    }
                    projection = completed
                }
                try await snapshotPublication.refreshWidget(using: projection)
            case let .liveActivityRefresh(show, forceRestart):
                try await refreshLiveActivityFromIntent(show: show, forceRestart: forceRestart)
            case let .liveActivityToggle(action):
                guard let toggleLiveActivity else { throw PlaybackIntentError.unavailableLiveActivity }
                if action != .close { await startPlayback() }
                try await toggleLiveActivity(action)
            case .music(.refresh, fromLiveActivity: true):
                try await refreshLiveActivityFromIntent(show: nil, forceRestart: nil)
            case let .music(action, fromLiveActivity):
                try await performMusicAction(action, fromWidget: !fromLiveActivity)
            case let .floatingLyrics(action, player):
                guard let showFloatingLyrics else { throw PlaybackIntentError.unavailableFloatingLyrics }
                if action != .close { await startPlayback() }
                try await showFloatingLyrics(action, player)
            case .openApp:
                // openAppWhenRun has already requested foreground activation.
                break
            }
        }
    }

    @discardableResult
    func resampleCurrentSource() async throws -> PlaybackProjection {
        try await actions.run { [self] in try await resample() }
    }

    func runMusicAction(_ action: ButtonAction, for round: PlaybackRound) async {
        try? await actions.run { [self] in try await performMusicAction(action, expectedRound: round) }
    }

    func handleSpotifySDKCallback(_ url: URL) {
        if spotifyQuick.handleOpenURL(url) {
            acceptanceLogger.record("auth_return", source: .spotifyAppRemote)
        }
    }

    func handleSpotifyWebCallback(_ url: URL) {
        spotifyWeb.handleOpenURL(url)
    }

    func reconnectFromLink(_ source: LyrikaURLRoute.ReconnectSource) async {
        try? await actions.run { [self] in
            await startPlayback()
            try Task.checkCancellation()
            switch (source, selectedSource) {
            case (.appleMusic, .appleMusic) where appleMusic.isAuthorized, (.spotify, .spotifyWeb):
                _ = try await resample()
            case (.spotify, .spotifyAppRemote) where spotifyQuick.status != .connected:
                spotifyQuick.retry()
            default: break
            }
        }
    }

    private func resample() async throws -> PlaybackProjection {
        await startPlayback()
        try Task.checkCancellation()
        switch selectedSource {
        case .appleMusic: try await appleMusic.resample()
        case .spotifyAppRemote: try await spotifyQuick.resample()
        case .spotifyWeb: try await spotifyWeb.resample()
        }
        return await coordinator.projection
    }

    private func refreshLiveActivityFromIntent(show: Bool?, forceRestart: Bool?) async throws {
        guard let refreshLiveActivity else { throw PlaybackIntentError.unavailableLiveActivity }
        if show != false { _ = try await resample() }
        try await refreshLiveActivity(show, forceRestart)
    }

    private func performMusicAction(
        _ action: ButtonAction, expectedRound: PlaybackRound? = nil, fromWidget: Bool = false
    ) async throws {
        let projection: PlaybackProjection
        if let expectedRound {
            projection = await coordinator.projection
            guard projection.round == expectedRound else { throw PlaybackIntentError.unavailablePlayback }
        } else {
            projection = try await resample()
        }
        guard projection.phase == .active, !projection.isReconnecting,
              let track = projection.track, let sample = projection.playback else {
            throw PlaybackIntentError.unavailablePlayback
        }
        guard let command = action.playbackCommand(isPlaying: sample.isPlaying) else {
            throw PlaybackIntentError.unavailablePlayback
        }

        switch selectedSource {
        case .appleMusic:
            try await appleMusic.runControl(command.appleMusic, for: track)
        case .spotifyAppRemote:
            try await spotifyQuick.runControl(command.appRemote)
        case .spotifyWeb:
            do {
                try await spotifyWeb.runControl(command, track: track)
                snapshotPublication.setWidgetPremiumNotice(false)
            } catch SpotifyWebError.premiumRequired {
                if fromWidget { snapshotPublication.setWidgetPremiumNotice(true) }
                throw SpotifyWebError.premiumRequired
            }
        }
        // A command may succeed even if the follow-up sample is temporarily unavailable.
        if expectedRound == nil, let current = try? await resample() {
            try? await snapshotPublication.refreshWidget(using: current)
        }
    }
}

private extension ButtonAction {
    func playbackCommand(isPlaying: Bool) -> SpotifyWebControl? {
        switch self {
        case .prev: .previous
        case .playPause: isPlaying ? .pause : .play
        case .next: .next
        case .refresh: nil
        }
    }
}

private extension SpotifyWebControl {
    var appleMusic: AppleMusicPlayback.Command {
        switch self {
        case .previous: .previous
        case .play, .pause: .togglePlayback
        case .next: .next
        }
    }

    var appRemote: SpotifyAppRemoteControl {
        switch self {
        case .previous: .previous
        case .pause: .pause
        case .play: .play
        case .next: .next
        }
    }
}
