import Foundation
import LyricsEngineKit
import LyrikaSpotifyWeb
import XCTest

final class SpotifyWebPollingTests: XCTestCase {
    func testKnownPhoneCallDefersNetworkReadAndResumesAfterCallEnds() async {
        let script = PhoneCallPollScript()
        let http = RecordingHTTPClient { _ in
            let callIsActive = await script.isPhoneCallActive
            XCTAssertFalse(callIsActive, "Spotify was contacted during the phone call")
            return (204, [:], "")
        }
        let session = SpotifyWebSession(http: http, store: MemoryCredentialStore(testCredentials()), now: { testDate })
        let api = SpotifyWebAPI(http: http, session: session, isPhoneCallActive: {
            await script.isPhoneCallActive
        }, now: { testDate })
        let poller = SpotifyWebPoller(api: api) { try await script.sleep($0) }
        await poller.poll { await script.receive($0) }
        let samples = await script.samples
        let requests = await http.requests
        let delays = await script.delays
        let failures = await script.failures
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(delays, [15, 8])
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(samples.count, 1)
        guard case .idle? = samples.first else { return XCTFail("Expected the first sample after the call") }
    }

    func testPhoneCallSuppressesPlaybackResponseFromAnInFlightPoll() async {
        let script = PhoneCallPollScript()
        await script.setPhoneCallActive(false)
        let http = RecordingHTTPClient { _ in await script.responseInterruptedByCall() }
        let session = SpotifyWebSession(http: http, store: MemoryCredentialStore(testCredentials()), now: { testDate })
        let api = SpotifyWebAPI(http: http, session: session, isPhoneCallActive: {
            await script.isPhoneCallActive
        }, now: { testDate })
        let poller = SpotifyWebPoller(api: api) { try await script.sleep($0) }
        await poller.poll { await script.receive($0) }
        let samples = await script.samples
        let delays = await script.delays
        let failures = await script.failures
        XCTAssertEqual(delays, [15, 8])
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(samples.count, 1)
        guard case .idle? = samples.first else { return XCTFail("Expected the first sample after the call") }
    }

    func testPhoneCallBacksOffWithoutPublishingAnUnavailableSampleOrError() async {
        let script = PhoneCallPollScript()
        let http = RecordingHTTPClient { _ in try await script.nextResponse() }
        let session = SpotifyWebSession(http: http, store: MemoryCredentialStore(testCredentials()), now: { testDate })
        let api = SpotifyWebAPI(http: http, session: session, now: { testDate })
        let poller = SpotifyWebPoller(api: api) { try await script.sleep($0) }
        await poller.poll { await script.receive($0) }
        let samples = await script.samples
        let delays = await script.delays
        let failures = await script.failures
        XCTAssertEqual(delays, [15, 8])
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(samples.count, 1)
        guard case .idle? = samples.first else { return XCTFail("Expected the first sample after the call") }
    }

    func testPollingHonorsRetryAfterAndSlowsDownWhenIdleOrInBackground() async {
        let script = PollScript()
        let http = RecordingHTTPClient { _ in await script.nextResponse() }
        let session = SpotifyWebSession(http: http, store: MemoryCredentialStore(testCredentials()), now: { testDate })
        let api = SpotifyWebAPI(http: http, session: session, now: { testDate })
        let poller = SpotifyWebPoller(api: api) { try await script.sleep($0) }
        await poller.poll(isForeground: { await script.isInForeground }) { _ in true }
        let delays = await script.delays
        XCTAssertEqual(delays, [12, 5, 8, 15])
    }

    func testAuthorizationFailureStopsPollingOnlyWhenAccepted() async {
        for accepted in [true, false] {
            let script = PollScript()
            let http = RecordingHTTPClient { _ in throw SpotifyWebError.reauthorizationRequired }
            let session = SpotifyWebSession(
                http: http, store: MemoryCredentialStore(testCredentials()), now: { testDate }
            )
            let api = SpotifyWebAPI(http: http, session: session, now: { testDate })
            let poller = SpotifyWebPoller(api: api) {
                try await script.sleep($0)
                throw CancellationError()
            }

            await poller.poll { read in
                guard case let .failure(error) = read.result else {
                    XCTFail("Expected an authorization failure")
                    return true
                }
                XCTAssertEqual(error as? SpotifyWebError, .reauthorizationRequired)
                return accepted
            }

            let delays = await script.delays
            XCTAssertEqual(delays, accepted ? [] : [8])
        }
    }

