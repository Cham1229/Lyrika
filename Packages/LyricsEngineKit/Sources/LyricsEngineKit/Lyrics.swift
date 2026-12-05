import Foundation

public struct LyricsLine: Codable, Hashable, Sendable {
    public let index: Int
    public let startTime: TimeInterval
    public let endTime: TimeInterval?
    public let text: String
    public let inlineSegments: [InlineTimeSegment]?
    public let translations: [String: String]
    public let furigana: [RangeAnnotation]
    public let romaji: String?
    public let backgroundVocals: [LyricsLine]
    public var isFilteredOut: Bool

    public init(
        index: Int,
        startTime: TimeInterval,
        endTime: TimeInterval? = nil,
        text: String,
        inlineSegments: [InlineTimeSegment]? = nil,
        translations: [String: String] = [:],
        furigana: [RangeAnnotation] = [],
        romaji: String? = nil,
        backgroundVocals: [LyricsLine] = [],
        isFilteredOut: Bool = false
    ) {
        self.index = index
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.inlineSegments = inlineSegments
        self.translations = translations
        self.furigana = furigana
        self.romaji = romaji
        self.backgroundVocals = backgroundVocals
        self.isFilteredOut = isFilteredOut
    }

    /// Returns the timed text segment covering the given playback time.
    public func activeInlineSegment(at effectiveTime: TimeInterval) -> InlineTimeSegment? {
        guard !isFilteredOut, effectiveTime.isFinite, effectiveTime >= startTime,
              endTime.map({ effectiveTime < $0 }) ?? true else { return nil }

        return inlineSegments?.last { segment in
            effectiveTime >= segment.startTime && effectiveTime < segment.startTime + segment.duration
        }
    }

    /// Resolves a nonempty range expressed in Swift character offsets.
    public func textRange(from startOffset: Int, to endOffset: Int) -> Range<String.Index>? {
        guard startOffset >= 0, endOffset > startOffset,
              let start = text.index(text.startIndex, offsetBy: startOffset, limitedBy: text.endIndex),
              let end = text.index(start, offsetBy: endOffset - startOffset, limitedBy: text.endIndex)
        else { return nil }
        return start..<end
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            index: try fields.decode(Int.self, forKey: .index),
            startTime: try fields.decode(TimeInterval.self, forKey: .startTime),
            endTime: try fields.decodeIfPresent(TimeInterval.self, forKey: .endTime),
            text: try fields.decode(String.self, forKey: .text),
            inlineSegments: try fields.decodeIfPresent([InlineTimeSegment].self, forKey: .inlineSegments),
            translations: try fields.decodeIfPresent([String: String].self, forKey: .translations) ?? [:],
            furigana: try fields.decodeIfPresent([RangeAnnotation].self, forKey: .furigana) ?? [],
            romaji: try fields.decodeIfPresent(String.self, forKey: .romaji),
            backgroundVocals: try fields.decodeIfPresent([LyricsLine].self, forKey: .backgroundVocals) ?? [],
            isFilteredOut: try fields.decodeIfPresent(Bool.self, forKey: .isFilteredOut) ?? false
        )
    }
}

public struct Lyrics: Codable, Hashable, Sendable {
    public let format: LyricsFormat
    public let lines: [LyricsLine]
    public let isSynced: Bool
    public let lrcOffsetMS: Int
    public let metadata: LyricsMetadata
    private let visibleLineIndices: [Int]

    public init(
        format: LyricsFormat = .lrc,
        lines: [LyricsLine],
        isSynced: Bool? = nil,
        lrcOffsetMS: Int = 0,
        metadata: LyricsMetadata? = nil
    ) {
        self.format = format
        self.lines = lines
        self.isSynced = isSynced ?? (format != .plain && !lines.isEmpty)
        self.lrcOffsetMS = lrcOffsetMS
        self.metadata = metadata ?? LyricsMetadata(provider: .localFile)
        self.visibleLineIndices = lines.indices.filter { !lines[$0].isFilteredOut }
    }

    private enum CodingKeys: String, CodingKey {
        case format, lines, isSynced, lrcOffsetMS, metadata
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            format: try fields.decodeIfPresent(LyricsFormat.self, forKey: .format) ?? .lrc,
            lines: try fields.decode([LyricsLine].self, forKey: .lines),
            isSynced: try fields.decodeIfPresent(Bool.self, forKey: .isSynced),
            lrcOffsetMS: try fields.decodeIfPresent(Int.self, forKey: .lrcOffsetMS) ?? 0,
            metadata: try fields.decodeIfPresent(LyricsMetadata.self, forKey: .metadata)
        )
    }

    /// Returns the last line whose start time is at or before the effective time.
    public func activeLineIndex(at effectiveTime: TimeInterval) -> Int? {
        guard isSynced, effectiveTime.isFinite else { return nil }

        var lower = 0
        var upper = visibleLineIndices.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if lines[visibleLineIndices[middle]].startTime <= effectiveTime {
                lower = middle + 1
            } else {
                upper = middle
            }
        }

        return lower == 0 ? nil : visibleLineIndices[lower - 1]
    }

    public func currentLine(at playbackPosition: TimeInterval) -> LyricsLine? {
        guard let index = activeLineIndex(at: playbackPosition) else { return nil }
        return lines[index]
    }
}
