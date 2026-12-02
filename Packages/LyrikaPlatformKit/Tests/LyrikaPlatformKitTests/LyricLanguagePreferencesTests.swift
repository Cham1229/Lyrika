import Foundation
import LyrikaPlatformKit
import XCTest

final class LyricLanguagePreferencesTests: XCTestCase {
    func testDisplayOptionsReadExistingLanguageSettingsAtLaunch() throws {
        let name = "lyrika.language-settings-test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = LyrikaSettingsStore(defaults: defaults)
        let initial = settings.lyricLanguagePreferences.displayOptions
        XCTAssertFalse(initial.traditionalChinese)
        XCTAssertTrue(initial.japaneseReadings)
        XCTAssertNil(initial.translationLanguage)

        defaults.set(true, forKey: "lyrika.v1.text.traditionalChinese")
        defaults.set(false, forKey: "lyrika.v1.text.japaneseReadings")
        defaults.set(true, forKey: "lyrika.v1.text.offlineTranslation")
        defaults.set("ja", forKey: "lyrika.v1.text.translationLanguage")
        let saved = LyrikaSettingsStore(defaults: defaults).lyricLanguagePreferences.displayOptions
        XCTAssertTrue(saved.traditionalChinese)
        XCTAssertFalse(saved.japaneseReadings)
        XCTAssertEqual(saved.translationLanguage, "ja")
    }
}