    func testSwitchingSourceCancelsInFlightReadAndIgnoresItsResult() async throws {
        let started = expectation(description: "Spotify poll started")
        let cancelled = expectation(description: "Spotify network request cancelled")
        let gate = RequestGate()
        let http = RecordingHTTPClient { _ in
            await withTaskCancellationHandler {
                started.fulfill()
                await gate.waitForRelease()
            } onCancel: {
                cancelled.fulfill()
            }
            return (200, [:], #"{"is_playing":true,"item":{"type":"track","id":"lateTrack","name":"Late"}}"#)
        }
        let session = SpotifyWebSession(http: http, store: MemoryCredentialStore(testCredentials()))
        let api = SpotifyWebAPI(http: http, session: session)
        let poller = SpotifyWebPoller(api: api)
        let coordinator = PlaybackCoordinator()

        let connection = await coordinator.selectSource(.spotifyWeb)
        let observation = Task {
            await poller.poll { read in
                if let sample = try? read.result.get() {
                    await coordinator.receive(sample, from: connection, sequence: read.sequence)
                }
                return true
            }
        }
        await fulfillment(of: [started], timeout: 3)
        observation.cancel()
        await coordinator.selectSource(.appleMusic)
        await fulfillment(of: [cancelled], timeout: 3)
        await gate.release()
        await observation.value

        let projection = await coordinator.projection
        XCTAssertEqual(projection.phase, .coldSyncing)
        XCTAssertNil(projection.track)
        let requests = await http.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testSlowPollCannotReplaceTrackConfirmedByNewerExplicitRefresh() async throws {
        let pollStarted = expectation(description: "The old poll is in flight")
        let script = OverlappingReadScript()
        let http = RecordingHTTPClient { _ in
            await script.respond(whenPollStarts: { pollStarted.fulfill() })
        }
        let session = SpotifyWebSession(http: http, store: MemoryCredentialStore(testCredentials()), now: { testDate })
        let api = SpotifyWebAPI(http: http, session: session, now: { testDate })
        let poller = SpotifyWebPoller(api: api) { _ in throw CancellationError() }
        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.selectSource(.spotifyWeb)
        let observation = Task {
            await poller.poll { read in
                if let sample = try? read.result.get() {
                    await coordinator.receive(sample, from: connection, sequence: read.sequence)
                }
                return true
            }
        }
        await fulfillment(of: [pollStarted], timeout: 3)

        let refresh = await poller.read()
        if let sample = try? refresh.result.get() {
            await coordinator.receive(sample, from: connection, sequence: refresh.sequence)
        }
        let latest = await coordinator.projection
        XCTAssertEqual(latest.track?.title, "New track")
        XCTAssertEqual(latest.playback?.observedAt, testDate)

        await script.releasePoll()
        await observation.value
        let afterLatePoll = await coordinator.projection
        XCTAssertEqual(afterLatePoll.track, latest.track)
        XCTAssertEqual(afterLatePoll.round, latest.round)
    }
}

private actor PhoneCallPollScript {
    private var requests = 0
    private(set) var delays: [TimeInterval] = []
    private(set) var failures: [Error] = []
    private(set) var samples: [PlaybackObservation] = []

    private(set) var isPhoneCallActive = true

    func setPhoneCallActive(_ active: Bool) { isPhoneCallActive = active }

    func responseInterruptedByCall() -> RecordingHTTPClient.Reply {
        requests += 1
        if requests == 1 {
            setPhoneCallActive(true)
            return (200, [:], #"{"is_playing":true,"item":{"type":"track","id":"beforeCall","name":"Late"}}"#)
        }
        return (204, [:], "")
    }

    func nextResponse() throws -> RecordingHTTPClient.Reply {
        requests += 1
        if requests == 1 { throw URLError(.callIsActive) }
        return (204, [:], "")
    }

    func sleep(_ delay: TimeInterval) throws {
        delays.append(delay)
        setPhoneCallActive(false)
        if delays.count == 2 { throw CancellationError() }
    }

    func receive(_ read: SpotifyWebPoller.Read) -> Bool {
        switch read.result {
        case let .success(sample): samples.append(sample)
        case let .failure(error): failures.append(error)
        }
        return true
    }
}

private actor OverlappingReadScript {
    private let gate = RequestGate()
    private var requests = 0

    func respond(whenPollStarts: @Sendable () -> Void) async -> RecordingHTTPClient.Reply {
        requests += 1
        if requests == 1 {
            whenPollStarts()
            await gate.waitForRelease()
            return (200, [:], #"{"is_playing":true,"progress_ms":1000,"item":{"type":"track","id":"old","name":"Old track"}}"#)
        }
        return (200, [:], #"{"is_playing":true,"progress_ms":2000,"item":{"type":"track","id":"new","name":"New track"}}"#)
    }

    func releasePoll() async { await gate.release() }
}

private actor PollScript {
    private var requests = 0
    private(set) var delays: [TimeInterval] = []

    var isInForeground: Bool { requests < 4 }

    func nextResponse() -> RecordingHTTPClient.Reply {
        requests += 1
        switch requests {
        case 1: return (429, ["Retry-After": "12"], "")
        case 2: return (429, ["Retry-After": "2"], "")
        default: return (204, [:], "")
        }
    }

    func sleep(_ delay: TimeInterval) throws {
        delays.append(delay)
        if delays.count == 4 { throw CancellationError() }
    }
}
