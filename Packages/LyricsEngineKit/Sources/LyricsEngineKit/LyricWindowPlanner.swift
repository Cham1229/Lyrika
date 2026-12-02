import Foundation

public enum LockScreenDegradedState: String, Codable, Hashable, Sendable {
    case normal, pendingSync, reconnecting, staleRefresh
}

public enum LiveActivityAutoClose: Int, CaseIterable, Sendable {
    case fiveSeconds = 5, thirtySeconds = 30, oneMinute = 60, fiveMinutes = 300, never = 0

    public func deadline(after pausedAt: Date) -> Date? {
        self == .never ? nil : pausedAt.addingTimeInterval(TimeInterval(rawValue))
    }
}

public struct LyricsActivityAppearance: Codable, Hashable, Sendable {
    public enum IslandWidth: String, Codable, CaseIterable, Sendable {
        case standard, longest
    }

    public enum IslandFontSize: String, Codable, CaseIterable, Sendable {
        case small, standard, large
    }

    public var showTranslation = true
    public var showRefreshButton = true
    public var islandShowTranslation = false
    public var islandWidth: IslandWidth = .standard
    public var islandFontSize: IslandFontSize = .standard
    public var islandUsesArtworkColor = true
    public var islandHideOnPause = false
    public var islandHidden = false
    public var usesTimerMasks = true
    public var showsSupplementalArtwork: Bool?
    public var carPlayCompatibility: Bool?
    public var carPlayAvoidOverlap: Bool?
    public var singleLineOnLockScreen: Bool?
    public var disablesLockScreenTimerMasks: Bool?

    public var usesLockScreenTimerMasks: Bool {
        usesTimerMasks && disablesLockScreenTimerMasks != true
    }

    public init() {}

    public mutating func applyCarPlay(connected: Bool, compatibility: Bool, avoidsOverlap: Bool) {
        disablesLockScreenTimerMasks = connected && compatibility ? true : nil
        singleLineOnLockScreen = connected && avoidsOverlap ? true : nil
    }
}

public struct LyricSlot: Codable, Hashable, Sendable {
    public let lineIndex: Int
    public let start: TimeInterval
    public let duration: TimeInterval
    public let text: String
    public let translation: String?

    public var end: TimeInterval { start + duration }

    private enum CodingKeys: String, CodingKey {
        case lineIndex = "i", start = "s", duration = "d", text = "t", translation = "tr"
    }
}

public struct LyricTimerMask: Hashable, Sendable {
    public let opening: ClosedRange<Date>
    public let closing: ClosedRange<Date>

    public init(start: Date, end: Date) {
        opening = start...start.addingTimeInterval(30)
        closing = end.addingTimeInterval(-30)...end
    }

    public func contains(_ date: Date) -> Bool {
        date >= opening.lowerBound && date < closing.upperBound
    }
}

public struct LyricsActivityState: Codable, Hashable, Sendable {
    public enum Placeholder: String, Codable, Hashable, Sendable {
        case waiting, loading, plain, noMatch, instrumental, failed, stopped
    }

    public struct Display: Equatable, Sendable {
        public let degraded: LockScreenDegradedState
        public let current: LyricSlot?
        public let next: LyricSlot?
    }

    public let generation: UInt64
    public let playbackRoundID: UUID?
    public let trackKey: String
    public let title: String
    public let artist: String
    public let isPlaying: Bool
    public let isPaused: Bool
    public let degraded: LockScreenDegradedState
    public let windowStartDate: Date
    public private(set) var windowEndDate: Date
    public private(set) var slots: [LyricSlot]
    public let placeholder: Placeholder
    public let appearance: LyricsActivityAppearance

    public var staleDate: Date? { isPlaying ? windowEndDate : nil }
    public var hidesIsland: Bool { appearance.islandHidden || (isPaused && appearance.islandHideOnPause) }

    public func nextUpdateDate(after date: Date) -> Date? {
        guard isPlaying, date < windowEndDate else { return nil }
        let refresh = windowEndDate.addingTimeInterval(-2)
        var next = refresh > date ? refresh : windowEndDate
        if !appearance.usesLockScreenTimerMasks {
            for slot in slots {
                for boundary in [slot.start, slot.end] {
                    let instant = windowStartDate.addingTimeInterval(boundary)
                    if instant > date { next = min(next, instant) }
                }
            }
        }
        return next
    }

