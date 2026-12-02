import Foundation
import LyricsEngineKit
import SwiftUI
import UniformTypeIdentifiers

struct LocalLyricsFile: Sendable {
    static let lrc = UTType(importedAs: "com.lyrika.lyrics.lrc")
    static let lrcx = UTType(importedAs: "com.lyrika.lyrics.lrcx")
    static let ttml = UTType(importedAs: "com.lyrika.lyrics.ttml")
    static let contentTypes = [lrc, lrcx, ttml]

    let id = UUID()
    let name: String
    let data: Data

    static func read(_ url: URL) async throws -> Self {
        guard url.isFileURL, ["lrc", "lrcx", "ttml"].contains(url.pathExtension.lowercased()) else {
            throw ManualLyricsError.invalidLyrics
        }
        return try await Task.detached(priority: .userInitiated) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            var coordinationError: NSError?
            var contents: Result<Data, Error>?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
                contents = Result { try Data(contentsOf: file) }
            }
            if let coordinationError { throw coordinationError }
            guard let contents else { throw CocoaError(.fileReadUnknown) }
            return Self(name: url.lastPathComponent, data: try contents.get())
        }.value
    }

    func bind(to round: PlaybackRound, in coordinator: PlaybackCoordinator) async throws {
        try await coordinator.importLocalLyrics(data, named: name, for: round)
    }
}

struct LRCExportDocument: FileDocument {
    static let readableContentTypes = [LocalLyricsFile.lrc]
    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
