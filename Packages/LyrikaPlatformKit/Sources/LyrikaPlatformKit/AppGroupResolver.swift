import Foundation
#if canImport(OSLog)
import OSLog
#endif

public struct AppGroupLocation: Sendable {
    public enum Resolution: String, Sendable {
        case infoPlist, bundleIdentifier, privateSandbox
    }

    public let directory: URL
    public let groupID: String?
    public let resolution: Resolution
    public var sharedDirectory: URL? { groupID == nil ? nil : directory }
}

public enum AppGroupResolver {
    public static let current: AppGroupLocation = {
        let bundle = Bundle.main
        let files = FileManager.default
        let privateDirectory = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let location = resolve(
            configuredGroupID: bundle.object(forInfoDictionaryKey: "LYRIKA_APP_GROUP_ID") as? String,
            bundleIdentifier: bundle.bundleIdentifier,
            isWidget: bundle.bundleURL.pathExtension == "appex",
            privateDirectory: privateDirectory
        ) { id in
            #if os(iOS)
            files.containerURL(forSecurityApplicationGroupIdentifier: id)
            #else
            nil
            #endif
        }
        #if canImport(OSLog)
        let logger = Logger(subsystem: "com.lyrika.app", category: "app-group")
        let bundleID = bundle.bundleIdentifier ?? "unknown"
        if let groupID = location.groupID {
            let container = location.directory.standardizedFileURL.lastPathComponent
            logger.info("event=container_resolved bundle=\(bundleID, privacy: .public) group=\(groupID, privacy: .public) container=\(container, privacy: .public) via=\(location.resolution.rawValue, privacy: .public)")
        } else {
            logger.error("event=container_unavailable bundle=\(bundleID, privacy: .public) via=privateSandbox")
        }
        #endif
        return location
    }()

    public static func resolve(
        configuredGroupID: String?, bundleIdentifier: String?, isWidget: Bool, privateDirectory: URL,
        containerURL: (String) -> URL?
    ) -> AppGroupLocation {
        let configured = configuredGroupID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let configured, configured.hasPrefix("group."), let directory = containerURL(configured) {
            return AppGroupLocation(directory: directory, groupID: configured, resolution: .infoPlist)
        }
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            var parts = bundleIdentifier.split(separator: ".")
            if isWidget {
                // Some signing tools append the team's suffix after ".widget".
                if parts.last == "widget" {
                    parts.removeLast()
                } else if parts.count > 2, parts[parts.count - 2] == "widget" {
                    parts.remove(at: parts.count - 2)
                }
            }
            let derived = "group." + parts.joined(separator: ".")
            if !parts.isEmpty, derived != configured, let directory = containerURL(derived) {
                return AppGroupLocation(directory: directory, groupID: derived, resolution: .bundleIdentifier)
            }
        }
        return AppGroupLocation(directory: privateDirectory, groupID: nil, resolution: .privateSandbox)
    }
}
