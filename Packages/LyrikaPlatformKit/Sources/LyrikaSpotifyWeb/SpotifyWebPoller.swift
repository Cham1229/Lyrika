import Foundation
import LyricsEngineKit

public actor SpotifyWebPoller {
    public struct Read: Sendable {
        public let sequence: UInt64
        public let result: Result<PlaybackObservation, Error>
    }

    private let api: SpotifyWebAPI
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var sequence: UInt64 = 0

    public init(
        api: SpotifyWebAPI,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.api = api
        self.sleep = sleep
    }

    /// Polling and explicit refreshes share the same order, assigned before either suspends for HTTP.
    public func read() async -> Read {
        sequence += 1
        let order = sequence
        do {
            return Read(sequence: order, result: .success(try await api.playback()))
        } catch {
            return Read(sequence: order, result: .failure(error))
        }
    }

    /// Cancel the owning task on a source switch to cancel the active request and sleep.
    public func poll(
        isForeground: @escaping @Sendable () async -> Bool = { true },
        receive: @escaping @Sendable (Read) async -> Bool
    ) async {
        while !Task.isCancelled {
            let read = await read()
            guard !Task.isCancelled else { return }
            let delay: TimeInterval
            switch read.result {
            case let .success(sample):
                _ = await receive(read)
                delay = await isForeground() ? foregroundInterval(for: sample) : 15
            case .failure(is CancellationError):
                return
            case let .failure(error as URLError) where error.code == .callIsActive:
                // Let the phone call own the connection. Keep the last confirmed playback state.
                delay = 15
            case let .failure(error):
                let accepted = await receive(read)
                switch error as? SpotifyWebError {
                case .reauthorizationRequired where accepted: return
                case let .rateLimited(retryAfter): delay = retryAfter
                default: delay = await isForeground() ? 8 : 15
                }
            }
            do { try await sleep(delay) }
            catch { return }
        }
    }

    private func foregroundInterval(for observation: PlaybackObservation) -> TimeInterval {
        guard case let .track(_, playback) = observation else { return 8 }
        return playback.isPlaying ? 2 : 5
    }
}
