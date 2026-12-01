import LyricsEngineKit
import LyrikaPlatformKit
import SwiftUI

enum LyricsPlaybackPreferences {
    private static let matchKey = "lyrika.v1.full.fuzzyMatch"
    private static let delayKey = "lyrika.v1.full.globalDelayMS"

    private static var defaults: UserDefaults {
        AppGroupResolver.current.groupID.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    static var fuzzyMatch: Bool { defaults.object(forKey: matchKey) as? Bool ?? true }
    static var globalDelayMS: Int { defaults.integer(forKey: delayKey) }

    static func saveFuzzyMatch(_ enabled: Bool) {
        defaults.set(enabled, forKey: matchKey)
    }

    static func saveGlobalDelayMS(_ milliseconds: Int) {
        defaults.set(milliseconds, forKey: delayKey)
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
    @State private var importsLyrics = false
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

                Section {
                    Button("导入本地歌词", systemImage: "doc.badge.plus") { importsLyrics = true }
                    if state.playback.hasLocalLyrics {
                        Button("刷新本地歌词", systemImage: "arrow.clockwise") {
                            Task {
                                do { try await state.coordinator.refreshLocalLyrics(for: context.round) }
                                catch { problem = LyricsActionProblem("无法刷新本地歌词", error) }
                            }
                        }
                        .disabled(state.playback.isMarkedInstrumental)
                    }
                } header: {
                    Text("本地歌词")
                } footer: {
                    if state.playback.hasLocalLyrics {
                        Text("将同名文件放入「文件 → 我的 iPhone 或 iPad → Lyrika」，再点按刷新。")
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
            .fileImporter(isPresented: $importsLyrics, allowedContentTypes: LocalLyricsFile.contentTypes) { result in
                Task {
                    do {
                        let file = try await LocalLyricsFile.read(result.get())
                        try await file.bind(to: context.round, in: state.coordinator)
                        problem = .localLyricsApplied
                    } catch {
                        problem = LyricsActionProblem("无法导入歌词", error)
                    }
                }
            }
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
struct GlobalLyricsDelaySettingsSection: View {
    let state: AppState
    @State private var draft: String?
    @FocusState private var editing: Bool

    private var milliseconds: Int? {
        guard let draft, let value = Int(draft), (-5_000...5_000).contains(value) else { return nil }
        return value
    }

    var body: some View {
        Section {
            TextField("全局延迟（毫秒）", text: Binding(
                get: { draft ?? String(state.playback.globalDelayMS) }, set: { draft = $0 }
            ))
            .keyboardType(.numbersAndPunctuation)
            .focused($editing)
            .onSubmit(apply)
            Button("应用全局延迟", action: apply).disabled(milliseconds == nil)
        } header: {
            Text("全局延迟（毫秒）")
        } footer: {
            Text("范围为 -5000 到 5000 毫秒。正值提前显示，负值延后显示。")
        }
    }

    private func apply() {
        guard let milliseconds else { return }
        editing = false
        Task {
            await state.coordinator.setGlobalDelayMS(milliseconds)
            if draft.flatMap(Int.init) == milliseconds { draft = nil }
        }
    }
}

@MainActor
struct ManualLyricsTrackMenu: View {
    let state: AppState
    let round: PlaybackRound
    @State private var importsLyrics = false
    @State private var exportsLyrics = false
    @State private var exportDocument: LRCExportDocument?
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
            if projection.hasLocalLyrics {
                Button("刷新本地歌词", systemImage: "arrow.clockwise") {
                    perform { try await state.coordinator.refreshLocalLyrics(for: round) }
                }
                .disabled(projection.isMarkedInstrumental)
            }
            if case .timeline = projection.lyrics {
                Button("导出当前歌词", systemImage: "square.and.arrow.up") {
                    perform {
                        let data = try await state.coordinator.exportCurrentLyrics(for: round)
                        exportDocument = LRCExportDocument(data: data)
                        exportsLyrics = true
                    }
                }
            }
        }
        .labelStyle(.iconOnly)
        .fileImporter(isPresented: $importsLyrics, allowedContentTypes: LocalLyricsFile.contentTypes, onCompletion: importLyrics)
        .fileExporter(
            isPresented: $exportsLyrics, document: exportDocument,
            contentType: LocalLyricsFile.lrc, defaultFilename: "\(exportName).lrc"
        ) { result in
            if case let .failure(error) = result { problem = LyricsActionProblem("无法导出歌词", error) }
        }
        .lyricsActionAlert($problem)
    }

    private var exportName: String {
        let title = state.playback.track?.title ?? "歌词"
        let separators = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        let name = title.components(separatedBy: separators).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name == "." || name == ".." ? "歌词" : String(name.prefix(100))
    }

    private func importLyrics(_ result: Result<URL, Error>) {
        perform {
            let file = try await LocalLyricsFile.read(result.get())
            try await file.bind(to: round, in: state.coordinator)
            problem = .localLyricsApplied
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await operation() }
            catch { problem = LyricsActionProblem("无法更改当前曲目的歌词", error) }
        }
    }
}

@MainActor
struct OpenedLyricsFileControls: View {
    let state: AppState

    var body: some View {
        if state.openedLyricsFile != nil || state.lyricsFileOpenProblem != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let file = state.openedLyricsFile {
                    Text(file.name).font(.headline)
                    if let round = state.playback.round, let track = state.playback.track, !state.isSwitchingSource {
                        Button("绑定到「\(track.title)」") {
                            Task { await state.bindOpenedLyricsFile(for: round) }
                        }
                        .disabled(state.isBindingOpenedLyricsFile)
                    } else {
                        Text("开始播放后即可绑定歌词。").foregroundStyle(.secondary)
                    }
                    Button("取消", role: .cancel) {
                        state.dismissOpenedLyricsFile()
                        state.lyricsFileOpenProblem = nil
                    }
                    .disabled(state.isBindingOpenedLyricsFile)
                }
                if let problem = state.lyricsFileOpenProblem {
                    Text(problem.title).font(.headline)
                    Text(problem.message).foregroundStyle(.secondary)
                    Button("好") { state.lyricsFileOpenProblem = nil }
                }
            }
            .buttonStyle(.borderless)
        }
    }
}

struct LyricsActionProblem {
    static let localLyricsApplied = Self("已应用本地歌词", message: "单曲偏移已重置。")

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
