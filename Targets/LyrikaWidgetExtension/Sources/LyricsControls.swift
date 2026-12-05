import LyrikaPlatformKit
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct LiveLyricsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: PlaybackControlKind.live, provider: LyricsControlValue(live: true)) { enabled in
            ControlWidgetToggle("实时活动歌词", isOn: enabled, action: ControlLiveActivityToggleIntent()) { enabled in
                Label(enabled ? "已开启" : "已关闭", systemImage: "waveform")
            }
        }
        .displayName("实时活动歌词")
        .description("在锁屏和灵动岛显示歌词。")
    }
}

@available(iOS 18.0, *)
struct FloatingLyricsControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: PlaybackControlKind.floating, provider: LyricsControlValue(live: false)) { enabled in
            ControlWidgetToggle("悬浮歌词", isOn: enabled, action: ControlFloatingLyricsToggleIntent()) { enabled in
                Label(enabled ? "已开启" : "已关闭", systemImage: "pip")
            }
        }
        .displayName("悬浮歌词")
        .description("通过画中画显示歌词。")
    }
}

@available(iOS 18.0, *)
private struct LyricsControlValue: ControlValueProvider {
    let live: Bool
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        guard let settings = LyrikaSettingsStore.shared else { return false }
        return live ? settings.liveLyricsEnabled : settings.floatingLyricsRequested
    }
}
