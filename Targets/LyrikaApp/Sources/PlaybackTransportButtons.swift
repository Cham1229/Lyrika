import LyricsEngineKit
import SwiftUI

struct PlaybackTransportButtons: View {
    enum Command { case previous, toggle, next }

    let isPlaying: Bool
    var canToggle = true
    var isBusy = false
    var prominent = false
    let command: ((Command) -> Void)?

    var body: some View {
        HStack(spacing: prominent ? 12 : 0) {
            button("上一首", icon: "backward.end.fill", action: .previous)
            button(isPlaying ? "暂停" : "播放", icon: isPlaying ? "pause.fill" : "play.fill", action: .toggle)
                .disabled(!canToggle)
            button("下一首", icon: "forward.end.fill", action: .next)
        }
        .buttonStyle(.plain)
        .disabled(isBusy || command == nil)
        .opacity(command == nil ? 0.55 : 1)
    }

    private func button(_ title: String, icon: String, action: Command) -> some View {
        Button {
            command?(action)
        } label: {
            Image(systemName: icon)
                .font(.system(size: iconSize(action), weight: .semibold))
                .frame(width: prominent ? 48 : 44, height: prominent ? 52 : 44)
                .background {
                    if action == .toggle {
                        Circle().fill(.primary.opacity(0.12)).frame(width: prominent ? 48 : 40)
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    private func iconSize(_ action: Command) -> CGFloat {
        if prominent { return action == .toggle ? 22 : 16 }
        return action == .toggle ? 18 : 14
    }
}

@MainActor
struct PlaybackControls: View {
    let state: AppState
    var prominent = false

    var body: some View {
        let playback = state.playback
        if let sample = playback.playback, let track = state.displayedTrack {
            switch state.selectedSource {
            case .appleMusic:
                let player = state.appleMusic
                PlaybackTransportButtons(
                    isPlaying: sample.isPlaying,
                    canToggle: sample.status == .playing || sample.status == .paused,
                    isBusy: player.runningCommand, prominent: prominent
                ) { command in
                    Task {
                        switch command {
                        case .previous: await player.run(.previous, for: track)
                        case .toggle: await player.run(.togglePlayback, for: track)
                        case .next: await player.run(.next, for: track)
                        }
                    }
                }
            case .spotifyWeb:
                let player = state.spotifyWeb
                PlaybackTransportButtons(
                    isPlaying: sample.isPlaying,
                    isBusy: player.isSendingControl || player.requiresPremium, prominent: prominent
                ) { command in
                    Task {
                        switch command {
                        case .previous: await player.control(.previous, track: track)
                        case .toggle: await player.control(sample.isPlaying ? .pause : .play, track: track)
                        case .next: await player.control(.next, track: track)
                        }
                    }
                }
            case .spotifyAppRemote:
                PlaybackTransportButtons(isPlaying: sample.isPlaying, prominent: prominent, command: nil)
            }
        } else {
            PlaybackTransportButtons(isPlaying: false, prominent: prominent, command: nil)
        }
    }
}
