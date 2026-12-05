import Foundation
import Observation

public enum FloatingLyricsMusicApp: String, CaseIterable, Identifiable, Sendable {
    case none, appleMusic, spotify

    public var id: Self { self }
}

/// Coordinates a single system PiP session with its audio-session lease.
@MainActor
@Observable
public final class FloatingLyricsPiPSession {
    public private(set) var isActive = false
    public private(set) var didFail = false
    public var isRequested: Bool { request != nil }
    public var canPrepare: Bool { phase == .idle || phase == .releasing }
    public var isWaitingForReadiness: Bool {
        canPrepare && isRequested && isForeground && !isReady && isAllowed
    }

    private let acquireLease: () async throws -> Void
    private let releaseLease: () async throws -> Void
    private let startPiP: () -> Bool
    private let stopPiP: () -> Void
    private let openMusicApp: (FloatingLyricsMusicApp) -> Void
    private let persistEnabled: (Bool) -> Void
    private let onRequestChanged: @MainActor (Bool) -> Void
    private let reportError: (Error) -> Void

    private var request: Request? {
        didSet {
            guard (oldValue != nil) != isRequested else { return }
            onRequestChanged(isRequested)
        }
    }
    private var isForeground = false
    private var isReady = false
    private var isAllowed = false
    private var phase = Phase.idle

    private struct Request {
        let id = UUID()
        var musicApp: FloatingLyricsMusicApp
    }

    private enum Phase: Equatable {
        case idle, acquiring, starting(UUID), active, stopping, releasing
    }

    private enum StartupError: Error {
        case pictureInPictureUnavailable
    }

    public init(
        acquireLease: @escaping () async throws -> Void,
        releaseLease: @escaping () async throws -> Void,
        startPiP: @escaping () -> Bool,
        stopPiP: @escaping () -> Void,
        openMusicApp: @escaping (FloatingLyricsMusicApp) -> Void,
        persistEnabled: @escaping (Bool) -> Void,
        onRequestChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        reportError: @escaping (Error) -> Void
    ) {
        self.acquireLease = acquireLease
        self.releaseLease = releaseLease
        self.startPiP = startPiP
        self.stopPiP = stopPiP
        self.openMusicApp = openMusicApp
        self.persistEnabled = persistEnabled
        self.onRequestChanged = onRequestChanged
        self.reportError = reportError
    }

    public func requestStart(musicApp: FloatingLyricsMusicApp) {
        guard !isRequested else { return }
        didFail = false
        request = Request(musicApp: musicApp)
        reconcile()
    }

    public func requestStop() {
        request = nil
        didFail = false
        reconcile()
    }

    public func updateEnvironment(isForeground: Bool, isReady: Bool, isAllowed: Bool) {
        self.isForeground = isForeground
        self.isReady = isReady
        self.isAllowed = isAllowed
        reconcile()
    }

    public func didStart() {
        guard case let .starting(requestID) = phase else { return }
        phase = .active
        isActive = true
        guard request?.id == requestID, isAllowed else {
            beginStopping()
            return
        }
        persistEnabled(true)
        let musicApp = request?.musicApp ?? .none
        request?.musicApp = .none
        if isForeground, musicApp != .none { openMusicApp(musicApp) }
    }

    public func didFailToPrepare(_ error: Error) {
        guard canPrepare, let request else { return }
        fail(request.id, with: error)
    }

    public func didFailToStart(_ error: Error) {
        guard case let .starting(requestID) = phase else { return }
        fail(requestID, with: error)
        release()
    }

    public func didStop() {
        if case let .starting(requestID) = phase {
            fail(requestID, with: StartupError.pictureInPictureUnavailable)
            release()
            return
        }
        guard phase == .active || phase == .stopping else { return }
        if phase == .active { request = nil }
        isActive = false
        persistEnabled(false)
        release()
    }

    private func reconcile() {
        if phase == .active, !isRequested || !isAllowed {
            beginStopping()
            return
        }
        guard phase == .idle, let request, canStart(request.id) else { return }
        phase = .acquiring
        Task {
            guard canStart(request.id) else {
                phase = .idle
                reconcile()
                return
            }
            do {
                try await acquireLease()
            } catch {
                fail(request.id, with: error)
                phase = .idle
                reconcile()
                return
            }
            guard canStart(request.id) else {
                release()
                return
            }
            phase = .starting(request.id)
            if !startPiP() {
                didFailToStart(StartupError.pictureInPictureUnavailable)
            }
        }
    }

    private func canStart(_ requestID: UUID) -> Bool {
        request?.id == requestID && isForeground && isReady && isAllowed
    }

    private func beginStopping() {
        phase = .stopping
        stopPiP()
    }

    private func fail(_ requestID: UUID, with error: Error) {
        reportError(error)
        guard request?.id == requestID else { return }
        request = nil
        didFail = true
    }

    private func release() {
        phase = .releasing
        Task {
            do { try await releaseLease() } catch { reportError(error) }
            phase = .idle
            reconcile()
        }
    }
}
