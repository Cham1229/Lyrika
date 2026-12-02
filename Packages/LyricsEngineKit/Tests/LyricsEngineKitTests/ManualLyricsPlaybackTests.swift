import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyricsEngineKit
import XCTest

final class ManualLyricsPlaybackTests: XCTestCase {
    func testConfiguredCustomSourceWorksForAutomaticAndManualLookup() async throws {
        let provider = try CustomHTTPProvider(endpoint: "https://lyrics.example") { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["fuzzyMatch"] as? Bool, true)
            let title = try XCTUnwrap(body["title"] as? String)
            let reply: [String: Any] = [
                "protocolVersion": 1,
                "candidates": [["token": title, "title": title, "artist": "Artist", "format": "lrc",
                                "content": "[00:00.00]\(title) lyrics"]]
            ]
            return (try JSONSerialization.data(withJSONObject: reply), try XCTUnwrap(HTTPURLResponse(
                url: XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil
            )))
        }
        let engine = LyricsSearchEngine(providers: [], repository: try ConfigRepository(appVersion: "0.1.0"))
        let coordinator = PlaybackCoordinator(fuzzyMatch: true, searchEngine: engine, customHTTPProvider: { provider })
        let round = try await play("Automatic", in: coordinator)
        let automatic = expectation(description: "The configured source supplies automatic lyrics")
        let updates = Task {
            for await projection in await coordinator.projections()
                where projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text == "Automatic lyrics" {
                automatic.fulfill()
                return
            }
        }
        defer { updates.cancel() }
        await fulfillment(of: [automatic], timeout: 2)

        let choices = try await coordinator.searchManualLyrics(title: "Edited", artist: "Artist", for: round)
        let choice = try XCTUnwrap(choices.first)
        XCTAssertEqual(choice.candidate.provider, .customHTTP)
        try await coordinator.selectManualLyrics(choice, for: round)
        let projection = await coordinator.projection
        XCTAssertEqual(projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Edited lyrics")
    }

