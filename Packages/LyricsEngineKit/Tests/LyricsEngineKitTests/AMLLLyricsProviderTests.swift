import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyricsEngineKit
import XCTest

final class AMLLLyricsProviderTests: XCTestCase {
    private let primary = URL(string: "https://primary.example/main")!
    private let mirror = URL(string: "https://mirror.example/main")!

    func testAppleMusicIDFetchesBilingualWordTimedLyrics() async throws {
        let provider = AMLLLyricsProvider(
            baseURLs: [primary],
            httpClient: StubHTTPClient([
                "https://primary.example/main/am-lyrics/123.ttml": .response(200, Self.bilingualTTML)
            ])
        )

        let result = try await provider.lookup(platform: .appleMusic, rawExternalID: "123")
        let lyrics = try XCTUnwrap(result)
        XCTAssertEqual(lyrics.format, .ttml)
        XCTAssertEqual(lyrics.metadata.provider, .amllTTML)
        XCTAssertEqual(lyrics.lines.map(\.text), ["晨光 来了", "云散"])
        XCTAssertEqual(lyrics.lines.first?.translations, ["en": "Morning light arrives"])
        XCTAssertEqual(lyrics.lines.first?.inlineSegments, [
            InlineTimeSegment(charStart: 0, charEnd: 2, startTime: 1, duration: 0.5),
            InlineTimeSegment(charStart: 3, charEnd: 5, startTime: 1.5, duration: 0.75)
        ])
    }

    func testSpotifyLookupUsesMirrorAfterTimeoutOrServerError() async throws {
        let primaryTrack = "https://primary.example/main/spotify-lyrics/aB123.ttml"
        let mirrorTrack = "https://mirror.example/main/spotify-lyrics/aB123.ttml"
        let failures: [StubHTTPClient.Outcome] = [.error(.timedOut), .response(503, "")]

        for failure in failures {
            let provider = AMLLLyricsProvider(
                baseURLs: [primary, mirror],
                httpClient: StubHTTPClient([
                    primaryTrack: failure,
                    mirrorTrack: .response(200, Self.bilingualTTML)
                ])
            )

            let result = try await provider.lookup(platform: .spotify, rawExternalID: "aB123")
            XCTAssertEqual(result?.metadata.remoteURL?.absoluteString, mirrorTrack)
            XCTAssertEqual(result?.lines.first?.text, "晨光 来了")
        }
    }

    func testMissingIDAndDefinitive404AllowAnotherSource() async throws {
        let provider = AMLLLyricsProvider(
            baseURLs: [primary, mirror],
            httpClient: StubHTTPClient([
                "https://primary.example/main/am-lyrics/123.ttml": .response(404, "")
            ])
        )

        let missing = try await provider.lookup(platform: .appleMusic, rawExternalID: nil)
        let invalid = try await provider.lookup(platform: .appleMusic, rawExternalID: "local:123")
        let notFound = try await provider.lookup(platform: .appleMusic, rawExternalID: "123")
        XCTAssertNil(missing)
        XCTAssertNil(invalid)
        XCTAssertNil(notFound)
    }

    func testDecodedLyricsSelectTheWordAndTranslationForPlaybackTime() async throws {
        let provider = AMLLLyricsProvider(
            baseURLs: [primary],
            httpClient: StubHTTPClient([
                "https://primary.example/main/am-lyrics/123.ttml": .response(200, Self.bilingualTTML)
            ])
        )
        let result = try await provider.lookup(platform: .appleMusic, rawExternalID: "123")
        let lyrics = try XCTUnwrap(result)

        XCTAssertNil(lyrics.currentLine(at: 0.99))
        let first = try XCTUnwrap(lyrics.currentLine(at: 1))
        XCTAssertEqual(first.activeInlineSegment(at: 1)?.charStart, 0)
        XCTAssertEqual(first.activeInlineSegment(at: 1.5)?.charStart, 3)
        XCTAssertEqual(first.translations["en"], "Morning light arrives")
        XCTAssertNil(lyrics.currentLine(at: 2.25)?.activeInlineSegment(at: 2.25))
        XCTAssertEqual(lyrics.currentLine(at: 3)?.text, "云散")
        XCTAssertTrue(lyrics.currentLine(at: 3)?.translations.isEmpty == true)
    }

    func testAuxiliaryLyricsStayAttachedToTheirLineAndVoice() async throws {
        let source = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
            xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions">
          <head><metadata><iTunesMetadata>
            <translations><translation xml:lang="en">
              <text for="L1">Light turns<span ttm:role="x-bg">Echo</span></text>
            </translation></translations>
          </iTunesMetadata></metadata></head>
          <body><div><p begin="1s" end="3s" itunes:key="L1">光轉
            <span ttm:role="x-roman">guang zhuan</span>
            <span ttm:role="x-bg"><span begin="2s" end="2.5s">👩🏽‍🚀</span><span begin="2.5s" end="3s">回聲</span>
              <span ttm:role="x-translation" xml:lang="fr">Écho</span>
            </span>
          </p></div></body>
        </tt>
        """
        let provider = AMLLLyricsProvider(
            baseURLs: [primary],
            httpClient: StubHTTPClient([
                "https://primary.example/main/am-lyrics/123.ttml": .response(200, source)
            ])
        )
        let result = try await provider.lookup(platform: .appleMusic, rawExternalID: "123")
        let lead = try XCTUnwrap(result?.currentLine(at: 2.25))
        let background = try XCTUnwrap(lead.backgroundVocals.first)

        XCTAssertEqual(lead.text, "光轉")
        XCTAssertEqual(lead.romaji, "guang zhuan")
        XCTAssertEqual(lead.translations, ["en": "Light turns"])
        XCTAssertEqual(background.text, "👩🏽‍🚀回聲")
        XCTAssertEqual(background.activeInlineSegment(at: 2.25)?.charEnd, 1)
        XCTAssertEqual(background.activeInlineSegment(at: 2.5)?.charStart, 1)
        XCTAssertEqual(background.translations, ["en": "Echo", "fr": "Écho"])
    }

    private static let bilingualTTML = """
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
      <body dur="5s"><div>
        <p begin="00:00:01.000" end="2.250s">
          <span begin="00:01.000" end="1.500s">晨光</span> <span begin="1.500s" end="00:02.250">来了</span>
          <span ttm:role="x-translation" xml:lang="en">Morning light arrives</span>
        </p>
        <p begin="00:03.000" end="00:04.000">云散</p>
      </div></body>
    </tt>
    """
}

private struct StubHTTPClient: HTTPClientProtocol {
    enum Outcome: Sendable {
        case response(Int, String)
        case error(URLError.Code)
    }

    let outcomes: [String: Outcome]

    init(_ outcomes: [String: Outcome]) {
        self.outcomes = outcomes
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        let outcome = try XCTUnwrap(outcomes[url.absoluteString], "Unexpected request: \(url)")
        switch outcome {
        case let .response(status, body):
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        case let .error(code):
            throw URLError(code)
        }
    }
}
