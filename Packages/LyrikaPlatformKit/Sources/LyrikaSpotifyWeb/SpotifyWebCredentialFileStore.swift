import Foundation
import LyrikaPlatformKit

public struct SpotifyWebCredentialFileStore: SpotifyWebCredentialStore {
    private let file: URL?
    private let legacyKeychain: any SpotifyWebCredentialStore

    public init(appGroupDirectory: URL?, legacyKeychain: any SpotifyWebCredentialStore) {
        file = appGroupDirectory?
            .appendingPathComponent("credentials", isDirectory: true)
            .appendingPathComponent("spotify-web-session.v1.json")
        self.legacyKeychain = legacyKeychain
    }

    public func load() throws -> SpotifyWebCredentials? {
        guard let file else { return try legacyKeychain.load() }
        do {
            let data = try CoordinatedFile.access(file, as: .read) { try Data(contentsOf: $0) }
            return try JSONDecoder().decode(SpotifyWebCredentials.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            guard let credentials = try legacyKeychain.load() else { return nil }
            try save(credentials)
            // The shared file is authoritative once migration has written it.
            try? legacyKeychain.clear()
            return credentials
        }
    }

    public func save(_ credentials: SpotifyWebCredentials) throws {
        guard let file else { return try legacyKeychain.save(credentials) }
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        var folder = directory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try folder.setResourceValues(resources)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        let data = try JSONEncoder().encode(credentials)
        try CoordinatedFile.access(file, as: .replace) {
            try data.write(to: $0, options: options)
        }
    }

    public func clear() throws {
        // Clear the migration source first so it cannot reappear after deleting the file.
        try legacyKeychain.clear()
        guard let file else { return }
        do {
            try CoordinatedFile.access(file, as: .delete) {
                try FileManager.default.removeItem(at: $0)
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        }
    }
}
