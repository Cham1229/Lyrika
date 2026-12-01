import Foundation
import LyricsEngineKit

public enum SpotifyAppRemoteAvailability: Equatable {
    case available, spotifyNotInstalled, missingClientID
}

public enum SpotifyAppRemoteEvent {
    case playback(PlaybackObservation)
    case disconnected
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
}
