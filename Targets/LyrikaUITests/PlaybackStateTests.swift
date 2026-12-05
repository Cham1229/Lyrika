import XCTest

final class PlaybackStateTests: XCTestCase {
    @MainActor
    func testPlaybackStatusAndMiniPlayerUseTheSelectedAppLanguage() {
        let app = XCUIApplication()
        app.launchArguments = ["--playback-state-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let status = app.descendants(matching: .any).matching(identifier: "home-playback-status")
            .matching(NSPredicate(format: "label CONTAINS %@", "Syncing playback status")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))

        let reportIdle = app.buttons["report-idle-playback"]
        XCTAssertTrue(reportIdle.waitForExistence(timeout: 5))
        reportIdle.tap()
        let miniPlayer = app.buttons.matching(identifier: "open-fullscreen-lyrics")
            .matching(NSPredicate(format: "label CONTAINS %@", "Nothing playing")).firstMatch
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
    }

    @MainActor
    func testColdPlaybackStateSurvivesFullscreenUntilFirstPlayerSample() {
        let app = XCUIApplication()
        app.launchArguments = ["--playback-state-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()

        let homeStatus = app.descendants(matching: .any).matching(identifier: "home-playback-status")
        let waitingStatus = homeStatus
            .matching(NSPredicate(format: "label CONTAINS %@", "正在同步播放状态")).firstMatch
        XCTAssertTrue(waitingStatus.waitForExistence(timeout: 5))

        app.buttons["open-fullscreen-lyrics"].tap()
        let close = app.buttons["关闭全屏歌词"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let fullscreenStatus = app.staticTexts["fullscreen-playback-status"]
        XCTAssertTrue(fullscreenStatus.waitForExistence(timeout: 5))
        XCTAssertTrue(fullscreenStatus.label.contains("正在同步播放状态"))
        close.tap()

        let reportIdle = app.buttons["report-idle-playback"]
        XCTAssertTrue(reportIdle.waitForExistence(timeout: 5))
        reportIdle.tap()
        let idleStatus = homeStatus
            .matching(NSPredicate(format: "label CONTAINS %@", "未在播放")).firstMatch
        XCTAssertTrue(idleStatus.waitForExistence(timeout: 5))
        XCTAssertFalse(waitingStatus.exists)
    }
}
