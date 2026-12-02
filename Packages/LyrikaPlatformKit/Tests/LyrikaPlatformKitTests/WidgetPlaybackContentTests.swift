import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import LyrikaSnapshotWriter
import XCTest

final class WidgetPlaybackContentTests: XCTestCase {
    func testPlayingTimelineFollowsTimedClipAndStopsPredictingAfterTheConfirmedWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date(timeIntervalSince1970: 1_000)
        let coordinator = PlaybackCoordinator(globalDelayMS: 250)
        await coordinator.receive(.track(track("Timed track"), .init(
            status: .playing, rawPosition: 2, playbackRate: 2, observedAt: now, source: .musicKitState
        )), from: coordinator.connection)
        let projection = await coordinator.projection
        let round = try XCTUnwrap(projection.round)
        try await coordinator.setTrackOffset(0.25, for: round)
        await coordinator.applyLyrics(.timeline(Lyrics(lines: [
            .init(index: 0, startTime: 3.5, text: "First", translations: ["default": "第一句"]),
            .init(index: 1, startTime: 4, text: "Provider credit", isFilteredOut: true),
            .init(index: 2, startTime: 7.5, text: "Second"),
            .init(index: 3, startTime: 100, text: "Outside prediction window")
        ], lrcOffsetMS: 500)), for: round)
        try await CurrentPlaybackSnapshotWriter(directory: directory).publish(await coordinator.projection)
        let snapshot = try CurrentPlaybackSnapshotReader(directory: directory).read()
        let timeline = WidgetPlaybackContent.timeline(snapshot: snapshot, startingAt: now, lyricRows: 1, showsTranslation: true)
        XCTAssertEqual(timeline.entries.map(\.date), [now, now + 0.25, now + 2.25])
        XCTAssertEqual(timeline.entries.map(\.content.lyrics), [
            .waitingForLyrics, .lines([.init(text: "First", translation: "第一句")]),
            .lines([.init(text: "Second", translation: nil)])
        ])
        XCTAssertEqual(timeline.reloadAfter, now + 30)

