import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyricsEngineKit
import XCTest

final class RemoteConfigTests: XCTestCase {
    func testFirstOfflineStartReadsThePackagedPolicy() throws {
        let repository = try ConfigRepository(appVersion: "0.1.0")

        let policy = repository.snapshot()

        XCTAssertEqual(policy.schemaVersion, 1)
        XCTAssertEqual(policy.providers.map(\.id), ["netease", "qq_music", "kugou", "lrclib"])
        XCTAssertEqual(policy.providers.map(\.priority), [10, 20, 30, 40])
        XCTAssertEqual(policy.amll.timeoutMS, 1_200)
        XCTAssertEqual(policy.orchestration.hardTimeoutMS, 2_500)
        XCTAssertEqual(policy.scoring.strictMinScore, 0.85)
        XCTAssertEqual(policy.filter.patterns.count, 4)
        XCTAssertEqual(policy.singerAliases["Jay Chou"]?.tracks["Sunny Day"], "晴天")
    }

    func testSuccessfulRefreshIsVisibleToTheNextReadAndAfterRestart() async throws {
        let directory = try temporaryDirectory()
        let repository = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
        let readerOnly = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
        try await refresh(repository, with: fixtureData())
        let inFlightPolicy = readerOnly.snapshot()
        var candidate = try fixtureObject()
        candidate["configRevision"] = 3
        var providers = try XCTUnwrap(candidate["providers"] as? [[String: Any]])
        providers[0]["priority"] = 5
        candidate["providers"] = providers
        let remote = try JSONSerialization.data(withJSONObject: candidate)
        let endpoint = self.endpoint
        let refresher = ConfigRefresher(repository: repository) { request in
            XCTAssertEqual(request.url, endpoint)
            XCTAssertEqual(request.httpMethod, "GET")
            return (remote, try Self.response(url: endpoint))
        }

        try await refresher.refresh(from: endpoint)

        XCTAssertEqual(inFlightPolicy.providers.first?.priority, 90)
        XCTAssertEqual(readerOnly.snapshot().providers.first?.priority, 5)
        let restarted = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
        XCTAssertEqual(restarted.snapshot(), readerOnly.snapshot())
    }

    func testInvalidPolicyLeavesTheLastPublishedPolicyIntact() async throws {
        let directory = try temporaryDirectory()
        let repository = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
        try await refresh(repository, with: fixtureData())
        let validPolicy = repository.snapshot()
        XCTAssertEqual(validPolicy.configRevision, 2)

        let providers = try XCTUnwrap(try fixtureObject()["providers"] as? [[String: Any]])
        let invalidValues: [(group: String?, field: String, value: Any)] = [
            (nil, "schemaVersion", 2),
            (nil, "amll", NSNull()),
            (nil, "minAppVersion", "0.2.0"),
            (nil, "minAppVersion", "0.x.0"),
            (nil, "providers", []),
            (nil, "providers", providers.map { $0.merging(["enabled": false]) { _, new in new } }),
            (nil, "providers", providers.map { $0.merging(["id": "future_provider"]) { _, new in new } }),
            ("orchestration", "hardTimeoutMS", 799),
            ("orchestration", "hardTimeoutMS", 10_001),
            ("orchestration", "graceWindowMS", -1),
            ("orchestration", "graceWindowMS", 2_001),
            ("circuitBreaker", "failureThreshold", 0),
            ("circuitBreaker", "failureThreshold", 21),
            ("circuitBreaker", "initialCooldownSeconds", 29),
            ("circuitBreaker", "initialCooldownSeconds", 3_601),
            ("scoring", "strictMinScore", 0.60),
            ("scoring", "strictMinScore", 1.01),
            ("scoring", "strictMinTitleScore", -0.01),
            ("scoring", "fuzzyMinScore", -0.01),
            ("scoring", "fuzzyMinTitleScore", 1.01),
            ("scoring", "wordByWordBonus", 1.01),
            ("scoring", "translationBonus", -0.01),
            ("filter", "patterns", ["^Credit:", "/*"]),
        ]
        for (group, field, value) in invalidValues {
            var candidate = try fixtureObject()
            candidate["configRevision"] = 3
            if let group {
                var fields = try XCTUnwrap(candidate[group] as? [String: Any])
                fields[field] = value
                candidate[group] = fields
            } else {
                candidate[field] = value
            }
            await assertRejected(repository, data: try JSONSerialization.data(withJSONObject: candidate),
                                 message: "\(group ?? "root").\(field) = \(value)")
            XCTAssertEqual(repository.snapshot(), validPolicy)
        }
    }

