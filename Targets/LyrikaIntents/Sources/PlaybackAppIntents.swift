import AppIntents
import Foundation

enum ButtonAction: String, AppEnum {
    case prev, playPause, next, refresh

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "播放操作"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .prev: "上一首", .playPause: "播放或暂停", .next: "下一首", .refresh: "刷新"
    ]
}

enum ActionType: String, AppEnum {
    case open, close, toggle

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "开启或关闭"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .open: "开启", .close: "关闭", .toggle: "切换"
    ]
}

enum OpenPlayerType: String, AppEnum {
    case none, appleMusic, spotify

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "回跳音乐 App"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .none: "不回跳", .appleMusic: "Apple Music", .spotify: "Spotify"
    ]
}

struct WidgetRefreshAppIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "刷新歌词小组件"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "刷新标识") var random: Int?

    init() {}
    init(random: Int? = nil) { self.random = random }

    func perform() async throws -> some IntentResult {
        try await IntentExecution.perform(.widgetRefresh)
        return .result()
    }
}

struct RefreshAppIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "刷新实时歌词"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "刷新标识") var random: Int?
    @Parameter(title: "显示实时活动") var show: Bool?
    @Parameter(title: "重新启动实时活动") var forceRestart: Bool?

    init() {}
    init(random: Int? = nil, show: Bool? = nil, forceRestart: Bool? = nil) {
        self.random = random
        self.show = show
        self.forceRestart = forceRestart
    }

    func perform() async throws -> some IntentResult {
        try await IntentExecution.perform(.liveActivityRefresh(show: show, forceRestart: forceRestart))
        return .result()
    }
}

struct MusicActionAppIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "控制音乐播放"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "播放操作") var action: ButtonAction
    @Parameter(title: "从实时活动执行") var fromLiveActivity: Bool?

    init() {}
    init(action: ButtonAction, fromLiveActivity: Bool? = nil) {
        self.action = action
        self.fromLiveActivity = fromLiveActivity
    }

    func perform() async throws -> some IntentResult {
        try await IntentExecution.perform(.music(action, fromLiveActivity: fromLiveActivity == true))
        return .result()
    }
}

struct ToggleLiveActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "切换实时歌词"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "实时活动操作") var action: ActionType

    init() {}
    init(action: ActionType) { self.action = action }

    func perform() async throws -> some IntentResult {
        try await IntentExecution.perform(.liveActivityToggle(action))
        return .result()
    }
}

struct ShowFloatingLyricsIntent: AppIntent {
    static let title: LocalizedStringResource = "切换悬浮歌词"
    static let openAppWhenRun = true

    @Parameter(title: "悬浮歌词操作") var action: ActionType
    @Parameter(title: "回跳音乐 App", default: OpenPlayerType.none) var musicApp: OpenPlayerType

    init() {}
    init(action: ActionType, musicApp: OpenPlayerType = .none) {
        self.action = action
        self.musicApp = musicApp
    }

    func perform() async throws -> some IntentResult {
        try await IntentExecution.perform(.floatingLyrics(action, musicApp))
        return .result()
    }
}

struct HadShowFloatingLyricsIntent: AppIntent {
    static let title: LocalizedStringResource = "检查悬浮歌词是否开启"
    static let openAppWhenRun = false

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let isActive = try await IntentExecution.floatingLyricsIsActive()
        return .result(value: isActive)
    }
}

#if !LYRIKA_WIDGET_EXTENSION
// Keep this state query in the app process while Shortcuts stays onscreen.
extension HadShowFloatingLyricsIntent: ForegroundContinuableIntent {}
#endif

struct JustOpenAppIntent: AppIntent {
    static let title: LocalizedStringResource = "打开 Lyrika"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        try await IntentExecution.perform(.openApp)
        return .result()
    }
}

enum IntentCommand: Sendable {
    case widgetRefresh
    case liveActivityRefresh(show: Bool?, forceRestart: Bool?)
    case music(ButtonAction, fromLiveActivity: Bool)
    case liveActivityToggle(ActionType)
    case floatingLyrics(ActionType, OpenPlayerType?)
    case openApp
}

enum IntentExecution {
    @MainActor
    static func perform(_ command: IntentCommand) async throws {
        #if LYRIKA_WIDGET_EXTENSION
        throw PlaybackIntentError.requiresApp
        #else
        try await LyrikaRuntime.shared.state.performIntent(command)
        #endif
    }

    @MainActor
    static func floatingLyricsIsActive() async throws -> Bool {
        #if LYRIKA_WIDGET_EXTENSION
        throw PlaybackIntentError.requiresApp
        #else
        try await LyrikaRuntime.shared.state.floatingLyricsIsActive()
        #endif
    }
}

enum PlaybackIntentError: LocalizedError {
    case requiresApp, unavailableLiveActivity, unavailableFloatingLyrics, unavailablePlayback, lyricsRefreshIncomplete

    var errorDescription: String? {
        switch self {
        case .requiresApp: String(localized: "请在 Lyrika 主 App 中执行此操作。")
        case .unavailableLiveActivity: String(localized: "实时歌词服务暂不可用。")
        case .unavailableFloatingLyrics: String(localized: "悬浮歌词服务暂不可用。")
        case .unavailablePlayback: String(localized: "当前音源无法执行播放操作。")
        case .lyricsRefreshIncomplete: String(localized: "当前歌曲的歌词尚未同步完成，请稍后刷新。")
        }
    }
}
