import LyricsEngineKit
import SwiftUI

struct FullScreenLyricsView: View {
    let lyrics: Lyrics
    let effectiveTime: TimeInterval

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let activeLine = lyrics.activeLineIndex(at: effectiveTime)
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(lyrics.lines.indices, id: \.self) { index in
                        let line = lyrics.lines[index]
                        if !line.isFilteredOut {
                            lyricRow(line, isCurrent: index == activeLine)
                                .id(index)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 56)
                .frame(maxWidth: 650, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: activeLine, initial: true) { _, index in
                guard let index else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    scroll.scrollTo(index, anchor: .center)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
    }

    private func lyricRow(_ line: LyricsLine, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            mainText(line, isCurrent: isCurrent)
                .font(.title2.weight(.bold))
            auxiliaryText(line, isCurrent: isCurrent)

            ForEach(line.backgroundVocals, id: \.index) { vocal in
                VStack(alignment: .leading, spacing: 4) {
                    mainText(vocal, isCurrent: isCurrent)
                        .font(.body.weight(.medium))
                    auxiliaryText(vocal, isCurrent: isCurrent)
                }
                .padding(.leading, 14)
                .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func mainText(_ line: LyricsLine, isCurrent: Bool) -> Text {
        let text = line.text
        guard isCurrent, let segment = line.activeInlineSegment(at: effectiveTime),
              segment.charStart >= 0, segment.charEnd > segment.charStart,
              let start = text.index(text.startIndex, offsetBy: segment.charStart, limitedBy: text.endIndex),
              let end = text.index(start, offsetBy: segment.charEnd - segment.charStart, limitedBy: text.endIndex)
        else {
            return Text(verbatim: text)
        }

        var formatted = AttributedString(String(text[..<start]))
        var active = AttributedString(String(text[start..<end]))
        active.foregroundColor = .accentColor
        formatted += active
        formatted += AttributedString(String(text[end...]))
        return Text(formatted)
    }

    private func auxiliaryText(_ line: LyricsLine, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let romaji = line.romaji {
                Text(verbatim: romaji)
            }
            ForEach(line.translations.keys.sorted(), id: \.self) { language in
                if let text = line.translations[language] {
                    Text(verbatim: text)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
    }
}
