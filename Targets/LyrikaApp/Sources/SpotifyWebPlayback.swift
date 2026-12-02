import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import LyrikaSpotifyWeb
import Observation

@MainActor
@Observable
final class SpotifyWebPlayback {
    private let coordinator: PlaybackCoordinator
    private let authorizationReturned: @MainActor () -> Void
    private let session: SpotifyWebSession
    private let api: SpotifyWebAPI
    private let poller: SpotifyWebPoller
    private let phoneCall: PhoneCallState
    private let authentication = SpotifyWebAuthentication()
    private var observationID: UUID?
    private var isForeground = false
    private var retryAfterUptime: TimeInterval = 0
    private var pollIssue: SpotifyWebError?
    private var controlIssue: String?

    private(set) var clientID: String?
    private(set) var isAuthorizing = false
    private(set) var isSendingControl = false
    private(set) var requiresPremium = false
    private(set) var settingsMessage: String?

    var statusMessage: String? {
        pollIssue.map { Self.message(for: $0) } ?? controlIssue
            ?? (requiresPremium ? "Spotify 播控需要 Premium，仍会同步当前播放。" : nil)
    }

    init(coordinator: PlaybackCoordinator, authorizationReturned: @escaping @MainActor () -> Void = {}) {
        self.coordinator = coordinator
        self.authorizationReturned = authorizationReturned
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let http = URLSessionHTTPClient(session: URLSession(
            configuration: configuration, delegate: SpotifyWebRedirectPolicy(), delegateQueue: nil
        ))
        let store = SpotifyWebCredentialFileStore(
            appGroupDirectory: AppGroupResolver.current.sharedDirectory, legacyKeychain: SpotifyWebKeychain()
        )
        session = SpotifyWebSession(http: http, store: store)
        let phoneCall = PhoneCallState()
        self.phoneCall = phoneCall
        api = SpotifyWebAPI(http: http, session: session, isPhoneCallActive: { await phoneCall.isActive })
        poller = SpotifyWebPoller(api: api)
    }

    func setPhoneCallActive(_ active: Bool) {
        phoneCall.isActive = active
    }

    func setSceneActive(_ active: Bool) {
        isForeground = active
    }

    func start() async {
        let id = UUID()
        observationID = id
        pollIssue = nil
        controlIssue = nil
        await coordinator.selectSource(.spotifyWeb) { [weak self, poller] in
            poller.observations(isForeground: { [weak self] in
                await self?.isForeground ?? false
            }, report: { [weak self] problem in
                await self?.report(problem, for: id)
            }, reportRateLimit: { [weak self] delay in
                await self?.reportRateLimit(delay, for: id)
            })
        }
    }

    /// Call from the app's source switch before selecting the next coordinator transport.
    func stop() {
        observationID = nil
        pollIssue = nil
        controlIssue = nil
    }

    func loadConnection() async {
        do { clientID = try await session.clientID }
        catch { settingsMessage = Self.message(for: error) }
    }

    func authorize(clientID: String) async -> Bool {
        guard !isAuthorizing else { return false }
        isAuthorizing = true
        settingsMessage = nil
        defer { isAuthorizing = false }
        do {
            try await session.authorize(clientID: clientID, proof: .make()) { [authentication, authorizationReturned] url in
                let callback = try await authentication.open(url)
                await authorizationReturned()
                return callback
            }
            self.clientID = try await session.clientID
            requiresPremium = false
            return true
        } catch is CancellationError {
            return false
        } catch {
            settingsMessage = Self.message(for: error)
            return false
        }
    }

    func handleOpenURL(_ url: URL) {
        authentication.handleOpenURL(url)
    }

    func resample() async throws {
        let connection = await coordinator.connection
        guard connection.source == .spotifyWeb, let id = observationID else { throw CancellationError() }
        try checkRateLimit()
        do {
            let observation = try await api.playback()
            try Task.checkCancellation()
            guard observationID == id else { throw CancellationError() }
            report(nil, for: id)
            await coordinator.receive(observation, from: connection)
        } catch {
            if let problem = error as? SpotifyWebError {
                if case let .rateLimited(delay) = problem {
                    reportRateLimit(delay, for: id)
                } else {
                    report(problem, for: id)
                }
            }
            throw error
        }
    }

