import LyrikaPlatformKit
import SwiftUI

enum FloatingLyricsStyle: String, CaseIterable, Identifiable {
    case strip1, strip2, wide2

    var id: Self { self }

    var title: String {
        switch self {
        case .strip1: String(localized: "长条形 1")
        case .strip2: String(localized: "长条形 2")
        case .wide2: String(localized: "宽双行条")
        }
    }

    var resource: String {
        switch self {
        case .strip1: "pip_strip_1"
        case .strip2: "pip_strip_2"
        case .wide2: "pip_wide_2"
        }
    }

    var size: CGSize {
        switch self {
        case .strip1: CGSize(width: 352, height: 40)
        case .strip2: CGSize(width: 412, height: 62)
        case .wide2: CGSize(width: 412, height: 70)
        }
    }
}

enum FloatingLyricsFontSize: String, CaseIterable, Identifiable {
    case small, standard, large

    var id: Self { self }

    var title: String {
        switch self {
        case .small: String(localized: "小")
        case .standard: String(localized: "标准")
        case .large: String(localized: "大")
        }
    }

    var points: CGFloat {
        switch self {
        case .small: 14
        case .standard: 17
        case .large: 21
        }
    }
}

struct FloatingLyricsPreferences: Equatable {
    static let enabledKey = "lyrika.v1.pip.enabled"
    private static let prefix = "lyrika.v1.pip."

    var style: FloatingLyricsStyle
    var lineCount: Int
    var landscape: Bool
    var portrait: Bool
    var fontSize: FloatingLyricsFontSize
    var showTrans: Bool
    var useArtworkColor: Bool
    var autoHideOnPause: Bool
    var jumpBackApp: FloatingLyricsMusicApp

    static var store: UserDefaults {
        LyrikaSettingsStore.current.defaults
    }

    init(store: UserDefaults) {
        func bool(_ key: String, fallback: Bool) -> Bool {
            store.object(forKey: Self.prefix + key) as? Bool ?? fallback
        }

        let prefix = Self.prefix
        style = store.string(forKey: prefix + "style").flatMap(FloatingLyricsStyle.init(rawValue:)) ?? .strip2
        lineCount = store.integer(forKey: prefix + "lineCount") == 1 ? 1 : 2
        landscape = bool("landscape", fallback: true)
        portrait = bool("portrait", fallback: true)
        fontSize = store.string(forKey: prefix + "fontSize").flatMap(FloatingLyricsFontSize.init(rawValue:)) ?? .standard
        showTrans = bool("showTrans", fallback: true)
        useArtworkColor = bool("useArtworkColor", fallback: false)
        autoHideOnPause = bool("autoHideOnPause", fallback: true)
        jumpBackApp = store.string(forKey: prefix + "jumpBackApp").flatMap(FloatingLyricsMusicApp.init(rawValue:)) ?? .none
    }

    func save(to store: UserDefaults) {
        let prefix = Self.prefix
        store.set(style.rawValue, forKey: prefix + "style")
        store.set(lineCount, forKey: prefix + "lineCount")
        store.set(landscape, forKey: prefix + "landscape")
        store.set(portrait, forKey: prefix + "portrait")
        store.set(fontSize.rawValue, forKey: prefix + "fontSize")
        store.set(showTrans, forKey: prefix + "showTrans")
        store.set(useArtworkColor, forKey: prefix + "useArtworkColor")
        store.set(autoHideOnPause, forKey: prefix + "autoHideOnPause")
        store.set(jumpBackApp.rawValue, forKey: prefix + "jumpBackApp")
    }
}

struct FloatingLyricsPiPToggle: View {
    let manager: FloatingLyricsPiPManager

    var body: some View {
        Toggle("悬浮歌词", isOn: Binding(
            get: { manager.isRequested },
            set: { if $0 { manager.start() } else { manager.stop() } }
        ))
        .disabled(!manager.isSupported)
        .accessibilityHint(manager.statusMessage ?? "")
    }
}

struct FloatingLyricsPiPSettingsView: View {
    @Bindable var manager: FloatingLyricsPiPManager

    var body: some View {
        Form {
            Section {
                FloatingLyricsPiPToggle(manager: manager)
                if let status = manager.statusMessage {
                    Text(status).foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("窗口样式", selection: $manager.preferences.style) {
                    ForEach(FloatingLyricsStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .disabled(manager.isRequested || manager.isActive)
                Picker("显示行数", selection: $manager.preferences.lineCount) {
                    Text("1 行").tag(1)
                    Text("2 行").tag(2)
                }
                .disabled(manager.preferences.style == .strip1)
                Picker("字号", selection: $manager.preferences.fontSize) {
                    ForEach(FloatingLyricsFontSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                Toggle("显示译文", isOn: $manager.preferences.showTrans)
                    .disabled(manager.preferences.style == .strip1 || manager.preferences.lineCount == 1)
                Toggle("使用封面颜色", isOn: $manager.preferences.useArtworkColor)
            } header: {
                Text("样式")
            } footer: {
                if manager.isRequested || manager.isActive {
                    Text("关闭悬浮歌词后可更改窗口样式。")
                }
            }
            Section("显示") {
                Toggle("横屏显示", isOn: $manager.preferences.landscape)
                Toggle("竖屏显示", isOn: $manager.preferences.portrait)
                Toggle("音乐暂停时隐藏", isOn: $manager.preferences.autoHideOnPause)
                Picker("开启后返回", selection: $manager.preferences.jumpBackApp) {
                    Text("无").tag(FloatingLyricsMusicApp.none)
                    Text("Apple Music").tag(FloatingLyricsMusicApp.appleMusic)
                    Text("Spotify").tag(FloatingLyricsMusicApp.spotify)
                }
            }
        }
        .navigationTitle("悬浮歌词")
    }
}
