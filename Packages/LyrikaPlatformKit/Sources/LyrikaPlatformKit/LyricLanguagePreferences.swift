import Foundation
import LyricsEngineKit

public struct LyricLanguagePreferences: Sendable {
    public static let initial = Self()

    public let traditionalChinese: Bool
    public let japaneseReadings: Bool
    public let offlineTranslation: Bool
    public let translationLanguage: String

    public init(
        traditionalChinese: Bool = false, japaneseReadings: Bool = true,
        offlineTranslation: Bool = false, translationLanguage: String = ""
    ) {
        self.traditionalChinese = traditionalChinese
        self.japaneseReadings = japaneseReadings
        self.offlineTranslation = offlineTranslation
        self.translationLanguage = translationLanguage
    }

    public var displayOptions: LyricsDisplayOptions {
        let target = translationLanguage.isEmpty ? (Locale.preferredLanguages.first ?? "en") : translationLanguage
        return LyricsDisplayOptions(
            traditionalChinese: traditionalChinese, japaneseReadings: japaneseReadings,
            translationLanguage: offlineTranslation ? target : nil
        )
    }
}

extension LyrikaSettingsStore {
    public static let traditionalChineseKey = "lyrika.v1.text.traditionalChinese"
    public static let japaneseReadingsKey = "lyrika.v1.text.japaneseReadings"
    public static let offlineTranslationKey = "lyrika.v1.text.offlineTranslation"
    public static let translationLanguageKey = "lyrika.v1.text.translationLanguage"

    public var lyricLanguagePreferences: LyricLanguagePreferences {
        let initial = LyricLanguagePreferences.initial
        return LyricLanguagePreferences(
            traditionalChinese: defaults.object(forKey: Self.traditionalChineseKey) as? Bool ?? initial.traditionalChinese,
            japaneseReadings: defaults.object(forKey: Self.japaneseReadingsKey) as? Bool ?? initial.japaneseReadings,
            offlineTranslation: defaults.object(forKey: Self.offlineTranslationKey) as? Bool ?? initial.offlineTranslation,
            translationLanguage: defaults.string(forKey: Self.translationLanguageKey) ?? initial.translationLanguage
        )
    }
}
