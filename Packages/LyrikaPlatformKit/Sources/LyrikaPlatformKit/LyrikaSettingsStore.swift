import Foundation
import LyricsEngineKit

public struct LyrikaSettingsStore {
    private static let sourceKey = "lyrika.v1.playbackSource"
    private static let widgetPremiumNoticeKey = "lyrika.v1.widget.showNotPremiumToast"
    public static let diagnosticTimestampKey = "lyrika.v1.debugOverlayEnabled"
    public static let skippedAppleMusicOnboardingKey = "lyrika.v1.skippedAppleMusicOnboarding"

    public static var shared: Self? {
        guard let groupID = AppGroupResolver.current.groupID,
              let defaults = UserDefaults(suiteName: groupID) else { return nil }
        return Self(defaults: defaults)
    }

    public static var current: Self { shared ?? Self(defaults: .standard) }

    public let defaults: UserDefaults

    public init(defaults: UserDefaults, legacyDefaults: UserDefaults? = nil) {
        self.defaults = defaults
        if defaults.object(forKey: Self.sourceKey) == nil,
           let saved = legacyDefaults?.string(forKey: Self.sourceKey),
           let source = PlaybackSource(rawValue: saved) {
            selectedSource = source
        }
        for key in [Self.diagnosticTimestampKey, Self.skippedAppleMusicOnboardingKey]
            where defaults.object(forKey: key) == nil {
            if let value = legacyDefaults?.object(forKey: key) as? Bool {
                defaults.set(value, forKey: key)
            }
        }
    }

    public var selectedSource: PlaybackSource {
        get { defaults.string(forKey: Self.sourceKey).flatMap(PlaybackSource.init(rawValue:)) ?? .appleMusic }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.sourceKey) }
    }

    public var showsWidgetPremiumNotice: Bool {
        get { defaults.bool(forKey: Self.widgetPremiumNoticeKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.widgetPremiumNoticeKey) }
    }
}
