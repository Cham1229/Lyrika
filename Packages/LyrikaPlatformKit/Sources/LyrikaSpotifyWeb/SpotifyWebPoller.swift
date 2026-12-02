import Foundation
import LyricsEngineKit

public struct SpotifyWebPoller: Sendable {
    private let api: SpotifyWebAPI
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        api: SpotifyWebAPI,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.api = api
        self.sleep = sleep
    }

    /// The coordinator owns the stream. Switching away terminates it and cancels the active HTTP read.
    public func observations(
        isForeground: @escaping @Sendable () async -> Bool = { true },
        report: @escaping @Sendable (SpotifyWebError?) async -> Void = { _ in },
        reportRateLimit: @escaping @Sendable (TimeInterval) async -> Void = { _ in }
    ) -> AsyncStream<PlaybackObservation> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: PlaybackObservation.self, bufferingPolicy: .bufferingNewest(1)
        )
        let task = Task {
            defer { continuation.finish() }
            while !Task.isCancelled {
                let delay: TimeInterval
                do {
                    let sample = try await api.playback()
                    try Task.checkCancellation()
                    await report(nil)
                    try Task.checkCancellation()
                    continuation.yield(sample)
                    delay = await isForeground() ? foregroundInterval(for: sample) : 15
                } catch is CancellationError {
                    return
                } catch let error as URLError where error.code == .callIsActive {
                    // Let the phone call own the connection. Keep the last confirmed playback state.
                    delay = 15
                } catch {
                    guard !Task.isCancelled else { return }
                    let problem = error as? SpotifyWebError ?? .networkUnavailable
                    if case let .rateLimited(retryAfter) = problem {
                        await reportRateLimit(retryAfter)
                        delay = retryAfter
                    } else {
                        await report(problem)
                        guard !Task.isCancelled else { return }
                        if problem == .reauthorizationRequired { return }
                        continuation.yield(.unavailable(observedAt: api.now()))
                        delay = await isForeground() ? 8 : 15
                    }
                }
                do { try await sleep(delay) }
                catch { return }
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func foregroundInterval(for observation: PlaybackObservation) -> TimeInterval {
        guard case let .track(_, playback) = observation else { return 8 }
        return playback.isPlaying ? 2 : 5
    }
}
