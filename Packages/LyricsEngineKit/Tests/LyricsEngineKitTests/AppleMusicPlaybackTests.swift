import Foundation
import LyricsEngineKit
import XCTest

final class AppleMusicPlaybackTests: XCTestCase {
    func testCatalogSongStartsItsLyricRoundBeforeProgressIsReady() async throws {
        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        let entry = AppleMusicTrackSnapshot(
            entryID: "queue-42", item: .song("123456"), title: "Track", artist: "Artist", duration: 200
        )
        let track = entry.resolve()
        let now = Date(timeIntervalSince1970: 10)

        await coordinator.receive(.track(track, PlaybackState(
            status: .playing, rawPosition: .nan, observedAt: now, source: .musicKitQueue
        )), from: connection)

        let initial = await coordinator.projection
        let round = try XCTUnwrap(initial.round)
        XCTAssertEqual(round.trackKey, "apple_music::song:123456")
        XCTAssertEqual(initial.track?.stableKey?.rawExternalIDForAMLL, "123456")
        XCTAssertNil(initial.playback?.position)

        let lyrics = LRCParser.parse("[00:02.00]First line\n[00:05.00]Second line")
        await coordinator.applyLyrics(.timeline(lyrics), for: round)
        await coordinator.receive(.track(track, PlaybackState(
            status: .paused, rawPosition: 6, observedAt: now.addingTimeInterval(1), source: .musicKitState
        )), from: connection)

        let ready = await coordinator.projection
        XCTAssertEqual(ready.round, round)
        XCTAssertEqual(ready.currentLine(at: now.addingTimeInterval(10)), lyrics.lines.last)
    }

    func testLocalEntryOnlyUsesTheExactLibraryVersion() async {
        let entry = AppleMusicTrackSnapshot(
            entryID: "transient-1", title: "Track", artist: "Artist", album: "Studio", duration: 200
        )
        let live = AppleMusicTrackSnapshot.LibraryItem(
            persistentID: 3, title: "Track", artist: "Artist", album: "Live", duration: 200
        )
        let edit = AppleMusicTrackSnapshot.LibraryItem(
            persistentID: 4, title: "Track", artist: "Artist", album: "Studio", duration: 180
        )
        let exact = AppleMusicTrackSnapshot.LibraryItem(
            persistentID: 5, title: "Track", artist: "Artist", album: "Studio", duration: 199.9
        )
        let match = entry.libraryMatch(in: [live, edit, exact])
        let track = entry.resolve(libraryItem: match)

        XCTAssertEqual(match?.persistentID, 5)
        XCTAssertEqual(track.stableKey?.canonicalID, "local:5")
        XCTAssertNil(track.stableKey?.rawExternalIDForAMLL)
        XCTAssertNil(entry.resolve(libraryItem: entry.libraryMatch(in: [live, edit])).stableKey)

        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        let now = Date(timeIntervalSince1970: 10)
        await coordinator.receive(.track(track, PlaybackState(
            status: .paused, rawPosition: 4, observedAt: now, source: .musicKitQueue
        )), from: connection)
        let projection = await coordinator.projection
        if let round = projection.round {
            await coordinator.applyLyrics(.timeline(LRCParser.parse("[00:03.00]Local lyric")), for: round)
        }
        let ready = await coordinator.projection
        XCTAssertEqual(ready.currentLine(at: now)?.text, "Local lyric")
    }

    func testAmbiguousLocalVersionsKeepAnEphemeralQueueIdentity() {
        let entry = AppleMusicTrackSnapshot(entryID: "queued", title: "Track", artist: "Artist")
        let studio = AppleMusicTrackSnapshot.LibraryItem(
            persistentID: 3, title: "Track", artist: "Artist", album: "Studio", duration: 200
        )
        let live = AppleMusicTrackSnapshot.LibraryItem(
            persistentID: 4, title: "Track", artist: "Artist", album: "Live", duration: 230
        )

        let match = entry.libraryMatch(in: [studio, live])
        XCTAssertNil(match)
        XCTAssertEqual(entry.resolve(libraryItem: match).dedupKey, "apple_music::ephemeral::queued")
    }

    func testLibrarySongIDStaysStableWithFallbackArtworkAndIsNotSentToAMLL() {
        let entry = AppleMusicTrackSnapshot(
            entryID: "queue-1", item: .song("i.PkdJNdAIrQozOW"), title: "Track", artist: "Artist"
        )
        let library = AppleMusicTrackSnapshot.LibraryItem(
            persistentID: 8, title: "Track", artist: "Artist", album: "Studio", duration: 200
        )
        let match = entry.libraryMatch(in: [library])
        let track = entry.resolve(libraryItem: match)

        XCTAssertEqual(match?.persistentID, 8)
        XCTAssertEqual(track.stableKey?.canonicalID, "song:i.PkdJNdAIrQozOW")
        XCTAssertNil(track.stableKey?.rawExternalIDForAMLL)
    }

    func testCatalogIdentityDisambiguatesExactLibraryArtwork() {
        let entry = AppleMusicTrackSnapshot(
            entryID: "queue-1", item: .song("123456"), title: "Track", artist: "Artist",
            album: "Studio", duration: 200
        )
        let imported = AppleMusicTrackSnapshot.LibraryItem(
            persistentID: 4, title: "Track", artist: "Artist", album: "Studio", duration: 200
        )
        let catalogCopy = AppleMusicTrackSnapshot.LibraryItem(
            persistentID: 8, title: "Track", artist: "Artist", album: "Studio", duration: 200, catalogID: "123456"
        )

        let match = entry.libraryMatch(in: [imported, catalogCopy])
        XCTAssertEqual(match?.persistentID, 8)
        XCTAssertEqual(entry.resolve(libraryItem: match).stableKey?.canonicalID, "song:123456")
    }
}
