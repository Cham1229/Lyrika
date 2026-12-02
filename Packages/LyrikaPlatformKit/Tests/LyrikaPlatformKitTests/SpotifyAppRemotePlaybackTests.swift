import Foundation
import LyricsEngineKit
import LyrikaSpotifyAppRemote
import XCTest

@MainActor
final class SpotifyAppRemotePlaybackTests: XCTestCase {
    func testQuickModeProvidesCoverForTheCurrentPlaybackRound() async throws {
        let coordinator = PlaybackCoordinator()
        let transport = TestAppRemoteTransport()
        let cover = Data([0xff, 0xd8, 0x41, 0xff, 0xd9])
        transport.coverForTrack = { track in track.title == "A" ? cover : nil }
        let playback = SpotifyAppRemotePlayback(coordinator: coordinator, transport: transport)
        let connection = await coordinator.selectSource(.spotifyAppRemote)
        playback.setSceneActive(true)
        playback.start(connection: connection)
        defer { playback.stop() }

        try transport.send(.playback(sample("A", position: 1, at: Date())), attempt: 0)
        let current = await waitForProjection(coordinator) { $0.track?.title == "A" }
        let round = try XCTUnwrap(current?.round)
        let loaded = try await playback.artworkJPEG(for: round)

        XCTAssertEqual(loaded, cover)
    }

    func testQuickModeDiscardsDelayedCoverWhenTheSameTrackReturns() async throws {
        let coordinator = PlaybackCoordinator()
        let transport = TestAppRemoteTransport()
        let playback = SpotifyAppRemotePlayback(coordinator: coordinator, transport: transport)
        let connection = await coordinator.selectSource(.spotifyAppRemote)
        playback.setSceneActive(true)
        playback.start(connection: connection)
        defer { playback.stop() }

        let now = Date()
        try transport.send(.playback(sample("A", position: 1, at: now)), attempt: 0)
        let first = await waitForProjection(coordinator) { $0.track?.title == "A" }
        let originalRound = try XCTUnwrap(first?.round)
        let response = AsyncStream.makeStream(of: Data.self)
        defer { response.continuation.finish() }
        let requested = expectation(description: "cover requested for the first playback round")
        transport.coverForTrack = { _ in
            requested.fulfill()
            for await cover in response.stream { return cover }
            return nil
        }
        let delayed = Task { try await playback.artworkJPEG(for: originalRound) }
        await fulfillment(of: [requested], timeout: 2)

        try transport.send(.playback(sample("B", position: 1, at: now + 1)), attempt: 0)
        _ = await waitForProjection(coordinator) { $0.track?.title == "B" }
        try transport.send(.playback(sample("A", position: 1, at: now + 2)), attempt: 0)
        let current = await waitForProjection(coordinator) { $0.track?.title == "A" }
        XCTAssertNotEqual(try XCTUnwrap(current?.round), originalRound)
        response.continuation.yield(Data([0xff, 0xd8, 0x41, 0xff, 0xd9]))

        let staleCover = try await delayed.value
        XCTAssertNil(staleCover)
    }

    func testSameTrackReconnectKeepsLyricsAndUsesFreshPosition() async throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let transport = TestAppRemoteTransport()
        let coordinator = PlaybackCoordinator()
        let playback = SpotifyAppRemotePlayback(coordinator: coordinator, transport: transport, now: { now })
        let connection = await coordinator.selectSource(.spotifyAppRemote)
        playback.setSceneActive(true)
        playback.start(connection: connection)
        defer { playback.stop() }

        try transport.send(.playback(sample("A", position: 2, at: now)), attempt: 0)
        let first = await waitForProjection(coordinator) { $0.track?.title == "A" }
        let round = try XCTUnwrap(first?.round)
        let lyrics = LRCParser.parse("[00:01.00]First\n[00:18.00]Second")
        await coordinator.applyLyrics(.timeline(lyrics), for: round)

        playback.setSceneActive(false)
        XCTAssertEqual(playback.status, .connected)
        XCTAssertTrue(transport.listening)
        transport.queriedPlayback = sample("A", position: 4, at: now)
        try await playback.resample()
        try await playback.runControl(.pause)
        XCTAssertEqual(transport.controls, [.pause])
        let backgroundProjection = await coordinator.projection
        XCTAssertEqual(backgroundProjection.playback?.position, 4)

