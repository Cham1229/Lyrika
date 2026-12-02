import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyricsEngineKit

public enum SpotifyWebError: Error, Equatable, Sendable {
    case missingClientID, authorizationInProgress, authorizationUnavailable, invalidCallback, authorizationDenied
    case credentialStorage, invalidResponse, reauthorizationRequired, networkUnavailable
    case premiumRequired, forbidden, noActiveDevice, unsupportedTrack
    case rateLimited(TimeInterval), httpStatus(Int)
}

public struct SpotifyPKCEProof: Sendable {
    public let verifier: String
    public let challenge: String
    public let state: String

    public init(verifier: String, challenge: String, state: String) {
        self.verifier = verifier
        self.challenge = challenge
        self.state = state
    }
}

public struct SpotifyWebCredentials: Codable, Sendable {
    public let clientID: String
    public let accessToken: String
    public let refreshToken: String
    public let expiresAt: Date

    public init(clientID: String, accessToken: String, refreshToken: String, expiresAt: Date) {
        self.clientID = clientID
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
}

/// The session actor performs all reads and writes for the app's single credential store.
public protocol SpotifyWebCredentialStore: Sendable {
    func load() throws -> SpotifyWebCredentials?
    func save(_ credentials: SpotifyWebCredentials) throws
    func clear() throws
}

public actor SpotifyWebSession {
    public static let callbackScheme = "lyrika-spotify-web"
    public static let redirectURI = "lyrika-spotify-web://callback"

    private let http: any HTTPClientProtocol
    private let store: any SpotifyWebCredentialStore
    private let now: @Sendable () -> Date
    private var authorizationAttempt: UUID?
    private var didLoadCredentials = false
    private var credentials: SpotifyWebCredentials?
    private var needsCredentialSave = false
    private var authorizationID = UUID()
    private var tokenID = UUID()
    private var refreshTask: Task<Access, Error>?

    struct Access: Sendable {
        let token: String
        let authorizationID: UUID
        let tokenID: UUID
    }

    public init(
        http: any HTTPClientProtocol, store: any SpotifyWebCredentialStore,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.http = http
        self.store = store
        self.now = now
    }

    public var clientID: String? { get throws { try storedCredentials()?.clientID } }

    public func authorize(
        clientID: String, proof: SpotifyPKCEProof,
        open: @Sendable (URL) async throws -> URL
    ) async throws {
        let clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else { throw SpotifyWebError.missingClientID }
        guard authorizationAttempt == nil else { throw SpotifyWebError.authorizationInProgress }
        let attempt = UUID()
        authorizationAttempt = attempt
        defer {
            if authorizationAttempt == attempt { authorizationAttempt = nil }
        }

        var url = URLComponents(string: "https://accounts.spotify.com/authorize")!
        url.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "state", value: proof.state),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: proof.challenge),
            URLQueryItem(name: "scope", value: [
                "user-read-playback-state", "user-modify-playback-state",
                "user-library-read", "user-library-modify"
            ].joined(separator: " "))
        ]
        let callback = try await open(url.url!)
        try Task.checkCancellation()
        guard authorizationAttempt == attempt else { throw CancellationError() }
        let code = try Self.authorizationCode(from: callback, state: proof.state)
        let credentials = try await exchange(clientID: clientID, fields: [
            ("grant_type", "authorization_code"), ("code", code),
            ("redirect_uri", Self.redirectURI), ("code_verifier", proof.verifier)
        ])
        try Task.checkCancellation()
        guard authorizationAttempt == attempt else { throw CancellationError() }
        try save(credentials)
        advanceAuthorization()
    }

    public func disconnect() throws {
        authorizationAttempt = nil
        do { try store.clear() }
        catch { throw SpotifyWebError.credentialStorage }
        credentials = nil
        didLoadCredentials = true
        needsCredentialSave = false
        advanceAuthorization()
    }

    func access(replacing rejected: Access? = nil) async throws -> Access {
        try Task.checkCancellation()
        if let rejected { try check(rejected) }
        guard let credentials = try storedCredentials() else { throw SpotifyWebError.reauthorizationRequired }
        if let refreshTask { return try await refreshTask.value }
        if needsCredentialSave { try save(credentials) }
        if credentials.expiresAt.timeIntervalSince(now()) > 30, rejected?.tokenID != tokenID {
            return self.access(using: credentials)
        }
        let authorizationID = self.authorizationID
        // Share the exchange and persistence. Canceling one request must not drop a rotated token.
        let task = Task { try await refresh(credentials, authorizationID: authorizationID) }
        refreshTask = task
        return try await task.value
    }

    func check(_ access: Access) throws {
        try Task.checkCancellation()
        guard access.authorizationID == authorizationID else { throw CancellationError() }
    }

    func reject(_ access: Access) throws {
        try check(access)
        if access.tokenID == tokenID { try invalidateCredentials() }
        throw SpotifyWebError.reauthorizationRequired
    }

    private func refresh(_ credentials: SpotifyWebCredentials, authorizationID: UUID) async throws -> Access {
        defer {
            if authorizationID == self.authorizationID { refreshTask = nil }
        }
        do {
            let updated = try await exchange(clientID: credentials.clientID, fields: [
                ("grant_type", "refresh_token"), ("refresh_token", credentials.refreshToken)
            ], refreshToken: credentials.refreshToken)
            try Task.checkCancellation()
            guard authorizationID == self.authorizationID else { throw CancellationError() }
            // Keep the rotated secret if protected storage is temporarily unavailable. The next caller
            // retries the save instead of exchanging the previous refresh token again.
            self.credentials = updated
            needsCredentialSave = true
            tokenID = UUID()
            try save(updated)
            return access(using: updated)
        } catch SpotifyWebError.reauthorizationRequired {
            guard authorizationID == self.authorizationID else { throw CancellationError() }
            try invalidateCredentials()
            throw SpotifyWebError.reauthorizationRequired
        }
    }

    private func access(using credentials: SpotifyWebCredentials) -> Access {
        Access(token: credentials.accessToken, authorizationID: authorizationID, tokenID: tokenID)
    }

    private func advanceAuthorization() {
        authorizationID = UUID()
        tokenID = UUID()
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func invalidateCredentials() throws {
        credentials = nil
        didLoadCredentials = true
        needsCredentialSave = false
        advanceAuthorization()
        do { try store.clear() }
        catch { throw SpotifyWebError.credentialStorage }
    }

    private static func authorizationCode(from url: URL, state: String) throws -> String {
        guard var callback = URLComponents(url: url, resolvingAgainstBaseURL: false),
              callback.fragment == nil else { throw SpotifyWebError.invalidCallback }
        let fields = callback.queryItems ?? []
        callback.query = nil
        let states = fields.filter { $0.name == "state" }
        guard callback.url?.absoluteString == redirectURI, states.count == 1, states[0].value == state else {
            throw SpotifyWebError.invalidCallback
        }
        if fields.contains(where: { $0.name == "error" }) { throw SpotifyWebError.authorizationDenied }
        let codes = fields.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else {
            throw SpotifyWebError.invalidCallback
        }
        return code
    }

    private func storedCredentials() throws -> SpotifyWebCredentials? {
        if !didLoadCredentials {
            do { credentials = try store.load() }
            catch { throw SpotifyWebError.credentialStorage }
            didLoadCredentials = true
        }
        return credentials
    }

    private func save(_ credentials: SpotifyWebCredentials) throws {
        do { try store.save(credentials) }
        catch { throw SpotifyWebError.credentialStorage }
        self.credentials = credentials
        didLoadCredentials = true
        needsCredentialSave = false
    }

    private func exchange(
        clientID: String, fields: [(String, String)], refreshToken: String? = nil
    ) async throws -> SpotifyWebCredentials {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((fields + [("client_id", clientID)]).map {
            "\(Self.formEncode($0.0))=\(Self.formEncode($0.1))"
        }.joined(separator: "&").utf8)
        let (data, response) = try await http.data(for: request)
        guard response.statusCode == 200 else {
            if refreshToken != nil,
               (try? JSONDecoder().decode(TokenError.self, from: data).error) == "invalid_grant" {
                throw SpotifyWebError.reauthorizationRequired
            }
            throw response.spotifyWebError
        }
        guard let token = try? JSONDecoder().decode(TokenResponse.self, from: data),
              !token.access_token.isEmpty, token.expires_in.isFinite, token.expires_in > 0,
              let renewal = token.refresh_token ?? refreshToken, !renewal.isEmpty else {
            throw SpotifyWebError.invalidResponse
        }
        return SpotifyWebCredentials(
            clientID: clientID, accessToken: token.access_token, refreshToken: renewal,
            expiresAt: now().addingTimeInterval(token.expires_in)
        )
    }

    private static func formEncode(_ input: String) -> String {
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return input.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: TimeInterval
    }

    private struct TokenError: Decodable {
        let error: String
    }
}

extension HTTPURLResponse {
    var spotifyWebError: SpotifyWebError {
        switch statusCode {
        case 401: return .reauthorizationRequired
        case 403: return .forbidden
        case 429:
            let header = value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces)
            let seconds = header.flatMap(Int.init) ?? 5
            return .rateLimited(TimeInterval(max(5, seconds)))
        default: return .httpStatus(statusCode)
        }
    }
}