    func disconnect() async {
        guard !isAuthorizing else { return }
        settingsMessage = nil
        do {
            try await session.disconnect()
            clientID = nil
            requiresPremium = false
            if await coordinator.connection.source == .spotifyWeb { await start() }
        } catch {
            settingsMessage = Self.message(for: error)
        }
    }

    func control(_ command: SpotifyWebControl, track: MusicTrack) async {
        guard !requiresPremium else { return }
        try? await runControl(command, track: track)
    }

    func runControl(_ command: SpotifyWebControl, track: MusicTrack) async throws {
        guard !isSendingControl, let id = observationID else { throw CancellationError() }
        isSendingControl = true
        controlIssue = nil
        defer { isSendingControl = false }
        guard await isCurrent(track, observationID: id) else { throw CancellationError() }
        try checkRateLimit()
        do {
            try await api.control(command)
            if observationID == id { requiresPremium = false }
        } catch {
            if observationID == id, !Task.isCancelled, !(error is CancellationError) {
                switch error as? SpotifyWebError {
                case .premiumRequired: requiresPremium = true
                case let .rateLimited(delay): reportRateLimit(delay, for: id)
                default: controlIssue = Self.message(for: error)
                }
            }
            throw error
        }
    }

    func isSaved(_ track: MusicTrack) async throws -> Bool {
        guard let id = observationID, let key = track.stableKey, await isCurrent(track, observationID: id) else {
            throw CancellationError()
        }
        let saved = try await api.isSaved(key)
        guard await isCurrent(track, observationID: id) else { throw CancellationError() }
        return saved
    }

    func setSaved(_ saved: Bool, track: MusicTrack) async throws {
        guard let id = observationID, let key = track.stableKey, await isCurrent(track, observationID: id) else {
            throw CancellationError()
        }
        try await api.setSaved(saved, track: key)
        guard await isCurrent(track, observationID: id) else { throw CancellationError() }
    }

    static func message(for error: Error) -> String {
        switch error as? SpotifyWebError {
        case .missingClientID: return String(localized: "请输入 Spotify Client ID。")
        case .authorizationInProgress: return String(localized: "Spotify 授权正在进行。")
        case .authorizationUnavailable: return String(localized: "无法打开 Spotify 授权页面。")
        case .authorizationDenied: return String(localized: "Spotify 授权未获批准。")
        case .invalidCallback: return String(localized: "Spotify 授权回调校验失败，请重新授权。")
        case .credentialStorage: return String(localized: "无法访问 Spotify 凭据，请解锁设备后重试。")
        case .reauthorizationRequired: return String(localized: "请在设置中重新授权 Spotify 完整模式。")
        case .premiumRequired: return String(localized: "Spotify 播控需要 Premium，仍会同步当前播放。")
        case .forbidden: return String(localized: "Spotify 拒绝了请求，请检查应用访问权限。")
        case .noActiveDevice: return String(localized: "请先在 Spotify 打开一个播放设备。")
        case .unsupportedTrack: return String(localized: "这首曲目无法通过 Spotify 收藏。")
        case .rateLimited: return String(localized: "Spotify 请求过多，请稍后重试。")
        default: return String(localized: "暂时无法连接 Spotify，请稍后重试。")
        }
    }

    private func isCurrent(_ track: MusicTrack, observationID: UUID) async -> Bool {
        let source = await coordinator.connection.source
        let currentTrack = await coordinator.projection.track
        return !Task.isCancelled && self.observationID == observationID
            && source == .spotifyWeb && currentTrack?.dedupKey == track.dedupKey
    }

    private func report(_ problem: SpotifyWebError?, for id: UUID) {
        guard observationID == id, !Task.isCancelled else { return }
        pollIssue = problem
        if problem == .reauthorizationRequired {
            clientID = nil
            requiresPremium = false
        }
    }

    private func checkRateLimit() throws {
        let remaining = retryAfterUptime - ProcessInfo.processInfo.systemUptime
        if remaining > 0 { throw SpotifyWebError.rateLimited(remaining) }
    }

    private func reportRateLimit(_ delay: TimeInterval, for id: UUID) {
        guard observationID == id else { return }
        retryAfterUptime = max(retryAfterUptime, ProcessInfo.processInfo.systemUptime + delay)
    }
}

@MainActor
private final class PhoneCallState {
    var isActive = false
}

private final class SpotifyWebRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
