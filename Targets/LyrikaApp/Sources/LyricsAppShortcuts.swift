import AppIntents

struct LyricsAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleLiveActivityIntent(action: .open),
                    phrases: ["在\(.applicationName)开启实时歌词"], shortTitle: "开启实时歌词", systemImageName: "waveform")
        AppShortcut(intent: ToggleLiveActivityIntent(action: .close),
                    phrases: ["在\(.applicationName)关闭实时歌词"], shortTitle: "关闭实时歌词", systemImageName: "waveform.slash")
        AppShortcut(intent: ShowFloatingLyricsIntent(action: .open),
                    phrases: ["在\(.applicationName)开启悬浮歌词"], shortTitle: "开启悬浮歌词", systemImageName: "pip.enter")
        AppShortcut(intent: ShowFloatingLyricsIntent(action: .close),
                    phrases: ["在\(.applicationName)关闭悬浮歌词"], shortTitle: "关闭悬浮歌词", systemImageName: "pip.exit")
        AppShortcut(intent: RefreshAppIntent(),
                    phrases: ["在\(.applicationName)刷新歌词"], shortTitle: "刷新歌词", systemImageName: "arrow.clockwise")
        AppShortcut(intent: JustOpenAppIntent(),
                    phrases: ["打开\(.applicationName)"], shortTitle: "打开 Lyrika", systemImageName: "music.note")
    }
}
