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
        var samples: [PlaybackObservation] = []
        for await sample in poller.observations(report: { await script.report($0) }) {
            samples.append(sample)
        }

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
        var samples: [PlaybackObservation] = []
        for await sample in poller.observations(report: { await script.report($0) }) {
            samples.append(sample)
        }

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
        var samples: [PlaybackObservation] = []
        for await sample in poller.observations(report: { await script.report($0) }) {
            samples.append(sample)
        }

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
        let observations = poller.observations(isForeground: { await script.isInForeground })
        for await _ in observations {}
        let delays = await script.delays
        XCTAssertEqual(delays, [12, 5, 8, 15])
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

        await coordinator.selectSource(.spotifyWeb) { poller.observations() }
        await fulfillment(of: [started], timeout: 3)
        await coordinator.selectSource(.appleMusic)
        await fulfillment(of: [cancelled], timeout: 3)
        await gate.release()

        let projection = await coordinator.projection
        XCTAssertEqual(projection.phase, .coldSyncing)
        XCTAssertNil(projection.track)
        let requests = await http.requests
        XCTAssertEqual(requests.count, 1)
    }
}

private actor PhoneCallPollScript {
    private var requests = 0
    private(set) var delays: [TimeInterval] = []
    private(set) var failures: [SpotifyWebError] = []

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

    func report(_ error: SpotifyWebError?) {
        if let error { failures.append(error) }
    }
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
