import Foundation

public enum LyrikaURLRoute: Equatable {
    public enum ReconnectSource: String, Equatable {
        case appleMusic = "apple_music"
        case spotify
    }

    case file, spotifySDKCallback, spotifyWebCallback
    case fullscreen, reconnect(ReconnectSource), lyricsSearch, spotifySettings

    public init?(url: URL) {
        if url.isFileURL {
            self = .file
            return
        }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        let query = parts.queryItems ?? []

        switch (parts.scheme?.lowercased(), parts.host?.lowercased(), parts.path) {
        case ("lyrika-spotify-sdk", "callback", ""), ("lyrika-spotify-sdk", "callback", "/"): self = .spotifySDKCallback
        case ("lyrika-spotify-web", "callback", ""): self = .spotifyWebCallback
        case ("lyrika", _, _) where parts.fragment != nil: return nil
        case ("lyrika", "fullscreen", "") where query.isEmpty: self = .fullscreen
        case ("lyrika", "player", "/reconnect"):
            guard query.count == 1, query[0].name == "source",
                  let value = query[0].value, let source = ReconnectSource(rawValue: value) else { return nil }
            self = .reconnect(source)
        case ("lyrika", "lyrics", "/search") where query.isEmpty: self = .lyricsSearch
        case ("lyrika", "settings", "/source") where query == [URLQueryItem(name: "platform", value: "spotify")]:
            self = .spotifySettings
        default: return nil
        }
    }
}
