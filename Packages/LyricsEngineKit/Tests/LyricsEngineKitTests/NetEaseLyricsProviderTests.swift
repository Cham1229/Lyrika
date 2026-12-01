import Foundation
import XCTest
import LyricsEngineKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class NetEaseLyricsProviderTests: XCTestCase {
    func testPlaybackProjectsTimedWordsAndAlignsAuxiliaryTracksToTheNearestLine() async throws {
        let projection = try await play(lyricResponse: #"""
            {
              "code": 200,
              "yrc": {"lyric":"{\"t\":0,\"c\":[]}\n[2000,800](2000,300,0)再(2300,500,0)见\n[1000,500](1000,200,0)你(1200,300,0)好👋🏽"},
              "lrc": {"lyric":"[00:01.000]Line-only version"},
              "tlyric": {"lyric":"[00:02.250]Goodbye\n[00:01.240]Hello\n[00:01.740]Too far"},
              "romalrc": {"lyric":"[00:01.180]nǐ hǎo\n[00:02.251]Too late"}
            }
            """#)

        guard case let .timeline(lyrics) = projection.lyrics else {
            return XCTFail("Expected a NetEase timeline, got \(projection.lyrics)")
        }
        XCTAssertEqual(lyrics.format, .yrc)
        XCTAssertEqual(lyrics.metadata.provider, .netease)
        XCTAssertEqual(lyrics.metadata.serviceToken, "42")
        XCTAssertTrue(lyrics.metadata.hasWordByWord)
        XCTAssertTrue(lyrics.metadata.hasTranslation)
        XCTAssertEqual(lyrics.lines.map(\.text), ["你好👋🏽", "再见"])
        XCTAssertEqual(lyrics.lines.map(\.endTime), [1.5, 2.8])

        let current = try XCTUnwrap(projection.currentLine(at: Self.observedAt))
        XCTAssertEqual(current.translations, ["zh-Hans": "Hello"])
        XCTAssertEqual(current.romaji, "nǐ hǎo")
        XCTAssertEqual(current.activeInlineSegment(at: 1.25), InlineTimeSegment(
            charStart: 1, charEnd: 3, startTime: 1.2, duration: 0.3
        ))
        XCTAssertNil(current.activeInlineSegment(at: 1.5))
        XCTAssertEqual(lyrics.lines[1].translations, ["zh-Hans": "Goodbye"])
        XCTAssertNil(lyrics.lines[1].romaji)
    }

    func testMissingOrUnusableYRCFallsBackToTheLineTimedLyrics() async throws {
        for yrc in ["", "[1000,500](1000,0,0)Unusable"] {
            let projection = try await play(lyricResponse: #"""
                {
                  "code":200,
                  "yrc":{"lyric":"\#(yrc)"},
                  "lrc":{"lyric":"[ar:Artist]\n[00:01.00][00:05.500]Line-only version"},
                  "tlyric":{"lyric":"[00:01.10]Translation"},
                  "romalrc":{"lyric":"[00:05.600]Romanization"}
                }
                """#)
            guard case let .timeline(lyrics) = projection.lyrics else {
                return XCTFail("Expected line-synced fallback, got \(projection.lyrics)")
            }
            XCTAssertEqual(lyrics.format, .lrc)
            XCTAssertFalse(lyrics.metadata.hasWordByWord)
            XCTAssertTrue(lyrics.metadata.hasTranslation)
            XCTAssertEqual(lyrics.lines.map(\.startTime), [1, 5.5])
            XCTAssertEqual(lyrics.lines[1].romaji, "Romanization")
            let current = try XCTUnwrap(projection.currentLine(at: Self.observedAt))
            XCTAssertEqual(current.text, "Line-only version")
            XCTAssertEqual(current.translations["zh-Hans"], "Translation")
            XCTAssertNil(current.inlineSegments)
        }
    }

    func testSearchAndLyricMissesProjectNoMatch() async throws {
        let empty = try await play(lyricResponse: nil, searchResponse: #"{"code":200,"result":{"songCount":0}}"#)
        XCTAssertEqual(empty.lyrics, .noMatch)

        for flag in ["nolyric", "uncollected"] {
            let miss = try await play(lyricResponse: #"""
                {"code":200,"\#(flag)":true,"lrc":{"lyric":"[00:01.00]Provider marked unavailable"}}
                """#)
            XCTAssertEqual(miss.lyrics, .noMatch, flag)
        }
        let noTracks = try await play(lyricResponse: #"{"code":200,"lrc":{"lyric":""}}"#)
        XCTAssertEqual(noTracks.lyrics, .noMatch)
        let malformed = try await play(lyricResponse: #"{"code":200,"lrc":{"lyric":"[broken]Unusable"}}"#)
        XCTAssertEqual(malformed.lyrics, .failed)
    }

    func testFetchUsesTheAlternateHTTPSHostAfterAServerError() async throws {
        let projection = try await play(
            lyricResponse: #"{"code":200,"lrc":{"lyric":"[00:01.000]Recovered from the alternate host"}}"#,
            failPrimary: true
        )
        guard case let .timeline(lyrics) = projection.lyrics else {
            return XCTFail("Expected alternate-host lyrics, got \(projection.lyrics)")
        }
        XCTAssertEqual(lyrics.metadata.remoteURL?.host, "interface.music.163.com")
        XCTAssertEqual(projection.currentLine(at: Self.observedAt)?.text, "Recovered from the alternate host")
    }

    func testCreditFilteringKeepsTimelineAndIgnoresAuxiliaryCredits() async throws {
        let projection = try await play(lyricResponse: #"""
            {
              "code":200,
              "lrc":{"lyric":"[00:01.000]Keep this verse\n[00:01.100]作词：Example"},
              "tlyric":{"lyric":"[00:01.000]Producer: Example"}
            }
            """#)
        guard case let .timeline(lyrics) = projection.lyrics else {
            return XCTFail("Expected the visible lyric, got \(projection.lyrics)")
        }
        XCTAssertEqual(projection.currentLine(at: Self.observedAt)?.text, "Keep this verse")
        XCTAssertTrue(lyrics.lines[1].isFilteredOut)
        XCTAssertFalse(lyrics.metadata.hasTranslation)
        XCTAssertEqual(lyrics.lines[0].translations, [:])

        let onlyCredit = try await play(lyricResponse: #"{"code":200,"lrc":{"lyric":"[00:01.000]作词：Example"}}"#)
        XCTAssertEqual(onlyCredit.currentLine(at: Self.observedAt)?.text, "作词：Example")
    }

    private static let observedAt = Date(timeIntervalSince1970: 10)

    private func play(
        lyricResponse: String?, searchResponse: String? = nil, failPrimary: Bool = false
    ) async throws -> PlaybackProjection {
        let provider = NetEaseLyricsProvider(httpClient: NetEaseTransport(
            lyricResponse: lyricResponse, searchResponse: searchResponse, failPrimary: failPrimary
        ))
        let repository = try ConfigRepository(appVersion: "0.1.0")
        let engine = LyricsSearchEngine(providers: [provider], repository: repository)
        let coordinator = PlaybackCoordinator(lookup: { track, started in
            await engine.lookup(track, onlineRequestStarted: started)
        })
        let track = MusicTrack(platform: .appleMusic, stableKey: nil, ephemeralID: "track",
                               title: "歌 & +", artist: "艺人", duration: 180)
        let playback = PlaybackState(
            status: .paused, rawPosition: 1.25, observedAt: Self.observedAt, source: .musicKitQueue
        )
        let connection = await coordinator.connection
        let stream = await coordinator.projections()
        let settled = expectation(description: "NetEase playback projection settled")
        let observer = Task {
            for await projection in stream where projection.lyrics != .loading {
                settled.fulfill()
                return
            }
        }
        defer { observer.cancel() }
        await coordinator.receive(.track(track, playback), from: connection)
        await fulfillment(of: [settled], timeout: 4)
        return await coordinator.projection
    }
}

private struct NetEaseTransport: HTTPClientProtocol {
    let lyricResponse: String?
    let searchResponse: String?
    let failPrimary: Bool

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://music.163.com/")
        let body: String
        let status: Int
        switch url.path {
        case "/api/search/get":
            XCTAssertEqual(url.host, "music.163.com")
            status = 200
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
            let rawBody = try XCTUnwrap(request.httpBody)
            let form = String(decoding: rawBody, as: UTF8.self).replacingOccurrences(of: "+", with: "%20")
            let fields = URLComponents(string: "https://example.test/?\(form)")?.queryItems
            XCTAssertEqual(fields?.first { $0.name == "s" }?.value, "歌 & + 艺人")
            XCTAssertEqual(fields?.first { $0.name == "type" }?.value, "1")
            XCTAssertEqual(fields?.first { $0.name == "offset" }?.value, "0")
            XCTAssertEqual(fields?.first { $0.name == "limit" }?.value, "5")
            body = searchResponse ?? """
                {"code":200,"result":{"songs":[
                  {"id":41,"name":"歌 & + (Live)","artists":[{"name":"艺人"}],"duration":180000},
                  {"id":43,"name":"歌 & +","artists":[{"name":"艺人"}],"duration":230000},
                  {"id":42,"name":"歌 & +","artists":[{"name":"艺人"}],"duration":180000}
                ]}}
                """
        case "/api/song/lyric":
            XCTAssertEqual(request.httpMethod, "GET")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query?.first(where: { $0.name == "id" })?.value, "42")
            for flag in ["lv", "kv", "tv", "rv", "yv"] {
                XCTAssertEqual(query?.first(where: { $0.name == flag })?.value, "-1")
            }
            if failPrimary, url.host == "music.163.com" {
                status = 503
                body = ""
            } else {
                XCTAssertEqual(url.host, failPrimary ? "interface.music.163.com" : "music.163.com")
                status = 200
                body = try XCTUnwrap(lyricResponse, "A search miss should not request lyrics")
            }
        default:
            XCTFail("Unexpected NetEase request: \(url)")
            throw URLError(.badURL)
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}
