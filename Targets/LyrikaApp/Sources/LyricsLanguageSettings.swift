import CoreFoundation
import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import NaturalLanguage
import OpenCC
import SwiftUI
import Translation

private struct LyricsLanguageBindings: DynamicProperty {
    private static let store = LyrikaSettingsStore.current.defaults
    @AppStorage(LyrikaSettingsStore.traditionalChineseKey, store: store)
    var traditionalChinese = LyricLanguagePreferences.initial.traditionalChinese
    @AppStorage(LyrikaSettingsStore.japaneseReadingsKey, store: store)
    var japaneseReadings = LyricLanguagePreferences.initial.japaneseReadings
    @AppStorage(LyrikaSettingsStore.offlineTranslationKey, store: store)
    var offlineTranslation = LyricLanguagePreferences.initial.offlineTranslation
    @AppStorage(LyrikaSettingsStore.translationLanguageKey, store: store)
    var translationLanguage = LyricLanguagePreferences.initial.translationLanguage

    var options: LyricsDisplayOptions {
        LyricLanguagePreferences(
            traditionalChinese: traditionalChinese, japaneseReadings: japaneseReadings,
            offlineTranslation: offlineTranslation, translationLanguage: translationLanguage
        ).displayOptions
    }
}

struct LyricsLanguageSettingsSection: View {
    var body: some View {
        Section("歌词语言") {
            LyricsLanguageControls()
        }
    }
}

struct LyricsLanguageControls: View {
    private var preferences = LyricsLanguageBindings()
    @Environment(\.locale) private var locale

    var body: some View {
        Toggle("显示繁体中文", isOn: preferences.$traditionalChinese)
        Toggle("日语假名注音", isOn: preferences.$japaneseReadings)
        if #available(iOS 18.0, *) {
            Toggle("端侧离线翻译", isOn: preferences.$offlineTranslation)
            if preferences.offlineTranslation {
                Picker("翻译目标语言", selection: preferences.$translationLanguage) {
                    Text("跟随系统").tag("")
                    ForEach(["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "es", "ar"], id: \.self) { code in
                        Text(locale.localizedString(forIdentifier: code) ?? code).tag(code)
                    }
                }
            }
        }
    }
}

struct LyricsLanguageUpdates: ViewModifier {
    let state: AppState
    private var preferences = LyricsLanguageBindings()

    init(state: AppState) {
        self.state = state
    }

    func body(content: Content) -> some View {
        let options = preferences.options
        content
            .task(id: options) {
                await state.coordinator.setLyricsDisplayOptions(options)
            }
            .background {
                if #available(iOS 18.0, *) {
                    AutomaticLyricTranslation(state: state)
                }
            }
    }
}

@available(iOS 18.0, *)
private struct AutomaticLyricTranslation: View {
    let state: AppState
    @State private var input: LyricsTranslationInput?
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .task {
                for await _ in await state.coordinator.projections() {
                    guard !Task.isCancelled else { return }
                    let next = await state.coordinator.translationInput
                    guard input != next else { continue }
                    input = next
                    guard let next, !next.requests.isEmpty else {
                        configuration = nil
                        continue
                    }
                    let target = Locale.Language(identifier: next.language)
                    if configuration?.target == target {
                        configuration?.invalidate()
                    } else {
                        configuration = .init(source: nil, target: target)
                    }
                }
            }
            .translationTask(configuration) { [input] session in
                guard let input else { return }
                let requests = input.requests.sorted { $0.key < $1.key }.map { index, text in
                    TranslationSession.Request(sourceText: text, clientIdentifier: String(index))
                }
                do {
                    let responses = try await session.translations(from: requests)
                    guard !Task.isCancelled else { return }
                    var results: [Int: String] = [:]
                    for response in responses {
                        if let id = response.clientIdentifier.flatMap(Int.init) { results[id] = response.targetText }
                    }
                    await state.coordinator.applyTranslations(results, for: input)
                } catch {
                    // A missing model, unsupported pair, or cancelled prompt leaves the original text visible.
                }
            }
    }
}

enum SystemLyricsText {
    private static let chinese = try? ChineseConverter(options: .traditionalize)

    static let enhancer = LyricsTextEnhancer(
        traditionalChinese: { text in chinese?.convert(text) ?? text },
        japaneseReadings: { text in readings(in: text) }
    )

    private static func readings(in text: String) -> [RangeAnnotation] {
        guard NLLanguageRecognizer.dominantLanguage(for: text) == .japanese else { return [] }
        let locale = CFLocaleCreate(nil, CFLocaleIdentifier(rawValue: "ja_JP" as CFString))
        let options = kCFStringTokenizerUnitWord | kCFStringTokenizerAttributeLatinTranscription
        let tokenizer = CFStringTokenizerCreate(
            nil, text as CFString, CFRange(location: 0, length: text.utf16.count), options, locale
        )
        var result: [RangeAnnotation] = []
        while CFStringTokenizerAdvanceToNextToken(tokenizer).rawValue != 0 {
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard let range = Range(NSRange(location: token.location, length: token.length), in: text),
                  text[range].unicodeScalars.contains(where: { $0.properties.isIdeographic }),
                  let latin = CFStringTokenizerCopyCurrentTokenAttribute(
                    tokenizer, kCFStringTokenizerAttributeLatinTranscription
                  ) as? String,
                  let reading = latin.applyingTransform(StringTransform.latinToHiragana, reverse: false),
                  reading.unicodeScalars.contains(where: { (0x3040...0x309F).contains($0.value) })
            else { continue }
            result.append(RangeAnnotation(
                charStart: text.distance(from: text.startIndex, to: range.lowerBound),
                charEnd: text.distance(from: text.startIndex, to: range.upperBound), content: reading
            ))
        }
        return result
    }
}