        let retry = expectation(description: "background must wait to attempt reconnect")
        retry.isInverted = true
        transport.onConnect = { retry.fulfill() }
        try transport.send(.disconnected, attempt: 0)
        XCTAssertEqual(playback.status, .reconnecting)
        let disconnected = await waitForProjection(coordinator) { $0.isReconnecting }
        XCTAssertEqual(disconnected?.currentLine(at: now.addingTimeInterval(20))?.text, "First")
        await fulfillment(of: [retry], timeout: 0.7)
        transport.onConnect = nil

        playback.setSceneActive(true)
        try transport.send(.playback(sample("A", position: 20, at: now)), attempt: 1)
        let resumed = await waitForProjection(coordinator) { !$0.isReconnecting && $0.playback?.position == 20 }
        XCTAssertEqual(resumed?.round, round)
        XCTAssertEqual(resumed?.lyrics, .timeline(lyrics))
        XCTAssertEqual(resumed?.currentLine(at: now)?.text, "Second")
    }

    func testForegroundDisconnectRetriesAndWithdrawsOldLyricsForNewTrack() async throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let transport = TestAppRemoteTransport()
        let coordinator = PlaybackCoordinator()
        let playback = SpotifyAppRemotePlayback(coordinator: coordinator, transport: transport, now: { now })
        let connection = await coordinator.selectSource(.spotifyAppRemote)
        playback.setSceneActive(true)
        playback.start(connection: connection)
        defer { playback.stop() }

        try transport.send(.playback(sample("A", position: 10, at: now)), attempt: 0)
        let first = await waitForProjection(coordinator) { $0.track?.title == "A" }
        let round = try XCTUnwrap(first?.round)
        let lyrics = LRCParser.parse("[00:01.00]Old words")
        await coordinator.applyLyrics(.timeline(lyrics), for: round)
        let active = await coordinator.projection
        XCTAssertEqual(active.currentLine(at: now)?.text, "Old words")

        let retry = expectation(description: "foreground IPC retries automatically")
        transport.onConnect = { retry.fulfill() }
        try transport.send(.disconnected, attempt: 0)
        XCTAssertEqual(playback.status, .reconnecting)
        await fulfillment(of: [retry], timeout: 2)
        transport.onConnect = nil

        try transport.send(.disconnected, attempt: 0)
        try transport.send(.playback(sample("Old connection", position: 50, at: now.addingTimeInterval(60))), attempt: 0)
        try transport.send(.playback(sample("B", position: 1, at: now)), attempt: 1)
        let resumed = await waitForProjection(coordinator) { $0.track?.title == "B" }
        XCTAssertNotEqual(resumed?.round, round)
        XCTAssertEqual(resumed?.playback?.position, 1)
        XCTAssertEqual(resumed?.lyrics, .loading)
        XCTAssertNil(resumed?.currentLine(at: now))
    }

    func testSwitchingToFullModeStopsTheQuickModeListener() async throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let transport = TestAppRemoteTransport()
        let coordinator = PlaybackCoordinator()
        let playback = SpotifyAppRemotePlayback(coordinator: coordinator, transport: transport)
        let quick = await coordinator.selectSource(.spotifyAppRemote)
        playback.setSceneActive(true)
        playback.start(connection: quick)

        try transport.send(.playback(sample("Quick", position: 10, at: now)), attempt: 0)
        _ = await waitForProjection(coordinator) { $0.track?.title == "Quick" }
        playback.stop()
        let full = await coordinator.selectSource(.spotifyWeb)
        await coordinator.receive(sample("Full", position: 20, at: now, source: .spotifyWebPoll), from: full)

        try transport.send(.playback(sample("Late quick", position: 50, at: now.addingTimeInterval(60))), attempt: 0)
        XCTAssertFalse(transport.listening)
        XCTAssertEqual(playback.status, .idle)
        let projection = await coordinator.projection
        XCTAssertEqual(projection.track?.title, "Full")
        XCTAssertEqual(projection.playback?.position, 20)
    }

    func testQuickModeDoesNotStartWithoutSpotifyInstalled() async {
        let transport = TestAppRemoteTransport()
        transport.availability = .spotifyNotInstalled
        transport.hasAccessToken = false
        let coordinator = PlaybackCoordinator()
        let playback = SpotifyAppRemotePlayback(coordinator: coordinator, transport: transport)
        let connection = await coordinator.selectSource(.spotifyAppRemote)
        playback.setSceneActive(true)
        playback.start(connection: connection)
        defer { playback.stop() }

        XCTAssertEqual(playback.availability, .spotifyNotInstalled)
        XCTAssertFalse(transport.listening)
        XCTAssertFalse(transport.authorizing)
    }

    func testAuthorizationHandoffAutomaticallyReadsCurrentPlaybackOnReturn() async throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let transport = TestAppRemoteTransport()
        transport.hasAccessToken = false
        let coordinator = PlaybackCoordinator()
        let playback = SpotifyAppRemotePlayback(coordinator: coordinator, transport: transport)
        let connection = await coordinator.selectSource(.spotifyAppRemote)
        playback.setSceneActive(true)
        playback.start(connection: connection)
        defer { playback.stop() }

        XCTAssertEqual(playback.status, .authorizing)
        XCTAssertFalse(transport.listening)
        playback.setSceneActive(false)
        XCTAssertFalse(playback.handleOpenURL(URL(string: "lyrika-spotify-web://callback")!))
        XCTAssertTrue(playback.handleOpenURL(URL(string: "lyrika-spotify-sdk://callback")!))
        XCTAssertFalse(transport.listening)
        playback.setSceneActive(true)

        try transport.send(.playback(sample("Current song", position: 12, at: now)), attempt: 0)
        let projection = await waitForProjection(coordinator) { $0.track?.title == "Current song" }
        XCTAssertEqual(projection?.playback?.position, 12)
    }

    private func waitForProjection(
        _ coordinator: PlaybackCoordinator, matching condition: @escaping (PlaybackProjection) -> Bool
    ) async -> PlaybackProjection? {
        let found = expectation(description: "matching playback projection")
        var match: PlaybackProjection?
        let task = Task {
            for await projection in await coordinator.projections() where condition(projection) {
                match = projection
                found.fulfill()
                return
            }
        }
        await fulfillment(of: [found], timeout: 2)
        task.cancel()
        return match
    }

    private func sample(
        _ title: String, position: TimeInterval, at date: Date, source: PlaybackSampleSource = .appRemoteQuery
    ) -> PlaybackObservation {
        let key = PlatformTrackKey(platform: .spotify, rawID: "spotify:track:\(title)")
        let track = MusicTrack(platform: .spotify, stableKey: key, ephemeralID: title, title: title, artist: "Artist")
        return .track(track, PlaybackState(
            status: .playing, rawPosition: position, observedAt: date, source: source
        ))
    }
}

