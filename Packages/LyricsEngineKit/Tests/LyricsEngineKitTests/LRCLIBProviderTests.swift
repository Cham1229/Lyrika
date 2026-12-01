import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyricsEngineKit
import XCTest

final class LRCLIBProviderTests: XCTestCase {
    func testSearchEnginePublishesAnLRCLIBPlainResult() async throws {
        let provider = LRCLIBProvider(httpClient: LRCLIBHTTPClient { request in
            switch request.url?.path {
            case "/api/get":
                return try Self.response(to: request, status: 404)
            default:
                return try Self.response(to: request, body: #"""
                [{"id":42,"trackName":"Signal","artistName":"Harbor","duration":125,"plainLyrics":"Static verse"}]
                """#)
            }
        })
        let repository = try ConfigRepository(appVersion: "0.1.0")
        let engine = LyricsSearchEngine(providers: [provider], repository: repository)
        let track = MusicTrack(platform: .appleMusic, ephemeralID: "signal", title: "Signal", artist: "Harbor", duration: 125)

        let result = await engine.lookup(track)

        guard case let .plain(lyrics) = result else { return XCTFail("Expected an unsynchronized presentation") }
        XCTAssertEqual(lyrics.metadata.serviceToken, "42")
        XCTAssertEqual(lyrics.lines.map(\.text), ["Static verse"])
    }

    func testExactLookupSendsTrackSignatureAndProjectsSyncedLyrics() async throws {
        let provider = LRCLIBProvider(httpClient: LRCLIBHTTPClient { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "lrclib.net")
            XCTAssertEqual(url.path, "/api/get")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "User-Agent"),
                "Lyrika/1.0 (https://github.com/Cham1229/Lyrika)"
            )
            XCTAssertEqual(request.timeoutInterval, 2)
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
            XCTAssertEqual(query, [
                "track_name": "星 + Signal?", "artist_name": "A & B", "album_name": "Side/One", "duration": "125",
            ])
            XCTAssertTrue(components.percentEncodedQuery?.contains("%2B") == true)
            return try Self.response(to: request, body: #"""
            {"instrumental":false,"syncedLyrics":"[00:02.00] First line\n[00:04.25] Second line","plainLyrics":"Static copy"}
            """#)
        })

        let result = try await provider.lookup(
            title: "星 + Signal?", artist: "A & B", album: "Side/One", duration: 124.6, config: try policy()
        )

        guard case let .synced(lyrics) = result else { return XCTFail("Expected synchronized lyrics") }
        XCTAssertEqual(lyrics.format, .lrc)
        XCTAssertEqual(lyrics.metadata.provider, .lrclib)
        XCTAssertNil(lyrics.currentLine(at: 1.99))
        XCTAssertEqual(lyrics.currentLine(at: 4.24)?.text, "First line")
        XCTAssertEqual(lyrics.currentLine(at: 4.25)?.text, "Second line")
    }

    func testExactMissSearchesAndChoosesTheBestSyncedCandidate() async throws {
        let provider = LRCLIBProvider(httpClient: LRCLIBHTTPClient { request in
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/api/get":
                return try Self.response(to: request, status: 404, body: "Missing")
            case "/api/search":
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query, [
                    URLQueryItem(name: "track_name", value: "Signal"),
                    URLQueryItem(name: "artist_name", value: "Harbor"),
                ])
                return try Self.response(to: request, body: #"""
                [
                  {"trackName":"Different Song","artistName":"Harbor","duration":125,"syncedLyrics":"[00:01] Unrelated"},
                  {"trackName":"Signal","artistName":"Harbor","duration":125,"plainLyrics":"Static copy"},
                  {"trackName":"Signal (Live)","artistName":"Harbor","duration":141,"syncedLyrics":"[00:01] Live recording"},
                  {"trackName":"Signal","artistName":"Harbor","duration":128,"syncedLyrics":"[00:01] Longer recording"},
                  {"id":42,"trackName":"Signal","artistName":"Harbor","duration":125,"syncedLyrics":"[00:01] Studio recording"}
                ]
                """#)
            default:
                XCTFail("Unexpected route: \(url.path)")
                return try Self.response(to: request, status: 500)
            }
        })

        let result = try await provider.lookup(title: "Signal", artist: "Harbor", duration: 125, config: try policy())

        guard case let .synced(lyrics) = result else { return XCTFail("Expected synchronized lyrics") }
        XCTAssertEqual(lyrics.currentLine(at: 1)?.text, "Studio recording")
        XCTAssertEqual(lyrics.metadata.serviceToken, "42")
    }

    func testMissingDurationSearchesAndReturnsTaggedPlainLyricsWhenTimingIsUnusable() async throws {
        let provider = LRCLIBProvider(httpClient: LRCLIBHTTPClient { request in
            XCTAssertEqual(request.url?.path, "/api/search")
            return try Self.response(to: request, body: #"""
            [{"trackName":"Signal","artistName":"Harbor","syncedLyrics":"[00:02]  ","plainLyrics":"First verse\n\nSecond verse"}]
            """#)
        })

        let result = try await provider.lookup(title: "Signal", artist: "Harbor", config: try policy())

        guard case let .plain(lyrics) = result else { return XCTFail("Expected plain lyrics") }
        XCTAssertEqual(lyrics.format, .plain)
        XCTAssertFalse(lyrics.isSynced)
        XCTAssertEqual(lyrics.metadata.provider, .lrclib)
        XCTAssertEqual(lyrics.lines.map(\.text), ["First verse", "", "Second verse"])
        XCTAssertNil(lyrics.currentLine(at: 12))
    }

    func testSyncedLookupSkipsCreditsAndAdsWhilePreservingTimingAndPauses() async throws {
        let provider = LRCLIBProvider(httpClient: LRCLIBHTTPClient { request in
            try Self.response(to: request, body: #"""
            {"syncedLyrics":"[00:01] PRODUCER: Someone\n[00:02] First verse\n[00:03] www.example.test\n[00:04]\n[00:05] Second verse"}
            """#)
        })

        let result = try await provider.lookup(title: "Signal", artist: "Harbor", duration: 125, config: try policy())
        guard case let .synced(lyrics) = result else { return XCTFail("Expected synchronized lyrics") }
        XCTAssertEqual(lyrics.lines.map(\.isFilteredOut), [true, false, true, false, false])
        XCTAssertNil(lyrics.currentLine(at: 1.5))
        XCTAssertEqual(lyrics.currentLine(at: 3.5)?.text, "First verse")
        XCTAssertEqual(lyrics.currentLine(at: 4.5)?.text, "")
        XCTAssertEqual(lyrics.currentLine(at: 5)?.text, "Second verse")
    }

    func testAllFilteredLyricsKeepTheirOriginalTextEvenWithEmptyLines() async throws {
        let provider = LRCLIBProvider(httpClient: LRCLIBHTTPClient { request in
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            if query?.contains(URLQueryItem(name: "track_name", value: "Timed")) == true {
                return try Self.response(to: request, body: #"""
                {"syncedLyrics":"[00:01] Producer: Someone\n[00:02]\n[00:03] www.example.test"}
                """#)
            }
            return try Self.response(to: request, body: #"""
            {"plainLyrics":"Producer: Someone\n\nwww.example.test"}
            """#)
        })
        let policy = try policy()
        let timed = try await provider.lookup(title: "Timed", artist: "Harbor", duration: 125, config: policy)
        let plain = try await provider.lookup(title: "Plain", artist: "Harbor", duration: 125, config: policy)

        guard case let .synced(timeline) = timed, case let .plain(staticLyrics) = plain else {
            return XCTFail("Expected both lyric results to survive filtering")
        }
        XCTAssertEqual(timeline.currentLine(at: 1)?.text, "Producer: Someone")
        XCTAssertEqual(timeline.currentLine(at: 3)?.text, "www.example.test")
        XCTAssertEqual(
            staticLyrics.lines.filter { !$0.isFilteredOut }.map(\.text),
            ["Producer: Someone", "", "www.example.test"]
        )
    }

    func testUnusableExactAndSearchResultsReturnNoMatch() async throws {
        let provider = LRCLIBProvider(httpClient: LRCLIBHTTPClient { request in
            switch request.url?.path {
            case "/api/get":
                return try Self.response(to: request, body: #"{"syncedLyrics":null,"plainLyrics":" "}"#)
            case "/api/search":
                return try Self.response(to: request, body: #"""
                [
                  {"trackName":"Signal","artistName":"Harbor","syncedLyrics":"[00:01]  "},
                  {"trackName":"Unrelated","artistName":"Harbor","syncedLyrics":"[00:01] Unrelated verse"},
                  {"trackName":"Signal (Live)","artistName":"Harbor","duration":125,"syncedLyrics":"[00:01] Live verse"}
                ]
                """#)
            default:
                return try Self.response(to: request, status: 500)
            }
        })

        let result = try await provider.lookup(title: "Signal", artist: "Harbor", duration: 125, config: try policy())
        XCTAssertEqual(result, .noMatch)
    }

    func testRateLimitReturnsRetryAfterWithoutSendingFallbackRequest() async throws {
        let provider = LRCLIBProvider(httpClient: LRCLIBHTTPClient { request in
            XCTAssertEqual(request.url?.path, "/api/get")
            return try Self.response(to: request, status: 429, headers: ["Retry-After": "8"])
        })

        do {
            _ = try await provider.lookup(title: "Signal", artist: "Harbor", duration: 125, config: try policy())
            XCTFail("Expected a rate limit error")
        } catch let error as LRCLIBProvider.LookupError {
            XCTAssertEqual(error, .httpStatus(429, retryAfter: "8"))
        }
    }

    private func policy() throws -> LyricsRemoteConfig {
        try ConfigRepository(appVersion: "0.1.0").snapshot()
    }

    private static func response(
        to request: URLRequest, status: Int = 200, body: String = "", headers: [String: String] = [:]
    ) throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
        return (Data(body.utf8), response)
    }
}

private struct LRCLIBHTTPClient: HTTPClientProtocol {
    let response: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try response(request)
    }
}
