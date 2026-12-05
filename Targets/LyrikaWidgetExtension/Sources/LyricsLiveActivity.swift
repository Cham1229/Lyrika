import ActivityKit
import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import OSLog
import SwiftUI
import UIKit
import WidgetKit

struct LyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        if #available(iOSApplicationExtension 18.0, *) {
            return configuration.supplementalActivityFamilies([.small, .medium])
        } else {
            return configuration
        }
    }

    private var configuration: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            Group {
                if #available(iOSApplicationExtension 18.0, *) {
                    SupplementalLyrics(context: context)
                } else {
                    LockScreenLyrics(context: context)
                }
            }
            .widgetURL(destination(for: context.state))
        } dynamicIsland: { context in
            let state = context.state
            let artwork = ActivityArtwork(state: state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if !state.hidesIsland {
                        TrackHeading(state: state, artwork: artwork, artworkSize: 32)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !state.hidesIsland {
                        ActivityButtons(state: state, isStale: context.isStale, expanded: true)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if !state.hidesIsland {
                        ActivityLyricBody(
                            state: state, isStale: context.isStale, layout: .expanded,
                            tint: state.appearance.islandUsesArtworkColor ? artwork.tint : .primary
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } compactLeading: {
                if !state.hidesIsland { artwork.image(size: 24) }
            } compactTrailing: {
                if !state.hidesIsland {
                    let width: CGFloat = state.appearance.islandWidth == .longest ? .infinity : 74
                    ActivityLyricBody(
                        state: state, isStale: context.isStale, layout: .compact,
                        tint: state.appearance.islandUsesArtworkColor ? artwork.tint : .primary
                    )
                    .frame(maxWidth: width, alignment: .trailing)
                }
            } minimal: {
                if !state.hidesIsland { artwork.image(size: 22, circular: true) }
            }
            .widgetURL(destination(for: state))
        }
    }

    private func destination(for state: LyricsActivityState) -> URL? {
        if state.degraded == .reconnecting {
            return URL(string: "lyrika://player/reconnect?source=spotify")
        }
        return URL(string: "lyrika://fullscreen")
    }
}

@available(iOS 18.0, *)
private struct SupplementalLyrics: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    @Environment(\.activityFamily) private var family

    var body: some View {
        switch family {
        case .small:
            let state = context.state
            let artwork = ActivityArtwork(state: state)
            let background = state.appearance.showsSupplementalArtwork == false ? nil : artwork.cover
            VStack(alignment: .leading, spacing: 4) {
                Text(state.title.isEmpty ? "Lyrika" : state.title)
                    .font(.caption)
                    .foregroundStyle(background == nil ? Color.secondary : .white.opacity(0.8))
                    .lineLimit(1)
                ActivityLyricBody(
                    state: state, isStale: context.isStale, layout: .supplemental,
                    tint: background == nil ? .primary : .white
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background {
                if let background {
                    Color.black.overlay {
                        Image(uiImage: background).resizable().scaledToFill().opacity(0.3)
                    }
                    .clipped()
                }
            }
        case .medium:
            LockScreenLyrics(context: context)
        @unknown default:
            LockScreenLyrics(context: context)
        }
    }
}

private struct LockScreenLyrics: View {
    let context: ActivityViewContext<LyricsActivityAttributes>
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        let state = context.state
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TrackHeading(state: state, artwork: ActivityArtwork(state: state), artworkSize: 34)
                Spacer(minLength: 8)
                ActivityButtons(state: state, isStale: context.isStale, expanded: false)
            }
            ActivityLyricBody(state: state, isStale: context.isStale, layout: .lockScreen, tint: .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .activityBackgroundTint(
            (colorScheme == .dark ? Color.black : .white).opacity(isLuminanceReduced ? 0.25 : 0.5)
        )
    }
}

private struct TrackHeading: View {
    let state: LyricsActivityState
    let artwork: ActivityArtwork
    let artworkSize: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            artwork.image(size: artworkSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title.isEmpty ? "Lyrika" : state.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if !state.artist.isEmpty {
                    Text(state.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

private struct ActivityButtons: View {
    let state: LyricsActivityState
    let isStale: Bool
    let expanded: Bool

    var body: some View {
        let view = state.display(at: .now, isSystemStale: isStale)
        HStack(spacing: 9) {
            if view.degraded == .reconnecting, let link = URL(string: "lyrika://player/reconnect?source=spotify") {
                Link(destination: link) { Image(systemName: "link") }
                    .accessibilityLabel("重新连接")
            } else if state.appearance.showRefreshButton || view.degraded == .staleRefresh {
                Button(intent: RefreshAppIntent()) { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("刷新歌词")
            }
            if view.degraded == .normal && !state.trackKey.isEmpty {
                if !expanded { transport(.prev, icon: "backward.fill", label: "上一首") }
                transport(.playPause, icon: state.isPlaying ? "pause.fill" : "play.fill",
                          label: state.isPlaying ? "暂停" : "播放")
                transport(.next, icon: "forward.fill", label: "下一首")
            }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private func transport(_ action: ButtonAction, icon: String, label: LocalizedStringKey) -> some View {
        Group {
            if #available(iOSApplicationExtension 18.0, *) {
                Button(intent: MusicActionAppIntent18(action: action)) { Image(systemName: icon) }
            } else {
                Button(intent: MusicActionAppIntent(action: action, fromLiveActivity: true)) { Image(systemName: icon) }
            }
        }
        .accessibilityLabel(label)
    }
}

private struct ActivityLyricBody: View {
    enum Layout {
        case lockScreen, supplemental, compact, expanded

        var isCompact: Bool { self == .compact || self == .supplemental }
        var isIsland: Bool { self == .compact || self == .expanded }
    }

    private static let logger = Logger(subsystem: "com.lyrika.app", category: "live-activity-view")
    let state: LyricsActivityState
    let isStale: Bool
    let layout: Layout
    let tint: Color

    private var showTranslation: Bool {
        layout == .lockScreen ? state.appearance.showTranslation : state.appearance.islandShowTranslation
    }

    private var singleLine: Bool {
        layout.isCompact || (layout == .lockScreen && state.appearance.singleLineOnLockScreen == true)
    }

    private var lyricFont: Font {
        guard layout != .lockScreen else { return .headline }
        let sizes: (small: CGFloat, standard: CGFloat, large: CGFloat) =
            layout.isCompact ? (11, 13, 15) : (14, 16, 18)
        switch state.appearance.islandFontSize {
        case .small: return .system(size: sizes.small, weight: .semibold)
        case .standard: return .system(size: sizes.standard, weight: .semibold)
        case .large: return .system(size: sizes.large, weight: .semibold)
        }
    }

    private var usesTimerMasks: Bool {
        layout.isIsland ? state.appearance.usesTimerMasks : state.appearance.usesLockScreenTimerMasks
    }

    var body: some View {
        let display = state.display(at: .now, isSystemStale: isStale)
        if display.degraded == .staleRefresh {
            staleLabel()
        } else if !state.isPlaying || !usesTimerMasks || state.slots.isEmpty {
            let initial = state.display(at: state.windowStartDate)
            lyrics(initial, includeNext: state.isPlaying)
        } else {
            ZStack(alignment: .topLeading) {
                ForEach(intervals, id: \.lowerBound) { interval in
                    let slotDate = state.windowStartDate.addingTimeInterval(interval.lowerBound)
                    lyrics(state.display(at: slotDate), includeNext: true)
                        .mask {
                            WindowMask(
                                range: state.mask(start: interval.lowerBound, end: interval.upperBound),
                                startsWithWindow: interval.lowerBound == 0
                            )
                        }
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(display.current?.text ?? status(display.degraded))
        }
    }

    private var intervals: [Range<TimeInterval>] {
        let end = state.windowEndDate.timeIntervalSince(state.windowStartDate)
        let edges = Set(state.slots.flatMap { [$0.start, $0.end] } + [0, end])
            .filter { $0 >= 0 && $0 <= end }.sorted()
        return zip(edges, edges.dropFirst()).map { $0..<$1 }
    }

    @ViewBuilder
    private func lyrics(_ display: LyricsActivityState.Display, includeNext: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let current = display.current {
                Text(current.text)
                    .font(lyricFont)
                    .foregroundStyle(tint)
                    .lineLimit(singleLine ? 1 : 2)
                if showTranslation, !singleLine, let translation = current.translation {
                    Text(translation).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if display.current == nil || display.degraded != .normal || state.isPaused {
                Text(status(display.degraded))
                    .font(display.current == nil ? lyricFont : .caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if includeNext, !singleLine, let next = display.next {
                Text(next.text)
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                if showTranslation, let translation = next.translation {
                    Text(translation).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .multilineTextAlignment(.leading)
    }

    private func staleLabel() -> some View {
        Self.logger.info("event=la_stale_view generation=\(state.generation) systemStale=\(isStale)")
        return Text("待刷新")
            .font(lyricFont)
            .foregroundStyle(.secondary)
    }

    private func status(_ degraded: LockScreenDegradedState) -> String {
        switch degraded {
        case .pendingSync: return String(localized: "待同步")
        case .reconnecting: return String(localized: "重连中")
        case .staleRefresh: return String(localized: "待刷新")
        case .normal:
            if state.isPaused && state.placeholder != .stopped { return String(localized: "已暂停") }
            switch state.placeholder {
            case .waiting: return String(localized: "等待歌词开始")
            case .loading: return String(localized: "歌词加载中")
            case .plain: return String(localized: "打开 Lyrika 查看歌词")
            case .noMatch: return String(localized: "暂无匹配歌词")
            case .instrumental: return String(localized: "纯音乐，请欣赏")
            case .failed: return String(localized: "歌词加载失败")
            case .stopped: return String(localized: "未在播放")
            }
        }
    }
}

private struct WindowMask: View {
    let range: LyricTimerMask
    let startsWithWindow: Bool

    var body: some View {
        Group {
            if startsWithWindow {
                Rectangle()
            } else {
                timer(range.opening, countsDown: true)
            }
        }
        .mask { timer(range.closing, countsDown: false) }
        .accessibilityHidden(true)
    }

    private func timer(_ interval: ClosedRange<Date>, countsDown: Bool) -> some View {
        let size: CGFloat = 12
        return GeometryReader { geometry in
            Text(timerInterval: interval, countsDown: countsDown, showsHours: false)
                .font(.custom("Custom-Regular", fixedSize: size))
                .lineLimit(1)
                .fixedSize()
                .frame(width: size, height: size)
                .scaleEffect(x: geometry.size.width / size, y: geometry.size.height / size)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.layoutDirection, .leftToRight)
        }
    }
}

private struct ActivityArtwork {
    let cover: UIImage?
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 4
        return cache
    }()

    init(state: LyricsActivityState) {
        guard let snapshot = try? CurrentPlaybackSnapshotReader().read(), snapshot.matchesPlaybackRound(of: state),
              let artworkID = snapshot.artworkID, let jpeg = snapshot.artworkJPEG else {
            cover = nil
            return
        }
        let identifier = artworkID.uuidString as NSString
        if let cached = Self.cache.object(forKey: identifier) {
            cover = cached
        } else if let image = UIImage(data: jpeg) {
            Self.cache.setObject(image, forKey: identifier)
            cover = image
        } else {
            cover = nil
        }
    }

    var tint: Color {
        guard let image = cover?.cgImage else { return .primary }
        var rgba = [UInt8](repeating: 0, count: 4)
        rgba.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        func brighten(_ component: UInt8) -> Double { 0.45 + 0.55 * Double(component) / 255 }
        return Color(red: brighten(rgba[0]), green: brighten(rgba[1]), blue: brighten(rgba[2]))
    }

    func image(size: CGFloat, circular: Bool = false) -> some View {
        Group {
            if let cover {
                Image(uiImage: cover).resizable().scaledToFill()
            } else {
                Color.secondary.opacity(0.2).overlay {
                    Image(systemName: "music.note").font(.system(size: size * 0.48, weight: .semibold))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: circular ? size / 2 : size * 0.22))
        .accessibilityHidden(true)
    }
}
