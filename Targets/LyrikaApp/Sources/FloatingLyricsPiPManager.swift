import AVKit
import LyricsEngineKit
import LyrikaPlatformKit
import Observation
import OSLog
import UIKit

@MainActor
@Observable
final class FloatingLyricsPiPManager {
    let isSupported = AVPictureInPictureController.isPictureInPictureSupported()

    private let store: UserDefaults
    private let content: FloatingLyricsContent
    private let acquireLease: @MainActor () async throws -> Void
    private let releaseLease: @MainActor () async throws -> Void
    private let onRequestChanged: @MainActor (Bool) -> Void
    private let logger = Logger(subsystem: "com.lyrika.app", category: "floating-lyrics")
    private var isCurrentOrientationAllowed = true
    @ObservationIgnored private weak var host: FloatingLyricsPiPSourceView?
    @ObservationIgnored private var readinessTimeout: Task<Void, Never>?

    @ObservationIgnored private lazy var adapter = FloatingLyricsPiPAdapter { [weak self] event in
        self?.receive(event)
    }

    @ObservationIgnored private lazy var session = FloatingLyricsPiPSession(
        acquireLease: acquireLease,
        releaseLease: releaseLease,
        startPiP: { [weak self] in self?.adapter.start() == true },
        stopPiP: { [weak self] in self?.adapter.stop() },
        openMusicApp: { [weak self] in self?.openMusicApp($0) },
        persistEnabled: { [store] in store.set($0, forKey: FloatingLyricsPreferences.enabledKey) },
        onRequestChanged: onRequestChanged,
        reportError: { [weak self] error in self?.logFailure(error) }
    )

    init(
        acquireLease: @escaping @MainActor () async throws -> Void,
        releaseLease: @escaping @MainActor () async throws -> Void,
        onRequestChanged: @escaping @MainActor (Bool) -> Void,
        store: UserDefaults = FloatingLyricsPreferences.store
    ) {
        self.acquireLease = acquireLease
        self.releaseLease = releaseLease
        self.onRequestChanged = onRequestChanged
        self.store = store
        content = FloatingLyricsContent(preferences: FloatingLyricsPreferences(store: store))
        store.set(false, forKey: FloatingLyricsPreferences.enabledKey)
    }

    var preferences: FloatingLyricsPreferences {
        get { content.preferences }
        set {
            guard newValue != content.preferences else { return }
            content.preferences = newValue
            newValue.save(to: store)
            refreshEnvironment()
        }
    }

    var isRequested: Bool { session.isRequested }
    var isActive: Bool { session.isActive }

    var statusMessage: String? {
        if !isSupported { return String(localized: "此设备不支持画中画。") }
        if session.didFail { return String(localized: "无法开启悬浮歌词，请重试。") }
        if isRequested && !isCurrentOrientationAllowed { return String(localized: "已按屏幕方向设置隐藏。") }
        if isRequested && isHiddenForPause { return String(localized: "音乐暂停，悬浮歌词已收起。") }
        if isRequested && !isActive { return String(localized: "正在等待画中画…") }
        return nil
    }

    func start(musicApp: FloatingLyricsMusicApp? = nil) {
        guard isSupported else { return }
        session.requestStart(musicApp: musicApp ?? preferences.jumpBackApp)
        refreshEnvironment()
    }

    func stop() {
        session.requestStop()
        refreshEnvironment()
    }

    func toggle(musicApp: FloatingLyricsMusicApp? = nil) {
        if isRequested {
            stop()
        } else {
            start(musicApp: musicApp)
        }
    }

    func updatePlayback(_ projection: PlaybackProjection, cover: PlaybackCover? = nil) {
        content.playback = projection
        content.cover = cover
        refreshEnvironment()
    }

    func hostDidChange(_ candidate: FloatingLyricsPiPSourceView) {
        if host !== candidate {
            guard candidate.window != nil, session.canPrepare,
                  host?.window == nil || candidate.window?.isKeyWindow == true else { return }
            host = candidate
        }
        refreshEnvironment()
    }

    private var isHiddenForPause: Bool {
        preferences.autoHideOnPause && content.playback.playback?.status == .paused
    }

    private func refreshEnvironment() {
        guard isSupported else { return }
        let scene = host?.window?.windowScene
        let isForeground = scene?.activationState == .foregroundActive
        isCurrentOrientationAllowed = allowsOrientation(in: scene, isForeground: isForeground)
        let isAllowed = scene != nil && isCurrentOrientationAllowed && !isHiddenForPause

        if session.canPrepare {
            if let host, isForeground, isAllowed, isRequested, !host.bounds.isEmpty {
                do {
                    try adapter.prepare(in: host, content: content)
                } catch {
                    session.didFailToPrepare(error)
                }
            } else if !isRequested || scene == nil {
                adapter.reset()
            }
        }
        session.updateEnvironment(isForeground: isForeground, isReady: adapter.isReady, isAllowed: isAllowed)
        updateReadinessTimeout()
    }

    private func allowsOrientation(in scene: UIWindowScene?, isForeground: Bool) -> Bool {
        if preferences.landscape == preferences.portrait { return preferences.landscape }
        // A background Lyrika window can keep its old interface orientation while the device rotates.
        let deviceOrientation = UIDevice.current.orientation
        if !isForeground {
            if deviceOrientation.isLandscape { return preferences.landscape }
            if deviceOrientation.isPortrait { return preferences.portrait }
        }
        if scene?.interfaceOrientation.isLandscape == true { return preferences.landscape }
        if scene?.interfaceOrientation.isPortrait == true { return preferences.portrait }
        return true
    }

    private func updateReadinessTimeout() {
        guard session.isWaitingForReadiness else {
            readinessTimeout?.cancel()
            readinessTimeout = nil
            return
        }
        guard readinessTimeout == nil else { return }
        readinessTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self else { return }
            readinessTimeout = nil
            if session.isWaitingForReadiness {
                session.didFailToPrepare(PiPError.readinessTimedOut)
                refreshEnvironment()
            }
        }
    }

    private func receive(_ event: FloatingLyricsPiPAdapter.Event) {
        switch event {
        case .readinessChanged:
            refreshEnvironment()
        case .started:
            refreshEnvironment()
            session.didStart()
        case let .failed(error):
            adapter.reset()
            session.didFailToStart(error)
            refreshEnvironment()
        case .stopped:
            adapter.reset()
            session.didStop()
            refreshEnvironment()
        }
    }

    private func openMusicApp(_ app: FloatingLyricsMusicApp) {
        guard host?.window?.windowScene?.activationState == .foregroundActive else { return }
        let address: String
        switch app {
        case .none: return
        case .appleMusic: address = "music://"
        case .spotify: address = "spotify://"
        }
        guard let url = URL(string: address) else { return }
        UIApplication.shared.open(url, options: [:])
    }

    private func logFailure(_ error: Error) {
        let error = error as NSError
        logger.error("event=pip_failure domain=\(error.domain, privacy: .public) code=\(error.code)")
    }

    private enum PiPError: Error {
        case readinessTimedOut
    }
}
