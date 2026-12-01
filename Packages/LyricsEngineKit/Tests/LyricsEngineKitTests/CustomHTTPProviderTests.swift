import Foundation
import XCTest
import LyricsEngineKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class CustomHTTPProviderTests: XCTestCase {
    func testV1RequestIncludesBothNamesAndPlaysTheMatchingLRC() async throws {
        let provider = try CustomHTTPProvider(endpoint: "https://lyrics.example/proxy/") { request in
            XCTAssertEqual(request.url?.absoluteString, "https://lyrics.example/proxy/v1/lyrics/resolve")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Lyrika-Protocol-Version"), "1")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertLessThanOrEqual(request.timeoutInterval, 2.5)
            let body = try XCTUnwrap(
                JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
            )
            XCTAssertEqual(body["platform"] as? String, "spotify")
            XCTAssertEqual(body["canonicalTrackId"] as? String, "spotify:track:123")
            XCTAssertEqual(body["title"] as? String, "Blue and White Porcelain")
            XCTAssertEqual(body["artist"] as? String, "Jay Chou")
            XCTAssertEqual(body["aliasedTitle"] as? String, "青花瓷")
            XCTAssertEqual(body["aliasedArtist"] as? String, "周杰伦")
            XCTAssertEqual(body["album"] as? String, "On the Run")
            XCTAssertEqual(body["durationSeconds"] as? Double, 239)
            XCTAssertEqual(body["fuzzyMatch"] as? Bool, true)
            return try Self.reply(request, body: #"""
              {"protocolVersion":1,"candidates":[{
                "token":"unrelated","title":"Different song","artist":"Different artist",
                "durationSeconds":239,"format":"lrc","content":"[00:01.00]Wrong lyrics"
              },{
                "token":"custom:1","title":"青花瓷","artist":"周杰伦","durationSeconds":239,
                "format":"lrc","content":"[00:01.00]First line","hasWordByWord":true
              }]}
              """#)
        }
        let repository = try ConfigRepository(appVersion: "0.1.0")
        let engine = LyricsSearchEngine(providers: [provider], repository: repository)
        let track = MusicTrack(
            platform: .spotify, stableKey: PlatformTrackKey(platform: .spotify, rawID: "123"),
            ephemeralID: "test", title: "Blue and White Porcelain", artist: "Jay Chou",
            album: "On the Run", duration: 239
        )
        guard case let .timeline(lyrics) = await engine.lookup(track, fuzzyMatch: true) else {
            return XCTFail("Expected custom lyrics")
        }
        XCTAssertEqual(lyrics.currentLine(at: 1)?.text, "First line")
        XCTAssertEqual(lyrics.metadata.provider, .customHTTP)
        XCTAssertEqual(lyrics.metadata.serviceToken, "custom:1")
        XCTAssertFalse(lyrics.metadata.hasWordByWord)
    }

    func testBearerRequestPlaysWordTimedTTMLWithItsSeparateLRCTranslation() async throws {
        let provider = try CustomHTTPProvider(
            endpoint: "https://lyrics.example", bearerToken: "test-auth-secret"
        ) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-auth-secret")
            XCTAssertFalse(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).contains("test-auth-secret"))
            return try Self.reply(request, body: #"""
              {"protocolVersion":1,"candidates":[{
                "token":"candidate-id","title":"Song","artist":"Artist",
                "format":"ttml","content":"<tt><body><div><p begin=\"1s\" end=\"4s\"><span begin=\"1s\" end=\"2s\">First</span></p></div></body></tt>",
                "translationFormat":"lrc","translationContent":"[00:01.02]Translated"
              }]}
              """#)
        }
        let repository = try ConfigRepository(appVersion: "0.1.0")
        let engine = LyricsSearchEngine(providers: [provider], repository: repository)
        let track = MusicTrack(platform: .shazam, ephemeralID: "test", title: "Song", artist: "Artist")
        guard case let .timeline(lyrics) = await engine.lookup(track) else {
            return XCTFail("Expected custom lyrics")
        }
        let line = try XCTUnwrap(lyrics.currentLine(at: 1.5))
        XCTAssertEqual(lyrics.format, .ttml)
        XCTAssertEqual(line.text, "First")
        XCTAssertEqual(line.activeInlineSegment(at: 1.5)?.charEnd, 5)
        XCTAssertEqual(line.translations["default"], "Translated")
        XCTAssertTrue(lyrics.metadata.hasWordByWord)
        XCTAssertTrue(lyrics.metadata.hasTranslation)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(lyrics), as: UTF8.self).contains("test-auth-secret"))
    }

    func testYRCUsesWordTimingAndKeepsItsSeparateTranslation() async throws {
        let provider = try CustomHTTPProvider(endpoint: "https://lyrics.example") { request in
            try Self.reply(request, body: #"""
              {"protocolVersion":1,"candidates":[{
                "token":"word-timed","title":"Song","artist":"Artist",
                "format":"yrc","content":"[1000,1200](1000,500,0)First (1500,700,0)line",
                "translationFormat":"lrc","translationContent":"[00:01.02]Translated"
              }]}
              """#)
        }
        let engine = LyricsSearchEngine(
            providers: [provider], repository: try ConfigRepository(appVersion: "0.1.0")
        )
        guard case let .timeline(lyrics) = await engine.lookup(Self.track) else {
            return XCTFail("Expected word-timed lyrics")
        }
        let line = try XCTUnwrap(lyrics.currentLine(at: 1.6))
        XCTAssertEqual(lyrics.format, .yrc)
        XCTAssertEqual(line.text, "First line")
        XCTAssertEqual(line.activeInlineSegment(at: 1.6)?.charStart, 6)
        XCTAssertEqual(line.translations["default"], "Translated")
        XCTAssertTrue(lyrics.metadata.hasWordByWord)
    }

    func testLRCXPlaysLegacyAttachmentsAndInlineWordTiming() async throws {
        let provider = try CustomHTTPProvider(endpoint: "https://lyrics.example") { request in
            try Self.reply(request, body: #"""
              {"protocolVersion":1,"candidates":[{
                "token":"lrcx","title":"Song","artist":"Artist","format":"lrcx",
                "content":"[00:01.000]👨‍👩‍👦海\n[00:01.000][tt]<0,0><450,1><900,2>\n[00:01.000][tr:en]Sea\n[00:01.000][fu]<うみ,1,2>\n[00:03.000]<0,0>月<500,1>光\n[00:03.000][rb:]<つき,0,1>"
              }]}
              """#)
        }
        let engine = LyricsSearchEngine(
            providers: [provider], repository: try ConfigRepository(appVersion: "0.1.0")
        )
        guard case let .timeline(lyrics) = await engine.lookup(Self.track) else {
            return XCTFail("Expected word-timed LRCX lyrics")
        }
        let first = try XCTUnwrap(lyrics.currentLine(at: 1.5))
        XCTAssertEqual(lyrics.format, .lrcx)
        XCTAssertEqual(first.text, "👨‍👩‍👦海")
        XCTAssertEqual(first.activeInlineSegment(at: 1.5)?.charStart, 1)
        XCTAssertNil(first.activeInlineSegment(at: 1.9))
        XCTAssertEqual(first.translations["en"], "Sea")
        XCTAssertEqual(first.furigana, [RangeAnnotation(charStart: 1, charEnd: 2, content: "うみ")])
        let second = try XCTUnwrap(lyrics.currentLine(at: 3.6))
        XCTAssertEqual(second.text, "月光")
        XCTAssertEqual(second.activeInlineSegment(at: 3.6)?.charStart, 1)
        XCTAssertEqual(second.furigana.first?.content, "つき")
    }

    func testQRCUsesTheSharedWordTimedParser() async throws {
        let provider = try CustomHTTPProvider(endpoint: "https://lyrics.example") { request in
            try Self.reply(request, body: #"""
              {"protocolVersion":1,"candidates":[{
                "token":"qrc","title":"Song","artist":"Artist",
                "format":"qrc","content":"[1000,1200]First (1000,500)line(1500,700)",
                "translationFormat":"lrc","translationContent":"[00:01.00]Translated"
              }]}
              """#)
        }
        let engine = LyricsSearchEngine(
            providers: [provider], repository: try ConfigRepository(appVersion: "0.1.0")
        )
        guard case let .timeline(lyrics) = await engine.lookup(Self.track) else {
            return XCTFail("Expected word-timed QRC lyrics")
        }
        let line = try XCTUnwrap(lyrics.currentLine(at: 1.6))
        XCTAssertEqual(lyrics.format, .qrc)
        XCTAssertEqual(line.activeInlineSegment(at: 1.6)?.charStart, 6)
        XCTAssertEqual(line.translations["default"], "Translated")
    }

    func testKRCUsesTheSharedWordTimedParser() async throws {
        let provider = try CustomHTTPProvider(endpoint: "https://lyrics.example") { request in
            try Self.reply(request, body: #"""
              {"protocolVersion":1,"candidates":[{
                "token":"krc","title":"Song","artist":"Artist","format":"krc",
                "content":"a3JjMTjb6CZStKUjoZAW70vzU3FGMV3prw2s+flcY9531wqCuf5mmUMd3GqpPAPy/ufTRXA="
              }]}
              """#)
        }
        let engine = LyricsSearchEngine(
            providers: [provider], repository: try ConfigRepository(appVersion: "0.1.0")
        )
        guard case let .timeline(lyrics) = await engine.lookup(Self.track) else {
            return XCTFail("Expected word-timed KRC lyrics")
        }
        XCTAssertEqual(lyrics.format, .krc)
        XCTAssertEqual(lyrics.currentLine(at: 1.25)?.text, "Local format compatibility")
        XCTAssertTrue(lyrics.metadata.hasWordByWord)
    }

    func testPlainLyricsStayReadableWithoutAPlaybackTimeline() async throws {
        let provider = try CustomHTTPProvider(endpoint: "https://lyrics.example") { request in
            try Self.reply(request, body: #"""
              {"protocolVersion":1,"candidates":[{
                "token":"plain","title":"Song","artist":"Artist","format":"plain",
                "content":"Producer: Someone\nFirst verse\n\nSecond verse"
              }]}
              """#)
        }
        let engine = LyricsSearchEngine(
            providers: [provider], repository: try ConfigRepository(appVersion: "0.1.0")
        )
        guard case let .plain(lyrics) = await engine.lookup(Self.track) else {
            return XCTFail("Expected static lyrics")
        }
        XCTAssertEqual(lyrics.format, .plain)
        XCTAssertEqual(lyrics.lines.filter { !$0.isFilteredOut }.map(\.text), ["First verse", "", "Second verse"])
        XCTAssertNil(lyrics.currentLine(at: 1))
    }

    func testNewSettingsCanResolveAfterPreviousCredentialsOpenedTheCircuit() async throws {
        let previous = try CustomHTTPProvider(
            endpoint: "https://lyrics.example", bearerToken: "expired-token"
        ) { request in
            try Self.reply(request, status: 403)
        }
        let updated = try CustomHTTPProvider(
            endpoint: "https://lyrics.example", bearerToken: "replacement-token"
        ) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer replacement-token")
            return try Self.reply(request, body: #"""
              {"protocolVersion":1,"candidates":[{
                "token":"new","title":"Song","artist":"Artist","format":"lrc",
                "content":"[00:01.00]From the updated configuration"
              }]}
              """#)
        }
        let repository = try ConfigRepository(appVersion: "0.1.0")
        let skipped = expectation(description: "Open circuit skips the previous configuration")
        let engine = LyricsSearchEngine(providers: [], repository: repository, circuitSkipped: { id in
            if id == .customHTTP { skipped.fulfill() }
        })
        for _ in 0..<repository.snapshot().circuitBreaker.failureThreshold {
            let result = await engine.lookup(Self.track, customHTTPProvider: previous)
            XCTAssertEqual(result, .failed)
        }
        let stillOpen = await engine.lookup(Self.track, customHTTPProvider: previous)
        XCTAssertEqual(stillOpen, .failed)
        await fulfillment(of: [skipped], timeout: 1)

        let result = await engine.lookup(Self.track, customHTTPProvider: updated)
        guard case let .timeline(lyrics) = result else { return XCTFail("Expected lyrics after updating settings") }
        XCTAssertEqual(lyrics.currentLine(at: 1)?.text, "From the updated configuration")
        let disabled = await engine.lookup(Self.track)
        XCTAssertEqual(disabled, .noMatch)
    }

    func testUnavailableCustomEndpointDoesNotBlockLRCLIB() async throws {
        let custom = try CustomHTTPProvider(endpoint: "https://lyrics.example") { request in
            try Self.reply(request, status: 503)
        }
        let lrclib = LRCLIBProvider(httpClient: StubHTTPClient { request in
            try Self.reply(request, body: #"""
              [{"id":1,"trackName":"Song","artistName":"Artist","syncedLyrics":"[00:01.00]Healthy fallback"}]
              """#)
        })
        let engine = LyricsSearchEngine(
            providers: [custom, lrclib], repository: try ConfigRepository(appVersion: "0.1.0")
        )
        guard case let .timeline(lyrics) = await engine.lookup(Self.track) else {
            return XCTFail("Expected a healthy lyrics source to win")
        }
        XCTAssertEqual(lyrics.metadata.provider, .lrclib)
        XCTAssertEqual(lyrics.currentLine(at: 1)?.text, "Healthy fallback")
    }

    func testNoContentAndEmptyCandidatesAreOrdinaryMisses() async throws {
        let repository = try ConfigRepository(appVersion: "0.1.0")
        for (status, body) in [(204, ""), (200, #"{"protocolVersion":1,"candidates":[]}"#)] {
            let provider = try CustomHTTPProvider(endpoint: "https://lyrics.example") { request in
                try Self.reply(request, status: status, body: body)
            }
            let engine = LyricsSearchEngine(providers: [provider], repository: repository)
            let result = await engine.lookup(Self.track)
            XCTAssertEqual(result, .noMatch)
        }
    }

    func testConfigurationRejectsInsecureEndpointsAndHeaderInjection() throws {
        for endpoint in ["http://lyrics.example", "https://user:secret@lyrics.example", "https://lyrics.example?q=1"] {
            XCTAssertThrowsError(try CustomHTTPProvider(endpoint: endpoint)) {
                XCTAssertEqual($0 as? CustomHTTPProvider.ConfigurationError, .invalidEndpoint)
            }
        }
        XCTAssertThrowsError(try CustomHTTPProvider(endpoint: "https://lyrics.example", bearerToken: "token\r\nX-Test: value")) {
            XCTAssertEqual($0 as? CustomHTTPProvider.ConfigurationError, .invalidBearerToken)
        }
    }

    private static let track = MusicTrack(platform: .shazam, ephemeralID: "test", title: "Song", artist: "Artist")

    private static func reply(
        _ request: URLRequest, status: Int = 200, body: String = ""
    ) throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}

private struct StubHTTPClient: HTTPClientProtocol {
    let handle: CustomHTTPProvider.Transport

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handle(request)
    }
}
