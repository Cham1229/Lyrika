import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(OSLog)
import OSLog
#endif

struct ManualLyricSelection: Codable, Sendable {
    let provider: LyricProviderID
    let serviceToken: String
    let cachedLyricsSnapshot: Lyrics?
    let selectedAt: Date
}

struct UserTrackOverride: Codable, Sendable {
    let trackKey: PlatformTrackKey?
    var manualSelection: ManualLyricSelection?
    var localFileName: String?
    var localSourceName: String?
    var trackOffsetSeconds: TimeInterval = 0
    var isPureMusic = false
    var updatedAt: Date = .distantPast

    init(trackKey: PlatformTrackKey?) {
        self.trackKey = trackKey
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        trackKey = try fields.decode(PlatformTrackKey.self, forKey: .trackKey)
        manualSelection = try fields.decodeIfPresent(ManualLyricSelection.self, forKey: .manualSelection)
        localFileName = try fields.decodeIfPresent(String.self, forKey: .localFileName)
        localSourceName = try fields.decodeIfPresent(String.self, forKey: .localSourceName)
        trackOffsetSeconds = try fields.decodeIfPresent(TimeInterval.self, forKey: .trackOffsetSeconds) ?? 0
        isPureMusic = try fields.decodeIfPresent(Bool.self, forKey: .isPureMusic) ?? false
        updatedAt = try fields.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }
}

/// The playback coordinator owns the only writer. Persisted overrides always have a platform key.
struct LyricsPlaybackStorage: Sendable {
    let directory: URL
    let sharedLyricsDirectory: URL?
    private var loadedOverrides: OverrideTable?

    init(directory: URL, sharedLyricsDirectory: URL? = nil) {
        self.directory = directory
        self.sharedLyricsDirectory = sharedLyricsDirectory
    }

    private var overrideDirectory: URL { directory.appendingPathComponent("user-overrides", isDirectory: true) }
    private var overrideFile: URL { overrideDirectory.appendingPathComponent("overrides-v1.json") }
    private var cacheDirectory: URL { directory.appendingPathComponent("auto-cache", isDirectory: true) }
    private var localDirectory: URL { directory.appendingPathComponent("local-lyrics", isDirectory: true) }

    mutating func trackOverride(for track: PlatformTrackKey) throws -> UserTrackOverride? {
        try overrides().entries[track.storageKey]
    }

    mutating func save(_ override: UserTrackOverride) throws {
        guard let track = override.trackKey else { throw CocoaError(.fileWriteInvalidFileName) }
        var table = try overrides()
        if let damagedData = table.damagedData { try backup(damagedData, from: overrideFile) }
        table.entries[track.storageKey] = override
        try write(JSONEncoder().encode(table.entries), to: overrideFile)
        loadedOverrides = OverrideTable(entries: table.entries)
    }

    func cachedLyrics(for track: PlatformTrackKey, fuzzyMatch: Bool) -> LyricPresentation? {
        guard let data = try? read(cacheFile(for: track)),
              let entry = try? JSONDecoder().decode(AutomaticLyricsEntry.self, from: data),
              entry.trackKey == track, entry.fuzzyMatch == fuzzyMatch else { return nil }
        switch entry.lyrics {
        case let .timeline(lyrics) where lyrics.isSynced && lyrics.hasVisibleText: return entry.lyrics
        case let .plain(lyrics) where lyrics.hasVisibleText: return entry.lyrics
        case .instrumental: return entry.lyrics
        default: return nil
        }
    }

    func cache(_ lyrics: LyricPresentation, for track: PlatformTrackKey, fuzzyMatch: Bool) throws {
        switch lyrics {
        case .timeline, .plain, .instrumental:
            let entry = AutomaticLyricsEntry(trackKey: track, fuzzyMatch: fuzzyMatch, lyrics: lyrics)
            try write(JSONEncoder().encode(entry), to: cacheFile(for: track))
        case .loading, .noMatch, .failed:
            break
        }
    }