    public func display(at date: Date, isSystemStale: Bool = false) -> Display {
        if isSystemStale || degraded == .staleRefresh || staleDate.map({ date >= $0 }) == true {
            return Display(degraded: .staleRefresh, current: nil, next: nil)
        }
        guard isPlaying else { return Display(degraded: degraded, current: slots.first, next: nil) }
        let current = slots.last { mask(start: $0.start, end: $0.end).contains(date) }
        let position = date.timeIntervalSince(windowStartDate)
        let next = slots.first { $0.start > position && $0.lineIndex != current?.lineIndex }
        return Display(degraded: degraded, current: current, next: next)
    }

    public func mask(start: TimeInterval, end: TimeInterval) -> LyricTimerMask {
        LyricTimerMask(
            start: windowStartDate.addingTimeInterval(start),
            end: windowStartDate.addingTimeInterval(end)
        )
    }

    init(
        generation: UInt64, playbackRoundID: UUID?, trackKey: String, title: String, artist: String,
        isPlaying: Bool, isPaused: Bool, degraded: LockScreenDegradedState, windowStartDate: Date,
        windowEndDate: Date, slots: [LyricSlot], placeholder: Placeholder, appearance: LyricsActivityAppearance
    ) {
        self.generation = generation
        self.playbackRoundID = playbackRoundID
        self.trackKey = trackKey
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
        self.isPaused = isPaused
        self.degraded = degraded
        self.windowStartDate = windowStartDate
        self.windowEndDate = windowEndDate
        self.slots = slots
        self.placeholder = placeholder
        self.appearance = appearance
    }

    fileprivate mutating func fitPayload() -> Bool {
        let encoder = JSONEncoder()
        func fits(_ state: Self) -> Bool {
            (try? encoder.encode(state).count).map { $0 <= LyricWindowPlanner.maxPayloadBytes } ?? false
        }

        guard !fits(self) else { return true }
        for index in slots.indices.reversed() {
            let slot = slots[index]
            guard let translation = slot.translation, translation.utf8.count > 60 else { continue }
            slots[index] = LyricSlot(
                lineIndex: slot.lineIndex, start: slot.start, duration: slot.duration,
                text: slot.text, translation: LyricWindowPlanner.truncate(translation, bytes: 60)
            )
            if fits(self) { return true }
        }
        while slots.count > 1 {
            slots.removeLast()
            if let last = slots.last, isPlaying {
                windowEndDate = windowStartDate.addingTimeInterval(last.end)
            }
            if fits(self) { return true }
        }
        return fits(self)
    }
}

public struct LyricWindowPlanner: Sendable {
    public static let maxHorizon: TimeInterval = 30
    public static let maxPayloadBytes = 1_800

    public init() {}

