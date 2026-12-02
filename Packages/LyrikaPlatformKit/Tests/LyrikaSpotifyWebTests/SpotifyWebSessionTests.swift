import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyricsEngineKit
import LyrikaSpotifyWeb
import XCTest

final class SpotifyWebSessionTests: XCTestCase {
    func testExistingAuthorizationSurvivesRestartFromAppGroupCredentials() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let http = RecordingHTTPClient { _ in (204, [:], "") }
        let legacyKeychain = MemoryCredentialStore(testCredentials())
        let first = SpotifyWebSession(
            http: http, store: SpotifyWebCredentialFileStore(appGroupDirectory: directory, legacyKeychain: legacyKeychain)
        )
        let originalClientID = try await first.clientID
        XCTAssertEqual(originalClientID, "test-client")

        let restarted = SpotifyWebSession(
            http: http, store: SpotifyWebCredentialFileStore(appGroupDirectory: directory, legacyKeychain: MemoryCredentialStore())
        )
        let restartedClientID = try await restarted.clientID
        XCTAssertEqual(restartedClientID, "test-client")
    }

    func testPKCEValidatesCallbackBeforeExchangingCodeAndStoresSession() async throws {
        let http = RecordingHTTPClient { request in
            XCTAssertEqual(request.url?.absoluteString, "https://accounts.spotify.com/api/token")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
            let form = URLComponents(string: "?" + String(decoding: request.httpBody ?? Data(), as: UTF8.self))
            let fields = Dictionary(uniqueKeysWithValues: (form?.queryItems ?? []).map { ($0.name, $0.value) })
            XCTAssertEqual(fields["grant_type"], "authorization_code")
            XCTAssertEqual(fields["code"], "code+with&separator")
            XCTAssertEqual(fields["client_id"], "test-client")
            XCTAssertEqual(fields["redirect_uri"], "lyrika-spotify-web://callback")
            XCTAssertEqual(fields["code_verifier"], proof.verifier)
            return (200, [:], #"{"access_token":"first","refresh_token":"refresh","expires_in":3600}"#)
        }
        let store = MemoryCredentialStore()
        let session = SpotifyWebSession(http: http, store: store, now: { testDate })
        for invalidURL in [
            "lyrika-spotify-web://callback?state=wrong&code=stolen",
            "lyrika-spotify-web://other?state=test-state&code=stolen",
            "lyrika-spotify-web://callback?state=test-state&state=test-state&code=stolen"
        ] {
            do {
                try await session.authorize(clientID: "test-client", proof: proof) { _ in URL(string: invalidURL)! }
                XCTFail("Invalid callback reached the token endpoint")
            } catch let error as SpotifyWebError {
                XCTAssertEqual(error, .invalidCallback)
            }
        }
        let rejected = await http.requests
        XCTAssertTrue(rejected.isEmpty)
        try await session.authorize(clientID: " test-client ", proof: proof) { url in
            XCTAssertEqual(url.host, "accounts.spotify.com")
            XCTAssertEqual(url.path, "/authorize")
            let fields = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!
                .queryItems!.map { ($0.name, $0.value) })
            XCTAssertEqual(fields["response_type"], "code")
            XCTAssertEqual(fields["state"], "test-state")
            XCTAssertEqual(fields["code_challenge_method"], "S256")
            XCTAssertEqual(fields["code_challenge"], "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
            XCTAssertEqual(
                fields["scope"], "user-read-playback-state user-modify-playback-state user-library-read user-library-modify"
            )
            return URL(string: "lyrika-spotify-web://callback?state=test-state&code=code%2Bwith%26separator")!
        }
        let result = try await session.clientID
        XCTAssertEqual(result, "test-client")
        XCTAssertEqual(try store.load()?.refreshToken, "refresh")
        XCTAssertEqual(try store.load()?.expiresAt, testDate.addingTimeInterval(3600))
    }
}

let testDate = Date(timeIntervalSince1970: 1_800_000_000)
private let proof = SpotifyPKCEProof(
    verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
    challenge: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", state: "test-state"
)

actor RecordingHTTPClient: HTTPClientProtocol {
    typealias Reply = (status: Int, headers: [String: String], body: String)
    private let respond: @Sendable (URLRequest) async throws -> Reply
    private(set) var requests: [URLRequest] = []

    init(respond: @escaping @Sendable (URLRequest) async throws -> Reply) {
        self.respond = respond
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let reply = try await respond(request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers
        )!
        return (Data(reply.body.utf8), response)
    }
}

final class MemoryCredentialStore: SpotifyWebCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: SpotifyWebCredentials?

    init(_ credentials: SpotifyWebCredentials? = nil) { self.credentials = credentials }

    func load() throws -> SpotifyWebCredentials? { lock.withLock { credentials } }
    func save(_ credentials: SpotifyWebCredentials) throws { lock.withLock { self.credentials = credentials } }
    func clear() throws { lock.withLock { credentials = nil } }
}