    func testEditedSearchOffersLiveVersionsAndLateLookupKeepsTheChoice() async throws {
        let (release, releaseAutomatic) = AsyncStream<Void>.makeStream()
        let automaticStarted = expectation(description: "Automatic lookup is in flight")
        let automaticReturned = expectation(description: "Automatic lookup returns its old result")
        let transport = ManualSearchHTTP { request in
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(url.path, "/api/search")
            XCTAssertTrue(query.contains(URLQueryItem(name: "track_name", value: "Edited")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "artist_name", value: "Another artist")))
            let json = #"""
                [
                  {"id":1,"trackName":"Edited","artistName":"Another artist","syncedLyrics":"[00:00.00]Studio"},
                  {"id":2,"trackName":"Edited (Live)","artistName":"Another artist","syncedLyrics":"[00:00.00]Live"}
                ]
                """#
            return (Data(json.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let engine = LyricsSearchEngine(
            providers: [LRCLIBProvider(httpClient: transport)], repository: try ConfigRepository(appVersion: "0.1.0")
        )
        let coordinator = PlaybackCoordinator(lookup: { _, started in
            await started()
            automaticStarted.fulfill()
            // An independent producer can complete even after the coordinator cancels its lookup.
            _ = await Task { for await _ in release {} }.value
            automaticReturned.fulfill()
            return .timeline(LRCParser.parse("[00:00.00]Late automatic"))
        }, searchEngine: engine)
        let round = try await play("Original", in: coordinator)
        defer { releaseAutomatic.finish() }
        await fulfillment(of: [automaticStarted], timeout: 2)

        let candidates = try await coordinator.searchManualLyrics(title: "Edited", artist: "Another artist", for: round)
        XCTAssertEqual(candidates.map(\.candidate.title), ["Edited", "Edited (Live)"])
        try await coordinator.selectManualLyrics(try XCTUnwrap(candidates.last), for: round)
        releaseAutomatic.finish()
        await fulfillment(of: [automaticReturned], timeout: 2)
        let resolved = await coordinator.projection
        XCTAssertEqual(resolved.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Live")
    }

    func testExpandedLocalLRCGroupsNearbyTranslations() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator(lyricsDirectory: directory)
        let round = try await play("A", in: coordinator)
        let bytes = Data("""
            [ti:Title]
            [ar:Artist]
            [al:Album]
            [offset:+120]
            [00:03][00:01.00]原詞
            [00:01.050][00:03.02]Translation
            [00:05.000]Last
            """.utf8)
        try await coordinator.importLocalLyrics(bytes, named: "Song.lrc", for: round)
        guard case let .timeline(lyrics) = await coordinator.projection.lyrics else {
            return XCTFail("Expected a local lyric timeline")
        }
        XCTAssertEqual(lyrics.lines.map(\.startTime), [1, 3, 5])
        XCTAssertEqual(lyrics.lines.map { $0.translations["default"] }, ["Translation", "Translation", nil])
        XCTAssertEqual(lyrics.lrcOffsetMS, 120)
        XCTAssertEqual(lyrics.metadata.title, "Title")
        XCTAssertEqual(lyrics.metadata.artist, "Artist")
        XCTAssertEqual(lyrics.metadata.album, "Album")
    }

    func testSharedFilesReloadAcrossAllFormatsAndSurviveReopening() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = directory.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        func makeCoordinator() -> PlaybackCoordinator {
            PlaybackCoordinator(lyricsDirectory: directory, sharedLyricsDirectory: shared)
        }
        let fixtures: [(LyricsFormat, (String) -> String)] = [
            (.lrc, { "[00:00.50][00:02.00]\($0)\n[00:00.50][00:02.00]Translation" }),
            (.lrcx, { "[00:00.50][00:02.00]<0,0>\($0)\n[00:00.50][00:02.00][tr:en]Translation" }),
            (.ttml, { """
                <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
                <body><div><p begin="0.5s" end="1.5s"><span begin="0.5s" end="1s">\($0)</span>
                <span ttm:role="x-translation" xml:lang="en">Translation</span></p></div></body></tt>
                """ })
        ]
        for (format, fixture) in fixtures {
            let name = "Song.\(format.rawValue)"
            let url = shared.appendingPathComponent(name)
            let imported = Data(fixture("Original").utf8)
            try imported.write(to: url)
            let coordinator = makeCoordinator()
            let round = try await play(name, in: coordinator)
            try await coordinator.importLocalLyrics(imported, named: name, for: round)
            var live = await coordinator.projection
            XCTAssertEqual(live.currentLine(at: .distantPast)?.text, "Original")
            XCTAssertEqual(live.currentLine(at: .distantPast)?.translations.values.first, "Translation")
            try await coordinator.adjustTrackOffset(by: 0.5, for: round)

            try Data(fixture("Updated").utf8).write(to: url, options: .atomic)
            try await coordinator.refreshLocalLyrics(for: round)
            live = await coordinator.projection
            XCTAssertEqual(live.trackOffsetSeconds, 0.5)
            XCTAssertEqual(live.currentLine(at: .distantPast)?.text, "Updated")

            try Data("Invalid replacement".utf8).write(to: url, options: .atomic)
            do {
                try await coordinator.refreshLocalLyrics(for: round)
                XCTFail("Invalid shared replacements should be rejected")
            } catch ManualLyricsError.invalidLyrics {}
            let reopened = makeCoordinator()
            _ = try await play(name, in: reopened)
            let restored = await reopened.projection
            guard case let .timeline(lyrics) = restored.lyrics else { return XCTFail("Expected saved lyrics") }
            XCTAssertEqual(lyrics.format, format)
            XCTAssertEqual(lyrics.lines.count, format == .ttml ? 1 : 2)
            XCTAssertEqual(restored.currentLine(at: .distantPast)?.text, "Updated")
            XCTAssertEqual(restored.trackOffsetSeconds, 0.5)
        }
    }

    func testRefreshingAnUnchangedLocalFileKeepsGeneratedTranslations() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator(
            lyricsDirectory: directory, lyricsDisplayOptions: .init(translationLanguage: "en")
        )
        let round = try await play("Song", in: coordinator)
        let data = Data("[00:00.50]风".utf8)
        try await coordinator.importLocalLyrics(data, named: "Song.lrc", for: round)
        let request = await coordinator.translationInput
        let input = try XCTUnwrap(request)
        await coordinator.applyTranslations([0: "Wind"], for: input)

        try await coordinator.refreshLocalLyrics(for: round)
        let refreshed = await coordinator.projection
        XCTAssertEqual(refreshed.currentLine(at: .distantPast)?.translations, ["en": "Wind"])
    }

    func testExportAndRebindPreserveDisplayTimeWithBothOffsets() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator(lyricsDirectory: directory)
        let round = try await play("A", in: coordinator, playing: true)
        let original = Data("""
            [offset:+121]
            [00:01.621]原詞
            [00:01.621]Translation
            [00:04.621]Next
            """.utf8)
        try await coordinator.importLocalLyrics(original, named: "Original.lrc", for: round)
        await coordinator.setGlobalDelayMS(250)
        try await coordinator.adjustTrackOffset(by: 0.5, for: round)
        let before = await coordinator.projection
        XCTAssertEqual(before.globalDelayMS, 250)
        XCTAssertEqual(before.trackOffsetSeconds, 0.5)

        let exported = try await coordinator.exportCurrentLyrics(for: round)
        let content = try XCTUnwrap(String(data: exported, encoding: .utf8))
        XCTAssertTrue(content.contains("[00:01.000]原詞"))
        XCTAssertTrue(content.contains("[00:04.000]Next"))
        XCTAssertFalse(content.contains("[offset:"))

        try await coordinator.importLocalLyrics(exported, named: "Export.lrc", for: round)
        let after = await coordinator.projection
        XCTAssertEqual(after.trackOffsetSeconds, 0)
        XCTAssertEqual(after.globalDelayMS, 250)
        let samples: [(TimeInterval, String?)] = [(1, "原詞"), (3.999, "原詞"), (4.001, "Next")]
        for (timestamp, expected) in samples {
            let date = Date(timeIntervalSince1970: timestamp)
            XCTAssertEqual(before.currentLine(at: date)?.text, expected)
            XCTAssertEqual(after.currentLine(at: date)?.text, expected)
            XCTAssertEqual(after.currentLine(at: date)?.translations, before.currentLine(at: date)?.translations)
        }
    }

    func testUnstableChoicesExpireAndImportedFileSurvives() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator(lyricsDirectory: directory)
        let round = try await play("A", in: coordinator, stable: false)
        try await coordinator.selectManualLyrics(LRCParser.parse("[00:01.00]Temporary"), provider: .lrclib,
                                                 serviceToken: "temporary", for: round)
        try await coordinator.setTrackOffset(0.5, for: round)
        let bytes = Data("[00:00.50]Imported".utf8)
        try await coordinator.importLocalLyrics(bytes, named: "Temp.lrc", for: round)
        let bound = await coordinator.projection
        XCTAssertEqual(bound.trackOffsetSeconds, 0)
        XCTAssertEqual(bound.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Imported")

        _ = try await play("B", in: coordinator, at: 2, stable: false)
        _ = try await play("A", in: coordinator, at: 3, stable: false)
        let revisited = await coordinator.projection
        XCTAssertNil(revisited.currentLine(at: Date(timeIntervalSince1970: 3)))
        XCTAssertEqual(revisited.trackOffsetSeconds, 0)
        do {
            try await coordinator.setInstrumental(true, for: round)
            XCTFail("An old round must not be edited after A → B → A")
        } catch ManualLyricsError.trackChanged {}

        try await coordinator.clearAutomaticCache()
        let imported = try FileManager.default.contentsOfDirectory(
            at: directory.appendingPathComponent("local-lyrics"), includingPropertiesForKeys: nil
        )
        XCTAssertEqual(try imported.map { try Data(contentsOf: $0) }, [bytes])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("user-overrides").path))
    }

    func testMigrationRecoversValidTrackAndBacksUpUnreadableEntries() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let overrides = directory.appendingPathComponent("user-overrides", isDirectory: true)
        try FileManager.default.createDirectory(at: overrides, withIntermediateDirectories: true)
        let legacyFile = overrides.appendingPathComponent("overrides-v0.json")
        let raw = Data(#"""
            {
              "apple_music::song:A": {
                "trackKey": {"platform":"apple_music","canonicalID":"song:A"},
                "trackOffsetSeconds":0.5,
                "isPureMusic":true
              },
              "apple_music::song:B": {"trackKey":false},
              "apple_music::ephemeral::C": {
                "trackKey": {"platform":"apple_music","canonicalID":"queue:C"},
                "isPureMusic":true
              }
            }
            """#.utf8)
        try raw.write(to: legacyFile)
        let coordinator = PlaybackCoordinator(lyricsDirectory: directory)
        let round = try await play("A", in: coordinator)
        let projection = await coordinator.projection
        XCTAssertEqual(projection.lyrics, .instrumental)
        XCTAssertEqual(projection.trackOffsetSeconds, 0.5)
        let backups = try FileManager.default.contentsOfDirectory(
            at: overrides.appendingPathComponent("backups"), includingPropertiesForKeys: nil
        )
        XCTAssertEqual(try backups.map { try Data(contentsOf: $0) }, [raw])
        XCTAssertEqual(try Data(contentsOf: legacyFile), raw)
        let current = try Data(contentsOf: overrides.appendingPathComponent("overrides-v1.json"))
        let records = try XCTUnwrap(try JSONSerialization.jsonObject(with: current) as? [String: Any])
        XCTAssertEqual(Set(records.keys), ["apple_music::song:A"])

        try await coordinator.setInstrumental(false, for: round)
        let restarted = PlaybackCoordinator(lyricsDirectory: directory)
        _ = try await play("A", in: restarted)
        let saved = await restarted.projection
        XCTAssertFalse(saved.isMarkedInstrumental)
        XCTAssertEqual(saved.trackOffsetSeconds, 0.5)
    }

    func testChangingMatchingModeInvalidatesOldCacheEvenIfModeIsLaterRestored() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let automatic = LyricPresentation.timeline(LRCParser.parse("[00:00.00]Old match"))
        let first = PlaybackCoordinator(lookup: { _, _ in automatic }, lyricsDirectory: directory)
        _ = try await play("A", in: first)
        try await waitForLyrics(automatic, in: first)

        let settings = PlaybackCoordinator(lyricsDirectory: directory)
        try await settings.setFuzzyMatch(true)
        let offline = PlaybackCoordinator(lookup: { _, _ in .failed }, lyricsDirectory: directory)
        _ = try await play("A", in: offline)
        try await waitForLyrics(.failed, in: offline)
    }

    func testInstrumentalMarkerSurvivesRestartAndCanBeRemovedOffline() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = PlaybackCoordinator(lyricsDirectory: directory)
        let round = try await play("A", in: first)
        let manual = LRCParser.parse("[00:01.00]Chosen version")
        try await first.selectManualLyrics(manual, provider: .lrclib, serviceToken: "chosen", for: round)
        try await first.setInstrumental(true, for: round)

        let restarted = PlaybackCoordinator(lookup: { _, _ in
            XCTFail("The local marker and selection both resolve without network")
            return .failed
        }, lyricsDirectory: directory)
        let restartedRound = try await play("A", in: restarted)
        let marked = await restarted.projection
        XCTAssertEqual(marked.lyrics, .instrumental)
        XCTAssertTrue(marked.isMarkedInstrumental)

        try await restarted.setInstrumental(false, for: restartedRound)
        let unmarked = await restarted.projection
        XCTAssertEqual(unmarked.lyrics, .timeline(manual))
        XCTAssertFalse(unmarked.isMarkedInstrumental)
    }

    func testMatchingModeAndCacheClearKeepOverridesAndImports() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let automatic = LRCParser.parse("[00:00.00]Automatic")
        let first = PlaybackCoordinator(lookup: { _, _ in .timeline(automatic) }, lyricsDirectory: directory)
        _ = try await play("Automatic", in: first)
        try await waitForLyrics(.timeline(automatic), in: first)

        let offline = PlaybackCoordinator(lookup: { _, _ in .failed }, lyricsDirectory: directory)
        _ = try await play("Automatic", in: offline)
        let reused = await offline.projection
        XCTAssertEqual(reused.lyrics, .timeline(automatic))

        let manualRound = try await play("Manual", in: offline, at: 2)
        let manual = LRCParser.parse("[00:01.00]Manual")
        try await offline.selectManualLyrics(manual, provider: .lrclib, serviceToken: "manual", for: manualRound)
        try await offline.setTrackOffset(0.5, for: manualRound)
        try await offline.setInstrumental(true, for: manualRound)
        let localRound = try await play("Local", in: offline, at: 3)
        let imported = Data("[00:01.00]Imported".utf8)
        try await offline.importLocalLyrics(imported, named: "Test.lrc", for: localRound)
        try await offline.clearAutomaticCache()
        try await offline.setFuzzyMatch(true)

        let restarted = PlaybackCoordinator(lookup: { _, _ in .failed }, lyricsDirectory: directory, fuzzyMatch: true)
        _ = try await play("Automatic", in: restarted)
        try await waitForLyrics(.failed, in: restarted)
        let restartedManual = try await play("Manual", in: restarted, at: 2)
        let marker = await restarted.projection
        XCTAssertEqual(marker.lyrics, .instrumental)
        XCTAssertEqual(marker.trackOffsetSeconds, 0.5)
        try await restarted.setInstrumental(false, for: restartedManual)
        let chosen = await restarted.projection
        XCTAssertEqual(chosen.lyrics, .timeline(manual))
        _ = try await play("Local", in: restarted, at: 3)
        let local = await restarted.projection
        guard case let .timeline(lyrics) = local.lyrics else { return XCTFail("Expected the bound local timeline") }
        XCTAssertEqual(lyrics.lines.first?.text, "Imported")
    }

    func testStableChoiceAndOffsetSurviveRestartOffline() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = PlaybackCoordinator(lyricsDirectory: directory)
        let round = try await play("A", in: coordinator)
        let manual = LRCParser.parse("[00:01.00]Chosen version")
        try await coordinator.selectManualLyrics(manual, provider: .lrclib, serviceToken: "chosen", for: round)
        try await coordinator.setTrackOffset(0.5, for: round)

        let restarted = PlaybackCoordinator(lyricsDirectory: directory)
        _ = try await play("A", in: restarted)
        let projection = await restarted.projection
        XCTAssertEqual(projection.lyrics, .timeline(manual))
        XCTAssertEqual(projection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Chosen version")
    }

    func testLocalAndCachedLyricsAreReadyWithin50MillisecondsOfConfirmation() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let verses = (1...59).map { "[00:\(String(format: "%02d", $0)).00]Verse \($0)" }
        let remainingLyrics = verses.joined(separator: "\n")
        let cached = LyricPresentation.timeline(LRCParser.parse(
            "[00:00.00]Opening\n[00:00.50]Cached line\n" + remainingLyrics
        ))
        let first = PlaybackCoordinator(lookup: { _, _ in cached }, lyricsDirectory: directory)
        _ = try await play("Cached", in: first)
        try await waitForLyrics(cached, in: first)
        let localRound = try await play("Local", in: first, at: 2)
        let local = Data(("[00:00.00]Opening\n[00:00.50]Local line\n" + remainingLyrics).utf8)
        try await first.importLocalLyrics(local, named: "Timed.lrc", for: localRound)

        let (events, recorder) = AsyncStream<(PlaybackTimingEvent, ContinuousClock.Instant)>.makeStream()
        let offline = PlaybackCoordinator(lookup: { _, _ in
            XCTFail("Both tracks should resolve offline")
            return .failed
        }, lyricsDirectory: directory, log: { event in
            recorder.yield((event, ContinuousClock().now))
        })
        let localReplay = try await play("Local", in: offline)
        let localProjection = await offline.projection
        XCTAssertEqual(localProjection.currentLine(at: Date(timeIntervalSince1970: 1))?.text, "Local line")
        let cachedReplay = try await play("Cached", in: offline, at: 2)
        let cachedProjection = await offline.projection
        XCTAssertEqual(cachedProjection.currentLine(at: Date(timeIntervalSince1970: 2))?.text, "Cached line")
        recorder.finish()

        var confirmations: [UInt64: ContinuousClock.Instant] = [:]
        var lookupTimes: [UInt64: Duration] = [:]
        for await (event, instant) in events {
            if event.kind == .trackConfirmed {
                confirmations[event.generation] = instant
            } else if event.kind == .timelineReady, let start = confirmations[event.generation] {
                lookupTimes[event.generation] = start.duration(to: instant)
            }
        }
        for (label, round) in [("Local LRC", localReplay), ("Automatic cache", cachedReplay)] {
            let elapsed = try XCTUnwrap(lookupTimes[round.generation], "\(label) must publish a timeline")
            print("\(label), confirmation to timeline: \(elapsed)")
            XCTAssertLessThan(elapsed, .milliseconds(50), label)
        }
    }

    func testManualLyricsWinOverAnAutomaticResultForTheSameRound() async throws {
        let coordinator = PlaybackCoordinator()
        let round = try await play("A", in: coordinator)
        let manual = LRCParser.parse("[00:01.00]Chosen version")
        try await coordinator.selectManualLyrics(manual, provider: .lrclib, serviceToken: "chosen", for: round)

        await coordinator.applyLyrics(.timeline(LRCParser.parse("[00:01.00]Automatic version")), for: round)

        let projection = await coordinator.projection
        XCTAssertEqual(projection.lyrics, .timeline(manual))
    }

    private func play(
        _ name: String, in coordinator: PlaybackCoordinator, at time: TimeInterval = 1, stable: Bool = true,
        playing: Bool = false
    ) async throws -> PlaybackRound {
        let track = MusicTrack(
            platform: .appleMusic, stableKey: stable ? PlatformTrackKey(platform: .appleMusic, rawID: "song:\(name)") : nil,
            ephemeralID: name, title: name, artist: "Artist"
        )
        await coordinator.receive(.track(track, PlaybackState(
            status: playing ? .playing : .paused, rawPosition: 0.75,
            observedAt: Date(timeIntervalSince1970: time), source: .musicKitQueue
        )), from: coordinator.connection)
        let projection = await coordinator.projection
        return try XCTUnwrap(projection.round)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func waitForLyrics(_ expected: LyricPresentation, in coordinator: PlaybackCoordinator) async throws {
        let ready = expectation(description: "Expected lyrics were published")
        let task = Task {
            for await projection in await coordinator.projections() where projection.lyrics == expected {
                ready.fulfill()
                return
            }
        }
        defer { task.cancel() }
        await fulfillment(of: [ready], timeout: 2)
    }
}

private struct ManualSearchHTTP: HTTPClientProtocol {
    let response: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await response(request)
    }
}
