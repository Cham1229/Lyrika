import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import Observation
import WidgetKit

/// The foreground views and background intents share these system surfaces.
@MainActor
final class PlaybackSurfaces {
    let liveActivity: LyricsLiveActivityService
    let floatingLyrics: FloatingLyricsPiPManager

    private weak var state: AppState?
    private let audio: IOSAudioSessionRuntime
    private var wantsKeepAlive: Bool?
    private var leaseUpdate: Task<Void, Never>?
    private var resampleTask: Task<Void, Never>?

    init(state: AppState) {
        self.state = state
        let liveActivity = LyricsLiveActivityService(coordinator: state.coordinator) { [weak state] event, projection, detail in
            state?.acceptanceLogger.record(
                event, source: state?.selectedSource, projection: projection, detail: ["activity": detail]
            )
        }
        self.liveActivity = liveActivity
        let audio = IOSAudioSessionRuntime(
            onInterruptionChanged: { [weak state, weak liveActivity] interrupted in
                liveActivity?.setInterrupted(interrupted)
                state?.acceptanceLogger.record(
                    interrupted ? "audio_interruption_began" : "audio_interruption_ended",
                    source: state?.selectedSource, projection: state?.playback
                )
            },
            onPhoneCallChanged: { [weak state] active in
                state?.setPhoneCallActive(active)
            },
            onRouteChanged: { [weak state] isCarPlay in
                state?.surfaces.setCarPlayConnected(isCarPlay)
                state?.acceptanceLogger.record(
                    "audio_route_changed", source: state?.selectedSource, projection: state?.playback,
                    detail: ["carplay": String(isCarPlay)]
                )
            },
            onResample: { [weak state] in state?.surfaces.requestResample(reason: "audio_session") }
        )
        self.audio = audio
        let floatingLyrics = FloatingLyricsPiPManager(
            acquireLease: { try await audio.coordinator.acquire(.floatingPiP) },
            releaseLease: { try await audio.coordinator.release(.floatingPiP) }
        )
        self.floatingLyrics = floatingLyrics

        state.installLiveActivityActions(
            refresh: { show, forceRestart in
                if let show { liveActivity.setEnabled(show) }
                await liveActivity.refresh(forceRestart: forceRestart == true, allowsBackgroundStart: true)
            },
            toggle: { action in
                let isEnabled = action == .open || (action == .toggle && !liveActivity.isEnabled)
                liveActivity.setEnabled(isEnabled)
                await liveActivity.refresh(allowsBackgroundStart: true)
            }
        )
        state.installFloatingLyricsActions(
            show: { action, player in
                let musicApp: FloatingLyricsMusicApp? = switch player {
                case .some(.none): FloatingLyricsMusicApp.none
                case .some(.appleMusic): .appleMusic
                case .some(.spotify): .spotify
                case nil: nil
                }
                switch action {
                case .open: floatingLyrics.start(musicApp: musicApp)
                case .close: floatingLyrics.stop()
                case .toggle: floatingLyrics.toggle(musicApp: musicApp)
                }
            },
            isActive: { floatingLyrics.isActive }
        )
        receive(state.playback)
        observeKeepAlive()
        LyrikaSettingsStore.current.floatingLyricsActive = false
        observeFloatingControl()
    }

    private func observeFloatingControl() {
        let active = withObservationTracking {
            floatingLyrics.isActive
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeFloatingControl() }
        }
        let settings = LyrikaSettingsStore.current
        settings.floatingLyricsActive = active
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadControls(ofKind: PlaybackControlKind.floating)
        }
    }

    private var carPlayConnected = false

    func setCarPlayConnected(_ connected: Bool) {
        carPlayConnected = connected
        applyCarPlayPreferences()
    }

    func applyCarPlayPreferences() {
        liveActivity.setCarPlayConnected(carPlayConnected)
        Task { [weak self] in
            guard let self, let state else { return }
            await state.coordinator.setCarPlayDelayOverrideMS(
                carPlayConnected ? LyricsPlaybackPreferences.carPlayDelayOverrideMS : nil
            )
        }
    }

    func receive(_ projection: PlaybackProjection) {
        floatingLyrics.updatePlayback(projection, cover: state?.artwork(for: projection))
    }

    func requestResample(reason: String) {
        resampleTask?.cancel()
        resampleTask = Task { [weak state = state] in
            guard let state else { return }
            do {
                try await state.resampleCurrentSource()
            } catch {
                guard !Task.isCancelled, (error as? URLError)?.code != .callIsActive else { return }
                let problem = error as NSError
                state.acceptanceLogger.record(
                    "source_resample_failed", source: state.selectedSource,
                    detail: ["reason": reason, "domain": problem.domain, "code": String(problem.code)]
                )
            }
        }
    }

    private func observeKeepAlive() {
        let desired = withObservationTracking {
            liveActivity.wantsKeepAlive
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeKeepAlive() }
        }
        guard desired != wantsKeepAlive else { return }
        wantsKeepAlive = desired

        let previousUpdate = leaseUpdate
        leaseUpdate = Task { [weak self, coordinator = audio.coordinator] in
            await previousUpdate?.value
            guard let self, wantsKeepAlive == desired else { return }
            do {
                if desired {
                    try await coordinator.acquire(.liveActivityKeepAlive)
                } else {
                    try await coordinator.release(.liveActivityKeepAlive)
                }
            } catch {
                let problem = error as NSError
                state?.acceptanceLogger.record(
                    "audio_keepalive_failed", source: state?.selectedSource, projection: state?.playback,
                    detail: ["requested": String(desired), "domain": problem.domain, "code": String(problem.code)]
                )
            }
        }
    }
}
