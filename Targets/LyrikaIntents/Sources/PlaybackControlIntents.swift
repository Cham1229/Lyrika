import AppIntents
import WidgetKit

enum PlaybackControlKind {
    static let live = "com.lyrika.app.control.liveLyrics"
    static let floating = "com.lyrika.app.control.floatingLyrics"
}

@available(iOS 18.0, *)
struct ControlLiveActivityToggleIntent: SetValueIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "设置实时活动歌词"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "实时活动歌词") var value: Bool

    func perform() async throws -> some IntentResult {
        try await IntentExecution.perform(.liveActivityToggle(value ? .open : .close))
        return .result()
    }
}

@available(iOS 18.0, *)
struct ControlFloatingLyricsToggleIntent: SetValueIntent {
    static let title: LocalizedStringResource = "设置悬浮歌词"
    static let openAppWhenRun = true

    @Parameter(title: "悬浮歌词") var value: Bool

    func perform() async throws -> some IntentResult {
        try await IntentExecution.perform(.floatingLyrics(value ? .open : .close, nil))
        return .result()
    }
}

@available(iOS 18.0, *)
struct MusicActionAppIntent18: LiveActivityIntent {
    static let title: LocalizedStringResource = "控制音乐播放"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "播放操作") var action: ButtonAction

    init() {}
    init(action: ButtonAction) { self.action = action }

    func perform() async throws -> some IntentResult {
        try await IntentExecution.perform(.music(action, fromLiveActivity: true))
        await MainActor.run {
            ControlCenter.shared.reloadControls(ofKind: PlaybackControlKind.live)
        }
        return .result()
    }
}
