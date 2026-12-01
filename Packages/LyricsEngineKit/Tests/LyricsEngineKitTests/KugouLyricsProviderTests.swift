import Foundation
import LyricsEngineKit
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class KugouLyricsProviderTests: XCTestCase {
    func testPlaybackProjectsTheDownloadedKRCWordsAndEmbeddedTranslation() async throws {
        let transport = KugouTransport(content: Self.translatedKRC)
        let provider: any LyricsProviderProtocol = KugouLyricsProvider(httpClient: transport)
        let repository = try ConfigRepository(appVersion: "0.1.0")
        let engine = LyricsSearchEngine(providers: [provider], repository: repository)
        let projection = await play(using: engine)

        guard case let .timeline(lyrics) = projection.lyrics else {
            return XCTFail("Expected a Kugou timeline, got \(projection.lyrics)")
        }
        XCTAssertEqual(lyrics.format, .krc)
        XCTAssertEqual(lyrics.metadata.provider, .kugou)
        XCTAssertTrue(lyrics.metadata.hasWordByWord)
        XCTAssertTrue(lyrics.metadata.hasTranslation)
        XCTAssertEqual(lyrics.lines.map(\.text), ["你好👋🏽", "Producer: Example", "再见"])
        XCTAssertEqual(lyrics.lines.map(\.endTime), [1.5, 1.2, 2.8])
        XCTAssertTrue(lyrics.lines[1].isFilteredOut)
        XCTAssertEqual(lyrics.lines[2].translations, ["default": "Goodbye"])

        let current = try XCTUnwrap(projection.currentLine(at: Self.observedAt))
        XCTAssertEqual(current.text, "你好👋🏽")
        XCTAssertEqual(current.translations, ["default": "Hello"])
        XCTAssertEqual(current.romaji, "ni hao")
        XCTAssertEqual(current.activeInlineSegment(at: 1.25), InlineTimeSegment(
            charStart: 1, charEnd: 3, startTime: 1.2, duration: 0.3
        ))
        XCTAssertNil(current.activeInlineSegment(at: 1.5))
    }

    func testPlaybackAcceptsTheKRCKeyDocumentedInTheLocalSpec() async throws {
        // Python zlib fixture encoded using the alternative key from spec 03.
        let content = "a3JjMTjb6CZStKUjoZAW70vzU3FGMV3prw2s+flcY9531wqCuf5mmUMd3GqpPAPy/ufTRXA="
        let provider = KugouLyricsProvider(httpClient: KugouTransport(content: content))
        let repository = try ConfigRepository(appVersion: "0.1.0")
        let engine = LyricsSearchEngine(providers: [provider], repository: repository)

        let projection = await play(using: engine)

        XCTAssertEqual(projection.currentLine(at: Self.observedAt)?.text, "Local format compatibility")
    }

    func testCorruptDownloadsOpenOnlyTheKugouCircuitAndKeepLRCLIBAvailable() async throws {
        // Retain krc1 and a valid Base64 envelope while truncating the zlib stream.
        let content = String(Self.translatedKRC.dropLast(8))
        let repository = try ConfigRepository(appVersion: "0.1.0")
        let skipped = expectation(description: "Kugou circuit skipped")
        let engine = LyricsSearchEngine(
            providers: [
                KugouLyricsProvider(httpClient: KugouTransport(content: content)),
                LRCLIBProvider(httpClient: HealthyLRCLIBTransport()),
            ],
            repository: repository,
            now: { Self.observedAt },
            circuitSkipped: { id in
                XCTAssertEqual(id, .kugou)
                skipped.fulfill()
            }
        )

        for _ in 0...repository.snapshot().circuitBreaker.failureThreshold {
            let result = await engine.lookup(Self.track)
            guard case let .timeline(lyrics) = result else {
                return XCTFail("Expected a working LRCLIB timeline, got \(result)")
            }
            XCTAssertEqual(lyrics.metadata.provider, .lrclib)
            XCTAssertEqual(lyrics.lines.first?.text, "Healthy alternate lyric")
        }
        await fulfillment(of: [skipped], timeout: 1)
    }

    func testPlaybackRejectsKRCThatInflatesBeyondOneMiB() async throws {
        // Python zlib fixture containing a valid cue followed by 1 MiB of spaces.
        let content = "a3JjMTidjLL/P/R3QTZx4trPzotRf6NvRrBU8/N/QJ3x20UJr4sMFBrWXSXOiUMBJQM1IDf8Cz65YfNDUTYxLc7Sbml"
            + String(repeating: "AR2F3XjJ0R1E2MS3O0m5pQEdhd14ydEdRNjEtztJuaUBHYXdeMnRHUTYxLc7Sbml", count: 20)
            + "AR2F3XjJ0R1E2MS3O0m5pQEdhd14ydEdRNjEtztJuaUBHYXdeMnRHUTYxLc7SbpmTTM8Web4="
        let provider = KugouLyricsProvider(httpClient: KugouTransport(content: content))
        let repository = try ConfigRepository(appVersion: "0.1.0")
        let engine = LyricsSearchEngine(providers: [provider], repository: repository)

        let result = await engine.lookup(Self.track)
        XCTAssertEqual(result, .failed)
    }

    private static let track = MusicTrack(
        platform: .appleMusic, ephemeralID: "track", title: "Song + &", artist: "Example", duration: 123.456
    )
    private static let observedAt = Date(timeIntervalSince1970: 10)

    private func play(using engine: LyricsSearchEngine) async -> PlaybackProjection {
        let coordinator = PlaybackCoordinator(lookup: { track, started in
            await engine.lookup(track, onlineRequestStarted: started)
        })
        let connection = await coordinator.connection
        let stream = await coordinator.projections()
        let settled = expectation(description: "Kugou playback projection settled")
        let observer = Task {
            for await projection in stream where projection.lyrics != .loading {
                settled.fulfill()
                return
            }
        }
        defer { observer.cancel() }
        let playback = PlaybackState(
            status: .paused, rawPosition: 1.25, observedAt: Self.observedAt, source: .musicKitQueue
        )
        await coordinator.receive(.track(Self.track, playback), from: connection)
        await fulfillment(of: [settled], timeout: 4)
        return await coordinator.projection
    }

    // Synthetic UTF-8 KRC, packaged independently with Python's zlib and the endpoint's XOR key.
    // The cues are deliberately out of order. The embedded auxiliary rows remain in file order.
    private static let translatedKRC = """
        a3JjMTjbLPkffLYHRbDGCRITbdnY7khdXyXUwjgiHWlo/w9Yg8tZEgQY0fMk0feg/xR9iYY/aTTivlKptT5/LN2lkRKvvJ6AoY4LS3U/9xzXIWSmDIrUugWw+yW1e+KeSDs/JEdpt3ascN6pwLXEra/xHhLoO78/Wlm9ox7lp+HGvPGVt6etW2VKVhOHO/BrQvbmvY5cmIpXg1kmpmS7UfOWTHjkLk3n2t7e0E8WDpBo7O1nJhUUPsotBPx/QYwPoEnPappMewN7P1iWwEW7C6KTW0K/YlnJglS/PReDH1l6rLh4NcRW+qea7Y0MOdXP+nD3oCwcnMI0hxX2YeYxLWuRbu8VF7sgTC4Lmm5gQoihdIHeewIg31iK0ac3SQC2fKqqDtX6suOmk5B+VICHsRzkuo6q4vvcA8CfLexKT3XhTTisgmi8/9hp
        """
}

