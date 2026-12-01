import Foundation

struct LyricsLineFilter {
    private let patterns: [NSRegularExpression]

    init(policy: LyricsRemoteConfig.Filter) {
        patterns = policy.enabledByDefault ? policy.patterns.compactMap {
            try? NSRegularExpression(pattern: $0, options: .caseInsensitive)
        } : []
    }

    func matches(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    func markCredits(in lines: [LyricsLine]) -> [LyricsLine] {
        let marked = lines.map { line in
            var line = line
            line.isFilteredOut = line.isFilteredOut || matches(line.text)
            return line
        }
        return marked.contains { !$0.isFilteredOut && $0.text.contains { !$0.isWhitespace } } ? marked : lines
    }
}
