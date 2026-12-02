import Foundation

public enum LyricsFormat: String, Codable, Hashable, Sendable {
    case lrc, lrcx, ttml, yrc, qrc, krc, plain
}

public enum LyricProviderID: String, Codable, Hashable, Sendable, CaseIterable {
    case localFile = "local_file"
    case amllTTML = "amll_ttml"
    case netease
    case qqMusic = "qq_music"
    case kugou
    case lrclib
    case customHTTP = "custom_http"
}

public struct InlineTimeSegment: Codable, Hashable, Sendable {
    /// Half-open range of Character offsets in the owning lyric text.
    public let charStart: Int
    public let charEnd: Int
    /// Absolute playback time in seconds.
    public let startTime: TimeInterval
    public let duration: TimeInterval

    public init(charStart: Int, charEnd: Int, startTime: TimeInterval, duration: TimeInterval) {
        self.charStart = charStart
        self.charEnd = charEnd
        self.startTime = startTime
        self.duration = duration
    }
}

public struct RangeAnnotation: Codable, Hashable, Sendable {
    public let charStart: Int
    public let charEnd: Int
    public let content: String

    public init(charStart: Int, charEnd: Int, content: String) {
        self.charStart = charStart
        self.charEnd = charEnd
        self.content = content
    }
}

public struct LyricsMetadata: Codable, Hashable, Sendable {
    public let provider: LyricProviderID
    public let serviceToken: String?
    public let title: String?
    public let artist: String?
    public let album: String?
    public let duration: TimeInterval?
    public let qualityScore: Double
    public let hasWordByWord: Bool
    public let hasTranslation: Bool
    public let remoteURL: URL?
    public let localFileName: String?

    public init(
        provider: LyricProviderID,
        serviceToken: String? = nil,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        duration: TimeInterval? = nil,
        qualityScore: Double = 0,
        hasWordByWord: Bool = false,
        hasTranslation: Bool = false,
        remoteURL: URL? = nil,
        localFileName: String? = nil
    ) {
        self.provider = provider
        self.serviceToken = serviceToken
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.qualityScore = qualityScore
        self.hasWordByWord = hasWordByWord
        self.hasTranslation = hasTranslation
        self.remoteURL = remoteURL
        self.localFileName = localFileName
    }
}