    func testCompatibleAdditionsAndAliasUpdatesAreVisibleToConsumers() async throws {
        let repository = try ConfigRepository(appVersion: "1.10.0", appGroupDirectory: temporaryDirectory())
        var candidate = try fixtureObject()
        candidate["minAppVersion"] = "1.2.0"
        candidate["optionalV1Metadata"] = ["schemaNote": "Ignored by older clients"]
        var providers = try XCTUnwrap(candidate["providers"] as? [[String: Any]])
        providers[0]["optionalV1ProviderField"] = true
        providers.append(providers[1].merging(["id": "future_provider"]) { _, new in new })
        candidate["providers"] = providers
        candidate["filter"] = ["enabledByDefault": true, "patterns": ["/^Credit:", "/^Producer:/gi", #"/^site\/"#]]
        candidate["singerAliases"] = [
            "Example Artist": ["canonicalArtist": "示例歌手", "tracks": ["Example": "示例"]],
        ]

        try await refresh(repository, with: JSONSerialization.data(withJSONObject: candidate))

        let policy = repository.snapshot()
        XCTAssertEqual(policy.configRevision, 2)
        XCTAssertEqual(policy.providers.last?.id, "future_provider")
        XCTAssertEqual(policy.filter.patterns, ["^Credit:", "^Producer:", #"^site\/"#])
        XCTAssertEqual(policy.singerAliases["Example Artist"]?.tracks["Example"], "示例")
        XCTAssertEqual(policy.singerAliases["Jay Chou"]?.tracks["Sunny Day"], "晴天")
    }

    func testMissingCorruptAndIncompatibleCachesFallBackForBothReaders() throws {
        let directory = try temporaryDirectory()
        let repository = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
        let readerOnly = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
        let bundled = try ConfigRepository(appVersion: "0.1.0").snapshot()
        let configDirectory = directory.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let cache = configDirectory.appendingPathComponent("remote-config-v1.json")

        XCTAssertEqual(repository.snapshot(), bundled)
        XCTAssertEqual(readerOnly.snapshot(), bundled)

        var incompatibleVersion = try fixtureObject()
        incompatibleVersion["minAppVersion"] = "0.2.0"
        var incompatibleSchema = try fixtureObject()
        incompatibleSchema["schemaVersion"] = 2
        let invalidCaches = [
            Data("{".utf8),
            try JSONSerialization.data(withJSONObject: incompatibleVersion),
            try JSONSerialization.data(withJSONObject: incompatibleSchema),
        ]
        for invalidCache in invalidCaches {
            try invalidCache.write(to: cache)
            XCTAssertEqual(repository.snapshot(), bundled)
            XCTAssertEqual(readerOnly.snapshot(), bundled)
        }
    }

    func testTransportFailureAndNon200LeaveTheLastPublishedPolicyIntact() async throws {
        let directory = try temporaryDirectory()
        let repository = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
        let readerOnly = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
        try await refresh(repository, with: fixtureData())
        let validPolicy = readerOnly.snapshot()
        XCTAssertEqual(validPolicy.providers.first?.priority, 90)

        let endpoint = self.endpoint
        for code in [URLError.Code.timedOut, .notConnectedToInternet] {
            let refresher = ConfigRefresher(repository: repository) { _ in throw URLError(code) }
            do {
                try await refresher.refresh(from: endpoint)
                XCTFail("Expected transport failure for \(code)")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, code)
            }
            XCTAssertEqual(readerOnly.snapshot(), validPolicy)
        }
        var candidate = try fixtureObject()
        candidate["configRevision"] = 3
        let remote = try JSONSerialization.data(withJSONObject: candidate)
        await assertRejected(repository, data: remote, status: 503, message: "HTTP 503")
        XCTAssertEqual(readerOnly.snapshot(), validPolicy)
        let restarted = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: directory)
        XCTAssertEqual(restarted.snapshot(), validPolicy)
    }

    func testRefreshRejectsCleartextEndpointsAndResponses() async throws {
        let repository = try ConfigRepository(appVersion: "0.1.0", appGroupDirectory: temporaryDirectory())
        let cleartext = try XCTUnwrap(URL(string: "http://example.test/lyrics-config.v1.json"))
        let remote = try fixtureData()
        let refresher = ConfigRefresher(repository: repository) { request in
            XCTAssertEqual(request.url?.scheme, "https")
            return (remote, try Self.response(url: cleartext))
        }

        for url in [cleartext, endpoint] {
            do {
                try await refresher.refresh(from: url)
                XCTFail("Expected cleartext request or response to be rejected")
            } catch {
                XCTAssertEqual(error as? ConfigRefresher.RefreshError, .insecureURL)
            }
            XCTAssertEqual(repository.snapshot().configRevision, 1)
        }
    }

    private let endpoint = URL(string: "https://example.test/lyrics-config.v1.json")!

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func fixtureData() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "remote-policy", withExtension: "json"))
        return try Data(contentsOf: url)
    }

    private func fixtureObject() throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: fixtureData()) as? [String: Any])
    }

    private func refresh(_ repository: ConfigRepository, with data: Data, status: Int = 200) async throws {
        let endpoint = self.endpoint
        let refresher = ConfigRefresher(repository: repository) { _ in
            (data, try Self.response(url: endpoint, status: status))
        }
        try await refresher.refresh(from: endpoint)
    }

    private func assertRejected(
        _ repository: ConfigRepository,
        data: Data,
        status: Int = 200,
        message: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await refresh(repository, with: data, status: status)
            XCTFail("Expected rejection for \(message)", file: file, line: line)
        } catch {
            // The public refresh failed. Callers also check that the last policy remains visible.
        }
    }

    private static func response(url: URL, status: Int = 200) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    }
}
