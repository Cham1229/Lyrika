import Foundation

public struct LyricsDisplayOptions: Equatable, Sendable {
    public var traditionalChinese: Bool
    public var japaneseReadings: Bool
    public var translationLanguage: String?

    public init(traditionalChinese: Bool = false, japaneseReadings: Bool = true, translationLanguage: String? = nil) {
        self.traditionalChinese = traditionalChinese
        self.japaneseReadings = japaneseReadings
        self.translationLanguage = translationLanguage
    }
}

public struct LyricsTranslationInput: Equatable, Sendable {
    public let round: PlaybackRound
    public let lyrics: Lyrics
    public let language: String

    public var requests: [Int: String] {
        Dictionary(uniqueKeysWithValues: lyrics.lines.enumerated().compactMap { offset, line in
            guard !line.isFilteredOut, line.translations.values.allSatisfy(\.isEmpty),
                  !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (offset, line.text)
        })
    }
}

public struct LyricsTextEnhancer: Sendable {
    public var traditionalChinese: @Sendable (String) -> String
    public var japaneseReadings: @Sendable (String) -> [RangeAnnotation]

    public init(
        traditionalChinese: @escaping @Sendable (String) -> String = { $0 },
        japaneseReadings: @escaping @Sendable (String) -> [RangeAnnotation] = { _ in [] }
    ) {
        self.traditionalChinese = traditionalChinese
        self.japaneseReadings = japaneseReadings
    }

    func display(_ original: Lyrics, options: LyricsDisplayOptions, translations: [Int: String]) -> Lyrics {
        Lyrics(
            format: original.format, lines: original.lines.enumerated().map { offset, line in
                display(line, options: options, translation: translations[offset])
            },
            isSynced: original.isSynced, lrcOffsetMS: original.lrcOffsetMS, metadata: original.metadata
        )
    }

    private func display(_ line: LyricsLine, options: LyricsDisplayOptions, translation: String? = nil) -> LyricsLine {
        guard !line.isFilteredOut else { return line }
        var readings = line.furigana
        if readings.isEmpty, options.japaneseReadings || options.traditionalChinese {
            readings = japaneseReadings(line.text)
        }
        let text = options.traditionalChinese && readings.isEmpty ? traditionalChinese(line.text) : line.text
        let preservesOffsets = text.count == line.text.count
        var translations = line.translations
        if let language = options.translationLanguage, let translation, !translation.isEmpty,
           translations.values.allSatisfy(\.isEmpty) {
            translations[language] = translation
        }
        if options.traditionalChinese {
            translations = translations.mapValues(traditionalChinese)
        }
        return LyricsLine(
            index: line.index, startTime: line.startTime, endTime: line.endTime, text: text,
            inlineSegments: preservesOffsets ? line.inlineSegments : nil,
            translations: translations, furigana: options.japaneseReadings && preservesOffsets ? readings : [],
            romaji: line.romaji, backgroundVocals: line.backgroundVocals.map { display($0, options: options) }
        )
    }
}
