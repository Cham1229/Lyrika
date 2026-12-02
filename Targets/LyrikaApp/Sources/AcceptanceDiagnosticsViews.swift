import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct AcceptanceDiagnosticsSection: View {
    let state: AppState
    @State private var document: AcceptanceLogDocument?
    @State private var isExporting = false
    @State private var exportFailed = false
    #if DEBUG
    @AppStorage(LyrikaSettingsStore.diagnosticTimestampKey, store: LyrikaSettingsStore.current.defaults)
    private var showsTimestamp = false
    #endif

    var body: some View {
        Section("验收诊断") {
            #if DEBUG
            Toggle("显示毫秒时间戳浮层", isOn: $showsTimestamp)
            #endif
            Button("导出验收日志", systemImage: "square.and.arrow.up") {
                Task {
                    do {
                        document = AcceptanceLogDocument(data: try await state.acceptanceLogger.export())
                        isExporting = true
                    } catch {
                        exportFailed = true
                    }
                }
            }
        }
        .fileExporter(isPresented: $isExporting, document: document, contentType: AcceptanceLogDocument.contentType,
                      defaultFilename: "acceptance-events.jsonl") { result in
            if case .failure = result { exportFailed = true }
        }
        .alert("无法导出验收日志", isPresented: $exportFailed) {
            Button("好", role: .cancel) {}
        }
    }
}

private struct AcceptanceLogDocument: FileDocument {
    static let contentType = UTType(filenameExtension: "jsonl", conformingTo: .plainText) ?? .plainText
    static let readableContentTypes = [contentType]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

#if DEBUG
@MainActor
struct AcceptanceTimestampOverlay: ViewModifier {
    let projection: PlaybackProjection
    @AppStorage(LyrikaSettingsStore.diagnosticTimestampKey, store: LyrikaSettingsStore.current.defaults)
    private var isEnabled = false

    private static let clockFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if isEnabled {
                TimelineView(.animation) { frame in
                    let date = frame.date
                    let clock = Self.clockFormat.string(from: date)
                    let position = projection.playback?.extrapolatedPosition(at: date)
                        .map { String(format: "%.2fs", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "–"
                    Text(verbatim: "\(clock) | gen=\(projection.generation) | pos=\(position)")
                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.76), in: .capsule)
                }
                .padding(6)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}
#endif
