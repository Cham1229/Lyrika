import Foundation
import LyrikaPlatformKit
import XCTest

final class AcceptanceLoggerTests: XCTestCase {
    func testExportKeepsNewestRecordsAcrossAppLaunches() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }

        let firstLaunch = AcceptanceLogger(directory: directory, capacity: 3)
        firstLaunch.record("app_launch")
        firstLaunch.record("auth_return", source: .spotifyWeb)
        firstLaunch.record("la_update_submitted", source: .spotifyWeb, detail: ["surface": "liveActivity"])
        _ = try await firstLaunch.export()

        let nextLaunch = AcceptanceLogger(directory: directory, capacity: 3)
        nextLaunch.record("app_launch")
        let exported = try await nextLaunch.export()
        let persisted = try Data(contentsOf: directory.appendingPathComponent("logs/acceptance-events.jsonl"))
        XCTAssertEqual(exported, persisted)
        XCTAssertEqual(exported.last, 10)

        let records = try exported.split(separator: 10).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
        XCTAssertEqual(records.compactMap { $0["event"] as? String }, ["auth_return", "la_update_submitted", "app_launch"])
        XCTAssertEqual(records[0]["platform"] as? String, "spotify")
        XCTAssertEqual(records[0]["mode"] as? String, "web_pkce")
        XCTAssertEqual(records[1]["detail"] as? [String: String], ["surface": "liveActivity"])
        for record in records {
            let wall = try XCTUnwrap(record["tsWall"] as? String)
            XCTAssertNotNil(wall.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$"#, options: .regularExpression))
        }
        let times = try records.map { try XCTUnwrap($0["tsMonoMS"] as? Double) }
        XCTAssertEqual(times, times.sorted())
    }
}
