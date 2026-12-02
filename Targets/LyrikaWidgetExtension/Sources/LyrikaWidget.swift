import SwiftUI
import WidgetKit

@main
struct LyrikaWidget: WidgetBundle {
    var body: some Widget {
        LyricsWidget()
        CoverControlWidget()
        LyricsLiveActivity()
        if #available(iOSApplicationExtension 18.0, *) {
            LiveLyricsControl()
        }
        if #available(iOSApplicationExtension 18.0, *) {
            FloatingLyricsControl()
        }
    }
}

private let supportedFamilies: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]

struct LyricsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "LyrikaWidget",
            intent: LyricsWidgetConfiguration.self,
            provider: LyrikaTimelineProvider<LyricsWidgetConfiguration>(options: \.options)
        ) { entry in
            LyrikaWidgetView(entry: entry, showsPlaybackControls: false)
        }
        .configurationDisplayName("Lyrika 歌词")
        .description("查看当前曲目和同步歌词。")
        .supportedFamilies(supportedFamilies)
    }
}

struct CoverControlWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "LyrikaCoverControlWidget",
            intent: CoverControlWidgetConfiguration.self,
            provider: LyrikaTimelineProvider<CoverControlWidgetConfiguration>(options: \.options)
        ) { entry in
            LyrikaWidgetView(entry: entry, showsPlaybackControls: true)
        }
        .configurationDisplayName("Lyrika 封面播控")
        .description("查看封面，切换歌曲或播放与暂停。")
        .supportedFamilies(supportedFamilies)
    }
}
