import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import OSLog
import SwiftUI
import UIKit
import WidgetKit

private struct LyrikaEntry: TimelineEntry {
    let date: Date
    let snapshot: CurrentPlaybackSnapshot?
}

private struct LyrikaTimelineProvider: TimelineProvider {
    private let logger = Logger(subsystem: "com.lyrika.app", category: "app-group")
    private let configRepository = try? ConfigRepository(
        appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0",
        appGroupDirectory: AppGroupResolver.current.sharedDirectory
    )

    func placeholder(in context: Context) -> LyrikaEntry {
        LyrikaEntry(date: .now, snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (LyrikaEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LyrikaEntry>) -> Void) {
        completion(Timeline(entries: [currentEntry()], policy: .never))
    }

    private func currentEntry() -> LyrikaEntry {
        let date = Date()
        if let revision = configRepository?.snapshot().configRevision {
            logger.info("event=config_read revision=\(revision)")
        }
        do {
            let snapshot = try CurrentPlaybackSnapshotReader().read()
            if let snapshot {
                let hasLine = snapshot.currentLine(at: date) != nil
                logger.info("event=snapshot_read id=\(snapshot.id.uuidString, privacy: .public) generation=\(snapshot.playbackGeneration) phase=\(snapshot.phase.rawValue, privacy: .public) lyric=\(hasLine) artwork=\(snapshot.artworkJPEG != nil)")
            } else {
                logger.info("event=snapshot_missing")
            }
            return LyrikaEntry(date: date, snapshot: snapshot)
        } catch {
            let problem = error as NSError
            logger.error("event=snapshot_read_failed domain=\(problem.domain, privacy: .public) code=\(problem.code)")
            return LyrikaEntry(date: date, snapshot: nil)
        }
    }
}

@main
struct LyrikaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LyrikaWidget", provider: LyrikaTimelineProvider()) { entry in
            VStack(alignment: .leading) {
                if let snapshot = entry.snapshot, let track = snapshot.track {
                    HStack {
                        if let jpeg = snapshot.artworkJPEG, let image = UIImage(data: jpeg) {
                            Image(uiImage: image)
                                .resizable().scaledToFit().frame(width: 32, height: 32)
                                .clipShape(.rect(cornerRadius: 6))
                        }
                        VStack(alignment: .leading) {
                            Text(track.title).font(.headline).lineLimit(1)
                            Text(track.artist).font(.caption).lineLimit(1)
                        }
                    }
                    if let line = snapshot.currentLine(at: entry.date) {
                        Text(line.text).font(.subheadline).lineLimit(3)
                    } else {
                        switch snapshot.lyrics {
                        case .loading: Text("歌词加载中")
                        case .timeline: Text("等待歌词开始")
                        case .plain: Text("歌词仅在 App 中静态显示")
                        case .noMatch: Text("未找到歌词")
                        case .instrumental: Text("纯音乐")
                        case .failed: Text("歌词加载失败")
                        }
                    }
                } else {
                    Text("Lyrika").font(.headline)
                    Text(entry.snapshot?.phase == .idle ? "未在播放" : "打开 Lyrika 同步歌词")
                        .font(.subheadline)
                }
            }
            .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Lyrika")
        .description("查看当前曲目与歌词。")
        .supportedFamilies([.systemSmall])
    }
}
