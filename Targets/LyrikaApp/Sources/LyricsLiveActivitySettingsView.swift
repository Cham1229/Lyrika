import LyricsEngineKit
import SwiftUI

struct LyricsLiveActivitySettingsView: View {
    @Bindable var service: LyricsLiveActivityService

    var body: some View {
        Form {
            Section("锁屏实时活动") {
                Toggle("开启实时活动歌词", isOn: Binding(
                    get: { service.isEnabled },
                    set: { service.setEnabled($0) }
                ))
                if !service.systemAllowsActivities {
                    Text("在系统设置中允许 Lyrika 显示实时活动。")
                        .foregroundStyle(.secondary)
                }
                Toggle("后台静音保活", isOn: $service.autoKeepAlive)
                Toggle("显示译文", isOn: $service.appearance.showTranslation)
                Toggle("显示刷新按钮", isOn: $service.appearance.showRefreshButton)
                Picker("停止播放后关闭", selection: $service.autoClose) {
                    Text("5 秒").tag(LiveActivityAutoClose.fiveSeconds)
                    Text("30 秒").tag(LiveActivityAutoClose.thirtySeconds)
                    Text("1 分钟").tag(LiveActivityAutoClose.oneMinute)
                    Text("5 分钟").tag(LiveActivityAutoClose.fiveMinutes)
                    Text("不自动关闭").tag(LiveActivityAutoClose.never)
                }
                Toggle("自动切行遮罩", isOn: $service.appearance.usesTimerMasks)
            }
            Section("灵动岛") {
                Picker("宽度", selection: $service.appearance.islandWidth) {
                    Text("标准").tag(LyricsActivityAppearance.IslandWidth.standard)
                    Text("最长").tag(LyricsActivityAppearance.IslandWidth.longest)
                }
                Picker("字号", selection: $service.appearance.islandFontSize) {
                    Text("小").tag(LyricsActivityAppearance.IslandFontSize.small)
                    Text("标准").tag(LyricsActivityAppearance.IslandFontSize.standard)
                    Text("大").tag(LyricsActivityAppearance.IslandFontSize.large)
                }
                Toggle("显示译文", isOn: $service.appearance.islandShowTranslation)
                Toggle("使用封面颜色", isOn: $service.appearance.islandUsesArtworkColor)
                Toggle("暂停时隐藏歌词", isOn: $service.appearance.islandHideOnPause)
                Toggle("全屏歌词时隐藏", isOn: $service.hideInFullscreen)
            }
            Section("Apple Watch 与 CarPlay") {
                Toggle("显示封面背景", isOn: optionalFlag(\.showsSupplementalArtwork, default: true))
                Toggle("锁屏延迟兼容模式", isOn: optionalFlag(\.carPlayCompatibility, default: false))
                Toggle("锁屏歌词重叠修复", isOn: optionalFlag(\.carPlayAvoidOverlap, default: false))
            }
        }
        .navigationTitle("实时活动与灵动岛")
    }

    private func optionalFlag(
        _ keyPath: WritableKeyPath<LyricsActivityAppearance, Bool?>, default fallback: Bool
    ) -> Binding<Bool> {
        Binding(get: { service.appearance[keyPath: keyPath] ?? fallback },
                set: { service.appearance[keyPath: keyPath] = $0 })
    }
}
