import SwiftUI
import LyricsEngineKit

@MainActor
struct OfflineLyricsView: View {
    let track: OfflineTrack

    @Environment(\.scenePhase) private var scenePhase
    @State private var position: TimeInterval = 0
    @State private var showsAMLLDemo = false
    @State private var playbackAnchor: ContinuousClock.Instant? = nil
    private let clock = ContinuousClock()

    private var isPlaying: Bool { playbackAnchor != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("离线演示") {
                    LabeledContent("曲目", value: track.title)
                    LabeledContent("歌手", value: track.artist)
                }

                Section("当前歌词") {
                    Text(track.lyrics.currentLine(at: position)?.text ?? String(localized: "等待歌词开始"))
                        .font(.title2.bold())
                }

                Section("播放进度") {
                    Slider(
                        value: Binding(get: { position }, set: seek),
                        in: 0...track.duration,
                        step: 0.25
                    ) {
                        Text("播放进度")
                    }

                    LabeledContent("位置", value: "\(position.formatted(.number.precision(.fractionLength(2)))) 秒")
                        .monospacedDigit()

                    Button(isPlaying ? "暂停" : "播放", systemImage: isPlaying ? "pause.fill" : "play.fill") {
                        togglePlayback()
                    }
                }
            }
            .navigationTitle("Lyrika")
            .toolbar {
                Button("AMLL 逐字演示") { showsAMLLDemo = true }
            }
        }
        .fullScreenCover(isPresented: $showsAMLLDemo) {
            AMLLLyricsDemoView()
        }
        .task(id: isPlaying) {
            await advancePlayback()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { playbackAnchor = nil }
        }
    }

    private func seek(to position: TimeInterval) {
        playbackAnchor = nil
        self.position = position
    }

    private func togglePlayback() {
        if isPlaying {
            playbackAnchor = nil
        } else {
            if position >= track.duration { position = 0 }
            playbackAnchor = clock.now.advanced(by: .seconds(-position))
        }
    }

    private func advancePlayback() async {
        while let anchor = playbackAnchor, !Task.isCancelled {
            let elapsed = anchor.duration(to: clock.now).components
            position = min(track.duration, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)

            if position >= track.duration {
                playbackAnchor = nil
                return
            }

            do {
                try await clock.sleep(for: .milliseconds(30))
            } catch {
                return
            }
        }
    }
}
