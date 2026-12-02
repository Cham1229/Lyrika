import Foundation
import XCTest
import LyrikaPlatformKit

final class LyrikaSettingsStoreTests: XCTestCase {
    func testControlsReadAppPublishedValuesFromTheSameSuite() throws {
        let name = "lyrika.control-test.\(UUID())"
        let app = LyrikaSettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        let control = LyrikaSettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        defer { app.defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(control.liveLyricsEnabled)
        XCTAssertFalse(control.floatingLyricsActive)
        app.liveLyricsEnabled = false
        app.floatingLyricsActive = true
        XCTAssertFalse(control.liveLyricsEnabled)
        XCTAssertTrue(control.floatingLyricsActive)
    }

    func testSelectedSourceSurvivesMovingToSharedSettingsAndRestart() throws {
        let sharedName = "lyrika.settings-test.\(UUID())"
        let legacyName = "lyrika.settings-test.\(UUID())"
        let shared = try XCTUnwrap(UserDefaults(suiteName: sharedName))
        let legacy = try XCTUnwrap(UserDefaults(suiteName: legacyName))
        defer {
            shared.removePersistentDomain(forName: sharedName)
            legacy.removePersistentDomain(forName: legacyName)
        }
        legacy.set("spotifyWeb", forKey: "lyrika.v1.playbackSource")

        let app = LyrikaSettingsStore(defaults: shared, legacyDefaults: legacy)
        XCTAssertEqual(app.selectedSource, .spotifyWeb)
        app.selectedSource = .spotifyAppRemote

        let relaunchedApp = LyrikaSettingsStore(defaults: shared, legacyDefaults: legacy)
        XCTAssertEqual(relaunchedApp.selectedSource, .spotifyAppRemote)
    }

    func testTimestampPreferenceMigratesOnceAndCanRemainOff() throws {
        let sharedName = "lyrika.settings-test.\(UUID())"
        let legacyName = "lyrika.settings-test.\(UUID())"
        let shared = try XCTUnwrap(UserDefaults(suiteName: sharedName))
        let legacy = try XCTUnwrap(UserDefaults(suiteName: legacyName))
        defer {
            shared.removePersistentDomain(forName: sharedName)
            legacy.removePersistentDomain(forName: legacyName)
        }
        let timestamp = "lyrika.v1.debugOverlayEnabled"
        legacy.set(true, forKey: timestamp)

        let app = LyrikaSettingsStore(defaults: shared, legacyDefaults: legacy)
        XCTAssertTrue(app.defaults.bool(forKey: timestamp))
        app.defaults.set(false, forKey: timestamp)

        let relaunchedApp = LyrikaSettingsStore(defaults: shared, legacyDefaults: legacy)
        XCTAssertFalse(relaunchedApp.defaults.bool(forKey: timestamp))
    }
}
