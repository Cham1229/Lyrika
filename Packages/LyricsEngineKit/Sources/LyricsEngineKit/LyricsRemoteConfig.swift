import Foundation

/// The immutable policy a consumer holds for one lyrics search.
public struct LyricsRemoteConfig: Decodable, Equatable, Sendable {
    public let schemaVersion: Int
    public let configRevision: Int
    public let minAppVersion: String
    public let updatedAt: String
    public let amll: AMLL
    public let providers: [Provider]
    public let orchestration: Orchestration
    public let circuitBreaker: CircuitBreaker
    public let scoring: Scoring
    public let filter: Filter
    public private(set) var singerAliases: [String: SingerAlias]
    public let featureFlags: FeatureFlags

    var customHTTPPolicy: Provider {
        providers.first { $0.id == LyricProviderID.customHTTP.rawValue } ?? Provider(
            id: LyricProviderID.customHTTP.rawValue, enabled: true, priority: 50,
            preferAliasedQuery: false, timeoutMS: CustomHTTPProvider.timeoutMS, maxCandidates: 5
        )
    }

    public struct AMLL: Decodable, Equatable, Sendable {
        public let enabled: Bool
        public let timeoutMS: Int
        public let baseURLs: [URL]
    }

    public struct Provider: Decodable, Equatable, Sendable {
        // Preserve IDs introduced by newer clients. Consumers use only providers they support.
        public let id: String
        public let enabled: Bool
        public let priority: Int
        public let preferAliasedQuery: Bool
        public let timeoutMS: Int
        public let maxCandidates: Int
    }

    public struct Orchestration: Decodable, Equatable, Sendable {
        public let graceWindowMS: Int
        public let hardTimeoutMS: Int
        public let earlyAcceptMinScore: Double
        public let requireWordAndTransForInstantWin: Bool
    }

    public struct CircuitBreaker: Decodable, Equatable, Sendable {
        public let failureThreshold: Int
        public let initialCooldownSeconds: Int
        public let maxCooldownSeconds: Int
    }

    public struct Scoring: Decodable, Equatable, Sendable {
        public let strictMinScore: Double
        public let strictMinTitleScore: Double
        public let fuzzyMinScore: Double
        public let fuzzyMinTitleScore: Double
        public let wordByWordBonus: Double
        public let translationBonus: Double
    }

    public struct Filter: Decodable, Equatable, Sendable {
        public let enabledByDefault: Bool
        /// Expressions with optional JavaScript delimiters and flags removed.
        public let patterns: [String]

        private enum CodingKeys: String, CodingKey {
            case enabledByDefault, patterns
        }

        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            enabledByDefault = try fields.decode(Bool.self, forKey: .enabledByDefault)
            patterns = try fields.decode([String].self, forKey: .patterns).map(Self.normalizedPattern)
        }

        private static func normalizedPattern(_ pattern: String) -> String {
            guard pattern.hasPrefix("/") else { return pattern }
            let expression = pattern.dropFirst()
            guard let closingSlash = expression.lastIndex(of: "/"),
                  expression.suffix(from: expression.index(after: closingSlash))
                    .allSatisfy({ "dgimsuvy".contains($0) }) else {
                return String(expression)
            }

            let body = expression[..<closingSlash]
            let escapes = body.reversed().prefix(while: { $0 == "\\" }).count
            return escapes.isMultiple(of: 2) ? String(body) : String(expression)
        }
    }

    public struct SingerAlias: Decodable, Equatable, Sendable {
        public let canonicalArtist: String
        public let tracks: [String: String]
    }

    public struct FeatureFlags: Decodable, Equatable, Sendable {
        public let enablePlainLyricsFallback: Bool
        public let enableErrorReporting: Bool
    }

    func addingDefaultAliases(_ defaults: [String: SingerAlias]) -> Self {
        var policy = self
        policy.singerAliases = defaults.merging(singerAliases) { _, remote in remote }
        return policy
    }
}
