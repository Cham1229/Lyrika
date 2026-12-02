import Foundation
import XCTest
import LyricsEngineKit
import LyrikaPlatformKit
import LyrikaSnapshotWriter

final class CurrentPlaybackSnapshotTests: XCTestCase {
    func testAppleMusicLocalCoverWithoutURLReachesTheSharedSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator()
        let writer = CurrentPlaybackSnapshotWriter(directory: directory)
        let reader = CurrentPlaybackSnapshotReader(directory: directory)
        let track = MusicTrack(platform: .appleMusic, ephemeralID: "local-track", title: "Local track", artist: "Artist")
        let sample = PlaybackState(status: .paused, rawPosition: 0, observedAt: Date(), source: .musicKitState)
        await coordinator.receive(.track(track, sample), from: coordinator.connection)
        let projection = await coordinator.projection
        let round = try XCTUnwrap(projection.round)
        try await writer.publish(projection)

        let cover = Data([0xff, 0xd8, 0x41, 0xff, 0xd9])
        try await writer.publishArtwork(cover, for: round)

        let snapshot = try XCTUnwrap(reader.read())
        XCTAssertEqual(snapshot.track?.title, "Local track")
        XCTAssertEqual(snapshot.artworkJPEG, cover)
    }

    func testEquivalentPlaybackSamplesRefreshTheSnapshotAtABoundedRate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        let writer = CurrentPlaybackSnapshotWriter(directory: directory)
        let track = MusicTrack(platform: .appleMusic, ephemeralID: "a", title: "A", artist: "Artist")
        let now = Date(timeIntervalSince1970: 500)

        for seconds in [0.0, 0.25, 2.0] {
            let playback = PlaybackState(
                status: .playing, rawPosition: seconds, observedAt: now + seconds, source: .musicKitState
            )
            await coordinator.receive(.track(track, playback), from: connection)
            let written = try await writer.publish(await coordinator.projection)
            XCTAssertEqual(written == nil, seconds == 0.25)
        }
    }

    func testLiveActivityArtworkMatchesThePlaybackRoundAfterRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reader = CurrentPlaybackSnapshotReader(directory: directory)
        let planner = LyricWindowPlanner()
        let now = Date(timeIntervalSince1970: 500)
        let artworkURL = try XCTUnwrap(URL(string: "https://example.com/cover.jpg"))
        let track = MusicTrack(
            platform: .appleMusic, ephemeralID: "a", title: "A", artist: "Artist", artworkURL: artworkURL
        )
        let sample = PlaybackState(status: .playing, rawPosition: 1, observedAt: now, source: .musicKitState)
        let first = PlaybackCoordinator()
        await first.receive(.track(track, sample), from: first.connection)
        let firstProjection = await first.projection
        try await CurrentPlaybackSnapshotWriter(directory: directory).publish(firstProjection)
        let firstActivity = try XCTUnwrap(planner.plan(firstProjection, at: now))

        let relaunched = PlaybackCoordinator()
        await relaunched.receive(.track(track, sample), from: relaunched.connection)
        let currentProjection = await relaunched.projection
        let newActivity = try XCTUnwrap(planner.plan(currentProjection, at: now))
        let round = try XCTUnwrap(currentProjection.round)
        let writer = CurrentPlaybackSnapshotWriter(directory: directory)
        try await writer.publish(currentProjection)
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        try await writer.publishArtwork(jpeg, for: round, source: artworkURL)

        let snapshot = try XCTUnwrap(reader.read())
        XCTAssertEqual(firstActivity.generation, newActivity.generation)
        XCTAssertGreaterThan(snapshot.playbackGeneration, newActivity.generation)
        XCTAssertTrue(snapshot.matchesPlaybackRound(of: newActivity))
        XCTAssertFalse(snapshot.matchesPlaybackRound(of: firstActivity))
        let originalArtworkID = try XCTUnwrap(snapshot.artworkID)
        XCTAssertEqual(snapshot.artworkJPEG, jpeg)
        let updatedJPEG = Data([0xff, 0xd8, 0, 0xff, 0xd9])
        try await writer.publishArtwork(updatedJPEG, for: round, source: artworkURL)
        let artworkUpdate = try XCTUnwrap(reader.read())
        XCTAssertTrue(artworkUpdate.matchesPlaybackRound(of: newActivity))
        XCTAssertNotEqual(artworkUpdate.artworkID, originalArtworkID)
        XCTAssertEqual(artworkUpdate.artworkJPEG, updatedJPEG)
    }

    func testAppPlaybackProjectionBecomesAReadableWidgetSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = CurrentPlaybackSnapshotWriter(directory: directory)
        let reader = CurrentPlaybackSnapshotReader(directory: directory)
        XCTAssertNil(try reader.read())
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))

        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        var projections = await coordinator.projections().makeAsyncIterator()
        _ = await projections.next()
        let now = Date()
        let track = MusicTrack(
            platform: .appleMusic, ephemeralID: "test-a", title: "Song A", artist: "Artist",
            artworkURL: URL(string: "https://example.com/art/a.jpg")
        )
        await coordinator.receive(.track(
            track, PlaybackState(status: .paused, rawPosition: 6, observedAt: now, source: .musicKitState)
        ), from: connection)
        let loading = await projections.next()
        let firstProjection = try XCTUnwrap(loading)
        let round = try XCTUnwrap(firstProjection.round)
        _ = try await writer.publish(firstProjection)
        await coordinator.applyLyrics(.timeline(LRCParser.parse("[00:04.00]Current lyric\n[00:06.50]Next lyric")), for: round)
        let ready = await projections.next()
        _ = try await writer.publish(XCTUnwrap(ready))
        let artwork = Data([0xff, 0xd8, 0xff, 0xd9])
        let committed = try await writer.publishArtwork(artwork, for: round, source: XCTUnwrap(track.artworkURL))

        let result = try XCTUnwrap(reader.read())
        XCTAssertEqual(result.id, committed?.id)
        XCTAssertEqual(result.track?.title, "Song A")
        XCTAssertEqual(result.currentLine(at: now)?.text, "Current lyric")
        XCTAssertEqual(result.artworkJPEG, artwork)

        try await coordinator.adjustTrackOffset(by: 0.5, for: round)
        let adjusted = await coordinator.projection
        try await writer.publish(adjusted)
        XCTAssertEqual(try reader.read()?.currentLine(at: now)?.text, "Next lyric")

        await coordinator.setGlobalDelayMS(-1)
        try await writer.publish(await coordinator.projection)
        let delayed = try XCTUnwrap(reader.read())
        XCTAssertEqual(delayed.currentLine(at: now)?.text, "Current lyric")
        XCTAssertEqual(delayed.artworkJPEG, artwork)
    }

    func testConcurrentReadNeverPairsOldArtworkOrLyricsWithNewTrack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = CurrentPlaybackSnapshotWriter(directory: directory)
        let reader = CurrentPlaybackSnapshotReader(directory: directory)
        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        let now = Date()
        let artURL = try XCTUnwrap(URL(string: "https://example.com/art.jpg"))
        let oldArtwork = Data([0xff, 0xd8, 0x41, 0xff, 0xd9])
        let newArtwork = Data([0xff, 0xd8, 0x42, 0xff, 0xd9])
        let sample = PlaybackState(status: .paused, rawPosition: 6, observedAt: now, source: .musicKitState)

        let a = MusicTrack(platform: .appleMusic, ephemeralID: "a", title: "A", artist: "Artist", artworkURL: artURL)
        await coordinator.receive(.track(a, sample), from: connection)
        let activeRound = await coordinator.projection.round
        let roundA = try XCTUnwrap(activeRound)
        await coordinator.applyLyrics(.timeline(LRCParser.parse("[00:04.00]Lyric A")), for: roundA)
        let projectionA = await coordinator.projection
        try await writer.publish(projectionA)
        try await writer.publishArtwork(oldArtwork, for: roundA, source: artURL)

        let readTask = Task.detached {
            try (0..<50).map { _ in try XCTUnwrap(reader.read()) }
        }
        defer { readTask.cancel() }

        let b = MusicTrack(platform: .appleMusic, ephemeralID: "b", title: "B", artist: "Artist", artworkURL: artURL)
        await coordinator.receive(.track(b, sample), from: connection)
        let projectionB = await coordinator.projection
        let roundB = try XCTUnwrap(projectionB.round)
        try await writer.publish(projectionB)
        await coordinator.applyLyrics(.timeline(LRCParser.parse("[00:04.00]Late lyric A")), for: roundA)
        let lateArtwork = Task { try await writer.publishArtwork(oldArtwork, for: roundA, source: artURL) }
        let lateProjection = Task { try await writer.publish(projectionA) }
        await coordinator.applyLyrics(.timeline(LRCParser.parse("[00:04.00]Lyric B")), for: roundB)
        try await writer.publish(await coordinator.projection)
        try await writer.publishArtwork(newArtwork, for: roundB, source: artURL)
        let rejected = try await (lateArtwork.value, lateProjection.value)
        XCTAssertNil(rejected.0)
        XCTAssertNil(rejected.1)

        let newest = try XCTUnwrap(reader.read())
        XCTAssertEqual(newest.track?.title, "B")
        XCTAssertEqual(newest.currentLine(at: now)?.text, "Lyric B")
        XCTAssertEqual(newest.artworkJPEG, newArtwork)
        for snapshot in try await readTask.value {
            if snapshot.track?.title == "A" {
                XCTAssertEqual(snapshot.currentLine(at: now)?.text, "Lyric A")
                XCTAssertEqual(snapshot.artworkJPEG, oldArtwork)
            } else {
                XCTAssertEqual(snapshot.track?.title, "B")
                XCTAssertTrue([nil, "Lyric B"].contains(snapshot.currentLine(at: now)?.text))
                XCTAssertTrue([nil, newArtwork].contains(snapshot.artworkJPEG))
            }
        }
    }

    func testRelaunchPublishesOverPersistedGenerationAndIdleClearsTrack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reader = CurrentPlaybackSnapshotReader(directory: directory)
        let clock = Date()
        let sample = PlaybackState(status: .paused, rawPosition: 0, observedAt: clock, source: .musicKitState)
        let track = MusicTrack(platform: .appleMusic, ephemeralID: "a", title: "A", artist: "Artist")
        let first = PlaybackCoordinator()
        await first.receive(.track(track, sample), from: first.connection)
        try await CurrentPlaybackSnapshotWriter(directory: directory).publish(await first.projection)
        let previous = try XCTUnwrap(reader.read())

        let second = PlaybackCoordinator()
        let writer = CurrentPlaybackSnapshotWriter(directory: directory)
        try await writer.publish(await second.projection)
        XCTAssertEqual(try reader.read()?.id, previous.id)
        await second.receive(.idle(observedAt: clock), from: second.connection)
        try await writer.publish(await second.projection)
        let idle = try XCTUnwrap(reader.read())
        XCTAssertEqual(idle.phase, .idle)
        XCTAssertNil(idle.track)
        XCTAssertNil(idle.artworkJPEG)
        XCTAssertGreaterThan(idle.playbackGeneration, previous.playbackGeneration)
    }
}
