import Foundation
import LyrikaPlatformKit
import XCTest

final class LyrikaURLRouteTests: XCTestCase {
    func testSystemLinksResolveWithoutTreatingCallbacksAsNavigation() throws {
        let routes: [(String, LyrikaURLRoute?)] = [
            ("lyrika://fullscreen", .fullscreen),
            ("lyrika://player/reconnect?source=apple_music", .reconnect(.appleMusic)),
            ("lyrika://player/reconnect?source=spotify", .reconnect(.spotify)),
            ("lyrika://lyrics/search", .lyricsSearch),
            ("lyrika://settings/source?platform=spotify", .spotifySettings),
            ("lyrika-spotify-sdk://callback#error=cancelled", .spotifySDKCallback),
            ("lyrika-spotify-sdk://callback/#access_token=test", .spotifySDKCallback),
            ("lyrika-spotify-sdk://callback/other#access_token=test", nil),
            ("lyrika-spotify-web://callback?code=test&state=test", .spotifyWebCallback),
            ("file:///lyrics.lrc", .file),
            ("lyrika://player/reconnect?source=spotify&source=apple_music", nil),
            ("lyrika://player/reconnect", nil),
            ("lyrika://settings/source?platform=apple_music", nil),
            ("lyrika://fullscreen/other", nil),
            ("https://fullscreen", nil),
        ]
        for (value, route) in routes {
            XCTAssertEqual(LyrikaURLRoute(url: try XCTUnwrap(URL(string: value))), route, value)
        }
    }
}
