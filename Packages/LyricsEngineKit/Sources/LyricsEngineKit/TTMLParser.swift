import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum TTMLParser {
    public enum ParseError: Swift.Error, Equatable {
        case invalidDocument
        case noTimedLines
    }

    public static func parse(
        _ data: Data,
        provider: LyricProviderID = .localFile,
        serviceToken: String? = nil,
        remoteURL: URL? = nil
    ) throws -> Lyrics {
        let reader = XMLReader()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), let root = reader.root, root.name == "tt",
              let body = root.children.first(where: { $0.name == "body" }) else {
            throw ParseError.invalidDocument
        }

        let paragraphs = body.descendants(named: "p").compactMap { paragraph -> (TimeInterval, Element)? in
            guard let start = time(paragraph.attributes["begin"]) else { return nil }
            return (start, paragraph)
        }.sorted { $0.0 < $1.0 }

        let header = root.children.first { $0.name == "head" }.map(headerLyrics) ?? [:]
        var lines: [LyricsLine] = []
        for (start, paragraph) in paragraphs {
            let auxiliary = paragraph.attributes["itunes:key"].flatMap { header[$0] } ?? AuxiliaryTracks()
            if let line = lyricLine(paragraph, declaredStart: start, index: lines.count, header: auxiliary) {
                lines.append(line)
            }
        }
        guard !lines.isEmpty else { throw ParseError.noTimedLines }

        let voices = lines.flatMap { [$0] + $0.backgroundVocals }
        let metadata = LyricsMetadata(
            provider: provider,
            serviceToken: serviceToken,
            duration: time(body.attributes["dur"]),
            hasWordByWord: voices.contains { $0.inlineSegments != nil },
            hasTranslation: voices.contains { !$0.translations.isEmpty },
            remoteURL: remoteURL
        )
        return Lyrics(format: .ttml, lines: lines, metadata: metadata)
    }

    private static func lyricLine(
        _ element: Element,
        declaredStart: TimeInterval?,
        index: Int,
        header: AuxiliaryTracks,
        parentTiming: (start: TimeInterval, end: TimeInterval?)? = nil
    ) -> LyricsLine? {
        var content = LineContent()
        content.append(element.content)
        guard let (text, segments) = content.renderedText(),
              let start = declaredStart ?? content.words.map(\.start).min() ?? parentTiming?.start else { return nil }

        var end = time(element.attributes["end"])
        if end == nil, let parentTiming {
            end = content.words.map(\.end).max() ?? parentTiming.end
        }
        let endTime = end.flatMap { $0 > start ? $0 : nil }

        let backgroundVocals = content.backgroundVocals.enumerated().compactMap { offset, vocal in
            lyricLine(
                vocal,
                declaredStart: time(vocal.attributes["begin"]),
                index: offset,
                header: AuxiliaryTracks(lead: header.backgrounds[offset] ?? AuxiliaryText()),
                parentTiming: (start, endTime)
            )
        }
        return LyricsLine(
            index: index,
            startTime: start,
            endTime: endTime,
            text: text,
            inlineSegments: segments.isEmpty ? nil : segments,
            translations: content.auxiliary.translations.merging(header.lead.translations) { inline, _ in inline },
            romaji: content.auxiliary.romaji ?? header.lead.romaji,
            backgroundVocals: backgroundVocals
        )
    }

    private static func headerLyrics(_ head: Element) -> [String: AuxiliaryTracks] {
        var tracksByLine: [String: AuxiliaryTracks] = [:]
        for (elementName, isRoman) in [("translation", false), ("transliteration", true)] {
            for track in head.descendants(named: elementName) {
                let language = track.attributes["xml:lang"] ?? "default"
                for text in track.children where text.name == "text" {
                    guard let lineKey = text.attributes["for"] else { continue }
                    var lineTracks = tracksByLine[lineKey] ?? AuxiliaryTracks()
                    lineTracks.lead.add(text.text(excludingBackground: true), language: language, isRoman: isRoman)
                    let vocals = text.children.filter { $0.role == "x-bg" }
                    for (index, vocal) in vocals.enumerated() {
                        lineTracks.backgrounds[index, default: AuxiliaryText()]
                            .add(vocal.text(), language: language, isRoman: isRoman)
                    }
                    tracksByLine[lineKey] = lineTracks
                }
            }
        }
        return tracksByLine
    }

    private struct AuxiliaryTracks {
        var lead = AuxiliaryText()
        var backgrounds: [Int: AuxiliaryText] = [:]
    }

    private struct AuxiliaryText {
        var translations: [String: String] = [:]
        var romaji: String?

        mutating func add(_ value: String, language: String, isRoman: Bool) {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            if isRoman {
                romaji = text
            } else {
                translations[language.isEmpty ? "default" : language] = text
            }
        }
    }

    private static func time(_ source: String?) -> TimeInterval? {
        guard let source else { return nil }
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(components.count) else { return nil }
        var seconds: TimeInterval = 0
        for (index, component) in components.enumerated() {
            let number = components.count == 1 && component.hasSuffix("s") ? component.dropLast() : component
            guard !number.isEmpty, number.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
                  let part = Double(number), part.isFinite else { return nil }
            if components.count > 1 {
                guard index == 0 || part < 60 else { return nil }
                guard index == components.count - 1 || !number.contains(".") else { return nil }
            }
            seconds = seconds * 60 + part
        }
        return seconds.isFinite ? seconds : nil
    }

    private struct LineContent {
        struct Word {
            let range: Range<Int>
            let start: TimeInterval
            let end: TimeInterval
        }

        var text = ""
        var words: [Word] = []
        var auxiliary = AuxiliaryText()
        var backgroundVocals: [Element] = []

        mutating func append(_ content: [Element.Content]) {
            for piece in content {
                switch piece {
                case let .text(chunk):
                    // Ignore XML indentation while preserving spaces separating inline spans.
                    if !chunk.allSatisfy(\.isWhitespace) || !chunk.contains(where: \.isNewline) {
                        text += chunk
                    }
                case let .element(span):
                    switch span.role {
                    case "x-translation", "x-roman":
                        auxiliary.add(
                            span.text(),
                            language: span.attributes["xml:lang"] ?? "default",
                            isRoman: span.role == "x-roman"
                        )
                        continue
                    case "x-bg":
                        backgroundVocals.append(span)
                        continue
                    default:
                        break
                    }
                    let first = text.utf16.count
                    append(span.content)
                    let last = text.utf16.count
                    if span.name == "span", first < last,
                       let start = time(span.attributes["begin"]),
                       let end = time(span.attributes["end"]), start < end {
                        words.append(Word(range: first..<last, start: start, end: end))
                    }
                }
            }
        }

        func renderedText() -> (String, [InlineTimeSegment])? {
            guard let first = text.firstIndex(where: { !$0.isWhitespace }),
                  let last = text.lastIndex(where: { !$0.isWhitespace }) else { return nil }
            let end = text.index(after: last)
            let rendered = String(text[first..<end])
            let startOffset = first.utf16Offset(in: text)
            let endOffset = end.utf16Offset(in: text)

            // Resolve XML offsets against the final String's grapheme boundaries after trimming.
            var characterOffsets: [Int: Int] = [:]
            var offset = startOffset
            for (index, character) in rendered.enumerated() {
                characterOffsets[offset] = index
                offset += String(character).utf16.count
            }
            characterOffsets[endOffset] = rendered.count
            let segments = words.compactMap { word -> InlineTimeSegment? in
                guard let charStart = characterOffsets[max(startOffset, word.range.lowerBound)],
                      let charEnd = characterOffsets[min(endOffset, word.range.upperBound)],
                      charStart < charEnd else { return nil }
                return InlineTimeSegment(
                    charStart: charStart,
                    charEnd: charEnd,
                    startTime: word.start,
                    duration: word.end - word.start
                )
            }
            return (rendered, segments)
        }
    }

    private final class Element {
        enum Content {
            case text(String)
            case element(Element)
        }

        let name: String
        let attributes: [String: String]
        var content: [Content] = []

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        var children: [Element] {
            content.compactMap {
                guard case let .element(child) = $0 else { return nil }
                return child
            }
        }

        var role: String? { attributes["ttm:role"] }

        func text(excludingBackground: Bool = false) -> String {
            content.map {
                switch $0 {
                case let .text(text): return text
                case let .element(child):
                    if excludingBackground, child.role == "x-bg" { return "" }
                    return child.text(excludingBackground: excludingBackground)
                }
            }.joined()
        }

        func descendants(named name: String) -> [Element] {
            children.flatMap { $0.name == name ? [$0] : $0.descendants(named: name) }
        }
    }

    private final class XMLReader: NSObject, XMLParserDelegate {
        private var stack: [Element] = []
        private var pendingText = ""
        private(set) var root: Element?

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            flushText()
            let element = Element(name: elementName, attributes: attributes)
            if let parent = stack.last {
                parent.content.append(.element(element))
            } else {
                root = element
            }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            pendingText += string
        }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            pendingText += String(decoding: data, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            flushText()
            _ = stack.popLast()
        }

        private func flushText() {
            if !pendingText.isEmpty {
                stack.last?.content.append(.text(pendingText))
                pendingText = ""
            }
        }
    }
}
