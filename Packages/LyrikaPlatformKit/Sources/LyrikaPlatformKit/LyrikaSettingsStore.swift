import Foundation
import LyricsEngineKit

public struct LyrikaSettingsStore {
    public static let liveLyricsEnabledKey = "lyrika.v1.la.enabled"
    public static let carPlayDelayEnabledKey = "lyrika.v1.full.carPlayDelayEnabled"
    public static let carPlayDelayMSKey = "lyrika.v1.full.carPlayDelayMS"
    private static let floatingLyricsRequestedKey = "lyrika.v1.pip.controlIsRequested"
    private static let liveActivityAppearanceKey = "lyrika.v1.la.appearance"
    private static let watchCarPlayBackgroundKey = "lyrika.v1.la.watchCarplayBg"
    private static let carPlayCompatibilityKey = "lyrika.v1.la.carPlayCompatibility"
    private static let carPlayAvoidOverlapKey = "lyrika.v1.la.carPlayAvoidOverlap"
    private static let sourceKey = "lyrika.v1.playbackSource"
    private static let widgetPremiumNoticeKey = "lyrika.v1.widget.showNotPremiumToast"
    private static let remoteLyricsPolicyURLKey = "lyrika.v1.lyrics.policyURL"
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

    public var remoteLyricsPolicyURL: String? {
        get { defaults.string(forKey: Self.remoteLyricsPolicyURLKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.remoteLyricsPolicyURLKey) }
    }

    public var liveLyricsEnabled: Bool {
        get { defaults.object(forKey: Self.liveLyricsEnabledKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.liveLyricsEnabledKey) }
    }

    public var floatingLyricsRequested: Bool {
        get { defaults.bool(forKey: Self.floatingLyricsRequestedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.floatingLyricsRequestedKey) }
    }

    public var liveActivityAppearance: LyricsActivityAppearance {
        get {
            defaults.data(forKey: Self.liveActivityAppearanceKey)
                .flatMap { try? JSONDecoder().decode(LyricsActivityAppearance.self, from: $0) } ?? .init()
        }
        nonmutating set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.liveActivityAppearanceKey) }
    }

    public var showsWatchCarPlayBackground: Bool {
        get {
            defaults.object(forKey: Self.watchCarPlayBackgroundKey) as? Bool
                ?? liveActivityAppearance.showsSupplementalArtwork ?? true
        }
        nonmutating set { defaults.set(newValue, forKey: Self.watchCarPlayBackgroundKey) }
    }

    public var carPlayCompatibility: Bool {
        get {
            defaults.object(forKey: Self.carPlayCompatibilityKey) as? Bool
                ?? liveActivityAppearance.carPlayCompatibility ?? false
        }
        nonmutating set { defaults.set(newValue, forKey: Self.carPlayCompatibilityKey) }
    }

    public var carPlayAvoidOverlap: Bool {
        get {
            defaults.object(forKey: Self.carPlayAvoidOverlapKey) as? Bool
                ?? liveActivityAppearance.carPlayAvoidOverlap ?? false
        }
        nonmutating set { defaults.set(newValue, forKey: Self.carPlayAvoidOverlapKey) }
    }

    public var carPlayDelayEnabled: Bool {
        get { defaults.bool(forKey: Self.carPlayDelayEnabledKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.carPlayDelayEnabledKey) }
    }

    public var carPlayDelayMS: Int {
        get { defaults.integer(forKey: Self.carPlayDelayMSKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.carPlayDelayMSKey) }
    }

    public var carPlayDelayOverrideMS: Int? {
        carPlayDelayEnabled ? carPlayDelayMS : nil
    }
}
