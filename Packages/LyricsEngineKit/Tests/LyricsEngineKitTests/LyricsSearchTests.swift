import Foundation
import XCTest
import LyricsEngineKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class LyricsSearchTests: XCTestCase {
    func testTrackChangeWithdrawsLyricsAndStartsOnlineRequestWithin500Milliseconds() async throws {
        enum Mark: Hashable { case confirmed, withdrawn, requested }
        let clock = ContinuousClock()
        let (marks, recorder) = AsyncStream<(Mark, ContinuousClock.Instant)>.makeStream()
        let (pendingResponse, releaseResponse) = AsyncStream<Void>.makeStream()
        defer { releaseResponse.finish() }
        let requestStarted = expectation(description: "The HTTP transport received the new track request")
        let nextTrack = MusicTrack(
            platform: .appleMusic, stableKey: PlatformTrackKey(platform: .appleMusic, rawID: "song:2"),
            ephemeralID: "2", title: "Second", artist: "Artist", duration: 180
        )
        let transport = FakeHTTP { request in
            let url = try XCTUnwrap(request.url)
            let title = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "track_name" })?.value)
            if title == nextTrack.title {
                recorder.yield((.requested, clock.now))
                requestStarted.fulfill()
                for await _ in pendingResponse {}
            }
            let json = #"{"id":1,"trackName":"\#(title)","artistName":"Artist","duration":180,"syncedLyrics":"[00:01.00]\#(title) line"}"#
            return (Data(json.utf8), try response(request, status: 200))
        }
        let engine = LyricsSearchEngine(
            providers: [LRCLIBProvider(httpClient: transport)], repository: try temporaryRepository()
        )
        let coordinator = PlaybackCoordinator(searchEngine: engine, log: { event in
            guard event.trackKey == nextTrack.dedupKey else { return }
            switch event.kind {
            case .trackConfirmed: recorder.yield((.confirmed, clock.now))
            case .lyricsWithdrawn: recorder.yield((.withdrawn, clock.now))
            default: break
            }
        })
        let initial = await play(coordinator, id: "1", title: "First")
        XCTAssertEqual(initial.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "First line")

        let nextSample = PlaybackState(
            status: .playing, rawPosition: .nan, observedAt: Date(timeIntervalSince1970: 2), source: .musicKitQueue
        )
        await coordinator.receive(.track(nextTrack, nextSample), from: coordinator.connection)
        await fulfillment(of: [requestStarted], timeout: 2)
        let loading = await coordinator.projection
        XCTAssertEqual(loading.track, nextTrack)
        XCTAssertEqual(loading.lyrics, .loading)
        XCTAssertNil(loading.currentLine(at: Date(timeIntervalSince1970: 2)))

        recorder.finish()
        var recorded: [Mark: ContinuousClock.Instant] = [:]
        for await (mark, instant) in marks { recorded[mark] = instant }
        let confirmed = try XCTUnwrap(recorded[.confirmed])
        let withdrawalTime = confirmed.duration(to: try XCTUnwrap(recorded[.withdrawn]))
        let requestTime = confirmed.duration(to: try XCTUnwrap(recorded[.requested]))
        XCTAssertLessThan(withdrawalTime, .milliseconds(500))
        XCTAssertGreaterThanOrEqual(requestTime, withdrawalTime)
        XCTAssertLessThan(requestTime, .milliseconds(500))
        print("Confirmation to old lyrics withdrawn: \(withdrawalTime); to HTTP transport: \(requestTime)")
    }

    func testConfirmedTrackSearchesBothNamesAndDisplaysTheMatchingTimeline() async throws {
        let source = FakeSource(id: .lrclib) { query, _, _ in
            switch query.title {
            case "Blue and White Porcelain":
                XCTAssertEqual(query.artist, "Jay Chou")
                return []
            case "青花瓷":
                XCTAssertEqual(query.artist, "周杰伦")
                return [candidate(source: .lrclib, title: query.title, artist: query.artist, line: "青花瓷")]
            default:
                XCTFail("Unexpected query \(query.title)")
                return []
            }
        }
        let coordinator = try makeCoordinator([source])
        let projection = await play(coordinator, id: "1", title: "Blue and White Porcelain", artist: "Jay Chou")
        XCTAssertEqual(projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "青花瓷")
    }

    func testAnExactVersionAndDurationBeatOtherwiseRicherCandidates() async throws {
        let source = FakeSource(id: .lrclib) { _, _, _ in
            [
                candidate(source: .lrclib, title: "Song (Live)", artist: "Artist",
                          line: "Live version", wordByWord: true, translation: true),
                candidate(source: .lrclib, title: "Song", artist: "Artist", duration: 210,
                          line: "Wrong duration", wordByWord: true, translation: true),
                candidate(source: .lrclib, title: "Song", artist: "Artist", duration: 190, line: "Plausible duration"),
                candidate(source: .lrclib, title: "Ｓｏｎｇ", artist: "ARTIST", duration: 181, line: "Studio")
            ]
        }
        let coordinator = try makeCoordinator([source])
        let projection = await play(coordinator, id: "1")
        XCTAssertEqual(projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Studio")
    }

    func testAMLLDirectHitPublishesWithoutWaitingForAnUncooperativeSource() async throws {
        let (started, start) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let slowCancelled = expectation(description: "Losing source receives cancellation")
        let slow = FakeSource(id: .lrclib) { _, _, _ in
            await withTaskCancellationHandler {
                start.finish()
                // Suspending on an independent task simulates a provider that ignores cancellation.
                _ = await Task { for await _ in released {} }.value
                return []
            } onCancel: {
                slowCancelled.fulfill()
            }
        }
        let amll = AMLLLyricsProvider(httpClient: FakeHTTP { request in
            for await _ in started {}
            XCTAssertTrue(request.url?.path.hasSuffix("/am-lyrics/1.ttml") == true)
            let ttml = """
                <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
                  <p begin="00:01.000" end="00:04.000">Direct hit</p>
                </div></body></tt>
                """
            return (Data(ttml.utf8), try response(request, status: 200))
        })
        let coordinator = try makeCoordinator([slow, amll])
        let projection = await play(coordinator, id: "1")
        XCTAssertEqual(projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Direct hit")
        await fulfillment(of: [slowCancelled], timeout: 1)
    }

    func testAMLLMirrorCanSucceedAfterPrimaryExhaustsItsRequestTimeout() async throws {
        let amll = AMLLLyricsProvider(httpClient: FakeHTTP { request in
            switch request.url?.host {
            case "raw.githubusercontent.com":
                try await Task.sleep(for: .seconds(request.timeoutInterval) + .milliseconds(10))
                throw URLError(.timedOut)
            case "cdn.jsdelivr.net":
                let ttml = """
                    <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
                      <p begin="00:01.000" end="00:04.000">Lyrics from mirror</p>
                    </div></body></tt>
                    """
                return (Data(ttml.utf8), try response(request, status: 200))
            default:
                throw URLError(.unsupportedURL)
            }
        })
        let coordinator = try makeCoordinator([amll])
        let projection = await play(coordinator, id: "1")
        XCTAssertEqual(projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Lyrics from mirror")
    }

    func testGraceAdoptsAnImprovedTimelineAndCancelsAThirdSource() async throws {
        let slowCancelled = expectation(description: "Grace cancels source still waiting")
        let fast = FakeSource(id: .lrclib) { _, _, _ in
            [candidate(source: .lrclib, title: "Song", artist: "Artist", line: "Line timed")]
        }
        let better = FakeSource(id: .netease) { _, _, _ in
            try await Task.sleep(for: .milliseconds(60))
            return [candidate(source: .netease, title: "Song", artist: "Artist", line: "Word timed", wordByWord: true)]
        }
        let slow = FakeSource(id: .qqMusic) { _, _, _ in
            try await withTaskCancellationHandler {
                try await Task.sleep(for: .seconds(10))
                return []
            } onCancel: {
                slowCancelled.fulfill()
            }
        }
        let coordinator = try makeCoordinator([fast, better, slow])
        let started = ContinuousClock().now
        let projection = await play(coordinator, id: "1")
        XCTAssertEqual(projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Word timed")
        XCTAssertLessThan(started.duration(to: ContinuousClock().now), .seconds(1))
        await fulfillment(of: [slowCancelled], timeout: 1)
    }

    func testFirstHighConfidenceWordTimedTranslationWinsImmediately() async throws {
        let (started, start) = AsyncStream<Void>.makeStream()
        let slow = FakeSource(id: .lrclib) { _, _, _ in
            start.finish()
            try await Task.sleep(for: .seconds(10))
            return []
        }
        let fast = FakeSource(id: .netease) { _, _, _ in
            for await _ in started {}
            return [candidate(source: .netease, title: "Song", artist: "Artist", line: "Translated",
                              wordByWord: true, translation: true)]
        }
        let coordinator = try makeCoordinator([slow, fast])
        let startedAt = ContinuousClock().now
        let projection = await play(coordinator, id: "1")
        XCTAssertEqual(projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Translated")
        XCTAssertLessThan(startedAt.duration(to: ContinuousClock().now), .milliseconds(300))
    }

    func testFiveSourcesKeepDisplayingLyricsWithTwoUnavailableProviders() async throws {
        let transport = FiveSourceOutageTransport()
        let engine = LyricsSearchEngine(repository: try temporaryRepository(), httpClient: transport)
        let coordinator = PlaybackCoordinator(searchEngine: engine)

        for round in 1...5 {
            let projection = await play(coordinator, id: "\(round)")
            XCTAssertEqual(projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Reliable line")
            guard case let .timeline(lyrics) = projection.lyrics else {
                return XCTFail("Expected synchronized lyrics in round \(round)")
            }
            XCTAssertEqual(lyrics.metadata.provider, .lrclib)
        }

        let requests = await transport.requestsByHost
        XCTAssertEqual(requests, [
            "raw.githubusercontent.com": 5,
            "music.163.com": 4,
            "u.y.qq.com": 3,
            "lyrics.kugou.com": 5,
            "lrclib.net": 5,
        ])
    }

    func testMissesResetFailuresAndOnlyTheFailingSourceCoolsDown() async throws {
        let clock = TestWallClock()
        let repository = try temporaryRepository()
        try await publishPolicy(to: repository, data: policyData(sourceTimeout: 80))
        let calls = SourceCalls()
        let probing = expectation(description: "One half-open probe starts after the extended cooldown")
        let (released, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let unreliable = FakeSource(id: .netease) { query, _, _ in
            let key = query.track.stableKey?.rawExternalIDForAMLL
            await calls.record(key)
            switch key {
            case "1", "4", "8": throw LyricsProviderError.httpStatus(429)
            case "2": throw LyricsProviderError.httpStatus(404)
            case "3": return []
            case "5":
                try await Task.sleep(for: .seconds(10))
                return []
            case "6": throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid response"))
            case "10":
                probing.fulfill()
                for await _ in released {}
            default: break
            }
            return [candidate(source: .netease, title: "Song", artist: "Artist", line: "Recovered", wordByWord: true)]
        }
        let reliable = FakeSource(id: .lrclib) { _, _, _ in
            [candidate(source: .lrclib, title: "Song", artist: "Artist", line: "Fallback")]
        }
        let engine = LyricsSearchEngine(providers: [unreliable, reliable], repository: repository, now: { clock.now })
        let coordinator = makeCoordinator(engine)
        func line(_ step: Int) async -> String? {
            let projection = await play(coordinator, id: "\(step)", at: Double(step))
            return projection.currentLine(at: Date(timeIntervalSince1970: Double(step)))?.text
        }
        for step in 1...7 {
            let result = await line(step)
            XCTAssertEqual(result, "Fallback", "Step \(step)")
        }
        // The first probe fails after one cooldown and extends the next cooldown to twice its length.
        clock.advance(by: 300)
        let failedProbe = await line(8)
        XCTAssertEqual(failedProbe, "Fallback")
        clock.advance(by: 300)
        let stillCooling = await line(9)
        XCTAssertEqual(stillCooling, "Fallback")
        // Give the half-open probe enough time to hold the permit across another lookup.
        try await publishPolicy(to: repository, data: policyData(sourceTimeout: 800))
        clock.advance(by: 300)
        let recovery = Task { await line(10) }
        await fulfillment(of: [probing], timeout: 1)
        let overlap = await play(makeCoordinator(engine), id: "12")
        XCTAssertEqual(overlap.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Fallback")
        release.finish()
        let recovered = await recovery.value
        let closed = await line(11)
        XCTAssertEqual(recovered, "Recovered")
        XCTAssertEqual(closed, "Recovered")
        let asked = await calls.keys
        XCTAssertEqual(asked, ["1", "2", "3", "4", "5", "6", "8", "10", "11"])
    }

    func testAdoptingAHalfOpenSourceWithNoGraceClosesItsCircuit() async throws {
        let clock = TestWallClock()
        let repository = try temporaryRepository()
        try await publishPolicy(to: repository, data: policyData(failureThreshold: 2, graceWindow: 0))
        let source = FakeSource(id: .netease) { query, _, _ in
            if ["1", "2", "4"].contains(query.track.stableKey?.rawExternalIDForAMLL) {
                throw LyricsProviderError.httpStatus(429)
            }
            return [candidate(source: .netease, title: "Song", artist: "Artist", line: "Recovered")]
        }
        let coordinator = try makeCoordinator([source], repository: repository, now: { clock.now })
        for step in 1...2 {
            let result = await play(coordinator, id: "\(step)", at: Double(step))
            XCTAssertEqual(result.lyrics, .failed)
        }

        clock.advance(by: 300)
        let recovery = await play(coordinator, id: "3", at: 3)
        XCTAssertEqual(recovery.currentLine(at: Date(timeIntervalSince1970: 3))?.text, "Recovered")
        let isolatedFailure = await play(coordinator, id: "4", at: 4)
        XCTAssertEqual(isolatedFailure.lyrics, .failed)
        let next = await play(coordinator, id: "5", at: 5)
        XCTAssertEqual(next.currentLine(at: Date(timeIntervalSince1970: 5))?.text, "Recovered")
    }

    func testHardDeadlineExitsWithoutOpeningALongerBudgetSource() async throws {
        let repository = try temporaryRepository()
        try await publishPolicy(to: repository, data: policyData(sourceTimeout: 4_000, hardTimeout: 800, failureThreshold: 1))
        let source = FakeSource(id: .netease) { query, _, timeout in
            XCTAssertGreaterThan(timeout, 3)
            if query.track.stableKey?.rawExternalIDForAMLL == "1" {
                try await Task.sleep(for: .seconds(10))
            }
            return [candidate(source: .netease, title: "Song", artist: "Artist", line: "Healthy")]
        }
        let coordinator = try makeCoordinator([source], repository: repository)
        let started = ContinuousClock().now
        let expired = await play(coordinator, id: "1")
        XCTAssertEqual(expired.lyrics, .failed)
        XCTAssertLessThan(started.duration(to: ContinuousClock().now), .seconds(2))
        let subsequent = await play(coordinator, id: "2", at: 2)
        XCTAssertEqual(subsequent.currentLine(at: Date(timeIntervalSince1970: 2))?.text, "Healthy")
    }

    func testPolicyPublishedDuringSearchOnlyAffectsTheNextTrack() async throws {
        let repository = try temporaryRepository()
        let startingRevision = repository.snapshot().configRevision
        let replacement = try policyData(aliases: [
            "Jay Chou": ["canonicalArtist": "周杰伦", "tracks": ["Blue and White Porcelain": "瓷"]]
        ])
        let refresher = ConfigRefresher(repository: repository) { request in
            (replacement, try response(request, status: 200))
        }
        let source = FakeSource(id: .lrclib) { query, config, _ in
            let isFirstTrack = query.track.stableKey?.rawExternalIDForAMLL == "1"
            XCTAssertEqual(config.configRevision, isFirstTrack ? startingRevision : 2)
            if query.title == "Blue and White Porcelain" {
                if isFirstTrack { try await refresher.refresh(from: URL(string: "https://example.test/config")!) }
                return []
            }
            let expectedAlias = isFirstTrack ? "青花瓷" : "瓷"
            XCTAssertEqual(query.title, expectedAlias)
            return [candidate(source: .lrclib, title: expectedAlias, artist: "周杰伦", line: expectedAlias)]
        }
        let coordinator = try makeCoordinator([source], repository: repository)
        let before = await play(coordinator, id: "1", title: "Blue and White Porcelain", artist: "Jay Chou")
        XCTAssertEqual(before.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "青花瓷")
        let after = await play(coordinator, id: "2", title: "Blue and White Porcelain", artist: "Jay Chou", at: 2)
        XCTAssertEqual(after.currentLine(at: Date(timeIntervalSince1970: 2))?.text, "瓷")
    }

    private func makeCoordinator(
        _ providers: [any LyricsProviderProtocol], repository: ConfigRepository? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws -> PlaybackCoordinator {
        let repository = try repository ?? ConfigRepository(appVersion: "0.1.0")
        return makeCoordinator(LyricsSearchEngine(providers: providers, repository: repository, now: now))
    }

    private func makeCoordinator(_ engine: LyricsSearchEngine) -> PlaybackCoordinator {
        PlaybackCoordinator(lookup: { track, started in
            await engine.lookup(track, onlineRequestStarted: started)
        })
    }

    private func temporaryRepository() throws -> ConfigRepository {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        return try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
    }

    private func policyData(
        sourceTimeout: Int? = nil, hardTimeout: Int? = nil, failureThreshold: Int? = nil, graceWindow: Int? = nil,
        aliases: [String: Any]? = nil
    ) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "remote-policy", withExtension: "json"))
        let fixture = try Data(contentsOf: url)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        if let graceWindow {
            var orchestration = try XCTUnwrap(object["orchestration"] as? [String: Any])
            orchestration["graceWindowMS"] = graceWindow
            object["orchestration"] = orchestration
        }
        if let sourceTimeout {
            var providers = try XCTUnwrap(object["providers"] as? [[String: Any]])
            let index = try XCTUnwrap(providers.firstIndex { $0["id"] as? String == "netease" })
            providers[index]["timeoutMS"] = sourceTimeout
            object["providers"] = providers
        }
        if let hardTimeout {
            var orchestration = try XCTUnwrap(object["orchestration"] as? [String: Any])
            orchestration["hardTimeoutMS"] = hardTimeout
            object["orchestration"] = orchestration
        }
        if let failureThreshold {
            var breaker = try XCTUnwrap(object["circuitBreaker"] as? [String: Any])
            breaker["failureThreshold"] = failureThreshold
            object["circuitBreaker"] = breaker
        }
        if let aliases { object["singerAliases"] = aliases }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func publishPolicy(to repository: ConfigRepository, data: Data) async throws {
        let refresher = ConfigRefresher(repository: repository) { request in
            (data, try response(request, status: 200))
        }
        try await refresher.refresh(from: URL(string: "https://example.test/config")!)
    }

    private func play(
        _ coordinator: PlaybackCoordinator, id: String, title: String = "Song", artist: String = "Artist",
        duration: TimeInterval = 180, at time: TimeInterval = 1
    ) async -> PlaybackProjection {
        let updated = expectation(description: "Search settled for \(id)")
        let stream = await coordinator.projections()
        let connection = await coordinator.connection
        let track = MusicTrack(
            platform: .appleMusic, stableKey: PlatformTrackKey(platform: .appleMusic, rawID: "song:\(id)"),
            ephemeralID: id, title: title, artist: artist, duration: duration
        )
        let state = PlaybackState(
            status: .paused, rawPosition: 2, observedAt: Date(timeIntervalSince1970: time), source: .musicKitQueue
        )
        let observer = Task {
            for await projection in stream where projection.track == track && projection.lyrics != .loading {
                updated.fulfill()
                return
            }
        }
        await coordinator.receive(.track(track, state), from: connection)
        await fulfillment(of: [updated], timeout: 4)
        observer.cancel()
        return await coordinator.projection
    }
}

private actor FiveSourceOutageTransport: HTTPClientProtocol {
    private(set) var requestsByHost: [String: Int] = [:]

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let host = try XCTUnwrap(request.url?.host)
        requestsByHost[host, default: 0] += 1
        switch host {
        case "raw.githubusercontent.com", "lyrics.kugou.com":
            return (Data(), try response(request, status: 404))
        case "music.163.com":
            let status = requestsByHost[host] == 1 ? 404 : 429
            return (Data(), try response(request, status: status))
        case "u.y.qq.com":
            return (Data(), try response(request, status: 403))
        case "lrclib.net":
            let json = #"{"id":42,"trackName":"Song","artistName":"Artist","duration":180,"syncedLyrics":"[00:02.00]Reliable line"}"#
            return (Data(json.utf8), try response(request, status: 200))
        default:
            XCTFail("Unexpected source host: \(host)")
            throw URLError(.unsupportedURL)
        }
    }
}

private actor SourceCalls {
    private(set) var keys: [String] = []

    func record(_ key: String?) {
        if let key { keys.append(key) }
    }
}

private struct FakeHTTP: HTTPClientProtocol {
    let send: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await send(request)
    }
}

private func response(_ request: URLRequest, status: Int) throws -> HTTPURLResponse {
    let url = try XCTUnwrap(request.url)
    return try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
}

private final class TestWallClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 0)

    var now: Date { lock.withLock { date } }

    func advance(by seconds: TimeInterval) {
        lock.withLock { date.addTimeInterval(seconds) }
    }
}

private struct FakeSource: LyricsProviderProtocol {
    let id: LyricProviderID
    let resolve: @Sendable (LyricsSearchQuery, LyricsRemoteConfig, TimeInterval) async throws -> [LyricsCandidate]

    func search(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate] {
        try await resolve(query, config, timeout)
    }
}

private func candidate(
    source: LyricProviderID, title: String, artist: String, duration: TimeInterval? = 180,
    line: String, wordByWord: Bool = false, translation: Bool = false
) -> LyricsCandidate {
    let lyrics = Lyrics(
        lines: [LyricsLine(
            index: 0, startTime: 1, text: line,
            inlineSegments: wordByWord ? [.init(charStart: 0, charEnd: line.count, startTime: 1, duration: 1)] : nil,
            translations: translation ? ["zh": "翻译"] : [:]
        )],
        metadata: LyricsMetadata(provider: source, hasWordByWord: wordByWord, hasTranslation: translation)
    )
    return LyricsCandidate(
        provider: source, serviceToken: line, title: title, artist: artist, duration: duration, inlineLyrics: lyrics
    )
}
