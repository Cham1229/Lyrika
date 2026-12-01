import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyricsEngineKit
import LyrikaSpotifyWeb
import XCTest

final class SpotifyWebAPITests: XCTestCase {
    func testLibraryUsesCanonicalURIAndPremiumResponseLeavesPlaybackReadable() async throws {
        let id = "4uLU6hMCjMI75M1A2tKUQC"
        let http = RecordingHTTPClient { request in
            switch request.url?.path {
            case "/v1/me/library/contains", "/v1/me/library":
                XCTAssertEqual(request.url?.query, "uris=spotify%3Atrack%3A\(id)")
                XCTAssertNil(request.httpBody)
                return request.httpMethod == "GET" ? (200, [:], "[true]") : (200, [:], "")
            case "/v1/me/player/pause":
                return (403, [:], #"{"error":{"status":403,"message":"Player command failed","reason":"PREMIUM_REQUIRED"}}"#)
            case "/v1/me/player":
                return (200, [:], """
                {"is_playing":true,"timestamp":123,"progress_ms":1250,
                 "item":{"type":"track","id":"\(id)","name":"Song",
                         "artists":[{"name":"Artist"}],"duration_ms":180000}}
                """)
            default:
                XCTFail("Unexpected request")
                return (500, [:], "")
            }
        }
        let store = MemoryCredentialStore(testCredentials())
        let session = SpotifyWebSession(http: http, store: store, now: { testDate })
        let api = SpotifyWebAPI(http: http, session: session, now: { testDate })
        let key = try XCTUnwrap(PlatformTrackKey(platform: .spotify, rawID: "spotify:track:\(id)"))
        let saved = try await api.isSaved(key)
        XCTAssertTrue(saved)
        try await api.setSaved(true, track: key)
        try await api.setSaved(false, track: key)
        do {
            try await api.control(.pause)
            XCTFail("Expected the Premium restriction")
        } catch let error as SpotifyWebError {
            XCTAssertEqual(error, .premiumRequired)
        }
        guard case let .track(track, playback) = try await api.playback() else {
            return XCTFail("Read-only playback must remain available")
        }
        XCTAssertEqual(track.stableKey, key)
        XCTAssertEqual(track.artist, "Artist")
        XCTAssertEqual(playback.position, 1.25)
        XCTAssertEqual(playback.observedAt, testDate)
        XCTAssertEqual(playback.source, .spotifyWebPoll)
        let requests = await http.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "PUT", "DELETE", "PUT", "GET"])
    }

    func testConcurrentExpiredReadsShareOneRefreshAndUseRotatedCredentials() async throws {
        let gate = RequestGate()
        let refreshStarted = expectation(description: "refresh reached the token endpoint")
        refreshStarted.assertForOverFulfill = false
        let http = RecordingHTTPClient { request in
            if request.url?.host == "accounts.spotify.com" {
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                XCTAssertTrue(body.contains("grant_type=refresh_token"))
                XCTAssertTrue(body.contains("refresh_token=initial-refresh"))
                XCTAssertTrue(body.contains("client_id=test-client"))
                refreshStarted.fulfill()
                await gate.waitForRelease()
                return (200, [:], #"{"access_token":"renewed","refresh_token":"rotated","expires_in":3600}"#)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer renewed")
            return (204, [:], "")
        }
        let store = MemoryCredentialStore(testCredentials(expiresAt: testDate))
        let session = SpotifyWebSession(http: http, store: store, now: { testDate })
        let api = SpotifyWebAPI(http: http, session: session, now: { testDate })

        async let first = api.playback()
        async let second = api.playback()
        await fulfillment(of: [refreshStarted], timeout: 3)
        await gate.release()
        _ = try await (first, second)

        let requests = await http.requests
        XCTAssertEqual(requests.filter { $0.url?.path == "/api/token" }.count, 1)
        XCTAssertEqual(requests.filter { $0.url?.path == "/v1/me/player" }.count, 2)
        XCTAssertEqual(try store.load()?.refreshToken, "rotated")
    }

    func testUnauthorizedReadRefreshesOnceAndKeepsOriginalRefreshTokenWhenOmitted() async throws {
        let http = RecordingHTTPClient { request in
            if request.url?.path == "/api/token" {
                return (200, [:], #"{"access_token":"renewed","expires_in":3600}"#)
            }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer initial"
                ? (401, [:], "") : (204, [:], "")
        }
        let store = MemoryCredentialStore(testCredentials())
        let session = SpotifyWebSession(http: http, store: store, now: { testDate })
        let api = SpotifyWebAPI(http: http, session: session, now: { testDate })
        guard case .idle = try await api.playback() else { return XCTFail("Expected HTTP 204 to be idle") }
        let requests = await http.requests
        XCTAssertEqual(requests.compactMap { $0.url?.path }, ["/v1/me/player", "/api/token", "/v1/me/player"])
        XCTAssertEqual(try store.load()?.accessToken, "renewed")
        XCTAssertEqual(try store.load()?.refreshToken, "initial-refresh")
    }

    func testInvalidRefreshGrantClearsCredentialsAndRequiresNewAuthorization() async throws {
        let http = RecordingHTTPClient { request in
            if request.url?.path == "/api/token" {
                return (400, [:], #"{"error":"invalid_grant"}"#)
            }
            return (401, [:], "")
        }
        let store = MemoryCredentialStore(testCredentials())
        let session = SpotifyWebSession(http: http, store: store, now: { testDate })
        let api = SpotifyWebAPI(http: http, session: session, now: { testDate })
        for _ in 0..<2 {
            do {
                _ = try await api.playback()
                XCTFail("The revoked authorization must stop being used")
            } catch let error as SpotifyWebError {
                XCTAssertEqual(error, .reauthorizationRequired)
            }
        }
        let requests = await http.requests
        XCTAssertEqual(requests.compactMap { $0.url?.path }, ["/v1/me/player", "/api/token"])
        XCTAssertNil(try store.load())
    }
}

func testCredentials(expiresAt: Date = testDate.addingTimeInterval(3600)) -> SpotifyWebCredentials {
    SpotifyWebCredentials(clientID: "test-client", accessToken: "initial", refreshToken: "initial-refresh", expiresAt: expiresAt)
}

actor RequestGate {
    private var released = false
    private var releases: [CheckedContinuation<Void, Never>] = []

    func waitForRelease() async {
        guard !released else { return }
        await withCheckedContinuation { releases.append($0) }
    }

    func release() {
        released = true
        for waiter in releases { waiter.resume() }
        releases.removeAll()
    }
}
