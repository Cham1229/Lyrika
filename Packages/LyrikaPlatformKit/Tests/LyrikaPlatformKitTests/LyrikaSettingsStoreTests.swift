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
        XCTAssertFalse(control.floatingLyricsRequested)
        app.liveLyricsEnabled = false
        app.floatingLyricsRequested = true
        XCTAssertFalse(control.liveLyricsEnabled)
        XCTAssertTrue(control.floatingLyricsRequested)
    }

    func testWatchAndCarPlaySettingsReadLegacyAppearanceAndPreferTypedValues() throws {
        let name = "lyrika.settings-test.\(UUID())"
        let app = LyrikaSettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        defer { app.defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(app.showsWatchCarPlayBackground)
        XCTAssertFalse(app.carPlayCompatibility)
        XCTAssertFalse(app.carPlayAvoidOverlap)

        var legacy = app.liveActivityAppearance
        legacy.showsSupplementalArtwork = false
        legacy.carPlayCompatibility = true
        legacy.carPlayAvoidOverlap = true
        app.liveActivityAppearance = legacy
        XCTAssertFalse(app.showsWatchCarPlayBackground)
        XCTAssertTrue(app.carPlayCompatibility)
        XCTAssertTrue(app.carPlayAvoidOverlap)

        app.showsWatchCarPlayBackground = true
        app.carPlayCompatibility = false
        app.carPlayAvoidOverlap = false
        let relaunched = LyrikaSettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        XCTAssertEqual(relaunched.defaults.object(forKey: "lyrika.v1.la.watchCarplayBg") as? Bool, true)
        XCTAssertTrue(relaunched.showsWatchCarPlayBackground)
        XCTAssertFalse(relaunched.carPlayCompatibility)
        XCTAssertFalse(relaunched.carPlayAvoidOverlap)
    }

    func testCarPlayDelayOverrideUsesTheExistingPreferenceKeys() throws {
        let name = "lyrika.settings-test.\(UUID())"
        let store = LyrikaSettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        defer { store.defaults.removePersistentDomain(forName: name) }
        XCTAssertNil(store.carPlayDelayOverrideMS)
        store.defaults.set(-800, forKey: "lyrika.v1.full.carPlayDelayMS")
        store.defaults.set(true, forKey: "lyrika.v1.full.carPlayDelayEnabled")
        XCTAssertEqual(store.carPlayDelayOverrideMS, -800)

        store.carPlayDelayEnabled = false
        XCTAssertNil(store.carPlayDelayOverrideMS)
        XCTAssertEqual(store.carPlayDelayMS, -800)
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
