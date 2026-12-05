import SwiftUI
import LyricsEngineKit
import LyrikaPlatformKit
import OSLog
import UIKit

private let playbackLogger = Logger(subsystem: "com.lyrika.app", category: "playback")
private let configLogger = Logger(subsystem: "com.lyrika.app", category: "remote-config")

@main
@MainActor
struct LyrikaApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private var runtime: LyrikaRuntime { .shared }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if PlaybackStateFixture.isRequested {
                PlaybackStateFixture()
            } else if let fixture = PlaybackLayoutFixture.launchFixture {
                fixture
            } else {
                playbackHome
            }
            #else
            playbackHome
            #endif
        }
    }

    private var playbackHome: some View {
        PlaybackHomeView(state: runtime.state)
            .modifier(LyricsLanguageUpdates(state: runtime.state))
            .background(alignment: .topLeading) {
                FloatingLyricsPiPHost(manager: runtime.state.surfaces.floatingLyrics)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
            .task { await runtime.state.observePlayback() }
            .task { await runtime.state.startPlayback() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                runtime.state.surfaces.requestResample(reason: "protected_data_available")
            }
            .task(id: scenePhase) {
                if scenePhase == .active { await runtime.refreshLyricsPolicy() }
            }
    }
}

@MainActor
final class LyrikaRuntime {
    static let shared = LyrikaRuntime()
    private static let defaultPolicyURL = URL(
        string: "https://raw.githubusercontent.com/Cham1229/Lyrika/refs/heads/main/config/lyrics-config.v1.json"
    )!

    let state: AppState
    private let configRepository: ConfigRepository?
    private let configRefresher: ConfigRefresher?
    private let configRefreshQueue = AppActionQueue()

    private init() {
        let acceptanceLogger = AcceptanceLogger()
        acceptanceLogger.record("app_launch")
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let repository = try? ConfigRepository(
            appVersion: appVersion, appGroupDirectory: AppGroupResolver.current.directory
        )
        configRepository = repository
        configRefresher = repository.map { ConfigRefresher(repository: $0) }
        let engine = repository.map { repository in
            LyricsSearchEngine(
                repository: repository,
                circuitSkipped: { provider in
                    playbackLogger.info("event=provider_circuit_skipped provider=\(provider.rawValue, privacy: .public)")
                }
            )
        }
        let fallbackLookup: PlaybackCoordinator.LyricsLookup? = if engine == nil { { _, _ in .failed } } else { nil }
        let coordinator = PlaybackCoordinator(
            lookup: fallbackLookup,
            lyricsDirectory: AppGroupResolver.current.directory,
            sharedLyricsDirectory: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
            fuzzyMatch: LyricsPlaybackPreferences.fuzzyMatch,
            globalDelayMS: LyricsPlaybackPreferences.globalDelayMS,
            searchEngine: engine,
            customHTTPProvider: { CustomHTTPSettingsStore.configuredProvider() },
            persistFuzzyMatch: { LyricsPlaybackPreferences.saveFuzzyMatch($0) },
            persistGlobalDelayMS: { LyricsPlaybackPreferences.saveGlobalDelayMS($0) },
            lyricsDisplayOptions: LyrikaSettingsStore.current.lyricLanguagePreferences.displayOptions,
            lyricsTextEnhancer: SystemLyricsText.enhancer,
            log: { event in
                acceptanceLogger.record(event)
                playbackLogger.info(
                    "event=\(event.kind.rawValue, privacy: .public) generation=\(event.generation) source=\(event.source.rawValue, privacy: .public) track=\(event.trackKey, privacy: .private(mask: .hash)) timestamp_ms=\(event.timestampMilliseconds)"
                )
            }
        )
        state = AppState(coordinator: coordinator, acceptanceLogger: acceptanceLogger)
        state.lyricsReportingEnabled = repository?.snapshot().featureFlags.enableErrorReporting == true
        _ = state.surfaces
    }

    func refreshLyricsPolicy() async {
        try? await refreshLyricsPolicy(applying: nil)
    }

    /// A provided empty string restores the default endpoint. Nil refreshes the saved setting.
    func refreshLyricsPolicy(applying editedURL: String?) async throws {
        try await configRefreshQueue.run { [self] in
            let settings = LyrikaSettingsStore.current
            let text = (editedURL ?? settings.remoteLyricsPolicyURL ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let endpoint = text.isEmpty ? Self.defaultPolicyURL : try Self.policyURL(from: text)
            if editedURL != nil { settings.remoteLyricsPolicyURL = text.isEmpty ? nil : text }
            try await fetchLyricsPolicy(from: endpoint)
        }
    }

    static func policyURL(from text: String) throws -> URL {
        guard let url = URL(string: text, encodingInvalidCharacters: false),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.fragment == nil else {
            throw ConfigRefresher.RefreshError.insecureURL
        }
        return url
    }

    private func fetchLyricsPolicy(from endpoint: URL) async throws {
        guard let configRefresher else { throw ConfigRefresher.RefreshError.missingCacheDirectory }
        do {
            try await configRefresher.refresh(from: endpoint)
            let policy = configRepository?.snapshot()
            state.lyricsReportingEnabled = policy?.featureFlags.enableErrorReporting == true
            if let revision = policy?.configRevision {
                configLogger.info("event=config_refreshed revision=\(revision)")
            }
        } catch {
            if !Task.isCancelled {
                let problem = error as NSError
                configLogger.error("event=config_refresh_failed domain=\(problem.domain, privacy: .public) code=\(problem.code)")
            }
            throw error
        }
    }
}

struct OfflineTrack {
    let lyrics: Lyrics
    let title = "晨光"
    let artist = "Lyrika"
    let duration: TimeInterval = 12

    static func load() -> Self? {
        guard let url = Bundle.main.url(forResource: "OfflineDemo", withExtension: "lrc"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }

        let lyrics = LRCParser.parse(source)
        guard lyrics.isSynced else { return nil }
        return Self(lyrics: lyrics)
    }
}