@MainActor
private final class TestAppRemoteTransport: SpotifyAppRemoteTransporting {
    var availability: SpotifyAppRemoteAvailability = .available
    var hasAccessToken = true
    var onConnect: (() -> Void)?
    var queriedPlayback: PlaybackObservation?
    var coverForTrack: (MusicTrack) async throws -> Data? = { _ in nil }
    private(set) var controls: [SpotifyAppRemoteControl] = []
    private(set) var listening = false
    var authorizing: Bool { authorization != nil }
    private var attempts: [@MainActor (SpotifyAppRemoteEvent) -> Void] = []
    private var authorization: (@MainActor (Bool) -> Void)?

    func authorize(_ completion: @escaping @MainActor (Bool) -> Void) { authorization = completion }
    func cancelAuthorization() { authorization = nil }
    func handleOpenURL(_ url: URL) -> Bool {
        guard url.scheme == "lyrika-spotify-sdk", let authorization else { return false }
        hasAccessToken = true
        authorization(true)
        return true
    }
    func connect(_ receive: @escaping @MainActor (SpotifyAppRemoteEvent) -> Void) {
        listening = true
        attempts.append(receive)
        onConnect?()
    }
    func disconnect() { listening = false }
    func playback() async throws -> PlaybackObservation {
        guard listening, let queriedPlayback else { throw SpotifyAppRemoteActionError.disconnected }
        return queriedPlayback
    }
    func artworkJPEG(for track: MusicTrack) async throws -> Data? {
        guard listening else { throw SpotifyAppRemoteActionError.disconnected }
        return try await coverForTrack(track)
    }
    func control(_ command: SpotifyAppRemoteControl) async throws {
        guard listening else { throw SpotifyAppRemoteActionError.disconnected }
        controls.append(command)
    }

    func send(_ event: SpotifyAppRemoteEvent, attempt: Int) throws {
        try XCTUnwrap(attempts.indices.contains(attempt) ? attempts[attempt] : nil)(event)
    }
}
