#if canImport(ActivityKit)
import ActivityKit
import LyricsEngineKit

public struct LyricsActivityAttributes: ActivityAttributes {
    public typealias ContentState = LyricsActivityState

    public let sessionID: String

    public init(sessionID: String) {
        self.sessionID = sessionID
    }
}
#endif
