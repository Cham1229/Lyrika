import Foundation

enum SourceSearchOutcome: Sendable {
    case healthy, instrumental, cancelled
    case failed(countsTowardBreaker: Bool)

    init(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            self = .cancelled
            return
        }
        switch error as? LyricsProviderError {
        case .notFound, .httpStatus(404): self = .healthy
        case .instrumental: self = .instrumental
        case let .httpStatus(status): self = .failed(
            countsTowardBreaker: status == 403 || status == 429 || (500...599).contains(status)
        )
        case .timedOut, .invalidResponse, nil: self = .failed(countsTowardBreaker: true)
        }
    }

    func combining(_ other: Self) -> Self {
        switch (self, other) {
        case (_, .cancelled), (.cancelled, _): return .cancelled
        case (_, .instrumental), (.instrumental, _): return .instrumental
        case (_, .failed(true)), (.failed(true), _): return .failed(countsTowardBreaker: true)
        case (_, .failed(false)), (.failed(false), _): return .failed(countsTowardBreaker: false)
        default: return .healthy
        }
    }
}

struct SourceCircuitBreaker {
    struct Permit {
        fileprivate let epoch: UUID
        fileprivate let probe: UUID?
    }

    private enum Phase {
        case closed(failures: Int)
        case open(until: Date, cooldown: TimeInterval)
        case halfOpen(probe: UUID, cooldown: TimeInterval)
    }

    private var phase: Phase = .closed(failures: 0)
    private var epoch = UUID()

    func isAvailable(at now: Date) -> Bool {
        switch phase {
        case .closed: return true
        case let .open(until, _): return now >= until
        case .halfOpen: return false
        }
    }

    mutating func begin(at now: Date) -> Permit? {
        guard isAvailable(at: now) else { return nil }
        switch phase {
        case .closed: return Permit(epoch: epoch, probe: nil)
        case let .open(_, cooldown):
            let probe = UUID()
            phase = .halfOpen(probe: probe, cooldown: cooldown)
            return Permit(epoch: epoch, probe: probe)
        case .halfOpen: return nil
        }
    }

    @discardableResult
    mutating func end(
        _ permit: Permit, outcome: SourceSearchOutcome, at now: Date, policy: LyricsRemoteConfig.CircuitBreaker
    ) -> Bool {
        guard permit.epoch == epoch else { return false }
        let failures: Int
        let cooldown: TimeInterval
        let maximum = TimeInterval(max(1, policy.maxCooldownSeconds))
        switch (phase, permit.probe) {
        case let (.closed(previous), nil):
            failures = previous + 1
            cooldown = min(TimeInterval(policy.initialCooldownSeconds), maximum)
        case let (.halfOpen(probe, previousCooldown), permitted) where probe == permitted:
            failures = policy.failureThreshold
            cooldown = min(previousCooldown * 2, maximum)
        default: return false
        }
        switch outcome {
        case .healthy, .instrumental:
            phase = .closed(failures: 0)
            if permit.probe != nil { epoch = UUID() }
        case .failed(true):
            if failures >= policy.failureThreshold {
                phase = .open(until: now.addingTimeInterval(cooldown), cooldown: cooldown)
                epoch = UUID()
                return true
            } else {
                phase = .closed(failures: failures)
            }
        case .failed(false), .cancelled:
            cancel(permit)
        }
        return false
    }

    mutating func cancel(_ permit: Permit) {
        guard permit.epoch == epoch, case let .halfOpen(probe, cooldown) = phase, probe == permit.probe else { return }
        phase = .open(until: .distantPast, cooldown: cooldown)
    }
}