        let stale = WidgetPlaybackContent.timeline(snapshot: snapshot, startingAt: now + 60, lyricRows: 1, showsTranslation: true)
        XCTAssertEqual(stale.entries.count, 1)
        XCTAssertEqual(stale.entries.first?.content.lyrics, .lines([.init(text: "Second", translation: nil)]))
        XCTAssertNil(stale.reloadAfter)
    }

    func testPlainLyricsKeepTrackVisibleWithNoSynchronizedLyricsStatus() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator()
        let now = Date(timeIntervalSince1970: 200)
        await coordinator.receive(.track(
            track("First Track"), .init(status: .playing, rawPosition: 6, observedAt: now, source: .musicKitState)
        ), from: coordinator.connection)
        let projection = await coordinator.projection
        let round = try XCTUnwrap(projection.round)
        await coordinator.applyLyrics(.plain(Lyrics(
            format: .plain, lines: [.init(index: 0, startTime: 0, text: "Only in full screen")]
        )), for: round)
        try await CurrentPlaybackSnapshotWriter(directory: directory).publish(await coordinator.projection)

        let snapshot = try CurrentPlaybackSnapshotReader(directory: directory).read()
        let content = WidgetPlaybackContent(snapshot: snapshot, at: now, lyricRows: 3, showsTranslation: false)

        XCTAssertEqual(content.track?.title, "First Track")
        XCTAssertEqual(content.lyrics, .noSynchronizedLyrics)
    }

    func testPausedWidgetKeepsCurrentLineWithOffsetAndShowsOnlyItsAvailableRows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator()
        let now = Date(timeIntervalSince1970: 300)
        await coordinator.receive(.track(
            track("Paused Track"), .init(status: .paused, rawPosition: 6, observedAt: now, source: .musicKitState)
        ), from: coordinator.connection)
        let projection = await coordinator.projection
        let round = try XCTUnwrap(projection.round)
        await coordinator.applyLyrics(.timeline(Lyrics(lines: [
            .init(index: 3, startTime: 4, text: "Previous line"),
            .init(index: 5, startTime: 6.5, text: "Current line", translations: ["zh-Hans": "当前句"]),
            .init(index: 8, startTime: 7, text: "Provider credit", isFilteredOut: true),
            .init(index: 10, startTime: 9, text: "Coming next"),
            .init(index: 12, startTime: 12, text: "Beyond these rows")
        ])), for: round)
        try await coordinator.adjustTrackOffset(by: 0.5, for: round)
        try await CurrentPlaybackSnapshotWriter(directory: directory).publish(await coordinator.projection)

        let snapshot = try CurrentPlaybackSnapshotReader(directory: directory).read()
        let content = WidgetPlaybackContent(snapshot: snapshot, at: now + 60, lyricRows: 2, showsTranslation: true)

        XCTAssertFalse(content.isPlaying)
        XCTAssertEqual(content.lyrics, .lines([
            .init(text: "Current line", translation: "当前句"),
            .init(text: "Coming next", translation: nil)
        ]))
    }

    func testPausedSpotifyDisconnectShowsReconnectWhileKeepingTheLastConfirmedLine() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator(source: .spotifyAppRemote)
        let connection = await coordinator.connection
        let now = Date(timeIntervalSince1970: 400)
        await coordinator.receive(.track(
            track("Spotify Track", platform: .spotify),
            .init(status: .paused, rawPosition: 6, observedAt: now, source: .appRemotePush)
        ), from: connection)
        let projection = await coordinator.projection
        let round = try XCTUnwrap(projection.round)
        await coordinator.applyLyrics(.timeline(LRCParser.parse("[00:04.00]Last confirmed line")), for: round)
        let writer = CurrentPlaybackSnapshotWriter(directory: directory)
        try await writer.publish(await coordinator.projection)

        await coordinator.receive(.reconnecting(observedAt: now + 1), from: connection)
        try await writer.publish(await coordinator.projection)
        let snapshot = try CurrentPlaybackSnapshotReader(directory: directory).read()
        let content = WidgetPlaybackContent(snapshot: snapshot, at: now + 2, lyricRows: 2, showsTranslation: false)

        XCTAssertTrue(content.isReconnecting)
        XCTAssertEqual(content.track?.title, "Spotify Track")
        XCTAssertEqual(content.lyrics, .lines([.init(text: "Last confirmed line", translation: nil)]))
    }

    func testRereadingSnapshotAfterTrackChangeWithdrawsOldLyricsAndArtwork() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reader = CurrentPlaybackSnapshotReader(directory: directory)
        let writer = CurrentPlaybackSnapshotWriter(directory: directory)
        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        let now = Date(timeIntervalSince1970: 500)
        let artworkURL = try XCTUnwrap(URL(string: "https://example.com/cover.jpg"))
        let firstTrack = MusicTrack(
            platform: .appleMusic, ephemeralID: "a", title: "Song A", artist: "Artist", artworkURL: artworkURL
        )
        let placeholder = WidgetPlaybackContent(
            snapshot: try reader.read(), at: now, lyricRows: 1, showsTranslation: false
        )
        XCTAssertEqual(placeholder.lyrics, .noSnapshot)

        await coordinator.receive(.track(
            firstTrack, .init(status: .playing, rawPosition: 6, observedAt: now, source: .musicKitState)
        ), from: connection)
        let firstProjection = await coordinator.projection
        let round = try XCTUnwrap(firstProjection.round)
        await coordinator.applyLyrics(.timeline(LRCParser.parse("[00:04.00]Old line")), for: round)
        try await writer.publish(await coordinator.projection)
        let artwork = Data([0xff, 0xd8, 0xff, 0xd9])
        try await writer.publishArtwork(artwork, for: round, source: artworkURL)
        let first = WidgetPlaybackContent(
            snapshot: try reader.read(), at: now, lyricRows: 1, showsTranslation: false
        )
        XCTAssertEqual(first.lyrics, .lines([.init(text: "Old line", translation: nil)]))
        XCTAssertEqual(first.artworkJPEG, artwork)

        await coordinator.receive(.track(
            track("Song B"), .init(status: .paused, rawPosition: 0, observedAt: now + 1, source: .musicKitState)
        ), from: connection)
        try await writer.publish(await coordinator.projection)
        let second = WidgetPlaybackContent(
            snapshot: try reader.read(), at: now + 1, lyricRows: 1, showsTranslation: false
        )
        XCTAssertEqual(second.track?.title, "Song B")
        XCTAssertEqual(second.lyrics, .loading)
        XCTAssertNil(second.artworkJPEG)
        XCTAssertFalse(second.isPlaying)
        XCTAssertNotEqual(second.playbackGeneration, first.playbackGeneration)
    }

    private func track(_ title: String, platform: MusicPlatform = .appleMusic) -> MusicTrack {
        MusicTrack(platform: platform, ephemeralID: title, title: title, artist: "Artist")
    }
}