    func clearAutomaticCache() throws {
        guard FileManager.default.fileExists(atPath: cacheDirectory.path) else { return }
        try coordinate(cacheDirectory, writing: true) { url in
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return
            }
        }
    }

    func importLyrics(_ data: Data, named originalName: String) throws -> (String, Lyrics) {
        let fileName = "\(UUID().uuidString).\((originalName as NSString).pathExtension.lowercased())"
        let lyrics = try parseLocalLyrics(data, named: fileName)
        try write(data, to: localDirectory.appendingPathComponent(fileName))
        return (fileName, lyrics)
    }

    func localLyrics(named fileName: String) throws -> Lyrics? {
        guard Self.isFileName(fileName),
              let data = try read(localDirectory.appendingPathComponent(fileName)) else { return nil }
        return try parseLocalLyrics(data, named: fileName)
    }

    func refreshLocalLyrics(named fileName: String, sourceName: String?) throws -> Lyrics? {
        if Self.isFileName(fileName), let sourceName, Self.isFileName(sourceName),
           let sharedURL = sharedLyricsDirectory?.appendingPathComponent(sourceName),
           let data = try read(sharedURL) {
            let lyrics = try parseLocalLyrics(data, named: fileName)
            try write(data, to: localDirectory.appendingPathComponent(fileName))
            return lyrics
        }
        return try localLyrics(named: fileName)
    }

    private static func isFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && (name as NSString).lastPathComponent == name
    }

    private func parseLocalLyrics(_ data: Data, named fileName: String) throws -> Lyrics {
        let lyrics: Lyrics
        let format = (fileName as NSString).pathExtension.lowercased()
        switch format {
        case "lrc", "lrcx":
            let hasUTF16BOM = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            guard let source = String(data: data, encoding: hasUTF16BOM ? .utf16 : .utf8) else {
                throw ManualLyricsError.invalidLyrics
            }
            lyrics = format == "lrc" ? LRCParser.parse(source) : LRCXParser.parse(source)
        case "ttml":
            guard let parsed = try? TTMLParser.parse(data, provider: .localFile) else {
                throw ManualLyricsError.invalidLyrics
            }
            lyrics = parsed
        default:
            throw ManualLyricsError.invalidLyrics
        }
        guard lyrics.isSynced, lyrics.hasVisibleText else { throw ManualLyricsError.invalidLyrics }
        return lyrics
    }

    private func cacheFile(for track: PlatformTrackKey) -> URL {
        let key = Data(track.storageKey.utf8)
        #if canImport(CryptoKit)
        let name = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        #else
        // The Linux core runs without Apple CryptoKit. The full key in each entry also verifies identity.
        let name = String(key.base64EncodedString().prefix(200))
            .replacingOccurrences(of: "/", with: "_")
        #endif
        return cacheDirectory.appendingPathComponent(track.platform.rawValue, isDirectory: true)
            .appendingPathComponent(name).appendingPathExtension("json")
    }

    private mutating func overrides() throws -> OverrideTable {
        if let loadedOverrides { return loadedOverrides }
        let table = try loadOverrides()
        loadedOverrides = table
        return table
    }

    private func loadOverrides() throws -> OverrideTable {
        if let currentData = try read(overrideFile) { return try OverrideTable(currentData) }
        let legacyFile = overrideDirectory.appendingPathComponent("overrides-v0.json")
        guard let legacyData = try read(legacyFile) else { return OverrideTable() }
        try backup(legacyData, from: legacyFile)
        let table = try OverrideTable(legacyData)
        guard table.damagedData == nil || !table.entries.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let data = try JSONEncoder().encode(table.entries)
        _ = try OverrideTable(data)
        try write(data, to: overrideFile)
        return OverrideTable(entries: table.entries)
    }

    private func backup(_ data: Data, from original: URL) throws {
        let backups = overrideDirectory.appendingPathComponent("backups", isDirectory: true)
        let name = "\(original.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).json"
        try write(data, to: backups.appendingPathComponent(name))
    }

    private func read(_ url: URL) throws -> Data? {
        // Coordinate files in existing directories. A first launch has no storage yet.
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) else { return nil }
        do {
            return try coordinate(url, writing: false) { try Data(contentsOf: $0) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try coordinate(url, writing: true) { try data.write(to: $0, options: .atomic) }
    }

    private func coordinate<T>(_ url: URL, writing: Bool, _ work: (URL) throws -> T) throws -> T {
        #if canImport(Darwin)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?
        var result: Result<T, Error>?
        if writing {
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &error) { coordinated in
                result = Result { try work(coordinated) }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &error) { coordinated in
                result = Result { try work(coordinated) }
            }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
        #else
        return try work(url)
        #endif
    }
}

private struct AutomaticLyricsEntry: Codable {
    let trackKey: PlatformTrackKey
    let fuzzyMatch: Bool
    let lyrics: LyricPresentation
}

private struct OverrideTable: Sendable {
    var entries: [String: UserTrackOverride] = [:]
    var damagedData: Data?

    init(entries: [String: UserTrackOverride] = [:]) {
        self.entries = entries
    }

    init(_ data: Data) throws {
        guard let values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoder = JSONDecoder()
        for (key, value) in values {
            guard let recordData = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
                  let override = try? decoder.decode(UserTrackOverride.self, from: recordData),
                  override.trackKey?.storageKey == key else {
                damagedData = data
                #if canImport(OSLog)
                Logger(subsystem: "com.lyrika.app", category: "lyrics-storage")
                    .error("event=override_record_unreadable track=\(key, privacy: .private(mask: .hash))")
                #endif
                continue
            }
            entries[key] = override
        }
    }
}
