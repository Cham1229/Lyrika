import Foundation
import Observation
import LyricsEngineKit
import LyrikaAppleMusic
import LyrikaSpotifyAppRemote

@MainActor
@Observable
final class AppState {
    let coordinator: PlaybackCoordinator
    private let snapshotPublication: PlaybackSnapshotPublication
    let appleMusic: AppleMusicPlayback
    let spotifyQuick: SpotifyAppRemotePlayback
    let spotifyWeb: SpotifyWebPlayback
    private(set) var playback = PlaybackProjection()
    private(set) var selectedSource: PlaybackSource
    private(set) var isSwitchingSource = false
    private(set) var openedLyricsFile: LocalLyricsFile?
    var lyricsFileOpenProblem: LyricsActionProblem?
    private(set) var isBindingOpenedLyricsFile = false
    private var startedPlayback = false
    private var lyricsFileOpenID: UUID?
    @ObservationIgnored private var appleObservation: Task<Void, Never>?

    private static let sourcePreference = "lyrika.v1.playbackSource"

    init(coordinator: PlaybackCoordinator) {
        self.coordinator = coordinator
        snapshotPublication = PlaybackSnapshotPublication(coordinator: coordinator)
        appleMusic = AppleMusicPlayback(coordinator: coordinator)
        spotifyQuick = SpotifyAppRemotePlayback(coordinator: coordinator, transport: SpotifyAppRemoteTransport())
        spotifyWeb = SpotifyWebPlayback(coordinator: coordinator)
        let saved = UserDefaults.standard.string(forKey: Self.sourcePreference)
        selectedSource = saved.flatMap(PlaybackSource.init(rawValue:)) ?? .appleMusic
    }

    deinit {
        appleObservation?.cancel()
    }

    func startPlayback() async {
        guard !startedPlayback else { return }
        startedPlayback = true
        await activate(selectedSource)
    }

    func selectPlaybackSource(_ source: PlaybackSource) async {
        guard selectedSource != source else { return }
        await activate(source)
    }

    func refreshAppleMusicObservation() {
        guard startedPlayback, selectedSource == .appleMusic, !isSwitchingSource else { return }
        startAppleObservation()
    }

    func setSceneActive(_ active: Bool) {
        spotifyQuick.setSceneActive(active)
        spotifyWeb.setSceneActive(active)
        if active { appleMusic.refreshPermissions() }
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
        selectedSource = source
        UserDefaults.standard.set(source.rawValue, forKey: Self.sourcePreference)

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
        }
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
            lyricsFileOpenProblem = LyricsActionProblem("无法打开歌词文件", error)
        }
    }

    func dismissOpenedLyricsFile() {
        openedLyricsFile = nil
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
            lyricsFileOpenProblem = LyricsActionProblem("无法导入歌词", error)
        }
    }

    func reportFullscreenLine(_ line: LyricsLine, round: PlaybackRound, evaluatedAt: Date) {
        let renderedAt = Date()
        Task {
            await coordinator.recordFullscreenRender(line, for: round, evaluatedAt: evaluatedAt, renderedAt: renderedAt)
        }
    }
}
