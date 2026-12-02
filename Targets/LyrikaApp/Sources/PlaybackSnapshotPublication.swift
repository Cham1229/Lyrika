import Foundation
import ImageIO
import LyricsEngineKit
import LyrikaPlatformKit
import LyrikaSnapshotWriter
import OSLog
import UniformTypeIdentifiers
import WidgetKit

@MainActor
final class PlaybackSnapshotPublication {
    private static let premiumNoticeKey = "lyrika.v1.widget.showNotPremiumToast"
    private struct ArtworkRequest: Equatable {
        let round: PlaybackRound
        let url: URL
    }

    private let writer = CurrentPlaybackSnapshotWriter()
    private let logger = Logger(subsystem: "com.lyrika.app", category: "app-group")
    private var observation: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var artworkRequest: ArtworkRequest?
    private var widgetSnapshot: CurrentPlaybackSnapshot?
    private var widgetLine: String?

    func refreshWidget(using projection: PlaybackProjection) async throws {
        if let snapshot = try await writer.publish(projection) {
            didPublish(snapshot, forceReload: true)
        } else {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func setWidgetPremiumNotice(_ visible: Bool) {
        guard let groupID = AppGroupResolver.current.groupID,
              let defaults = UserDefaults(suiteName: groupID),
              defaults.bool(forKey: Self.premiumNoticeKey) != visible else { return }
        defaults.set(visible, forKey: Self.premiumNoticeKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    init(coordinator: PlaybackCoordinator) {
        // The app keeps this subscriber for its lifetime, including background observations.
        observation = Task { [weak self] in
            for await projection in await coordinator.projections() {
                guard !Task.isCancelled, let self else { return }
                await self.publish(projection)
            }
        }
    }

    deinit {
        observation?.cancel()
        artworkTask?.cancel()
    }

    private func publish(_ projection: PlaybackProjection) async {
        do {
            if let snapshot = try await writer.publish(projection) {
                didPublish(snapshot)
            }
        } catch {
            logFailure("snapshot_write_failed", error)
        }

        let request: ArtworkRequest?
        if let round = projection.round, let url = projection.track?.artworkURL {
            request = ArtworkRequest(round: round, url: url)
        } else {
            request = nil
        }
        guard request != artworkRequest else { return }
        artworkRequest = request
        artworkTask?.cancel()
        guard let request else { return }
        artworkTask = Task { [weak self] in
            do {
                let jpeg = try await ArtworkThumbnail.load(from: request.url)
                try Task.checkCancellation()
                guard let self, self.artworkRequest == request else { return }
                if let snapshot = try await self.writer.publishArtwork(jpeg, for: request.round, source: request.url) {
                    self.didPublish(snapshot)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.logFailure("artwork_unavailable", error)
            }
        }
    }

    private func didPublish(_ snapshot: CurrentPlaybackSnapshot, forceReload: Bool = false) {
        let line = snapshot.currentLine(at: .now)?.text
        logger.info("event=snapshot_written id=\(snapshot.id.uuidString, privacy: .public) generation=\(snapshot.playbackGeneration) phase=\(snapshot.phase.rawValue, privacy: .public) lyric=\(line != nil) artwork=\(snapshot.artworkJPEG != nil)")
        if forceReload || widgetSnapshot?.phase != snapshot.phase || widgetSnapshot?.track != snapshot.track
            || widgetSnapshot?.playback != snapshot.playback
            || widgetSnapshot?.isReconnecting != snapshot.isReconnecting
            || widgetSnapshot?.isPendingSync != snapshot.isPendingSync
            || widgetSnapshot?.trackOffsetSeconds != snapshot.trackOffsetSeconds
            || widgetSnapshot?.globalDelayMS != snapshot.globalDelayMS
            || widgetSnapshot?.lyrics != snapshot.lyrics || widgetLine != line
            || widgetSnapshot?.artworkJPEG != snapshot.artworkJPEG {
            WidgetCenter.shared.reloadAllTimelines()
        }
        widgetSnapshot = snapshot
        widgetLine = line
    }

    private func logFailure(_ event: String, _ error: Error) {
        let problem = error as NSError
        logger.error("event=\(event, privacy: .public) domain=\(problem.domain, privacy: .public) code=\(problem.code)")
    }
}

private enum ArtworkThumbnail {
    static func load(from url: URL) async throws -> Data {
        let data: Data
        if url.isFileURL {
            data = try Data(contentsOf: url)
        } else {
            guard url.scheme?.lowercased() == "https" else { throw URLError(.unsupportedURL) }
            let (bytes, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.url?.scheme?.lowercased() == "https" else { throw URLError(.badServerResponse) }
            data = bytes
        }
        try Task.checkCancellation()

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 200
        ] as CFDictionary
        guard data.count <= 4 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary
        CGImageDestinationAddImage(destination, thumbnail, options)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return jpeg as Data
    }
}
