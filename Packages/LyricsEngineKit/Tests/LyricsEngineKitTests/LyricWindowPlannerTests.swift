import Foundation
import LyricsEngineKit
import XCTest

final class LyricWindowPlannerTests: XCTestCase {
    private let anchor = Date(timeIntervalSince1970: 1_800_000_000)

    func testWindowProjectsPlaybackRateAndOffsetAndSkipsFilteredRows() async throws {
        let coordinator = PlaybackCoordinator(globalDelayMS: 500)
        try await play(on: coordinator, lyrics: [
            LyricsLine(index: 0, startTime: 0, text: "First", translations: ["zh": "第一句"]),
            LyricsLine(index: 1, startTime: 2, text: "Credit", isFilteredOut: true),
            LyricsLine(index: 2, startTime: 5, text: "Second"),
            LyricsLine(index: 3, startTime: 62, text: "Outside")
        ], position: 1.5, rate: 2)
        let projection = await coordinator.projection
        let state = try XCTUnwrap(LyricWindowPlanner().plan(projection, at: anchor))

        XCTAssertEqual(state.slots.map(\.text), ["First", "Second"])
        XCTAssertEqual(state.slots.first?.translation, "第一句")
        XCTAssertEqual(state.slots.map(\.start), [0, 1.5])
        XCTAssertEqual(state.staleDate, anchor.addingTimeInterval(30))
        XCTAssertEqual(state.display(at: anchor.addingTimeInterval(1.499)).current?.text, "First")
        XCTAssertEqual(state.display(at: anchor.addingTimeInterval(1.499)).next?.text, "Second")
        XCTAssertEqual(state.display(at: anchor.addingTimeInterval(1.5)).current?.text, "Second")
    }

