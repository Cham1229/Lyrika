import Foundation
import LyricsEngineKit
#if canImport(OSLog)
import OSLog
#endif

/// The main app owns a single writer and exports a consistent snapshot from its serial queue.
public final class AcceptanceLogger: @unchecked Sendable {
    private struct Record: Encodable, Sendable {
        let tsWall: Date
        let tsMonoMS: Double
        let gen: UInt64?
        let event: String
        let platform: String?
        let mode: String?
        let trackKey: String?
        let posSec: Double?
        let detail: [String: String]
    }

    private let queue = DispatchQueue(label: "com.lyrika.app.acceptance-log", qos: .utility)
    private let file: URL
    private let capacity: Int
    private let encoder = JSONEncoder()
    private var entries: [Data] = []
    private var loaded = false
    private var dirty = false

    public init(directory: URL = AppGroupResolver.current.directory, capacity: Int = 2_000) {
        file = directory.appendingPathComponent("logs/acceptance-events.jsonl")
        self.capacity = max(1, min(2_000, capacity))
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(formatter.string(from: date))
        }
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    }

    public func record(
        _ event: String, source: PlaybackSource? = nil, projection: PlaybackProjection? = nil,
        detail: [String: String] = [:]
    ) {
        let date = Date()
        record(event, wall: date, monoMS: ProcessInfo.processInfo.systemUptime * 1_000,
               source: source, generation: projection?.generation,
               trackKey: projection?.track?.stableKey?.canonicalID ?? projection?.round?.trackKey,
               position: projection?.playback?.extrapolatedPosition(at: date), detail: detail)
    }

    public func record(_ timing: PlaybackTimingEvent) {
        let prefix = "\(timing.source.platform.rawValue)::"
        let key = timing.trackKey.hasPrefix(prefix) && !timing.trackKey.hasPrefix(prefix + "ephemeral::")
            ? String(timing.trackKey.dropFirst(prefix.count)) : timing.trackKey
        record(timing.kind.acceptanceName, wall: Date(timeIntervalSince1970: timing.timestampMilliseconds / 1_000),
               monoMS: timing.monotonicMilliseconds, source: timing.source, generation: timing.generation,
               trackKey: key, position: timing.position, detail: timing.detail)
    }

    public func export() async throws -> Data {
        try await withCheckedThrowingContinuation { result in
            queue.async {
                result.resume(with: Result {
                    try self.load()
                    let data = self.jsonLines()
                    try self.persist(data)
                    return data
                })
            }
        }
    }

    private func record(
        _ event: String, wall: Date, monoMS: Double, source: PlaybackSource?, generation: UInt64?,
        trackKey: String?, position: Double?, detail: [String: String]
    ) {
        let record = Record(tsWall: wall, tsMonoMS: monoMS, gen: generation, event: event,
                            platform: source?.platform.rawValue, mode: source?.acceptanceMode,
                            trackKey: trackKey, posSec: position.flatMap { $0.isFinite ? $0 : nil }, detail: detail)
        queue.async {
            do {
                self.entries.append(try self.encoder.encode(record))
                self.trim()
                self.dirty = true
                try self.load()
                try self.persist(self.jsonLines())
            } catch {
                #if canImport(OSLog)
                let issue = error as NSError
                Logger(subsystem: "com.lyrika.app", category: "acceptance").error(
                    "event=acceptance_log_write_failed domain=\(issue.domain, privacy: .public) code=\(issue.code)"
                )
                #endif
            }
        }
    }

    private func load() throws {
        guard !loaded else { return }
        do {
            let persisted = try CoordinatedFile.access(file, as: .read) {
                try Data(contentsOf: $0)
            }.split(separator: 10)
            let previous = persisted.suffix(capacity).map { Data($0) }
            entries = previous + entries
            if persisted.count > capacity { dirty = true }
            trim()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // The first event creates the file.
        }
        loaded = true
    }

    private func trim() {
        let excess = entries.count - capacity
        if excess > 0 { entries.removeFirst(excess) }
    }

    private func jsonLines() -> Data {
        entries.reduce(into: Data()) { result, entry in
            result.append(entry)
            result.append(10)
        }
    }

    private func persist(_ data: Data) throws {
        guard dirty else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try CoordinatedFile.access(file, as: .replace) {
            try data.write(to: $0, options: .atomic)
        }
        dirty = false
    }
}

private extension PlaybackSource {
    var acceptanceMode: String {
        switch self {
        case .appleMusic: "music_kit"
        case .spotifyAppRemote: "app_remote"
        case .spotifyWeb: "web_pkce"
        }
    }
}

private extension PlaybackTimingEvent.Kind {
    var acceptanceName: String {
        switch self {
        case .trackConfirmed: "track_confirmed"
        case .lyricsWithdrawn: "old_lyrics_cleared"
        case .lookupStarted: "lookup_started"
        case .onlineLookupStarted: "online_lookup_started"
        case .timelineReady: "timeline_ready"
        case .fullscreenRendered: "fullscreen_rendered"
        case .noMatch: "no_match"
        case .instrumental: "instrumental"
        case .lookupFailed: "lookup_failed"
        case .providerResult: "provider_result"
        case .providerCircuitOpen: "provider_circuit_open"
        case .reconnectRecovered: "reconnect_recovered"
        }
    }
}
