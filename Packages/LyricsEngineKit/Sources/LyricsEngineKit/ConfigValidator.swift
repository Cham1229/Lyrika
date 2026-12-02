import Foundation

public enum ConfigValidationError: Error, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case invalidVersion(String)
    case requiresAppVersion(String)
    case noEnabledKnownProvider
    case invalidThresholdRange(String)
    case invalidRegexPattern(String)
}

struct ConfigValidator: Sendable {
    private static let knownProviderIDs: Set<String> = [
        "local_file", "amll_ttml", "netease", "qq_music", "kugou", "lrclib", "custom_http",
    ]

    private let appVersion: [Int]

    init(appVersion: String) throws {
        self.appVersion = try Self.versionComponents(appVersion)
    }

    func decode(_ data: Data, bundled: Bool = false) throws -> LyricsRemoteConfig {
        let policy = try JSONDecoder().decode(LyricsRemoteConfig.self, from: data)
        guard policy.schemaVersion == 1 else {
            throw ConfigValidationError.unsupportedSchemaVersion(policy.schemaVersion)
        }
        let minimumVersion = try Self.versionComponents(policy.minAppVersion)
        if !bundled && appVersion.lexicographicallyPrecedes(minimumVersion) {
            throw ConfigValidationError.requiresAppVersion(policy.minAppVersion)
        }
        guard policy.providers.contains(where: { $0.enabled && Self.knownProviderIDs.contains($0.id) }) else {
            throw ConfigValidationError.noEnabledKnownProvider
        }

        try require(policy.orchestration.hardTimeoutMS, within: 800...10_000, field: "orchestration.hardTimeoutMS")
        try require(policy.orchestration.graceWindowMS, within: 0...2_000, field: "orchestration.graceWindowMS")
        try require(policy.circuitBreaker.failureThreshold, within: 1...20, field: "circuitBreaker.failureThreshold")
        try require(policy.circuitBreaker.initialCooldownSeconds, within: 30...3_600, field: "circuitBreaker.initialCooldownSeconds")

        let scoring = policy.scoring
        let scoringFields = [
            ("strictMinScore", scoring.strictMinScore),
            ("strictMinTitleScore", scoring.strictMinTitleScore),
            ("fuzzyMinScore", scoring.fuzzyMinScore),
            ("fuzzyMinTitleScore", scoring.fuzzyMinTitleScore),
            ("wordByWordBonus", scoring.wordByWordBonus),
            ("translationBonus", scoring.translationBonus),
        ]
        for (field, value) in scoringFields {
            try require(value, within: 0.0...1.0, field: "scoring.\(field)")
        }
        guard scoring.strictMinScore >= scoring.fuzzyMinScore else {
            throw ConfigValidationError.invalidThresholdRange("scoring.strictMinScore")
        }

        for pattern in policy.filter.patterns {
            do {
                _ = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            } catch {
                throw ConfigValidationError.invalidRegexPattern(pattern)
            }
        }
        return policy
    }

    private func require<T: Comparable>(_ value: T, within range: ClosedRange<T>, field: String) throws {
        guard range.contains(value) else {
            throw ConfigValidationError.invalidThresholdRange(field)
        }
    }

    private static func versionComponents(_ version: String) throws -> [Int] {
        guard !version.isEmpty else { throw ConfigValidationError.invalidVersion(version) }
        var components = try version.split(separator: ".", omittingEmptySubsequences: false).map { part in
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(part) else {
                throw ConfigValidationError.invalidVersion(version)
            }
            return number
        }
        // Trailing zero components do not change the version: 1.2 and 1.2.0 compare equally.
        while components.last == 0 {
            components.removeLast()
        }
        return components
    }
}
