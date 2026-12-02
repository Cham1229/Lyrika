import Foundation
import ImageIO
import LyricsEngineKit
import LyrikaPlatformKit
import LyrikaSnapshotWriter
import Observation
import OSLog
import UIKit
import UniformTypeIdentifiers
import WidgetKit

@MainActor
@Observable
final class PlaybackSnapshotPublication {
    private struct ArtworkRequest: Equatable {
        let round: PlaybackRound
        let url: URL?
    }

    private let writer = CurrentPlaybackSnapshotWriter()
    private let logger = Logger(subsystem: "com.lyrika.app", category: "app-group")
    private let coordinator: PlaybackCoordinator
    private let localArtwork: @MainActor (MusicTrack) -> UIImage?
    private let spotifyArtwork: @MainActor (PlaybackRound) async throws -> Data?
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var artworkRequest: ArtworkRequest?
    @ObservationIgnored private var wasReconnecting = false
    @ObservationIgnored private var widgetSnapshot: CurrentPlaybackSnapshot?
    @ObservationIgnored private var widgetLine: String?
    @ObservationIgnored var artworkDidChange: (() -> Void)?
    private var cover: (request: ArtworkRequest, value: PlaybackCover)?

    func artwork(for projection: PlaybackProjection) -> PlaybackCover? {
        guard let cover, cover.request.round == projection.round, cover.request.url == projection.track?.artworkURL
        else { return nil }
        return cover.value
    }

    func refreshWidget(using projection: PlaybackProjection) async throws {
        if let snapshot = try await writer.publish(projection) {
            didPublish(snapshot, forceReload: true)
        } else {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func setWidgetPremiumNotice(_ visible: Bool) {
        guard let settings = LyrikaSettingsStore.shared, settings.showsWidgetPremiumNotice != visible else { return }
        settings.showsWidgetPremiumNotice = visible
        WidgetCenter.shared.reloadAllTimelines()
    }

    init(
        coordinator: PlaybackCoordinator, localArtwork: @escaping @MainActor (MusicTrack) -> UIImage?,
        spotifyArtwork: @escaping @MainActor (PlaybackRound) async throws -> Data?
    ) {
        self.coordinator = coordinator
        self.localArtwork = localArtwork
        self.spotifyArtwork = spotifyArtwork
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
        if let round = projection.round, let track = projection.track {
            request = ArtworkRequest(round: round, url: track.artworkURL)
        } else {
            request = nil
        }
        let retryCoverAfterReconnect = wasReconnecting && !projection.isReconnecting && cover == nil
            && request?.url == nil && projection.track?.platform == .spotify
        wasReconnecting = projection.isReconnecting
        guard request != artworkRequest || retryCoverAfterReconnect else { return }
        artworkRequest = request
        artworkTask?.cancel()
        if cover != nil {
            cover = nil
            artworkDidChange?()
        }
        guard let request, let track = projection.track else { return }
        let local = request.url == nil ? localArtwork(track) : nil
        artworkTask = Task { [weak self, coordinator, spotifyArtwork] in
            do {
                let jpeg: Data
                if let url = request.url {
                    jpeg = try await ArtworkThumbnail.load(from: url)
                } else if let local, let bytes = local.jpegData(compressionQuality: 0.85) {
                    jpeg = try ArtworkThumbnail.makeJPEG(from: bytes)
                } else if track.platform == .spotify, let bytes = try await spotifyArtwork(request.round) {
                    jpeg = try ArtworkThumbnail.makeJPEG(from: bytes)
                } else {
                    return
                }
                let current = await coordinator.projection
                try Task.checkCancellation()
                guard let self, self.artworkRequest == request, request.round == current.round,
                      request.url == current.track?.artworkURL else { return }
                if let value = PlaybackCover(jpeg: jpeg) {
                    self.cover = (request, value)
                    self.artworkDidChange?()
                }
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
        return try makeJPEG(from: data)
    }

    static func makeJPEG(from data: Data) throws -> Data {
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