    /// Plans the state sent to ActivityKit and rendered by the extension.
    public func plan(
        _ projection: PlaybackProjection, at date: Date,
        appearance: LyricsActivityAppearance = .init(), interruptedAt: Date? = nil,
        waitingForFreshSample: Bool = false
    ) -> LyricsActivityState? {
        let track = projection.track
        guard track != nil || projection.phase == .idle else { return nil }
        let playback = projection.playback
        let position = projection.effectiveLyricPosition(at: interruptedAt ?? date)
        let playing = playback?.isPlaying == true && interruptedAt == nil
        let paused = playback?.status == .paused || projection.phase == .idle
        var horizon = Self.maxHorizon
        if playing, playback?.source == .spotifyWebPoll, let observation = projection.lastConfirmedAt {
            horizon = min(horizon, observation.addingTimeInterval(Self.maxHorizon).timeIntervalSince(date))
        }

        let degraded: LockScreenDegradedState
        if projection.isPendingSync || interruptedAt != nil {
            degraded = .pendingSync
        } else if projection.isReconnecting {
            degraded = .reconnecting
        } else if playing && (waitingForFreshSample || horizon <= 0) {
            degraded = .staleRefresh
        } else {
            degraded = .normal
        }
        let isPlaying = playing && degraded == .normal
        let includeTranslation = appearance.showTranslation || appearance.islandShowTranslation
        var slots: [LyricSlot] = []
        if case let .timeline(lyrics) = projection.lyrics, let position, degraded != .staleRefresh {
            if isPlaying, let playback {
                slots = timedSlots(
                    lyrics, at: position, rate: playback.playbackRate,
                    horizon: horizon, includeTranslation: includeTranslation
                )
            } else if let index = lyrics.activeLineIndex(at: position) {
                slots = [makeSlot(index, lyrics.lines[index], start: 0, duration: 0, translation: includeTranslation)]
            }
        }
        let end = isPlaying ? min(horizon, slots.last?.end ?? horizon) : 0
        var state = LyricsActivityState(
            generation: projection.generation, playbackRoundID: projection.round?.id,
            trackKey: Self.truncate(track?.dedupKey ?? "", bytes: 120),
            title: Self.truncate(String((track?.title ?? "").prefix(64)), bytes: 192),
            artist: Self.truncate(String((track?.artist ?? "").prefix(48)), bytes: 144),
            isPlaying: isPlaying, isPaused: paused, degraded: degraded, windowStartDate: date,
            windowEndDate: date.addingTimeInterval(end), slots: slots,
            placeholder: track == nil ? .stopped : placeholder(projection.lyrics),
            appearance: appearance
        )
        return state.fitPayload() ? state : nil
    }

    private func timedSlots(
        _ lyrics: Lyrics, at position: TimeInterval, rate: Double,
        horizon: TimeInterval, includeTranslation: Bool
    ) -> [LyricSlot] {
        let lines = lyrics.lines
        var index = lyrics.activeLineIndex(at: position) ?? 0
        var slots: [LyricSlot] = []
        while index < lines.count && slots.count < 5 {
            let line = lines[index]
            let start = max(0, (line.startTime - position) / rate)
            guard start < horizon else { break }
            var next = index + 1
            while next < lines.count, lines[next].isFilteredOut { next += 1 }
            if !line.isFilteredOut, !line.text.isEmpty {
                let nextStart = next < lines.count ? lines[next].startTime : .infinity
                let lineEnd = (min(nextStart, line.endTime ?? .infinity) - position) / rate
                let end = min(horizon, lineEnd)
                var segmentStart = start
                while segmentStart < end && slots.count < 5 {
                    let segmentEnd = lineEnd - (line.startTime - position) / rate > Self.maxHorizon
                        ? min(end, segmentStart + 28) : end
                    slots.append(makeSlot(
                        index, line, start: segmentStart, duration: segmentEnd - segmentStart,
                        translation: includeTranslation
                    ))
                    segmentStart = segmentEnd
                }
            }
            index = next
        }
        return slots
    }

    private func makeSlot(
        _ index: Int, _ line: LyricsLine, start: TimeInterval, duration: TimeInterval, translation: Bool
    ) -> LyricSlot {
        let translated = translation ? line.translations.keys.sorted().lazy
            .compactMap { line.translations[$0] }.first { !$0.isEmpty } : nil
        return LyricSlot(
            lineIndex: index, start: start, duration: duration, text: Self.truncate(line.text, bytes: 120),
            translation: translated.map { Self.truncate($0, bytes: 120) }
        )
    }

    private func placeholder(_ lyrics: LyricPresentation) -> LyricsActivityState.Placeholder {
        switch lyrics {
        case .timeline: return .waiting
        case .loading: return .loading
        case .plain: return .plain
        case .noMatch: return .noMatch
        case .instrumental: return .instrumental
        case .failed: return .failed
        }
    }

    fileprivate static func truncate(_ text: String, bytes: Int) -> String {
        var result = ""
        var remainingBytes = bytes
        for character in text {
            let length = String(character).utf8.count
            guard remainingBytes >= length else { break }
            result.append(character.unicodeScalars.contains(where: {
                $0.value < 32 || (127...159).contains($0.value)
            }) ? " " : character)
            remainingBytes -= length
        }
        return result
    }
}
