import AppIntents
import Foundation

enum WidgetTheme: String, AppEnum {
    case lightBg, darkBg, lightArtwork, darkArtwork, blurBg

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "主题"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .lightBg: "浅色背景",
        .darkBg: "深色背景",
        .lightArtwork: "封面浅色",
        .darkArtwork: "封面深色",
        .blurBg: "叠加模糊背景"
    ]
}

enum WidgetArtworkStyle: String, AppEnum {
    case cover = "default"
    case vinyl

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "封面样式"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .cover: "默认",
        .vinyl: "黑胶"
    ]
}

struct LyrikaWidgetOptions: Sendable {
    var theme: WidgetTheme = .blurBg
    var artworkStyle: WidgetArtworkStyle = .cover
    var animatesTrackChanges = true
    var showsRefreshButton = true
    var showsLyrics = true
    var showsTranslation = false
}

struct LyricsWidgetConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "歌词小组件"

    @Parameter(title: "主题", default: .blurBg) var theme: WidgetTheme
    @Parameter(title: "封面样式", default: .cover) var artworkStyle: WidgetArtworkStyle
    @Parameter(title: "切歌动画", default: true) var animatesTrackChanges: Bool
    @Parameter(title: "显示刷新按钮", default: true) var showsRefreshButton: Bool
    @Parameter(title: "显示歌词", default: true) var showsLyrics: Bool
    @Parameter(title: "显示译文", default: false) var showsTranslation: Bool

    var options: LyrikaWidgetOptions {
        .init(
            theme: theme, artworkStyle: artworkStyle, animatesTrackChanges: animatesTrackChanges,
            showsRefreshButton: showsRefreshButton, showsLyrics: showsLyrics, showsTranslation: showsTranslation
        )
    }
}

struct CoverControlWidgetConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "封面播控小组件"

    @Parameter(title: "主题", default: .blurBg) var theme: WidgetTheme
    @Parameter(title: "封面样式", default: .cover) var artworkStyle: WidgetArtworkStyle
    @Parameter(title: "切歌动画", default: true) var animatesTrackChanges: Bool
    @Parameter(title: "显示刷新按钮", default: true) var showsRefreshButton: Bool

    var options: LyrikaWidgetOptions {
        .init(
            theme: theme, artworkStyle: artworkStyle, animatesTrackChanges: animatesTrackChanges,
            showsRefreshButton: showsRefreshButton, showsLyrics: false
        )
    }
}
