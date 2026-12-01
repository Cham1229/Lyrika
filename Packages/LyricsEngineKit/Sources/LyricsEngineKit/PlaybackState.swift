import Foundation

public enum PlaybackStatus: String, Codable, Hashable, Sendable {
    case playing, paused, stopped, interrupted, idle
}

public enum PlaybackSampleSource: String, Codable, Hashable, Sendable {
    case musicKitQueue, musicKitState, appRemotePush, appRemoteQuery, spotifyWebPoll, intentRefresh
}

public struct PlaybackState: Codable, Hashable, Sendable {
    public let status: PlaybackStatus
    public let position: TimeInterval?
    public let playbackRate: Double
    public let observedAt: Date
    public let source: PlaybackSampleSource
    private let duration: TimeInterval?

    public var isPlaying: Bool { status == .playing }

    public init(
        status: PlaybackStatus, rawPosition: TimeInterval?, duration: TimeInterval? = nil,
        playbackRate: Double = 1, observedAt: Date = Date(), source: PlaybackSampleSource
    ) {
        self.status = status
        self.duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let rawPosition, rawPosition.isFinite, rawPosition >= 0 {
            position = min(rawPosition, self.duration ?? rawPosition)
        } else {
            position = nil
        }
        self.playbackRate = playbackRate.isFinite && playbackRate > 0 ? playbackRate : 1
        self.observedAt = observedAt
        self.source = source
    }

    public func extrapolatedPosition(at date: Date) -> TimeInterval? {
        guard let position else { return nil }
        guard isPlaying else { return position }
        let elapsed = date.timeIntervalSince(observedAt)
        guard elapsed.isFinite else { return nil }
        let projected = position + max(0, elapsed) * playbackRate
        if let duration { return min(duration, projected) }
        return projected.isFinite ? projected : nil
    }

    public func approximateEqual(to other: Self, tolerate: TimeInterval = 0.35) -> Bool {
        guard status == other.status, playbackRate == other.playbackRate else { return false }
        switch (extrapolatedPosition(at: other.observedAt), other.position) {
        case (nil, nil): return position == nil
        case let (left?, right?): return abs(left - right) <= tolerate
        default: return false
        }
    }

    func constrained(to duration: TimeInterval?) -> Self {
        Self(
            status: status, rawPosition: position, duration: duration ?? self.duration,
            playbackRate: playbackRate, observedAt: observedAt, source: source
        )
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            status: try values.decode(PlaybackStatus.self, forKey: .status),
            rawPosition: try values.decodeIfPresent(TimeInterval.self, forKey: .position),
            duration: try values.decodeIfPresent(TimeInterval.self, forKey: .duration),
            playbackRate: try values.decodeIfPresent(Double.self, forKey: .playbackRate) ?? 1,
            observedAt: try values.decode(Date.self, forKey: .observedAt),
            source: try values.decode(PlaybackSampleSource.self, forKey: .source)
        )
    }
}
