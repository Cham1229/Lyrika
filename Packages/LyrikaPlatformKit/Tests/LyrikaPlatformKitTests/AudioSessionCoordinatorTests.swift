import Foundation
import LyrikaPlatformKit
import XCTest

final class AudioSessionCoordinatorTests: XCTestCase {
    func testClosingPiPLeavesAnExistingKeepAliveRunning() async throws {
        let audio = RecordingAudioSession()
        let session = AudioSessionCoordinator(effects: audio)

        try await session.acquire(.liveActivityKeepAlive)
        try await session.acquire(.floatingPiP)
        try await session.release(.floatingPiP)

        XCTAssertEqual(audio.events, [.configure(.mixedPlayback), .activate, .startKeepAlive])

        try await session.release(.liveActivityKeepAlive)
        XCTAssertEqual(audio.events.suffix(2), [.stopKeepAlive, .deactivate])
    }

    func testReleasingRecordingLeaseReturnsToMixedPlaybackWhilePiPContinues() async throws {
        let audio = RecordingAudioSession()
        let session = AudioSessionCoordinator(effects: audio)

        try await session.acquire(.floatingPiP)
        try await session.acquire(.shazamP2)
        try await session.release(.shazamP2)

        XCTAssertEqual(audio.events, [
            .configure(.mixedPlayback), .activate,
            .configure(.mixedPlayAndRecord), .activate,
            .configure(.mixedPlayback), .activate
        ])
    }

    func testOverlappingCallAndAudioInterruptionsResumeOnlyAfterBothEnd() async throws {
        let audio = RecordingAudioSession()
        let session = AudioSessionCoordinator(effects: audio)
        try await session.acquire(.liveActivityKeepAlive)
        try await session.acquire(.floatingPiP)

        let call = await session.handle(.phoneCallActive(true))
        let interruption = await session.handle(.audioInterrupted(true))
        try await session.release(.floatingPiP)
        let hangup = await session.handle(.phoneCallActive(false))
        XCTAssertEqual(call.change, .interruption(true))
        XCTAssertNil(interruption.change)
        XCTAssertNil(hangup.change)
        XCTAssertEqual(audio.events, [.configure(.mixedPlayback), .activate, .startKeepAlive, .pauseKeepAlive])

        let resumed = await session.handle(.audioInterrupted(false))
        let duplicate = await session.handle(.audioInterrupted(false))
        XCTAssertEqual(resumed.change, .interruption(false))
        XCTAssertNil(resumed.recoveryError)
        XCTAssertNil(duplicate.change)
        XCTAssertEqual(audio.events.suffix(3), [.pauseKeepAlive, .activate, .startKeepAlive])

        try await session.release(.liveActivityKeepAlive)
        XCTAssertEqual(audio.events.suffix(2), [.stopKeepAlive, .deactivate])
    }

    func testKeepAliveRequestedDuringCallStartsOnHangupAndPiPReportsUnavailable() async throws {
        let audio = RecordingAudioSession()
        let session = AudioSessionCoordinator(effects: audio)
        _ = await session.handle(.phoneCallActive(true))

        try await session.acquire(.liveActivityKeepAlive)
        do {
            try await session.acquire(.floatingPiP)
            XCTFail("PiP requires an available audio session before starting")
        } catch {}
        XCTAssertTrue(audio.events.isEmpty)

        let hangup = await session.handle(.phoneCallActive(false))
        XCTAssertEqual(hangup.change, .interruption(false))
        XCTAssertEqual(audio.events, [.configure(.mixedPlayback), .activate, .startKeepAlive])

        try await session.release(.liveActivityKeepAlive)
        XCTAssertEqual(audio.events.suffix(2), [.stopKeepAlive, .deactivate])
    }

    func testFailedKeepAliveAcquireDoesNotRetainLeaseOrDisruptPiP() async throws {
        let audio = RecordingAudioSession(failFirstKeepAliveStart: true)
        let session = AudioSessionCoordinator(effects: audio)
        try await session.acquire(.floatingPiP)
        do {
            try await session.acquire(.liveActivityKeepAlive)
            XCTFail("The player start failure must reach its caller")
        } catch RecordingAudioSession.EffectError.failed {}

        XCTAssertEqual(audio.events, [.configure(.mixedPlayback), .activate])
        try await session.release(.floatingPiP)
        XCTAssertEqual(audio.events.last, .deactivate)
    }

