import Foundation
import LyricsEngineKit
import Observation

@MainActor
@Observable
public final class SpotifyAppRemotePlayback {
    public enum Status: Equatable {
        case idle, authorizing, authorizationTimedOut, connecting, connected, reconnecting, needsAuthorization
    }

    private struct Update {
        let observation: PlaybackObservation
        let attempt: UUID?
    }

    public private(set) var availability: SpotifyAppRemoteAvailability
    public private(set) var status: Status = .idle

    private let coordinator: PlaybackCoordinator
    private let transport: any SpotifyAppRemoteTransporting
    private let now: @MainActor () -> Date
    private var sceneActive = false
    private var connection: PlaybackConnection?
    private var attempt: UUID?
    private var authorization: UUID?
    private var failures = 0
    @ObservationIgnored private var updates: AsyncStream<Update>.Continuation?
    @ObservationIgnored private var delivery: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?

    public init(
        coordinator: PlaybackCoordinator, transport: any SpotifyAppRemoteTransporting,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.coordinator = coordinator
        self.transport = transport
        self.now = now
        availability = transport.availability
    }

    deinit {
        updates?.finish()
        delivery?.cancel()
        timer?.cancel()
    }

    /// Start with the connection selected by the app's source switch.
    public func start(connection: PlaybackConnection) {
        guard connection.source == .spotifyAppRemote, self.connection != connection else { return }
        stop()
        self.connection = connection
        let (stream, output) = AsyncStream.makeStream(of: Update.self)
        updates = output
        delivery = Task { [weak self, coordinator] in
            for await update in stream {
                guard let self, !Task.isCancelled, self.connection == connection else { return }
                if let attempt = update.attempt, self.attempt != attempt { continue }
                await coordinator.receive(update.observation, from: connection)
                if let attempt = update.attempt, self.attempt == attempt, self.connection == connection {
                    self.status = .connected
                }
            }
        }
        if sceneActive { begin() }
    }

    public func stop() {
        guard connection != nil else { return }
        connection = nil
        updates?.finish()
        updates = nil
        delivery?.cancel()
        delivery = nil
        clearAttempt()
        cancelAuthorization()
        failures = 0
        status = .idle
    }

    public func setSceneActive(_ active: Bool) {
        if active { availability = transport.availability }
        guard sceneActive != active else { return }
        sceneActive = active
        guard connection != nil else { return }
        if active {
            begin()
        } else if status == .connected {
            // An already live IPC connection can serve a background Intent while the OS keeps it open.
            return
        } else if attempt != nil || status == .reconnecting {
            clearAttempt()
            markReconnecting()
        } else {
            // The Spotify handoff is expected to take Lyrika out of the foreground.
            timer?.cancel()
        }
    }

    @discardableResult
    public func handleOpenURL(_ url: URL) -> Bool {
        guard connection != nil, authorization != nil else { return false }
        return transport.handleOpenURL(url)
    }

    public func retry() {
        guard connection != nil, sceneActive, status != .authorizing else { return }
        availability = transport.availability
        guard availability == .available else { return }
        clearAttempt()
        let needsAuthorization = failures > 0 || status == .needsAuthorization || !transport.hasAccessToken
        failures = 0
        if needsAuthorization {
            authorize()
        } else {
            connect()
        }
    }

    public func resample() async throws {
        guard let connection, let attempt, status == .connected else { throw SpotifyAppRemoteActionError.disconnected }
        let observation: PlaybackObservation
        do {
            observation = try await transport.playback()
        } catch SpotifyAppRemoteActionError.disconnected {
            if self.connection == connection, self.attempt == attempt { connectionLost() }
            throw SpotifyAppRemoteActionError.disconnected
        }
        try Task.checkCancellation()
        guard self.connection == connection, self.attempt == attempt else { throw CancellationError() }
        await coordinator.receive(observation, from: connection)
    }

    public func artworkJPEG(for round: PlaybackRound) async throws -> Data? {
        guard let connection, let attempt else { return nil }
        let projection = await coordinator.projection
        guard self.connection == connection, self.attempt == attempt, !projection.isReconnecting,
              projection.round == round, let track = projection.track else { return nil }
        let cover = try await transport.artworkJPEG(for: track)
        let currentRound = await coordinator.projection.round
        try Task.checkCancellation()
        guard self.connection == connection, self.attempt == attempt, currentRound == round else { return nil }
        return cover
    }

    public func runControl(_ command: SpotifyAppRemoteControl) async throws {
        guard let connection, await coordinator.connection == connection, let attempt, status == .connected else {
            throw SpotifyAppRemoteActionError.disconnected
        }
        try Task.checkCancellation()
        do {
            try await transport.control(command)
        } catch SpotifyAppRemoteActionError.disconnected {
            if self.connection == connection, self.attempt == attempt { connectionLost() }
            throw SpotifyAppRemoteActionError.disconnected
        }
    }

    private func begin() {
        availability = transport.availability
        guard availability == .available, attempt == nil else { return }
        if let authorization {
            scheduleAuthorizationTimeout(authorization)
        } else if status != .needsAuthorization && status != .authorizationTimedOut {
            if transport.hasAccessToken {
                failures = 0
                connect()
            } else {
                authorize()
            }
        }
    }

    private func authorize() {
        let authorization = UUID()
        self.authorization = authorization
        status = .authorizing
        scheduleAuthorizationTimeout(authorization)
        transport.authorize { [weak self] success in
            guard let self, self.authorization == authorization else { return }
            self.cancelAuthorization()
            if success {
                self.status = .connecting
                if self.sceneActive { self.connect() }
            } else {
                self.availability = self.transport.availability
                self.status = .needsAuthorization
            }
        }
    }

    private func scheduleAuthorizationTimeout(_ authorization: UUID) {
        schedule(after: .seconds(30)) { playback in
            guard playback.authorization == authorization else { return }
            playback.cancelAuthorization()
            playback.status = .authorizationTimedOut
        }
    }

    private func cancelAuthorization() {
        guard authorization != nil else { return }
        authorization = nil
        timer?.cancel()
        transport.cancelAuthorization()
    }

    private func connect() {
        let attempt = UUID()
        self.attempt = attempt
        if status != .reconnecting { status = .connecting }
        schedule(after: .seconds(8)) { playback in
            guard playback.attempt == attempt else { return }
            playback.connectionLost()
        }
        transport.connect { [weak self] event in
            guard let self, self.attempt == attempt else { return }
            switch event {
            case let .playback(observation):
                self.timer?.cancel()
                self.failures = 0
                self.updates?.yield(Update(observation: observation, attempt: attempt))
            case .disconnected:
                self.connectionLost()
            }
        }
    }

    private func connectionLost() {
        clearAttempt()
        markReconnecting()
        availability = transport.availability
        guard sceneActive, availability == .available else { return }
        let delays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8)]
        guard failures < delays.count else { return }
        let delay = delays[failures]
        failures += 1
        schedule(after: delay) { $0.connect() }
    }

    private func markReconnecting() {
        guard status != .reconnecting else { return }
        status = .reconnecting
        updates?.yield(Update(observation: .reconnecting(observedAt: now()), attempt: nil))
    }

    private func clearAttempt() {
        timer?.cancel()
        guard attempt != nil else { return }
        // Disconnect can synchronously emit SDK callbacks.
        attempt = nil
        transport.disconnect()
    }

    private func schedule(after delay: Duration, _ action: @escaping @MainActor (SpotifyAppRemotePlayback) -> Void) {
        timer?.cancel()
        timer = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            action(self)
        }
    }
}
