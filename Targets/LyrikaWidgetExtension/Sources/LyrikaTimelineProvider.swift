import AppIntents
import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import OSLog
import WidgetKit

struct LyrikaWidgetEntry: TimelineEntry {
    let date: Date
    let content: WidgetPlaybackContent
    let options: LyrikaWidgetOptions
    let showsPremiumNotice: Bool
}

struct LyrikaTimelineProvider<Intent: WidgetConfigurationIntent>: AppIntentTimelineProvider {
    private let options: KeyPath<Intent, LyrikaWidgetOptions>
    private let logger = Logger(subsystem: "com.lyrika.app", category: "app-group")
    private let reader = CurrentPlaybackSnapshotReader()
    private let configRepository = try? ConfigRepository(
        appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0",
        appGroupDirectory: AppGroupResolver.current.sharedDirectory
    )

    init(options: KeyPath<Intent, LyrikaWidgetOptions>) {
        self.options = options
    }

    func placeholder(in context: Context) -> LyrikaWidgetEntry {
        let date = Date()
        let content = WidgetPlaybackContent(snapshot: nil, at: date, lyricRows: rows(for: context.family), showsTranslation: false)
        return entry(content: content, at: date, options: .init())
    }

    func snapshot(for configuration: Intent, in context: Context) async -> LyrikaWidgetEntry {
        let date = Date()
        let options = configuration[keyPath: options]
        let content = WidgetPlaybackContent(
            snapshot: readSnapshot(at: date), at: date, lyricRows: rows(for: context.family),
            showsTranslation: options.showsTranslation
        )
        return entry(content: content, at: date, options: options)
    }

    func timeline(for configuration: Intent, in context: Context) async -> Timeline<LyrikaWidgetEntry> {
        let date = Date()
        let options = configuration[keyPath: options]
        let timeline = WidgetPlaybackContent.timeline(
            snapshot: readSnapshot(at: date), startingAt: date, lyricRows: rows(for: context.family),
            showsTranslation: options.showsTranslation
        )
        let entries = timeline.entries.map { entry(content: $0.content, at: $0.date, options: options) }
        let policy: TimelineReloadPolicy
        if let reloadAfter = timeline.reloadAfter {
            policy = .after(reloadAfter)
        } else if entries.first?.content.lyrics == .noSnapshot {
            policy = .after(date.addingTimeInterval(15 * 60))
        } else {
            policy = .never
        }
        return Timeline(entries: entries, policy: policy)
    }

    private func readSnapshot(at date: Date) -> CurrentPlaybackSnapshot? {
        let snapshot: CurrentPlaybackSnapshot?
        if let revision = configRepository?.snapshot().configRevision {
            logger.info("event=config_read revision=\(revision)")
        }
        do {
            snapshot = try reader.read()
            if let snapshot {
                let hasLine = snapshot.currentLine(at: date) != nil
                logger.info("event=snapshot_read id=\(snapshot.id.uuidString, privacy: .public) generation=\(snapshot.playbackGeneration) phase=\(snapshot.phase.rawValue, privacy: .public) lyric=\(hasLine) artwork=\(snapshot.artworkJPEG != nil)")
            } else {
                logger.info("event=snapshot_missing")
            }
        } catch {
            let problem = error as NSError
            logger.error("event=snapshot_read_failed domain=\(problem.domain, privacy: .public) code=\(problem.code)")
            snapshot = nil
        }
        return snapshot
    }

    private func rows(for family: WidgetFamily) -> Int {
        switch family {
        case .systemSmall: 1
        case .systemMedium: 3
        case .systemLarge: 6
        case .systemExtraLarge: 8
        default: 1
        }
    }

    private func entry(content: WidgetPlaybackContent, at date: Date, options: LyrikaWidgetOptions) -> LyrikaWidgetEntry {
        let defaults = AppGroupResolver.current.groupID.flatMap { UserDefaults(suiteName: $0) }
        let showsPremiumNotice = content.track?.platform == .spotify
            && defaults?.bool(forKey: "lyrika.v1.widget.showNotPremiumToast") == true
        return LyrikaWidgetEntry(date: date, content: content, options: options, showsPremiumNotice: showsPremiumNotice)
    }
}
