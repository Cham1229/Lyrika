public enum AudioSessionLease: Hashable, Sendable {
    case liveActivityKeepAlive
    case floatingPiP
    case shazamP2
}

public enum AudioSessionProfile: Equatable, Sendable {
    case mixedPlayback
    case mixedPlayAndRecord
}

/// Each instance belongs to one coordinator, which serializes all effect calls.
public protocol AudioSessionEffects: Sendable {
    func configure(_ profile: AudioSessionProfile) throws
    func activate() throws
    func deactivate() throws
    func startKeepAlive() throws
    func pauseKeepAlive()
    func stopKeepAlive()
}

public actor AudioSessionCoordinator {
    public enum LeaseError: Error {
        case interrupted
    }

    public enum Event: Sendable {
        case phoneCallActive(Bool)
        case audioInterrupted(Bool)
        case sessionWasSuspended
        case routeChanged(isCarPlayConnected: Bool)
    }

    public enum Change: Equatable, Sendable {
        case interruption(Bool)
        case route(isCarPlayConnected: Bool, resample: Bool)
        case resample
    }

    private enum SessionState {
        case inactive
        case active
        case needsReactivation
    }

    private enum KeepAliveState {
        case stopped
        case playing
        case paused
    }

    private let effects: any AudioSessionEffects
    private var activeLeases: Set<AudioSessionLease> = []
    private var configuredProfile: AudioSessionProfile?
    private var sessionState: SessionState = .inactive
    private var keepAliveState: KeepAliveState = .stopped
    private var phoneCallActive: Bool
    private var audioInterrupted = false
    public private(set) var isCarPlayConnected: Bool

    private var isInterrupted: Bool { phoneCallActive || audioInterrupted }

    public init(
        effects: any AudioSessionEffects,
        phoneCallActive: Bool = false,
        isCarPlayConnected: Bool = false
    ) {
        self.effects = effects
        self.phoneCallActive = phoneCallActive
        self.isCarPlayConnected = isCarPlayConnected
    }

    /// A feature owns at most one lease of its kind.
    public func acquire(_ lease: AudioSessionLease) throws {
        if isInterrupted && lease != .liveActivityKeepAlive {
            throw LeaseError.interrupted
        }
        let inserted = activeLeases.insert(lease).inserted
        do {
            try reconcile()
        } catch {
            if inserted {
                activeLeases.remove(lease)
                // Restore the remaining owners' profile. A later operation can retry failed cleanup.
                try? reconcile()
            }
            throw error
        }
    }

    public func release(_ lease: AudioSessionLease) throws {
        activeLeases.remove(lease)
        try reconcile()
    }

    public func handle(_ event: Event) -> (change: Change?, recoveryError: (any Error)?) {
        let wasInterrupted = isInterrupted
        switch event {
        case .phoneCallActive(let active):
            phoneCallActive = active
            if active && sessionState == .active {
                sessionState = .needsReactivation
            }
        case .audioInterrupted(let interrupted):
            audioInterrupted = interrupted
            if interrupted {
                // AVAudioSession has already deactivated the application's session.
                sessionState = .inactive
            }
        case .sessionWasSuspended:
            sessionState = .inactive
            pauseKeepAlive()
            // This notification describes a past suspension, with no matching end event.
            return isInterrupted ? (nil, nil) : recover(after: .resample)
        case .routeChanged(let connected):
            isCarPlayConnected = connected
            return (.route(isCarPlayConnected: connected, resample: !isInterrupted), nil)
        }

        guard isInterrupted != wasInterrupted else { return (nil, nil) }
        if isInterrupted {
            pauseKeepAlive()
            return (.interruption(true), nil)
        }
        return recover(after: .interruption(false))
    }

    private func pauseKeepAlive() {
        guard keepAliveState == .playing else { return }
        effects.pauseKeepAlive()
        keepAliveState = .paused
    }

    private func recover(after change: Change) -> (Change?, (any Error)?) {
        do {
            try reconcile()
            return (change, nil)
        } catch {
            return (change, error)
        }
    }

    private func reconcile() throws {
        let wantsKeepAlive = activeLeases.contains(.liveActivityKeepAlive)
        if !wantsKeepAlive && keepAliveState != .stopped {
            effects.stopKeepAlive()
            keepAliveState = .stopped
        }
        if activeLeases.isEmpty {
            if sessionState != .inactive {
                // The system can deactivate even when setActive(false) returns an error.
                sessionState = .needsReactivation
                try effects.deactivate()
                sessionState = .inactive
            }
            return
        }
        guard !isInterrupted else { return }

        let profile: AudioSessionProfile = activeLeases.contains(.shazamP2) ? .mixedPlayAndRecord : .mixedPlayback
        if configuredProfile != profile {
            try effects.configure(profile)
            configuredProfile = profile
            if sessionState == .active {
                sessionState = .needsReactivation
            }
        }
        if sessionState != .active {
            try effects.activate()
            sessionState = .active
        }
        if wantsKeepAlive && keepAliveState != .playing {
            try effects.startKeepAlive()
            keepAliveState = .playing
        }
    }
}
