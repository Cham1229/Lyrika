import CZlib
import Foundation

enum KRCParser {
    private static let signature = Array("krc1".utf8)
    // Matches the public Kugou download format and the KuGouMusicApi decoder.
    private static let kugouKey: [UInt8] = [
        0x40, 0x47, 0x61, 0x77, 0x5E, 0x32, 0x74, 0x47, 0x51, 0x36, 0x31, 0x2D, 0xCE, 0xD2, 0x6E, 0x69,
    ]
    // Compatibility with payloads produced using Lyrika spec 03.
    private static let specKey: [UInt8] = [
        0x40, 0x47, 0x63, 0x10, 0x66, 0x84, 0x95, 0xF3, 0x90, 0xA5, 0x26, 0x67, 0xFE, 0xF2, 0x00, 0x4B,
    ]
    private static let maximumBytes = 1_048_576
    private static let lineHeader = #/\[([0-9]+),([0-9]+)\]/#
    private static let wordMarker = #/<([0-9]+),([0-9]+),[0-9]+>/#
    private static let languageTag = "[language:"

    /// Parses the Base64 content of a KRC download, including its embedded language tracks.
    static func parse(_ encoded: String, filter: LyricsLineFilter) throws -> [LyricsLine] {
        // Bound both the decoded envelope and the space available to inflate().
        guard encoded.utf8.count <= ((maximumBytes + 2) / 3) * 4,
              let data = Data(base64Encoded: encoded), data.count <= maximumBytes,
              data.count > signature.count, data.starts(with: signature) else {
            throw LyricsProviderError.invalidResponse
        }
        let payload = data.dropFirst(signature.count)
        guard let text = inflateText(payload, key: kugouKey) ?? inflateText(payload, key: specKey) else {
            throw LyricsProviderError.invalidResponse
        }
        let rows = text.split(whereSeparator: \.isNewline).map { row in
            row.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
        }
        let languages = parseLanguages(in: rows)
        var cues: [Cue] = []
        var rowIndex = 0
        for row in rows {
            guard let header = row.prefixMatch(of: lineHeader) else { continue }
            let languageRow = rowIndex
            rowIndex += 1
            guard var cue = parseCue(header, in: row) else { continue }
            for layer in languages {
                guard layer.lyricContent.indices.contains(languageRow) else { continue }
                let value = layer.lyricContent[languageRow].joined(separator: layer.type == 0 ? " " : "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, !filter.matches(value) else { continue }
                switch layer.type {
                case 0: cue.romaji = value
                case 1: cue.translations["default"] = value
                default: break
                }
            }
            cues.append(cue)
        }
        guard !cues.isEmpty else { throw LyricsProviderError.invalidResponse }
        return cues.sorted { $0.startTime < $1.startTime }.enumerated().map { index, cue in
            LyricsLine(
                index: index, startTime: cue.startTime, endTime: cue.endTime, text: cue.text,
                inlineSegments: cue.segments, translations: cue.translations, romaji: cue.romaji
            )
        }
    }

    private struct Cue {
        let startTime: TimeInterval
        let endTime: TimeInterval
        let text: String
        let segments: [InlineTimeSegment]
        var translations: [String: String] = [:]
        var romaji: String?
    }

    private static func parseCue(
        _ header: Regex<(Substring, Substring, Substring)>.Match, in row: Substring
    ) -> Cue? {
        guard let start = Int64(header.output.1), let duration = Int64(header.output.2), duration > 0 else { return nil }
        let lineStart = TimeInterval(start) / 1_000
        let content = row[header.range.upperBound...]
        let markers = content.matches(of: wordMarker)
        guard markers.first?.range.lowerBound == content.startIndex else { return nil }

        var text = ""
        var byteCount = 0
        var words: [(end: Int, startTime: TimeInterval?, duration: TimeInterval?)] = []
        for (index, marker) in markers.enumerated() {
            let nextStart = index + 1 < markers.count ? markers[index + 1].range.lowerBound : content.endIndex
            let word = content[marker.range.upperBound..<nextStart]
            byteCount += word.utf8.count
            text.append(contentsOf: word)
            words.append((
                byteCount,
                Int64(marker.output.1).map { (TimeInterval(start) + TimeInterval($0)) / 1_000 },
                Int64(marker.output.2).map { TimeInterval($0) / 1_000 }
            ))
        }
        guard text.contains(where: { !$0.isWhitespace }) else { return nil }

        // Count graphemes once over the assembled string, including clusters that span two tags.
        var characters = text.makeIterator()
        var byteOffset = 0
        var charOffset = 0
        var segments: [InlineTimeSegment] = []
        for word in words {
            let charStart = charOffset
            while byteOffset < word.end, let character = characters.next() {
                byteOffset += character.utf8.count
                charOffset += 1
            }
            if charOffset > charStart, let startTime = word.startTime, let duration = word.duration, duration > 0 {
                segments.append(InlineTimeSegment(
                    charStart: charStart, charEnd: charOffset, startTime: startTime, duration: duration
                ))
            }
        }
        guard !segments.isEmpty else { return nil }
        return Cue(
            startTime: lineStart, endTime: (TimeInterval(start) + TimeInterval(duration)) / 1_000,
            text: text, segments: segments
        )
    }

    private struct Language: Decodable {
        struct Layer: Decodable {
            let type: Int
            let lyricContent: [[String]]
        }
        let content: [Layer]
    }

    private static func parseLanguages(in rows: [Substring]) -> [Language.Layer] {
        guard let row = rows.first(where: { $0.hasPrefix(languageTag) && $0.last == "]" }),
              let data = Data(base64Encoded: String(row.dropFirst(languageTag.count).dropLast())),
              let language = try? JSONDecoder().decode(Language.self, from: data) else { return [] }
        return language.content
    }

    private static func inflateText(_ payload: Data.SubSequence, key: [UInt8]) -> String? {
        var compressed = payload.enumerated().map { index, byte in byte ^ key[index % key.count] }
        var output = Data(count: maximumBytes)
        let size = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int? in
            compressed.withUnsafeMutableBufferPointer { input in
                var stream = z_stream()
                guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
                defer { inflateEnd(&stream) }
                stream.next_in = input.baseAddress
                stream.avail_in = UInt32(input.count)
                stream.next_out = destination.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = UInt32(destination.count)
                guard inflate(&stream, Z_FINISH) == Z_STREAM_END, stream.avail_in == 0 else { return nil }
                return Int(stream.total_out)
            }
        }
        guard let size else { return nil }
        return String(data: output.prefix(size), encoding: .utf8)
    }
}