private struct HealthyLRCLIBTransport: HTTPClientProtocol {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/api/get")
        let body = #"{"id":7,"trackName":"Song + &","artistName":"Example","duration":123,"syncedLyrics":"[00:01.00]Healthy alternate lyric"}"#
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}

private struct KugouTransport: HTTPClientProtocol {
    let content: String

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "lyrics.kugou.com")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertGreaterThan(request.timeoutInterval, 0)
        XCTAssertLessThanOrEqual(request.timeoutInterval, 2.2)
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value) })
        XCTAssertFalse(try XCTUnwrap(parts.percentEncodedQuery).contains("+"))

        let body: String
        switch url.path {
        case "/search":
            XCTAssertEqual(query, [
                "ver": "1", "man": "yes", "client": "pc", "keyword": "Example-Song + &", "duration": "123456",
            ])
            body = """
                {"status":200,"candidates":[
                  {"id":41,"accesskey":"wrong","song":"Song + & (Live)","singer":"Example","duration":123456,"score":100},
                  {"id":"42","accesskey":"key:+&/= test","song":"Song + &","singer":"Example","duration":123456,"score":99}
                ]}
                """
        case "/download":
            XCTAssertEqual(query, [
                "ver": "1", "client": "pc", "id": "42", "accesskey": "key:+&/= test", "fmt": "krc", "charset": "utf8",
            ])
            body = #"""
                {"status":200,"fmt":"krc","content":"\#(content)"}
                """#
        default:
            XCTFail("Unexpected Kugou URL: \(url)")
            throw URLError(.badURL)
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}
