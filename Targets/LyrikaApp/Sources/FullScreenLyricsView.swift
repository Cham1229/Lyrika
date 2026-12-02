import LyricsEngineKit
import SwiftUI

struct FullScreenLyricsView: View {
    let lyrics: Lyrics
    let effectiveTime: TimeInterval
    var size: FullscreenLyricsSize = .standard
    var alignment: FullscreenLyricsAlignment = .leading
    var showsTranslations = true
    var highlightsWords = true
    var usesSoftFocus = true
    var accent: Color = .accentColor
    var foreground: Color = .primary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .title2) private var textScale: CGFloat = 1

    private var allowsBlur: Bool {
        usesSoftFocus && contrast != .increased && !reduceTransparency && !voiceOverEnabled
    }

    var body: some View {
        let activeLine = lyrics.activeLineIndex(at: effectiveTime)

        ScrollViewReader { scroll in
            GeometryReader { viewport in
                ScrollView {
                    LazyVStack(alignment: alignment.stack, spacing: 24) {
                        if !lyrics.isSynced {
                            Text("仅找到无时间轴歌词")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(foreground.opacity(0.82))
                        }
                        ForEach(lyrics.lines.indices, id: \.self) { index in
                            let line = lyrics.lines[index]
                            if !line.isFilteredOut {
                                lyricRow(line, index: index, activeLine: activeLine)
                                    .id(index)
                            }
                        }
                    }
                    .frame(maxWidth: 620, alignment: alignment.frame)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 28)
                    .padding(.vertical, lyrics.isSynced ? max(24, viewport.size.height * 0.36) : 22)
                }
                .scrollIndicators(.hidden)
                .onChange(of: activeLine, initial: true) { _, index in
                    guard let index, !voiceOverEnabled else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                        scroll.scrollTo(index, anchor: .center)
                    }
                }
            }
        }
        .multilineTextAlignment(alignment.text)
    }

    private func lyricRow(_ line: LyricsLine, index: Int, activeLine: Int?) -> some View {
        let isCurrent = activeLine == index
        let dimmed = activeLine != nil && !isCurrent && usesSoftFocus && contrast != .increased
        let fontSize = size.points * textScale

        return VStack(alignment: alignment.stack, spacing: 7) {
            mainText(line, isCurrent: isCurrent)
                .font(.system(size: fontSize, weight: isCurrent ? .heavy : .semibold))
            auxiliaryText(line, points: fontSize * 0.62)

            ForEach(line.backgroundVocals.filter { !$0.isFilteredOut }, id: \.index) { vocal in
                mainText(vocal, isCurrent: isCurrent)
                    .font(.system(size: fontSize * 0.73, weight: .medium))
                auxiliaryText(vocal, points: fontSize * 0.62)
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment.frame)
        .foregroundStyle(foreground.opacity(dimmed ? 0.68 : 1))
        .blur(radius: dimmed && allowsBlur ? 0.65 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func mainText(_ line: LyricsLine, isCurrent: Bool) -> Text {
        let text = line.text
        guard highlightsWords, isCurrent, let segment = line.activeInlineSegment(at: effectiveTime),
              segment.charStart >= 0, segment.charEnd > segment.charStart,
              let start = text.index(text.startIndex, offsetBy: segment.charStart, limitedBy: text.endIndex),
              let end = text.index(start, offsetBy: segment.charEnd - segment.charStart, limitedBy: text.endIndex)
        else {
            return Text(verbatim: text)
        }

        var formatted = AttributedString(String(text[..<start]))
        var active = AttributedString(String(text[start..<end]))
        active.foregroundColor = accent
        if contrast == .increased { active.underlineStyle = .single }
        formatted += active
        formatted += AttributedString(String(text[end...]))
        return Text(formatted)
    }

    private func auxiliaryText(_ line: LyricsLine, points: CGFloat) -> some View {
        VStack(alignment: alignment.stack, spacing: 4) {
            if let romaji = line.romaji {
                Text(verbatim: romaji)
            }
            let readings = annotatedReadings(for: line)
            if !readings.isEmpty {
                Text(verbatim: readings)
            }
            if showsTranslations {
                ForEach(line.translations.keys.sorted(), id: \.self) { language in
                    if let text = line.translations[language], !text.isEmpty {
                        Text(verbatim: text)
                    }
                }
            }
        }
        .font(.system(size: points, weight: .medium))
    }

    private func annotatedReadings(for line: LyricsLine) -> String {
        line.furigana.compactMap { annotation in
            guard annotation.charStart >= 0, annotation.charEnd > annotation.charStart,
                  let start = line.text.index(line.text.startIndex, offsetBy: annotation.charStart, limitedBy: line.text.endIndex),
                  let end = line.text.index(start, offsetBy: annotation.charEnd - annotation.charStart, limitedBy: line.text.endIndex)
            else { return nil }
            return "\(line.text[start..<end])（\(annotation.content)）"
        }.joined(separator: " ")
    }
}
