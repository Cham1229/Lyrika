import Foundation
import LyricsEngineKit

public enum SpotifyAppRemoteAvailability: Equatable {
    case available, spotifyNotInstalled, missingClientID
}

public enum SpotifyAppRemoteEvent {
    case playback(PlaybackObservation)
    case disconnected
}

public enum SpotifyAppRemoteControl: Sendable {
    case previous, pause, play, next
}

public enum SpotifyAppRemoteActionError: LocalizedError {
    case disconnected, timedOut

    public var errorDescription: String? {
        switch self {
        case .disconnected: "请打开 Lyrika 重连 Spotify，或使用 Spotify 完整模式。"
        case .timedOut: "Spotify 暂未响应，请稍后重试。"
        }
    }
}

@MainActor
public protocol SpotifyAppRemoteTransporting: AnyObject {
    var availability: SpotifyAppRemoteAvailability { get }
    var hasAccessToken: Bool { get }

    func authorize(_ completion: @escaping @MainActor (Bool) -> Void)
    func cancelAuthorization()
    func handleOpenURL(_ url: URL) -> Bool
    func connect(_ receive: @escaping @MainActor (SpotifyAppRemoteEvent) -> Void)
    func disconnect()
    func playback() async throws -> PlaybackObservation
    func artworkJPEG(for track: MusicTrack) async throws -> Data?
    func control(_ command: SpotifyAppRemoteControl) async throws
}

public extension SpotifyAppRemoteTransporting {
    func playback() async throws -> PlaybackObservation { throw SpotifyAppRemoteActionError.disconnected }
    func control(_ command: SpotifyAppRemoteControl) async throws { throw SpotifyAppRemoteActionError.disconnected }
}