    func testBudgetKeepsTheCurrentLineWithWorstCaseChineseAndJSONEscaping() async throws {
        let coordinator = PlaybackCoordinator()
        let title = String(repeating: "界", count: 80)
        let artist = String(repeating: "語", count: 60)
        let track = MusicTrack(
            platform: .appleMusic, ephemeralID: String(repeating: "\\", count: 200), title: title, artist: artist
        )
        let text = String(repeating: "長句", count: 80)
        let translation = String(repeating: "翻譯", count: 80)
        let lines = (0..<7).map {
            LyricsLine(index: $0, startTime: Double($0 * 4), text: text, translations: ["zh": translation])
        }
        try await play(on: coordinator, lyrics: lines, track: track)
        let projection = await coordinator.projection
        let state = try XCTUnwrap(LyricWindowPlanner().plan(projection, at: anchor))
        let encoded = try JSONEncoder().encode(state)

        XCTAssertLessThanOrEqual(encoded.count, 1_800)
        XCTAssertEqual(try JSONDecoder().decode(LyricsActivityState.self, from: encoded), state)
        XCTAssertEqual(state.slots.first?.lineIndex, 0)
        XCTAssertEqual(state.slots.first?.text, String(text.prefix(40)))
        XCTAssertNotNil(state.slots.first?.translation)
        XCTAssertLessThanOrEqual(state.slots.count, 5)
        XCTAssertEqual(state.staleDate, state.slots.last.map { anchor.addingTimeInterval($0.end) })

        let escapedTrack = MusicTrack(
            platform: .appleMusic, ephemeralID: String(repeating: "\u{1}", count: 200),
            title: String(repeating: "\u{1}", count: 64), artist: String(repeating: "\u{1}", count: 48)
        )
        let escapedText = String(repeating: "\u{1}", count: 120)
        try await play(on: coordinator, lyrics: [
            LyricsLine(index: 0, startTime: 0, text: escapedText, translations: ["zh": escapedText])
        ], track: escapedTrack)
        let escapedProjection = await coordinator.projection
        let escaped = try XCTUnwrap(LyricWindowPlanner().plan(escapedProjection, at: anchor))
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(escaped).count, 1_800)
    }

    func testLongLineSegmentsAndMaskBoundariesNeverRevealAnExpiredWindow() async throws {
        let coordinator = PlaybackCoordinator()
        try await play(on: coordinator, lyrics: [
            LyricsLine(index: 0, startTime: 0, text: "Long line"),
            LyricsLine(index: 1, startTime: 60, text: "Future")
        ])
        let projection = await coordinator.projection
        let state = try XCTUnwrap(LyricWindowPlanner().plan(projection, at: anchor))
        XCTAssertEqual(state.slots.map(\.start), [0, 28])
        XCTAssertEqual(state.slots.map(\.duration), [28, 2])
        let last = try XCTUnwrap(state.slots.last)
        let mask = state.mask(start: last.start, end: last.end)
        XCTAssertEqual(mask.opening, anchor.addingTimeInterval(28)...anchor.addingTimeInterval(58))
        XCTAssertEqual(mask.closing, anchor...anchor.addingTimeInterval(30))
        XCTAssertFalse(mask.contains(anchor.addingTimeInterval(27.999)))
        XCTAssertTrue(mask.contains(anchor.addingTimeInterval(28)))
        XCTAssertFalse(mask.contains(anchor.addingTimeInterval(30)))
        let formatted = state.display(at: anchor.addingTimeInterval(90))
        XCTAssertEqual(formatted.degraded, .staleRefresh)
        XCTAssertNil(formatted.current)
        XCTAssertNil(formatted.next)
        XCTAssertEqual(state.display(at: anchor, isSystemStale: true).degraded, .staleRefresh)
    }

    func testCarPlayCompatibilityKeepsIslandMasksAndSchedulesLockScreenLineChanges() async throws {
        let coordinator = PlaybackCoordinator()
        try await play(on: coordinator, lyrics: [
            LyricsLine(index: 0, startTime: 0, text: "First"),
            LyricsLine(index: 1, startTime: 5, text: "Second")
        ])
        let projection = await coordinator.projection
        let planner = LyricWindowPlanner()
        var appearance = LyricsActivityAppearance()
        appearance.applyCarPlay(connected: true, compatibility: true, avoidsOverlap: true)
        let connected = try XCTUnwrap(planner.plan(projection, at: anchor, appearance: appearance))
        XCTAssertTrue(connected.appearance.usesTimerMasks)
        XCTAssertFalse(connected.appearance.usesLockScreenTimerMasks)
        XCTAssertEqual(connected.appearance.singleLineOnLockScreen, true)
        let boundary = anchor.addingTimeInterval(5)
        XCTAssertEqual(connected.nextUpdateDate(after: anchor), boundary)
        XCTAssertEqual(connected.display(at: boundary).current?.text, "Second")
        let encoded = try JSONEncoder().encode(connected)
        XCTAssertEqual(try JSONDecoder().decode(LyricsActivityState.self, from: encoded), connected)

        appearance.applyCarPlay(connected: false, compatibility: true, avoidsOverlap: true)
        let disconnected = try XCTUnwrap(planner.plan(projection, at: anchor, appearance: appearance))
        XCTAssertTrue(disconnected.appearance.usesLockScreenTimerMasks)
        XCTAssertNil(disconnected.appearance.singleLineOnLockScreen)
        XCTAssertEqual(disconnected.nextUpdateDate(after: anchor), anchor.addingTimeInterval(28))
        let legacy = try JSONEncoder().encode(disconnected)
        let decoded = try JSONDecoder().decode(LyricsActivityState.self, from: legacy)
        XCTAssertNil(decoded.appearance.disablesLockScreenTimerMasks)

        appearance.usesTimerMasks = false
        let unmasked = try XCTUnwrap(planner.plan(projection, at: anchor, appearance: appearance))
        XCTAssertFalse(unmasked.appearance.usesLockScreenTimerMasks)
        XCTAssertEqual(unmasked.nextUpdateDate(after: anchor), boundary)
    }

    func testPauseAndInvalidAppleObservationFreezeTheLastConfirmedLine() async throws {
        let coordinator = PlaybackCoordinator()
        let planner = LyricWindowPlanner()
        let lines = [
            LyricsLine(index: 0, startTime: 0, text: "First"),
            LyricsLine(index: 1, startTime: 5, text: "Second")
        ]
        try await play(on: coordinator, lyrics: lines)
        let connection = await coordinator.connection
        await coordinator.receive(.unavailable(observedAt: anchor.addingTimeInterval(4)), from: connection)
        let pending = await coordinator.projection
        let frozen = try XCTUnwrap(planner.plan(pending, at: anchor.addingTimeInterval(30)))
        XCTAssertEqual(frozen.degraded, .pendingSync)
        XCTAssertNil(frozen.staleDate)
        XCTAssertNil(frozen.nextUpdateDate(after: anchor))
        XCTAssertEqual(frozen.display(at: anchor.addingTimeInterval(90)).current?.text, "First")

        let track = try XCTUnwrap(pending.track)
        let pausedAt = anchor.addingTimeInterval(40)
        await coordinator.receive(.track(track, PlaybackState(
            status: .paused, rawPosition: 6, observedAt: pausedAt, source: .musicKitState
        )), from: connection)
        let paused = await coordinator.projection
        var appearance = LyricsActivityAppearance()
        appearance.islandHideOnPause = true
        let state = try XCTUnwrap(planner.plan(paused, at: pausedAt, appearance: appearance))
        XCTAssertEqual(state.degraded, .normal)
        XCTAssertTrue(state.isPaused)
        XCTAssertTrue(state.hidesIsland)
        XCTAssertNil(state.staleDate)
        XCTAssertEqual(state.display(at: pausedAt.addingTimeInterval(90)).current?.text, "Second")
        XCTAssertNil(state.display(at: pausedAt).next)
        XCTAssertEqual(LiveActivityAutoClose.allCases.compactMap { $0.deadline(after: pausedAt) }, [
            pausedAt.addingTimeInterval(5), pausedAt.addingTimeInterval(30), pausedAt.addingTimeInterval(60),
            pausedAt.addingTimeInterval(300)
        ])
    }

    func testAppRemoteDisconnectHoldsTheSameLineUntilARecoveryObservation() async throws {
        let coordinator = PlaybackCoordinator(source: .spotifyAppRemote)
        let planner = LyricWindowPlanner()
        let lines = [
            LyricsLine(index: 0, startTime: 0, text: "Before disconnect"),
            LyricsLine(index: 1, startTime: 5, text: "After seek")
        ]
        try await play(on: coordinator, lyrics: lines)
        let connection = await coordinator.connection
        await coordinator.receive(.reconnecting(observedAt: anchor.addingTimeInterval(3)), from: connection)
        let disconnected = await coordinator.projection
        let date = anchor.addingTimeInterval(20)
        let state = try XCTUnwrap(planner.plan(disconnected, at: date))
        XCTAssertEqual(state.degraded, .reconnecting)
        XCTAssertEqual(state.display(at: date).current?.text, "Before disconnect")
        XCTAssertNil(state.staleDate)

        try await play(on: coordinator, lyrics: lines, position: 10, at: date)
        let reconnected = await coordinator.projection
        let updated = try XCTUnwrap(planner.plan(reconnected, at: date))
        XCTAssertEqual(updated.degraded, .normal)
        XCTAssertEqual(updated.display(at: date).current?.text, "After seek")
        XCTAssertNotNil(updated.staleDate)
    }

    func testWebFailureCannotExtendTheLastConfirmedWindow() async throws {
        let coordinator = PlaybackCoordinator(source: .spotifyWeb)
        let planner = LyricWindowPlanner()
        try await play(on: coordinator, lyrics: [LyricsLine(index: 0, startTime: 0, text: "Last lineup")])
        let connection = await coordinator.connection
        await coordinator.receive(.unavailable(observedAt: anchor.addingTimeInterval(20)), from: connection)
        let projection = await coordinator.projection
        let update = try XCTUnwrap(planner.plan(projection, at: anchor.addingTimeInterval(25)))
        XCTAssertEqual(update.staleDate, anchor.addingTimeInterval(30))
        let expired = try XCTUnwrap(planner.plan(projection, at: anchor.addingTimeInterval(30)))
        XCTAssertEqual(expired.degraded, .staleRefresh)
        XCTAssertTrue(expired.slots.isEmpty)
        XCTAssertNil(expired.nextUpdateDate(after: anchor))
    }

    func testConfirmedStopClearsAnExpiredWindowAndStartsAutoClose() async throws {
        let coordinator = PlaybackCoordinator()
        try await play(on: coordinator, lyrics: [LyricsLine(index: 0, startTime: 0, text: "Old lyric")])
        let connection = await coordinator.connection
        let stoppedAt = anchor.addingTimeInterval(60)
        await coordinator.receive(.idle(observedAt: stoppedAt), from: connection)
        let projection = await coordinator.projection
        let state = try XCTUnwrap(LyricWindowPlanner().plan(
            projection, at: stoppedAt, waitingForFreshSample: true
        ))
        XCTAssertEqual(state.degraded, .normal)
        XCTAssertEqual(state.placeholder, .stopped)
        XCTAssertTrue(state.isPaused)
        XCTAssertTrue(state.slots.isEmpty)
        XCTAssertNil(state.staleDate)
    }

    private func play(
        on coordinator: PlaybackCoordinator, lyrics: [LyricsLine],
        position: TimeInterval = 0, rate: Double = 1, at date: Date? = nil,
        track: MusicTrack? = nil
    ) async throws {
        let connection = await coordinator.connection
        let track = track ?? MusicTrack(
            platform: connection.source.platform, ephemeralID: "test", title: "Song", artist: "Artist"
        )
        await coordinator.receive(.track(track, PlaybackState(
            status: .playing, rawPosition: position, playbackRate: rate, observedAt: date ?? anchor,
            source: connection.source == .spotifyWeb ? .spotifyWebPoll : .musicKitQueue
        )), from: connection)
        let projection = await coordinator.projection
        let round = try XCTUnwrap(projection.round)
        await coordinator.applyLyrics(.timeline(Lyrics(lines: lyrics)), for: round)
    }
}
