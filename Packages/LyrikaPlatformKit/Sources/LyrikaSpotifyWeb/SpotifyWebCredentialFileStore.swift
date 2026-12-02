import Foundation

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
            return try JSONDecoder().decode(SpotifyWebCredentials.self, from: Data(contentsOf: file))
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
        try JSONEncoder().encode(credentials).write(to: file, options: options)
    }

    public func clear() throws {
        // Clear the migration source first so it cannot reappear after deleting the file.
        try legacyKeychain.clear()
        guard let file else { return }
        do {
            try FileManager.default.removeItem(at: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        }
    }
}
