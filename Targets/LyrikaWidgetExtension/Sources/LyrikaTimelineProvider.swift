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
        entry(snapshot: nil, at: .now, options: .init(), family: context.family)
    }

    func snapshot(for configuration: Intent, in context: Context) async -> LyrikaWidgetEntry {
        currentEntry(options: configuration[keyPath: options], family: context.family)
    }

    func timeline(for configuration: Intent, in context: Context) async -> Timeline<LyrikaWidgetEntry> {
        let entry = currentEntry(options: configuration[keyPath: options], family: context.family)
        // The app requests reloads after publishing changes. Retry an unavailable read at low frequency.
        let policy: TimelineReloadPolicy = entry.content.lyrics == .noSnapshot
            ? .after(entry.date.addingTimeInterval(15 * 60)) : .never
        return Timeline(entries: [entry], policy: policy)
    }

    private func currentEntry(options: LyrikaWidgetOptions, family: WidgetFamily) -> LyrikaWidgetEntry {
        let date = Date()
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
        return entry(snapshot: snapshot, at: date, options: options, family: family)
    }

    private func entry(
        snapshot: CurrentPlaybackSnapshot?, at date: Date, options: LyrikaWidgetOptions, family: WidgetFamily
    ) -> LyrikaWidgetEntry {
        let lyricRows: Int
        switch family {
        case .systemSmall: lyricRows = 1
        case .systemMedium: lyricRows = 3
        case .systemLarge: lyricRows = 6
        case .systemExtraLarge: lyricRows = 8
        default: lyricRows = 1
        }
        let content = WidgetPlaybackContent(
            snapshot: snapshot, at: date, lyricRows: lyricRows, showsTranslation: options.showsTranslation
        )
        let defaults = AppGroupResolver.current.groupID.flatMap { UserDefaults(suiteName: $0) }
        let showsPremiumNotice = content.track?.platform == .spotify
            && defaults?.bool(forKey: "lyrika.v1.widget.showNotPremiumToast") == true
        return LyrikaWidgetEntry(date: date, content: content, options: options, showsPremiumNotice: showsPremiumNotice)
    }
}
