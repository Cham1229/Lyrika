import AVFoundation
import CallKit
import Foundation
import LyrikaPlatformKit
import OSLog

/// The app retains one runtime and passes its coordinator to both audio-session owners.
@MainActor
final class IOSAudioSessionRuntime: NSObject, CXCallObserverDelegate {
    let coordinator: AudioSessionCoordinator

    private enum SystemEvent: Sendable {
        case session(AudioSessionCoordinator.Event)
        case route(AudioRoute)
    }

    private let callObserver: CXCallObserver
    private let events: AsyncStream<SystemEvent>.Continuation
    private var notificationTokens: [NSObjectProtocol] = []
    private var observation: Task<Void, Never>?

    init(
        onInterruptionChanged: @escaping (Bool) -> Void,
        onPhoneCallChanged: @escaping (Bool) -> Void = { _ in },
        onRouteChanged: @escaping (Bool) -> Void = { _ in },
        onResample: @escaping () -> Void
    ) {
        let session = AVAudioSession.sharedInstance()
        let callObserver = CXCallObserver()
        let (stream, events) = AsyncStream<SystemEvent>.makeStream()
        let callActive = Self.hasActiveCall(callObserver)
        let initialRoute = AudioRoute(session.currentRoute)
        self.coordinator = AudioSessionCoordinator(
            effects: IOSAudioSessionEffects(session: session),
            phoneCallActive: callActive,
            isCarPlayConnected: initialRoute.isCarPlayConnected
        )
        self.callObserver = callObserver
        self.events = events
        super.init()

        onPhoneCallChanged(callActive)
        callObserver.setDelegate(self, queue: .main)
        events.yield(.session(.phoneCallActive(Self.hasActiveCall(callObserver))))
        let notifications = NotificationCenter.default
        notificationTokens = [
            notifications.addObserver(
                forName: AVAudioSession.interruptionNotification, object: session, queue: .main
            ) { notification in
                if let event = Self.interruptionEvent(from: notification) {
                    events.yield(.session(event))
                }
            },
            notifications.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
            ) { _ in
                events.yield(.route(AudioRoute(AVAudioSession.sharedInstance().currentRoute)))
            }
        ]
        events.yield(.route(AudioRoute(session.currentRoute)))

        observation = Task { [coordinator] in
            let logger = Logger(subsystem: "com.lyrika.app", category: "AudioSession")
            var route = initialRoute
            if callActive { onInterruptionChanged(true) }
            onRouteChanged(route.isCarPlayConnected)

            for await systemEvent in stream {
                let event: AudioSessionCoordinator.Event
                switch systemEvent {
                case .session(let sessionEvent):
                    if case let .phoneCallActive(active) = sessionEvent { onPhoneCallChanged(active) }
                    event = sessionEvent
                case .route(let current):
                    guard current != route else { continue }
                    route = current
                    event = .routeChanged(isCarPlayConnected: current.isCarPlayConnected)
                }

                let result = await coordinator.handle(event)
                guard !Task.isCancelled else { return }
                if let error = result.recoveryError {
                    logger.error("Audio session recovery failed: \(error.localizedDescription, privacy: .public)")
                }
                switch result.change {
                case .interruption(let interrupted):
                    onInterruptionChanged(interrupted)
                    if !interrupted { onResample() }
                case .route(let connected, let resample):
                    onRouteChanged(connected)
                    if resample { onResample() }
                case .resample:
                    onResample()
                case nil:
                    break
                }
            }
        }
    }

    deinit {
        observation?.cancel()
        events.finish()
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        events.yield(.session(.phoneCallActive(Self.hasActiveCall(callObserver))))
    }

    private nonisolated static func hasActiveCall(_ observer: CXCallObserver) -> Bool {
        observer.calls.contains { !$0.hasEnded }
    }

    private nonisolated static func interruptionEvent(
        from notification: Notification
    ) -> AudioSessionCoordinator.Event? {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return nil }
        switch type {
        case .began:
            let reason = notification.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            if reason == AVAudioSession.InterruptionReason.appWasSuspended.rawValue {
                return .sessionWasSuspended
            }
            return .audioInterrupted(true)
        case .ended:
            // The silent loop follows the current lease. External music playback is sampled separately.
            return .audioInterrupted(false)
        @unknown default:
            return nil
        }
    }
}

private struct AudioRoute: Equatable, Sendable {
    let outputIDs: Set<String>
    let isCarPlayConnected: Bool

    init(_ route: AVAudioSessionRouteDescription) {
        outputIDs = Set(route.outputs.map(\.uid))
        isCarPlayConnected = route.outputs.contains { $0.portType == .carAudio }
    }
}

// Only the coordinator accesses the player, through synchronous effect calls on its actor.
private final class IOSAudioSessionEffects: AudioSessionEffects, @unchecked Sendable {
    private enum KeepAliveError: LocalizedError {
        case missingResource
        case playbackFailed

        var errorDescription: String? {
            switch self {
            case .missingResource: return "The bundled sound.m4a keepalive resource is missing."
            case .playbackFailed: return "The silent keepalive player could not start."
            }
        }
    }

    private let session: AVAudioSession
    private var player: AVAudioPlayer?

    init(session: AVAudioSession) {
        self.session = session
    }

    func configure(_ profile: AudioSessionProfile) throws {
        switch profile {
        case .mixedPlayback:
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        case .mixedPlayAndRecord:
            // allowBluetooth is the HFP option on the minimum iOS 17 SDK.
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetooth])
        }
    }

    func activate() throws {
        try session.setActive(true)
    }

    func deactivate() throws {
        try session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    func startKeepAlive() throws {
        if let player {
            guard player.play() else { throw KeepAliveError.playbackFailed }
            return
        }
        guard let url = Bundle.main.url(forResource: "sound", withExtension: "m4a") else {
            throw KeepAliveError.missingResource
        }
        let player = try AVAudioPlayer(contentsOf: url)
        player.numberOfLoops = -1
        player.volume = 0
        guard player.prepareToPlay(), player.play() else { throw KeepAliveError.playbackFailed }
        self.player = player
    }

    func pauseKeepAlive() {
        player?.pause()
    }

    func stopKeepAlive() {
        player?.stop()
        player = nil
    }
}