    func testRouteChangesRequestFreshPlaybackOnlyWhenUninterrupted() async {
        let audio = RecordingAudioSession()
        let session = AudioSessionCoordinator(effects: audio)

        let connected = await session.handle(.routeChanged(isCarPlayConnected: true))
        XCTAssertEqual(connected.change, .route(isCarPlayConnected: true, resample: true))

        _ = await session.handle(.phoneCallActive(true))
        let disconnected = await session.handle(.routeChanged(isCarPlayConnected: false))
        XCTAssertEqual(disconnected.change, .route(isCarPlayConnected: false, resample: false))
        let isCarPlayConnected = await session.isCarPlayConnected
        XCTAssertFalse(isCarPlayConnected)
        XCTAssertTrue(audio.events.isEmpty)
    }

    func testDelayedSuspensionNoticeReactivatesCurrentLeaseAndRequestsResample() async throws {
        let audio = RecordingAudioSession()
        let session = AudioSessionCoordinator(effects: audio)
        try await session.acquire(.liveActivityKeepAlive)

        let recovery = await session.handle(.sessionWasSuspended)

        XCTAssertEqual(recovery.change, .resample)
        XCTAssertNil(recovery.recoveryError)
        XCTAssertEqual(audio.events.suffix(3), [.pauseKeepAlive, .activate, .startKeepAlive])
    }

    func testReleaseDuringInterruptionPreventsKeepAliveFromRestarting() async throws {
        let audio = RecordingAudioSession()
        let session = AudioSessionCoordinator(effects: audio)
        try await session.acquire(.floatingPiP)
        try await session.acquire(.liveActivityKeepAlive)

        _ = await session.handle(.phoneCallActive(true))
        try await session.release(.liveActivityKeepAlive)
        _ = await session.handle(.phoneCallActive(false))

        XCTAssertEqual(audio.events, [
            .configure(.mixedPlayback), .activate, .startKeepAlive, .pauseKeepAlive, .stopKeepAlive, .activate
        ])
        try await session.release(.floatingPiP)
        XCTAssertEqual(audio.events.last, .deactivate)
    }

    func testAcquireAfterFailedDeactivationReactivatesSession() async throws {
        let audio = RecordingAudioSession(failFirstDeactivation: true)
        let session = AudioSessionCoordinator(effects: audio)
        try await session.acquire(.floatingPiP)
        do {
            try await session.release(.floatingPiP)
            XCTFail("The failed deactivation must reach its caller")
        } catch RecordingAudioSession.EffectError.failed {}

        try await session.acquire(.floatingPiP)
        XCTAssertEqual(audio.events, [.configure(.mixedPlayback), .activate, .activate])
    }
}

private final class RecordingAudioSession: AudioSessionEffects, @unchecked Sendable {
    enum EffectError: Error { case failed }

    enum Event: Equatable {
        case configure(AudioSessionProfile)
        case activate
        case deactivate
        case startKeepAlive
        case pauseKeepAlive
        case stopKeepAlive
    }

    private let lock = NSLock()
    private var recorded: [Event] = []
    private var failNextKeepAliveStart: Bool
    private var failNextDeactivation: Bool

    init(failFirstKeepAliveStart: Bool = false, failFirstDeactivation: Bool = false) {
        failNextKeepAliveStart = failFirstKeepAliveStart
        failNextDeactivation = failFirstDeactivation
    }

    var events: [Event] { lock.withLock { recorded } }

    func configure(_ profile: AudioSessionProfile) throws { record(.configure(profile)) }
    func activate() throws { record(.activate) }
    func deactivate() throws {
        try lock.withLock {
            if failNextDeactivation {
                failNextDeactivation = false
                throw EffectError.failed
            }
            recorded.append(.deactivate)
        }
    }
    func startKeepAlive() throws {
        try lock.withLock {
            if failNextKeepAliveStart {
                failNextKeepAliveStart = false
                throw EffectError.failed
            }
            recorded.append(.startKeepAlive)
        }
    }
    func pauseKeepAlive() { record(.pauseKeepAlive) }
    func stopKeepAlive() { record(.stopKeepAlive) }

    private func record(_ event: Event) {
        lock.withLock { recorded.append(event) }
    }
}
