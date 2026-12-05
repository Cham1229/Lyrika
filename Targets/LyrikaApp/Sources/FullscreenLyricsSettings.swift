import LyrikaPlatformKit
import SwiftUI

enum FullscreenLyricsSize: String, CaseIterable, Identifiable {
    case extraSmall, small, standard, large

    var id: Self { self }

    var title: String {
        switch self {
        case .extraSmall: String(localized: "特小")
        case .small: String(localized: "小")
        case .standard: String(localized: "标准")
        case .large: String(localized: "大")
        }
    }

    var points: CGFloat {
        switch self {
        case .extraSmall: 20
        case .small: 24
        case .standard: 28
        case .large: 34
        }
    }
}

enum FullscreenLyricsAlignment: String, CaseIterable, Identifiable {
    case leading, center, trailing

    var id: Self { self }

    var title: String {
        switch self {
        case .leading: String(localized: "左对齐")
        case .center: String(localized: "居中")
        case .trailing: String(localized: "右对齐")
        }
    }

    var stack: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var frame: Alignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

struct FullscreenLyricsPreferences: DynamicProperty {
    static let launchKey = "lyrika.v1.fullscreen.opensOnLaunch"

    static var store: UserDefaults {
        LyrikaSettingsStore.current.defaults
    }

    @AppStorage(FullscreenLyricsPreferences.launchKey) var opensOnLaunch = false
    @AppStorage("lyrika.v1.fullscreen.size") var size = FullscreenLyricsSize.standard
    @AppStorage("lyrika.v1.fullscreen.alignment") var alignment = FullscreenLyricsAlignment.leading
    @AppStorage("lyrika.v1.fullscreen.translations") var showsTranslations = true
    @AppStorage("lyrika.v1.fullscreen.wordHighlight") var highlightsWords = true
    @AppStorage("lyrika.v1.fullscreen.softFocus") var usesSoftFocus = true
}

struct FullscreenLyricsSettingsSection: View {
    private var preferences = FullscreenLyricsPreferences()

    var body: some View {
        Section("全屏歌词") {
            Toggle("启动时打开全屏歌词", isOn: preferences.$opensOnLaunch)
            Picker("字号", selection: preferences.$size) {
                ForEach(FullscreenLyricsSize.allCases) { size in
                    Text(size.title).tag(size)
                }
            }
            Picker("对齐", selection: preferences.$alignment) {
                ForEach(FullscreenLyricsAlignment.allCases) { alignment in
                    Text(alignment.title).tag(alignment)
                }
            }
            Toggle("显示译文", isOn: preferences.$showsTranslations)
            Toggle("逐字高亮", isOn: preferences.$highlightsWords)
            Toggle("淡化非当前行", isOn: preferences.$usesSoftFocus)
        }
    }
}
