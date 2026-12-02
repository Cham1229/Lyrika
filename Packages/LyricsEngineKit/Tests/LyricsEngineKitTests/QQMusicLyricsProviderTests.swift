import Foundation
import XCTest
import LyricsEngineKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class QQMusicLyricsProviderTests: XCTestCase {
    func testSearchProjectsQRCWordsAndAlignsTranslationsByTimestamp() async throws {
        let original = """
            <?xml version="1.0" encoding="UTF-8"?>
            <QrcInfos><LyricInfo LyricCount="1"><Lyric_1 LyricType="1" LyricContent="[ti:Example]
            [2400,400]星(2400,400)
            [1000,600]你(1000,200)👩‍🎤 &amp; 我(1200,400)！"/></LyricInfo></QrcInfos>
            """
        let translation = """
            [00:02.50]Stars
            [00:01.240]Second choice
            [00:01.080]You and me
            [00:02.000]Outside tolerance
            """
        let projection = try await play(transport: QQMusicTransport(main: .init(body: """
            {"code":0,"req":{"code":0,"data":{
              "lyric":"\(encoded(original))","trans":"\(encoded(translation))"
            }}}
            """)))

        guard case let .timeline(lyrics) = projection.lyrics else {
            return XCTFail("Expected QQ Music lyrics, got \(projection.lyrics)")
        }
        XCTAssertEqual(lyrics.format, .qrc)
        XCTAssertEqual(lyrics.metadata.provider, .qqMusic)
        XCTAssertEqual(lyrics.metadata.serviceToken, "correctMid")
        XCTAssertEqual(lyrics.metadata.remoteURL?.host, "u.y.qq.com")
        XCTAssertTrue(lyrics.metadata.hasWordByWord)
        XCTAssertTrue(lyrics.metadata.hasTranslation)
        XCTAssertEqual(lyrics.lines.map(\.startTime), [1, 2.4])
        XCTAssertEqual(lyrics.lines.map(\.endTime), [1.6, 2.8])
        XCTAssertEqual(lyrics.lines[1].translations["zh-Hans"], "Stars")

        let line = try XCTUnwrap(projection.currentLine(at: Self.observedAt))
        XCTAssertEqual(line.text, "你👩‍🎤 & 我！")
        XCTAssertEqual(line.translations["zh-Hans"], "You and me")
        XCTAssertEqual(line.activeInlineSegment(at: 1.25), InlineTimeSegment(
            charStart: 1, charEnd: 6, startTime: 1.2, duration: 0.4
        ))
        XCTAssertNil(line.activeInlineSegment(at: 1.6))
    }

    func testRestrictedOrFailedMainEndpointFallsBackToLineTimedLyrics() async throws {
        let original = "[00:01.25]First line\n[00:03.005][00:05]Second line"
        let translation = "[00:01.320]Translated first line\n[00:03.100]Translated second line"
        let compatibility = QQMusicTransport.Response(body: """
            {"code":0,"retcode":0,"lyric":"\(encoded(original))","trans":"\(encoded(translation))"}
            """)
        for main: QQMusicTransport.Response in [
            .init(body: #"{"code":0,"req":{"code":500003}}"#),
            .init(status: 503, body: "")
        ] {
            let projection = try await play(transport: .init(main: main, compatibility: compatibility), position: 3.005)
            guard case let .timeline(lyrics) = projection.lyrics else {
                return XCTFail("Expected compatible lyrics, got \(projection.lyrics)")
            }
            XCTAssertEqual(lyrics.format, .lrc)
            XCTAssertEqual(lyrics.metadata.remoteURL?.host, "c.y.qq.com")
            XCTAssertFalse(lyrics.metadata.hasWordByWord)
            XCTAssertTrue(lyrics.metadata.hasTranslation)
            XCTAssertEqual(lyrics.lines.map(\.startTime), [1.25, 3.005, 5])
            XCTAssertEqual(lyrics.lines.first?.translations["zh-Hans"], "Translated first line")
            let line = try XCTUnwrap(projection.currentLine(at: Self.observedAt))
            XCTAssertEqual(line.text, "Second line")
            XCTAssertEqual(line.translations["zh-Hans"], "Translated second line")
            XCTAssertNil(line.activeInlineSegment(at: 3.005))
        }
    }

    func testCompatibilityRetriesTheWorkingPathAfterTheDocumentedPathReturns404() async throws {
        let original = "[00:01.000]Recovered line"
        let projection = try await play(transport: .init(
            main: .init(body: #"{"code":0,"req":{"code":500003}}"#),
            compatibility: .init(status: 404, body: ""),
            compatibilityFCG: .init(body: #"{"code":0,"retcode":0,"lyric":"\#(encoded(original))"}"#)
        ))
        guard case let .timeline(lyrics) = projection.lyrics else {
            return XCTFail("Expected recovered lyrics, got \(projection.lyrics)")
        }
        XCTAssertEqual(lyrics.metadata.remoteURL?.path, "/lyric/fcgi-bin/fcg_query_lyric_new.fcg")
        XCTAssertEqual(projection.currentLine(at: Self.observedAt)?.text, "Recovered line")
    }

    private static let observedAt = Date(timeIntervalSince1970: 10)

    private func play(transport: QQMusicTransport, position: TimeInterval = 1.25) async throws -> PlaybackProjection {
        let provider = QQMusicLyricsProvider(httpClient: transport)
        let engine = LyricsSearchEngine(providers: [provider], repository: try ConfigRepository(appVersion: "0.1.0"))
        let coordinator = PlaybackCoordinator(lookup: { track, started in
            await engine.lookup(track, onlineRequestStarted: started)
        })
        let track = MusicTrack(platform: .appleMusic, stableKey: nil, ephemeralID: "track",
                               title: "歌 & +", artist: "艺人 / 搭档", duration: 180)
        let playback = PlaybackState(
            status: .paused, rawPosition: position, observedAt: Self.observedAt, source: .musicKitQueue
        )
        let connection = await coordinator.connection
        let stream = await coordinator.projections()
        let settled = expectation(description: "QQ Music playback projection settled")
        let observer = Task {
            for await projection in stream where projection.round != nil && projection.lyrics != .loading {
                settled.fulfill()
                return
            }
        }
        defer { observer.cancel() }
        await coordinator.receive(.track(track, playback), from: connection)
        await fulfillment(of: [settled], timeout: 4)
        return await coordinator.projection
    }

    private func encoded(_ lyric: String) -> String {
        Data(lyric.utf8).base64EncodedString()
    }
}

private struct QQMusicTransport: HTTPClientProtocol {
    struct Response {
        var status = 200
        let body: String
    }

    let main: Response
    var compatibility: Response? = nil
    var compatibilityFCG: Response? = nil

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://y.qq.com/")
        if url.host == "c.y.qq.com" {
            XCTAssertEqual(request.httpMethod, "GET")
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(params?.first { $0.name == "songmid" }?.value, "correctMid")
            XCTAssertEqual(params?.first { $0.name == "format" }?.value, "json")
            XCTAssertEqual(params?.first { $0.name == "nobase64" }?.value, "0")
            switch url.path {
            case "/lyric/fcgi-bin/fcg_query_lyric_new.fcgi":
                return try httpResponse(XCTUnwrap(compatibility, "Unexpected QQ Music fallback"), from: url)
            case "/lyric/fcgi-bin/fcg_query_lyric_new.fcg":
                return try httpResponse(XCTUnwrap(compatibilityFCG, "Unexpected QQ Music fallback"), from: url)
            default:
                XCTFail("Unexpected QQ Music compatibility path: \(url.path)")
                throw URLError(.badURL)
            }
        }
        XCTAssertEqual(url.host, "u.y.qq.com")
        XCTAssertEqual(url.path, "/cgi-bin/musicu.fcg")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let document = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
        let rpc = try XCTUnwrap((document as? [String: Any])?["req"] as? [String: Any])
        let params = try XCTUnwrap(rpc["param"] as? [String: Any])
        let response: Response
        switch rpc["method"] as? String {
        case "DoSearchForQQMusicDesktop":
            XCTAssertEqual(rpc["module"] as? String, "music.search.SearchCgiService")
            XCTAssertEqual(params["query"] as? String, "歌 & + 艺人 / 搭档")
            XCTAssertEqual(params["num_per_page"] as? Int, 5)
            XCTAssertEqual(params["search_type"] as? Int, 0)
            XCTAssertEqual(params["page_num"] as? Int, 1)
            response = .init(body: """
                {"code":0,"req":{"code":0,"data":{"body":{"song":{"list":[
                  {"mid":"wrongMid","id":41,"name":"歌 & +","singer":[{"name":"艺人"},{"name":"搭档"}],"interval":230},
                  {"mid":"correctMid","id":42,"name":"歌 & +","singer":[{"name":"艺人"},{"name":"搭档"}],"interval":180}
                ]}}}}}
                """)
        case "GetCgiLyrics":
            XCTAssertEqual(rpc["module"] as? String, "music.musichallSong.PlayLyricServer")
            XCTAssertEqual(params["songmid"] as? String, "correctMid")
            XCTAssertEqual(params["songtype"] as? Int, 0)
            for flag in ["qrc", "trans", "roma"] {
                XCTAssertEqual(params[flag] as? Int, 1)
            }
            response = main
        default:
            XCTFail("Unexpected QQ Music request: \(url)")
            throw URLError(.badURL)
        }
        return try httpResponse(response, from: url)
    }

    private func httpResponse(_ response: Response, from url: URL) throws -> (Data, HTTPURLResponse) {
        (Data(response.body.utf8), try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: response.status, httpVersion: nil, headerFields: nil
        )))
    }
}
