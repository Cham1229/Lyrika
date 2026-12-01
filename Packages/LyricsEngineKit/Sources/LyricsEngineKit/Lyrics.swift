import Foundation

public struct LyricsLine: Codable, Hashable, Sendable {
    public let index: Int
    public let startTime: TimeInterval
    public let text: String
}

public struct Lyrics: Codable, Hashable, Sendable {
    public let lines: [LyricsLine]

    public var isSynced: Bool { !lines.isEmpty }

    /// Returns the last line whose start time is at or before the effective time.
    public func activeLineIndex(at effectiveTime: TimeInterval) -> Int? {
        guard effectiveTime.isFinite else { return nil }

        var lower = 0
        var upper = lines.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if lines[middle].startTime <= effectiveTime {
                lower = middle + 1
            } else {
                upper = middle
            }
        }

        return lower == 0 ? nil : lower - 1
    }

    public func currentLine(at playbackPosition: TimeInterval) -> LyricsLine? {
        guard let index = activeLineIndex(at: playbackPosition) else { return nil }
        return lines[index]
    }
}
