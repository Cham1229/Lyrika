import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyricsEngineKit
import XCTest

final class LyricsReportTests: XCTestCase {
    func testReportRequiresOptInAndSendsOnlyTheExpectedFields() async throws {
        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        let track = MusicTrack(
            platform: .appleMusic, stableKey: PlatformTrackKey(platform: .appleMusic, rawID: "song:42"),
            ephemeralID: "private queue identifier", title: "Private title", artist: "Private artist"
        )
        await coordinator.receive(.track(track, PlaybackState(
            status: .playing, rawPosition: 7, source: .musicKitQueue
        )), from: connection)
        let first = await coordinator.projection
        let round = try XCTUnwrap(first.round)
        await coordinator.applyLyrics(.timeline(Lyrics(
            lines: [LyricsLine(index: 0, startTime: 0, text: "Private lyric text")],
            metadata: LyricsMetadata(provider: .lrclib, serviceToken: "51")
        )), for: round)
        let playing = await coordinator.projection
        let report = try XCTUnwrap(LyricsReport(playback: playing, type: .delay))
        let endpoint = "https://example.test/lyrika"
        let client = ReportClient()

        do {
            try await report.send(endpoint: endpoint, enabled: false, client: client)
            XCTFail("A disabled feature must prevent delivery")
        } catch {}
        let unauthorized = await client.requests
        XCTAssertTrue(unauthorized.isEmpty)

        try await report.send(endpoint: endpoint, enabled: true, client: client)
        let requests = await client.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "\(endpoint)/v1/lyrics/report")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(request.httpBody)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["platformKey", "providerID", "serviceToken", "reportType", "suggestedOffsetSeconds"])
        XCTAssertEqual(fields["platformKey"] as? String, "apple_music::song:42")
        XCTAssertEqual(fields["providerID"] as? String, "lrclib")
        XCTAssertEqual(fields["serviceToken"] as? String, "51")
    }
}

private actor ReportClient: HTTPClientProtocol {
    private(set) var requests: [URLRequest] = []

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil))
        return (Data(), response)
    }
}
