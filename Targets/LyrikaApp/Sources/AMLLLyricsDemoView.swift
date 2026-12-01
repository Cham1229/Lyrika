import LyricsEngineKit
import SwiftUI

struct AMLLLyricsDemoView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var position: TimeInterval = 0

    private static let lyrics = try? TTMLParser.parse(Data("""
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
      <body dur="8s"><div>
        <p begin="1s" end="3s"><span begin="1s" end="2s">微風</span><span begin="2s" end="3s">醒了</span>
          <span ttm:role="x-translation" xml:lang="en">The breeze wakes.</span>
        </p>
        <p begin="4s" end="7s"><span begin="4s" end="5.5s">光落在</span><span begin="5.5s" end="7s">窗邊</span>
          <span ttm:role="x-translation" xml:lang="en">Light falls by the window.</span>
        </p>
      </div></body>
    </tt>
    """.utf8))

    var body: some View {
        NavigationStack {
            Group {
                if let lyrics = Self.lyrics {
                    FullScreenLyricsView(lyrics: lyrics, effectiveTime: position)
                        .safeAreaInset(edge: .bottom) {
                            VStack(spacing: 4) {
                                Slider(value: $position, in: 0...(lyrics.metadata.duration ?? 8), step: 0.05) {
                                    Text("播放进度")
                                }
                                Text("\(position.formatted(.number.precision(.fractionLength(2)))) 秒")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .padding()
                            .background(.regularMaterial)
                        }
                } else {
                    ContentUnavailableView("逐字歌词加载失败", systemImage: "music.note")
                }
            }
            .navigationTitle("AMLL 逐字演示")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
