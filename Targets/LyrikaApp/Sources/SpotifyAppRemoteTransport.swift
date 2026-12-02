import Foundation
import LyricsEngineKit
import LyrikaSpotifyAppRemote
import SpotifyiOS
import UIKit

@MainActor
final class SpotifyAppRemoteTransport: SpotifyAppRemoteTransporting {
    private static let redirectURL = URL(string: "lyrika-spotify-sdk://callback")!
    private static let spotifyURL = URL(string: "spotify:")!

    private let configuration: SPTConfiguration?
    private let clientID: String
    private var accessToken: String?
    private var authorizationRemote: SPTAppRemote?
    private var authorizationCompletion: (@MainActor (Bool) -> Void)?
    private var session: SpotifyAppRemoteSession?

    init(bundle: Bundle = .main) {
        let key = "LYRIKA_SPOTIFY_APP_REMOTE_CLIENT_ID"
        let value = (bundle.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        clientID = value.hasPrefix("$(") ? "" : value
        if clientID.isEmpty {
            configuration = nil
        } else {
            configuration = SPTConfiguration(clientID: clientID, redirectURL: Self.redirectURL)
            accessToken = SpotifyAppRemoteTokenStore.read(clientID: clientID)
        }
    }

    var availability: SpotifyAppRemoteAvailability {
        guard UIApplication.shared.canOpenURL(Self.spotifyURL) else { return .spotifyNotInstalled }
        return configuration == nil ? .missingClientID : .available
    }

    var hasAccessToken: Bool { accessToken != nil }

    func authorize(_ completion: @escaping @MainActor (Bool) -> Void) {
        guard availability == .available, let configuration else {
            completion(false)
            return
        }
        let remote = SPTAppRemote(configuration: configuration, logLevel: .none)
        authorizationRemote = remote
        authorizationCompletion = completion
        // An empty URI keeps current playback or wakes Spotify with its last track.
        remote.authorizeAndPlayURI("") { [weak self, weak remote] canOpen in
            guard let self, let remote, self.authorizationRemote === remote, !canOpen else { return }
            self.finishAuthorization(token: nil)
        }
    }

    func handleOpenURL(_ url: URL) -> Bool {
        guard let remote = authorizationRemote,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == Self.redirectURL.scheme, components.host == Self.redirectURL.host,
              components.path == Self.redirectURL.path, components.port == nil,
              components.user == nil, components.password == nil,
              let parameters = remote.authorizationParameters(from: url) else { return false }
        let token = parameters[SPTAppRemoteAccessTokenKey]
        guard token != nil || parameters[SPTAppRemoteErrorDescriptionKey] != nil
                || parameters[SPTAppRemoteErrorKey] != nil else { return false }
        finishAuthorization(token: token)
        return true
    }

    func cancelAuthorization() {
        authorizationRemote = nil
        authorizationCompletion = nil
    }

    func connect(_ receive: @escaping @MainActor (SpotifyAppRemoteEvent) -> Void) {
        disconnect()
        guard let configuration, let accessToken else {
            receive(.disconnected)
            return
        }
        let session = SpotifyAppRemoteSession(configuration: configuration, token: accessToken, receive: receive)
        self.session = session
        session.connect()
    }

    func disconnect() {
        let session = session
        self.session = nil
        session?.disconnect()
    }

    func playback() async throws -> PlaybackObservation {
        guard let session else { throw SpotifyAppRemoteActionError.disconnected }
        return try await session.playback()
    }

    func artworkJPEG(for track: MusicTrack) async throws -> Data? {
        try await session?.artworkJPEG(for: track)
    }

    func control(_ command: SpotifyAppRemoteControl) async throws {
        guard let session else { throw SpotifyAppRemoteActionError.disconnected }
        try await session.control(command)
    }

    private func finishAuthorization(token: String?) {
        let completion = authorizationCompletion
        cancelAuthorization()
        guard let token, !token.isEmpty else {
            completion?(false)
            return
        }
        accessToken = token
        SpotifyAppRemoteTokenStore.write(token: token, clientID: clientID)
        completion?(true)
    }
}

@MainActor
private final class SpotifyAppRemoteSession: NSObject,
    @preconcurrency SPTAppRemoteDelegate, @preconcurrency SPTAppRemotePlayerStateDelegate
{
    private let remote: SPTAppRemote
    private var receive: (@MainActor (SpotifyAppRemoteEvent) -> Void)?
    private var receivedPush = false
    private var trackForArtwork: (track: any SPTAppRemoteTrack, observedAt: Date)?

    init(configuration: SPTConfiguration, token: String, receive: @escaping @MainActor (SpotifyAppRemoteEvent) -> Void) {
        remote = SPTAppRemote(configuration: configuration, logLevel: .none)
        self.receive = receive
        super.init()
        remote.connectionParameters.accessToken = token
        remote.delegate = self
    }

    func connect() { remote.connect() }

    func disconnect() {
        // Clear callbacks before disconnecting so in-flight SDK work cannot publish.
        receive = nil
        trackForArtwork = nil
        remote.delegate = nil
        remote.playerAPI?.delegate = nil
        if remote.isConnected { remote.playerAPI?.unsubscribe(toPlayerState: nil) }
        remote.disconnect()
    }

    func appRemoteDidEstablishConnection(_ appRemote: SPTAppRemote) {
        guard receive != nil, let player = appRemote.playerAPI else {
            receive?(.disconnected)
            return
        }
        player.delegate = self
        player.subscribe { [weak self] _, error in
            if error != nil { self?.receive?(.disconnected) }
        }
        guard receive != nil else { return }
        player.getPlayerState { [weak self] result, error in
            // A push received during the initial query is newer for this connection.
            guard let self, self.receive != nil, !self.receivedPush else { return }
            if error == nil, let state = result as? SPTAppRemotePlayerState {
                self.publish(state, source: .appRemoteQuery)
            } else {
                self.receive?(.disconnected)
            }
        }
    }

    func appRemote(_ appRemote: SPTAppRemote, didFailConnectionAttemptWithError error: Error?) {
        receive?(.disconnected)
    }

    func appRemote(_ appRemote: SPTAppRemote, didDisconnectWithError error: Error?) {
        receive?(.disconnected)
    }

    func playerStateDidChange(_ playerState: SPTAppRemotePlayerState) {
        receivedPush = true
        publish(playerState, source: .appRemotePush)
    }

    func playback() async throws -> PlaybackObservation {
        guard remote.isConnected, let player = remote.playerAPI else { throw SpotifyAppRemoteActionError.disconnected }
        let requestedAt = Date()
        return try await request({ player.getPlayerState($0) }) { [weak self] result in
            guard let self, let state = result as? SPTAppRemotePlayerState else { return nil }
            return self.observation(state, source: .intentRefresh, at: requestedAt)
        }
    }

    func artworkJPEG(for track: MusicTrack) async throws -> Data? {
        guard remote.isConnected, let api = remote.imageAPI, let item = trackForArtwork?.track,
              item.uri == track.ephemeralID else { return nil }
        let jpeg: Data = try await request({ callback in
            api.fetchImage(forItem: item, with: CGSize(width: 200, height: 200), callback: callback)
        }) { result in
            (result as? UIImage)?.jpegData(compressionQuality: 0.85)
        }
        return jpeg
    }

    func control(_ command: SpotifyAppRemoteControl) async throws {
        guard remote.isConnected, let player = remote.playerAPI else { throw SpotifyAppRemoteActionError.disconnected }
        let _: Void = try await request({ callback in
            switch command {
            case .previous: player.skip(toPrevious: callback)
            case .pause: player.pause(callback)
            case .play: player.resume(callback)
            case .next: player.skip(toNext: callback)
            }
        }) { _ in () }
    }

    private func request<Value: Sendable>(
        _ send: (@escaping SPTAppRemoteCallback) -> Void, decode: @escaping (Any?) -> Value?
    ) async throws -> Value {
        let (responses, continuation) = AsyncThrowingStream<Value, Error>.makeStream()
        defer { continuation.finish() }
        send { result, error in
            if let error {
                continuation.finish(throwing: error)
            } else if let value = decode(result) {
                continuation.yield(value)
                continuation.finish()
            } else {
                continuation.finish(throwing: SpotifyAppRemoteActionError.disconnected)
            }
        }
        return try await withThrowingTaskGroup(of: Value.self) { tasks in
            tasks.addTask {
                for try await response in responses { return response }
                throw CancellationError()
            }
            tasks.addTask {
                try await Task.sleep(for: .seconds(4))
                throw SpotifyAppRemoteActionError.timedOut
            }
            defer { tasks.cancelAll() }
            guard let response = try await tasks.next() else { throw CancellationError() }
            return response
        }
    }

    private func publish(_ state: SPTAppRemotePlayerState, source: PlaybackSampleSource) {
        receive?(.playback(observation(state, source: source, at: Date())))
    }

    private func observation(
        _ state: SPTAppRemotePlayerState, source: PlaybackSampleSource, at date: Date
    ) -> PlaybackObservation {
        let item = state.track
        if date >= (trackForArtwork?.observedAt ?? .distantPast) {
            trackForArtwork = (item, date)
        }
        guard !item.uri.isEmpty else { return .idle(observedAt: date) }
        let track = MusicTrack(
            platform: .spotify, stableKey: PlatformTrackKey(platform: .spotify, rawID: item.uri),
            ephemeralID: item.uri, title: item.name, artist: item.artist.name, album: item.album.name,
            duration: TimeInterval(item.duration) / 1_000
        )
        let playback = PlaybackState(
            status: state.isPaused ? .paused : .playing, rawPosition: TimeInterval(state.playbackPosition) / 1_000,
            duration: track.duration, playbackRate: Double(state.playbackSpeed), observedAt: date, source: source
        )
        return .track(track, playback)
    }
}

private enum SpotifyAppRemoteTokenStore {
    private struct Credential: Codable {
        let clientID: String
        let accessToken: String
    }

    private static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "SpotifyAppRemote", directoryHint: .isDirectory)
    }

    static func read(clientID: String) -> String? {
        let file = directory.appending(path: "credential.json")
        guard let data = try? Data(contentsOf: file),
              let credential = try? JSONDecoder().decode(Credential.self, from: data),
              credential.clientID == clientID else { return nil }
        return credential.accessToken
    }

    static func write(token: String, clientID: String) {
        do {
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var resource = URLResourceValues()
            resource.isExcludedFromBackup = true
            try folder.setResourceValues(resource)
            let data = try JSONEncoder().encode(Credential(clientID: clientID, accessToken: token))
            try data.write(
                to: folder.appending(path: "credential.json"),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        } catch {
            // The authorization remains usable in this process without persisted credentials.
        }
    }
}
