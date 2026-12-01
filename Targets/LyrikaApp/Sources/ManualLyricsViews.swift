import LyricsEngineKit
import LyrikaPlatformKit
import SwiftUI
import UniformTypeIdentifiers

enum LyricsMatchingPreference {
    private static let key = "lyrika.v1.full.fuzzyMatch"

    private static var defaults: UserDefaults {
        AppGroupResolver.current.groupID.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    static var enabled: Bool { defaults.object(forKey: key) as? Bool ?? true }

    static func save(_ enabled: Bool) {
        defaults.set(enabled, forKey: key)
    }
}

struct ManualLyricsSearchContext: Identifiable {
    let round: PlaybackRound
    let track: MusicTrack

    var id: PlaybackRound { round }
}

@MainActor
struct ManualLyricsSearchView: View {
    let state: AppState
    let context: ManualLyricsSearchContext
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var request: SearchRequest?
    @State private var choice: ManualLyricsCandidate?
    @State private var results: [ManualLyricsCandidate] = []
    @State private var searched = false
    @State private var busy: Bool
    @State private var problem: LyricsActionProblem?

    private struct SearchRequest: Equatable {
        let id = UUID()
        let title: String
        let artist: String
    }

    init(state: AppState, context: ManualLyricsSearchContext) {
        self.state = state
        self.context = context
        _title = State(initialValue: context.track.title)
        _artist = State(initialValue: context.track.artist)
        let canSearch = !state.playback.isMarkedInstrumental
        _request = State(initialValue: canSearch ? SearchRequest(title: context.track.title, artist: context.track.artist) : nil)
        _busy = State(initialValue: canSearch)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("歌名", text: $title).onSubmit(startSearch)
                    TextField("歌手", text: $artist).onSubmit(startSearch)
                    Button("搜索", systemImage: "magnifyingglass", action: startSearch)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || choice != nil)
                } footer: {
                    if state.playback.isMarkedInstrumental {
                        Text("请先取消纯音乐标记后搜索。")
                    } else if context.track.stableKey == nil {
                        Text("当前曲目的选词和偏移仅在本次播放生效。")
                    }
                }
                .disabled(state.playback.isMarkedInstrumental)

                if !state.playback.isMarkedInstrumental {
                    Section("搜索结果") {
                        if busy {
                            ProgressView("正在搜索歌词…")
                        } else if results.isEmpty, searched {
                            Text("未找到歌词版本").foregroundStyle(.secondary)
                        }
                        ForEach(results) { result in
                            Button { choice = result } label: {
                                candidateRow(result)
                            }
                            .buttonStyle(.plain)
                            .disabled(choice != nil)
                        }
                        if choice != nil { ProgressView("正在应用歌词…") }
                    }
                }

