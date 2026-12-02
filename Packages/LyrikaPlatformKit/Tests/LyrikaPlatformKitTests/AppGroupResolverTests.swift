import Foundation
import XCTest
import LyrikaPlatformKit

final class AppGroupResolverTests: XCTestCase {
    func testConfiguredContainerWinsAndPrivateFallbackDoesNotExposeSharedCache() {
        let directory = URL(fileURLWithPath: "/shared/signed", isDirectory: true)
        let sandbox = URL(fileURLWithPath: "/private/app", isDirectory: true)
        let signed = AppGroupResolver.resolve(
            configuredGroupID: "group.signer.custom", bundleIdentifier: "dev.lyrika.widget",
            isWidget: true, privateDirectory: sandbox
        ) { id in
            XCTAssertEqual(id, "group.signer.custom")
            return directory
        }
        let unsigned = AppGroupResolver.resolve(
            configuredGroupID: "$(LYRIKA_APP_GROUP_ID)", bundleIdentifier: "dev.lyrika.widget",
            isWidget: true, privateDirectory: sandbox
        ) { id in
            XCTAssertEqual(id, "group.dev.lyrika")
            return nil
        }

        XCTAssertEqual(signed.sharedDirectory, directory)
        XCTAssertEqual(signed.resolution, .infoPlist)
        XCTAssertEqual(unsigned.directory, sandbox)
        XCTAssertNil(unsigned.sharedDirectory)
        XCTAssertEqual(unsigned.resolution, .privateSandbox)
    }

    func testResignedAppAndWidgetFindTheSameContainerWithStalePlists() {
        let assignedID = "group.dev.lyrika.Team123"
        let directory = URL(fileURLWithPath: "/shared/Team123", isDirectory: true)
        let app = AppGroupResolver.resolve(
            configuredGroupID: "group.dev.lyrika", bundleIdentifier: "dev.lyrika.Team123",
            isWidget: false, privateDirectory: URL(fileURLWithPath: "/private/app")
        ) { $0 == assignedID ? directory : nil }
        let widget = AppGroupResolver.resolve(
            configuredGroupID: "group.dev.lyrika", bundleIdentifier: "dev.lyrika.widget.Team123",
            isWidget: true, privateDirectory: URL(fileURLWithPath: "/private/widget")
        ) { $0 == assignedID ? directory : nil }

        XCTAssertEqual(app.sharedDirectory, directory)
        XCTAssertEqual(widget.sharedDirectory, directory)
        XCTAssertEqual(app.groupID, assignedID)
        XCTAssertEqual(widget.groupID, assignedID)
        XCTAssertEqual(widget.resolution, .bundleIdentifier)
    }
}
