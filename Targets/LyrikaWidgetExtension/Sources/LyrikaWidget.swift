import SwiftUI
import WidgetKit

private struct LyrikaEntry: TimelineEntry {
    let date: Date
}

private struct LyrikaTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> LyrikaEntry {
        LyrikaEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (LyrikaEntry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LyrikaEntry>) -> Void) {
        completion(Timeline(entries: [placeholder(in: context)], policy: .never))
    }
}

@main
struct LyrikaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LyrikaWidget", provider: LyrikaTimelineProvider()) { _ in
            VStack(alignment: .leading) {
                Text("Lyrika").font(.headline)
                Text("打开 App 查看离线歌词").font(.subheadline)
            }
            .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Lyrika")
        .description("打开 Lyrika 离线演示。")
        .supportedFamilies([.systemSmall])
    }
}