                LyricsSearchSettingsSection(state: state, disablesMatching: choice != nil)
            }
            .navigationTitle("搜索歌词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .onChange(of: state.playback.fuzzyMatch) { _, _ in startSearch() }
            .lyricsActionAlert($problem)
            .task(id: request) {
                if let request { await search(request) }
            }
            .task(id: choice) {
                if let choice { await apply(choice) }
            }
        }
    }

    private func candidateRow(_ result: ManualLyricsCandidate) -> some View {
        let candidate = result.candidate
        return VStack(alignment: .leading, spacing: 5) {
            Text(candidate.title).font(.headline)
            if !candidate.artist.isEmpty { Text(candidate.artist).foregroundStyle(.secondary) }
            HStack(spacing: 8) {
                Text(providerName(candidate.provider))
                if let duration = candidate.duration, duration.isFinite, duration > 0 {
                    Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                }
                Text(result.matchScore.formatted(.percent.precision(.fractionLength(0))))
                if candidate.inlineLyrics?.metadata.hasWordByWord == true { Text("逐字") }
                if candidate.inlineLyrics?.metadata.hasTranslation == true { Text("译文") }
                if candidate.inlineLyrics?.isSynced == false { Text("纯文本") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func startSearch() {
        guard !state.playback.isMarkedInstrumental, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              choice == nil else { return }
        request = SearchRequest(title: title, artist: artist)
        results = []
        searched = false
        busy = true
    }

    private func search(_ query: SearchRequest) async {
        defer { if request == query { busy = false } }
        do {
            let found = try await state.coordinator.searchManualLyrics(title: query.title, artist: query.artist, for: context.round)
            guard !Task.isCancelled, request == query else { return }
            results = found
            searched = true
        } catch is CancellationError {
            // SwiftUI cancels the task when the user submits a new search or closes the sheet.
        } catch {
            guard !Task.isCancelled, request == query else { return }
            problem = LyricsActionProblem("搜索歌词失败", error)
        }
    }

    private func apply(_ choice: ManualLyricsCandidate) async {
        do {
            try await state.coordinator.selectManualLyrics(choice, for: context.round)
            guard !Task.isCancelled else { return }
            dismiss()
        } catch is CancellationError {
            if !Task.isCancelled { self.choice = nil }
        } catch {
            guard !Task.isCancelled else { return }
            problem = LyricsActionProblem("无法应用歌词", error)
            self.choice = nil
        }
    }

    private func providerName(_ provider: LyricProviderID) -> String {
        switch provider {
        case .amllTTML: return "AMLL"
        case .netease: return "网易云"
        case .qqMusic: return "QQ 音乐"
        case .kugou: return "酷狗"
        case .lrclib: return "LRCLIB"
        case .customHTTP: return "自定义"
        case .localFile: return "本地歌词"
        }
    }
}

@MainActor
struct LyricsSearchSettingsSection: View {
    let state: AppState
    var disablesMatching = false
    @State private var changingMode = false
    @State private var confirmsCacheClear = false
    @State private var cacheCleared = false
    @State private var problem: LyricsActionProblem?

    var body: some View {
        Section {
            Toggle("模糊匹配", isOn: Binding(
                get: { state.playback.fuzzyMatch }, set: changeMatchingMode
            ))
            .disabled(changingMode || disablesMatching)
            Button("清除自动歌词缓存", role: .destructive) { confirmsCacheClear = true }
                .confirmationDialog("清除自动歌词缓存？", isPresented: $confirmsCacheClear, titleVisibility: .visible) {
                    Button("清除自动缓存", role: .destructive, action: clearCache)
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("已导入歌词、手选版本、单曲偏移和纯音乐标记会保留。")
                }
                .lyricsActionAlert($problem)
            if cacheCleared { Text("已清除自动歌词缓存。") }
        } header: {
            Text("歌词匹配")
        } footer: {
            Text("切换模糊匹配会重置自动缓存。已导入歌词、手选版本、单曲偏移和纯音乐标记会保留。")
        }
    }

    private func changeMatchingMode(_ enabled: Bool) {
        changingMode = true
        Task {
            defer { changingMode = false }
            do { try await state.coordinator.setFuzzyMatch(enabled) }
            catch { problem = LyricsActionProblem("无法切换模糊匹配", error) }
        }
    }

    private func clearCache() {
        Task {
            do {
                try await state.coordinator.clearAutomaticCache()
                cacheCleared = true
            } catch {
                cacheCleared = false
                problem = LyricsActionProblem("无法清除自动歌词缓存", error)
            }
        }
    }
}

@MainActor
struct ManualLyricsTrackMenu: View {
    let state: AppState
    let round: PlaybackRound
    @State private var importsLyrics = false
    @State private var problem: LyricsActionProblem?

    var body: some View {
        let projection = state.playback
        Menu("单曲操作", systemImage: "ellipsis.circle") {
            Section {
                Button("提前 0.5 秒") { perform { try await state.coordinator.adjustTrackOffset(by: 0.5, for: round) } }
                Button("延后 0.5 秒") { perform { try await state.coordinator.adjustTrackOffset(by: -0.5, for: round) } }
                Button("重置偏移") { perform { try await state.coordinator.setTrackOffset(0, for: round) } }
                    .disabled(projection.trackOffsetSeconds == 0)
            } header: {
                Text("单曲偏移 \(projection.trackOffsetSeconds.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))) 秒")
            }
            Button(projection.isMarkedInstrumental ? "取消纯音乐标记" : "标记为纯音乐") {
                perform { try await state.coordinator.setInstrumental(!projection.isMarkedInstrumental, for: round) }
            }
            Button("导入本地歌词", systemImage: "doc.badge.plus") { importsLyrics = true }
        }
        .labelStyle(.iconOnly)
        .fileImporter(isPresented: $importsLyrics, allowedContentTypes: [
            UTType(filenameExtension: "lrc") ?? .plainText,
            UTType(filenameExtension: "ttml") ?? .xml
        ], onCompletion: importLyrics)
        .lyricsActionAlert($problem)
    }

    private func importLyrics(_ result: Result<URL, Error>) {
        perform {
            let url = try result.get()
            let data = try await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: url)
            }.value
            try await state.coordinator.importLocalLyrics(data, named: url.lastPathComponent, for: round)
            problem = LyricsActionProblem("已应用本地歌词", message: "单曲偏移已重置。")
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await operation() }
            catch { problem = LyricsActionProblem("无法更改当前曲目的歌词", error) }
        }
    }
}

private struct LyricsActionProblem {
    let title: String
    let message: String

    init(_ title: String, message: String) {
        self.title = title
        self.message = message
    }

    init(_ title: String, _ error: Error) {
        self.title = title
        switch error {
        case ManualLyricsError.trackChanged: message = "当前播放曲目已更换。"
        case ManualLyricsError.markedInstrumental: message = "请先取消纯音乐标记。"
        case ManualLyricsError.invalidLyrics, is TTMLParser.ParseError: message = "此歌词文件无效或缺少时间轴。"
        case ManualLyricsError.unavailable: message = "歌词服务暂不可用，请稍后再试。"
        case LyricsProviderError.notFound, LyricsProviderError.instrumental: message = "该版本没有可用的歌词。"
        default: message = "请稍后重试。"
        }
    }
}

private extension View {
    func lyricsActionAlert(_ problem: Binding<LyricsActionProblem?>) -> some View {
        alert(problem.wrappedValue?.title ?? "", isPresented: Binding(
            get: { problem.wrappedValue != nil },
            set: { if !$0 { problem.wrappedValue = nil } }
        ), presenting: problem.wrappedValue) { _ in
            Button("好", role: .cancel) {}
        } message: { problem in
            Text(problem.message)
        }
    }
}
