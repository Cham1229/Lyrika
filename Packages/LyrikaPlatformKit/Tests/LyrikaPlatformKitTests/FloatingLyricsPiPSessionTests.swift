import LyrikaPlatformKit
import XCTest

@MainActor
final class FloatingLyricsPiPSessionTests: XCTestCase {
    func testStartWaitsForForegroundAndJumpsOnlyAfterSystemConfirms() async {
        let platform = PiPPlatformProbe()
        let session = platform.makeSession()

        session.requestStart(musicApp: .spotify)
        XCTAssertTrue(session.isRequested)
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(platform.events.isEmpty)

        session.updateEnvironment(isForeground: false, isReady: true, isAllowed: true)
        XCTAssertTrue(platform.events.isEmpty)

        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        await platform.waitForStart()
        XCTAssertEqual(platform.events, [.acquire, .start])
        XCTAssertFalse(session.isActive)

        session.didStart()
        session.didStart()
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(platform.events, [.acquire, .start, .enabled(true), .open(.spotify)])
    }

    func testStopKeepsLeaseUntilSystemConfirmsAndClearsEnabled() async {
        let platform = PiPPlatformProbe()
        let session = platform.makeSession()
        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        session.requestStart(musicApp: .none)
        await platform.waitForStart()
        session.didStart()

        session.requestStop()
        XCTAssertTrue(session.isActive)
        XCTAssertFalse(session.isRequested)
        XCTAssertEqual(platform.events, [.acquire, .start, .enabled(true), .stop])

        session.didStop()
        session.didStop()
        await platform.waitForRelease()
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(platform.events, [.acquire, .start, .enabled(true), .stop, .enabled(false), .release])
    }

    func testCancelDuringAcquireReleasesWithoutStartingAVKit() async {
        let platform = PiPPlatformProbe()
        let session = platform.makeSession(acquire: { await platform.suspendAcquire() })
        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        session.requestStart(musicApp: .appleMusic)
        await platform.waitForAcquire()

        session.requestStop()
        platform.finishAcquiring()
        await platform.waitForRelease()

        XCTAssertFalse(session.isActive)
        XCTAssertFalse(session.isRequested)
        XCTAssertEqual(platform.events, [.acquire, .release])
    }

    func testFailedAcquireLeavesNoPiPOrLeaseToRelease() async {
        let platform = PiPPlatformProbe()
        let session = platform.makeSession(acquire: { throw TestError.startFailed })
        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        session.requestStart(musicApp: .appleMusic)

        await platform.waitForError()
        XCTAssertTrue(session.didFail)
        XCTAssertFalse(session.isRequested)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(platform.events, [.acquire, .error])
    }

    func testFailedSystemStartReleasesLeaseAndDoesNotOpenMusic() async {
        let platform = PiPPlatformProbe()
        let session = platform.makeSession()
        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        session.requestStart(musicApp: .appleMusic)
        await platform.waitForStart()

        session.didFailToStart(TestError.startFailed)
        await platform.waitForRelease()
        XCTAssertTrue(session.didFail)
        XCTAssertFalse(session.isRequested)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(platform.events, [.acquire, .start, .error, .release])
    }

    func testCancelDuringAVKitStartStopsLateWindowWithoutOpeningMusic() async {
        let platform = PiPPlatformProbe()
        let session = platform.makeSession()
        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        session.requestStart(musicApp: .spotify)
        await platform.waitForStart()
        session.requestStop()

        session.didStart()
        XCTAssertEqual(platform.events, [.acquire, .start, .stop])
        session.didStop()
        await platform.waitForRelease()
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(platform.events, [.acquire, .start, .stop, .enabled(false), .release])
    }

    func testBackgroundConfirmationSkipsJumpAndSystemCloseClearsRequest() async {
        let platform = PiPPlatformProbe()
        let session = platform.makeSession()
        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        session.requestStart(musicApp: .appleMusic)
        await platform.waitForStart()

        session.updateEnvironment(isForeground: false, isReady: true, isAllowed: true)
        session.didStart()
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(platform.events, [.acquire, .start, .enabled(true)])

        session.didStop()
        await platform.waitForRelease()
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(session.isRequested)
        XCTAssertEqual(platform.events, [.acquire, .start, .enabled(true), .enabled(false), .release])
    }

