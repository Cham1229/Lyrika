import AuthenticationServices
import CryptoKit
import Foundation
import LyrikaSpotifyWeb
import Security
import UIKit

extension SpotifyPKCEProof {
    static func make() -> Self {
        let verifier = randomValue()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        return Self(verifier: verifier, challenge: challenge, state: randomValue())
    }

    private static func randomValue() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

@MainActor
final class SpotifyWebAuthentication: NSObject, ASWebAuthenticationPresentationContextProviding {
    private struct Attempt {
        let id: UUID
        let session: ASWebAuthenticationSession
        let window: UIWindow
        let state: String
        let result: CheckedContinuation<URL, Error>
    }

    private var active: Attempt?

    func open(_ url: URL) async throws -> URL {
        guard active == nil else { throw SpotifyWebError.authorizationInProgress }
        guard let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "state" })?.value else { throw SpotifyWebError.authorizationUnavailable }
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else {
            throw SpotifyWebError.authorizationUnavailable
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { result in
                let session = ASWebAuthenticationSession(
                    url: url, callbackURLScheme: SpotifyWebSession.callbackScheme
                ) { [weak self] callback, error in
                    Task { @MainActor in
                        if let callback {
                            self?.complete(id, with: .success(callback))
                        } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                            self?.complete(id, with: .failure(CancellationError()))
                        } else {
                            self?.complete(id, with: .failure(SpotifyWebError.authorizationUnavailable))
                        }
                    }
                }
                session.presentationContextProvider = self
                active = Attempt(id: id, session: session, window: window, state: state, result: result)
                if !session.start() {
                    complete(id, with: .failure(SpotifyWebError.authorizationUnavailable))
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    // ASWebAuthenticationSession normally consumes the callback directly. Accept a URL delivered
    // to the scene only for the matching in-flight attempt, then let SpotifyWebSession validate it.
    func handleOpenURL(_ url: URL) {
        guard let attempt = active,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.fragment == nil,
              parts.queryItems?.filter({ $0.name == "state" }) == [URLQueryItem(name: "state", value: attempt.state)]
        else { return }
        parts.query = nil
        guard parts.url?.absoluteString == SpotifyWebSession.redirectURI else { return }
        complete(attempt.id, with: .success(url))
        attempt.session.cancel()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        active?.window ?? ASPresentationAnchor()
    }

    private func complete(_ id: UUID, with result: Result<URL, Error>) {
        guard let attempt = active, attempt.id == id else { return }
        active = nil
        attempt.result.resume(with: result)
    }

    private func cancel(_ id: UUID) {
        guard let attempt = active, attempt.id == id else { return }
        complete(id, with: .failure(CancellationError()))
        attempt.session.cancel()
    }
}

struct SpotifyWebKeychain: SpotifyWebCredentialStore {
    private let service = Bundle.main.bundleIdentifier ?? "com.lyrika.app"
    private let account = "spotify-web-session.v1"

    func load() throws -> SpotifyWebCredentials? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw SpotifyWebError.credentialStorage
        }
        return try JSONDecoder().decode(SpotifyWebCredentials.self, from: data)
    }

    func save(_ credentials: SpotifyWebCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let values: [String: Any] = [kSecValueData as String: data]
        var result = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            var record = item.merging(values) { _, value in value }
            record[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            result = SecItemAdd(record as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw SpotifyWebError.credentialStorage }
    }

    func clear() throws {
        let result = SecItemDelete(item as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw SpotifyWebError.credentialStorage
        }
    }

    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
