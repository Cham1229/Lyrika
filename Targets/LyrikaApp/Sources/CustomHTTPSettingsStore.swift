import Foundation
import LyricsEngineKit
import Security

enum CustomHTTPSettingsStore {
    struct Settings {
        var enabled = false
        var endpoint = ""
        var hasBearerToken = false
    }

    // This record is written only to the main app's default Keychain access group.
    private struct Record: Codable {
        let enabled: Bool
        let endpoint: String
        let bearerToken: String?

        var settings: Settings {
            Settings(enabled: enabled, endpoint: endpoint, hasBearerToken: bearerToken != nil)
        }
    }

    enum StorageError: Error {
        case keychainUnavailable
    }

    static func load() throws -> Settings {
        try read()?.settings ?? Settings()
    }

    @MainActor
    static func save(enabled: Bool, endpoint: String, bearerToken: String, removeToken: Bool) throws -> Settings {
        let endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if endpoint.isEmpty, !enabled, replacement.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw StorageError.keychainUnavailable
            }
            return Settings()
        }

        let normalizedEndpoint = try CustomHTTPProvider.validatedEndpoint(endpoint).absoluteString
        let previous = try read()
        let token: String?
        if !replacement.isEmpty {
            token = replacement
        } else if !removeToken, previous?.endpoint == normalizedEndpoint {
            token = previous?.bearerToken
        } else {
            token = nil
        }
        _ = try CustomHTTPProvider(endpoint: normalizedEndpoint, bearerToken: token)

        let record = Record(enabled: enabled, endpoint: normalizedEndpoint, bearerToken: token)
        let values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(record)]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(values) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StorageError.keychainUnavailable }
        return record.settings
    }

    /// Read in the main app for each lyrics lookup.
    static func configuredProvider() -> CustomHTTPProvider? {
        guard let record = try? read(), record.enabled else { return nil }
        return try? CustomHTTPProvider(endpoint: record.endpoint, bearerToken: record.bearerToken)
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Lyrika.CustomHTTPProvider.v1",
            kSecAttrAccount as String: "settings",
        ]
    }

    private static func read() throws -> Record? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw StorageError.keychainUnavailable
        }
        return try JSONDecoder().decode(Record.self, from: data)
    }
}