    func testPauseOrOrientationSuppressionKeepsRequestButWaitsForForegroundToResume() async {
        let platform = PiPPlatformProbe()
        let session = platform.makeSession()
        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        session.requestStart(musicApp: .appleMusic)
        await platform.waitForStart()
        session.didStart()

        session.updateEnvironment(isForeground: false, isReady: true, isAllowed: false)
        session.didStop()
        await platform.waitForRelease()
        session.updateEnvironment(isForeground: false, isReady: true, isAllowed: true)
        XCTAssertTrue(session.isRequested)
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(platform.events, [
            .acquire, .start, .enabled(true), .open(.appleMusic), .stop, .enabled(false), .release
        ])

        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        await platform.waitForRestart()
        session.didStart()
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(Array(platform.events.suffix(3)), [.acquire, .start, .enabled(true)])
    }

    func testControlKeepsRequestOnWhilePiPWaitsOrIsAutomaticallyHidden() async throws {
        let name = "lyrika.pip-control-test.\(UUID())"
        let app = LyrikaSettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        let control = LyrikaSettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        defer { app.defaults.removePersistentDomain(forName: name) }
        let platform = PiPPlatformProbe()
        let session = platform.makeSession(onRequestChanged: { app.floatingLyricsRequested = $0 })

        session.requestStart(musicApp: .none)
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(control.floatingLyricsRequested)
        session.updateEnvironment(isForeground: true, isReady: true, isAllowed: true)
        await platform.waitForStart()
        session.didStart()

        session.updateEnvironment(isForeground: false, isReady: true, isAllowed: false)
        session.didStop()
        await platform.waitForRelease()
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(control.floatingLyricsRequested)

        session.requestStop()
        XCTAssertFalse(control.floatingLyricsRequested)
    }
}

private enum TestError: Error { case startFailed }

@MainActor
private final class PiPPlatformProbe {
    enum Event: Equatable {
        case acquire, start, stop, release, enabled(Bool), open(FloatingLyricsMusicApp), error
    }

    private(set) var events: [Event] = []
    private let started = XCTestExpectation(description: "AVKit start requested")
    private let restarted = XCTestExpectation(description: "AVKit start requested again")
    private let released = XCTestExpectation(description: "PiP audio lease released")
    private let acquiring = XCTestExpectation(description: "Audio lease acquisition suspended")
    private let receivedError = XCTestExpectation(description: "PiP failure surfaced")
    private var acquisition: CheckedContinuation<Void, Never>?

    func makeSession(
        acquire: @escaping () async throws -> Void = {},
        onRequestChanged: @escaping @MainActor (Bool) -> Void = { _ in }
    ) -> FloatingLyricsPiPSession {
        FloatingLyricsPiPSession(
            acquireLease: {
                self.events.append(.acquire)
                try await acquire()
            },
            releaseLease: {
                self.events.append(.release)
                self.released.fulfill()
            },
            startPiP: {
                let wait = self.events.contains(.start) ? self.restarted : self.started
                self.events.append(.start)
                wait.fulfill()
                return true
            },
            stopPiP: { self.events.append(.stop) },
            openMusicApp: { self.events.append(.open($0)) },
            persistEnabled: { self.events.append(.enabled($0)) },
            onRequestChanged: onRequestChanged,
            reportError: { _ in
                self.events.append(.error)
                self.receivedError.fulfill()
            }
        )
    }

    func suspendAcquire() async {
        await withCheckedContinuation { continuation in
            acquisition = continuation
            acquiring.fulfill()
        }
    }

    func waitForAcquire() async {
        let result = await XCTWaiter.fulfillment(of: [acquiring], timeout: 2)
        XCTAssertEqual(result, .completed)
    }

    func finishAcquiring() {
        acquisition?.resume()
        acquisition = nil
    }

    func waitForStart() async {
        let result = await XCTWaiter.fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(result, .completed)
    }

    func waitForRelease() async {
        let result = await XCTWaiter.fulfillment(of: [released], timeout: 2)
        XCTAssertEqual(result, .completed)
    }

    func waitForRestart() async {
        let result = await XCTWaiter.fulfillment(of: [restarted], timeout: 2)
        XCTAssertEqual(result, .completed)
    }

    func waitForError() async {
        let result = await XCTWaiter.fulfillment(of: [receivedError], timeout: 2)
        XCTAssertEqual(result, .completed)
    }
}
