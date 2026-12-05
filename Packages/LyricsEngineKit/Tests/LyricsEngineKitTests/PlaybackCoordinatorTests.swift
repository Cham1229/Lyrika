import Foundation
import XCTest
import LyricsEngineKit

final class PlaybackCoordinatorTests: XCTestCase {
    func testCarPlayDelayDoesNotReplaceTheSavedGlobalDelay() async {
        let coordinator = PlaybackCoordinator(globalDelayMS: 400)
        let connection = await coordinator.connection
        let instant = Date(timeIntervalSince1970: 1)
        await coordinator.receive(observation("A", at: 1), from: connection)
        let normal = await coordinator.projection
        await coordinator.setCarPlayDelayOverrideMS(-600)
        let inCar = await coordinator.projection
        await coordinator.setGlobalDelayMS(1_200)
        let stillInCar = await coordinator.projection
        await coordinator.setCarPlayDelayOverrideMS(nil)
        let disconnected = await coordinator.projection

        XCTAssertEqual(normal.round, disconnected.round)
        let baseline = normal.effectiveLyricPosition(at: instant) ?? .nan
        XCTAssertEqual(inCar.effectiveLyricPosition(at: instant) ?? .nan, baseline - 1, accuracy: 0.001)
        XCTAssertEqual(stillInCar.globalDelayMS, -600)
        XCTAssertEqual(disconnected.globalDelayMS, 1_200)
    }

    func testDisplayOptionsPreserveTimingAndRejectLateTranslations() async throws {
        let options = LyricsDisplayOptions(traditionalChinese: true, translationLanguage: "en")
        let coordinator = PlaybackCoordinator(lyricsDisplayOptions: options, lyricsTextEnhancer: .init(
            traditionalChinese: { $0.replacingOccurrences(of: "风", with: "風") }
        ))
        let connection = await coordinator.connection
        await coordinator.receive(observation("A", at: 1), from: connection)
        let first = await coordinator.projection
        let round = try XCTUnwrap(first.round)
        let timing = InlineTimeSegment(charStart: 0, charEnd: 1, startTime: 2, duration: 1)
        let content = Lyrics(lines: [
            LyricsLine(index: 0, startTime: 2, text: "风", inlineSegments: [timing]),
            LyricsLine(index: 1, startTime: 4, text: "去", translations: ["default": "Leave"])
        ])
        await coordinator.applyLyrics(.timeline(content), for: round)
        let request = await coordinator.translationInput
        let input = try XCTUnwrap(request)
        XCTAssertEqual(input.requests, [0: "风"])

        await coordinator.applyTranslations([0: "Wind", 1: "Unwanted"], for: input)
        let translated = await coordinator.projection
        guard case let .timeline(display) = translated.lyrics else { return XCTFail("Expected a timeline") }
        XCTAssertEqual(display.lines[0].text, "風")
        XCTAssertEqual(display.lines[0].inlineSegments, [timing])
        XCTAssertEqual(display.lines[0].translations, ["en": "Wind"])
        XCTAssertEqual(display.lines[1].translations, ["default": "Leave"])

        await coordinator.setLyricsDisplayOptions(.init())
        let original = await coordinator.projection
        XCTAssertEqual(original.lyrics, .timeline(content))
        await coordinator.setLyricsDisplayOptions(options)
        await coordinator.receive(observation("B", at: 2), from: connection)
        await coordinator.applyTranslations([0: "Late result"], for: input)
        let changed = await coordinator.projection
        XCTAssertEqual(changed.lyrics, .loading)
    }

    func testDisplaySkipsLanguageDetectionWhenReadingsAndTraditionalChineseAreOff() async throws {
        let coordinator = PlaybackCoordinator(
            lyricsDisplayOptions: .init(japaneseReadings: false, translationLanguage: "en"),
            lyricsTextEnhancer: .init(japaneseReadings: { _ in
                XCTFail("Disabled language enhancements should skip Japanese detection")
                return []
            })
        )
        let connection = await coordinator.connection
        await coordinator.receive(observation("A", at: 1), from: connection)
        let first = await coordinator.projection
        let round = try XCTUnwrap(first.round)
        await coordinator.applyLyrics(.timeline(lyrics("歌")), for: round)
        let request = await coordinator.translationInput
        let input = try XCTUnwrap(request)
        await coordinator.applyTranslations([0: "Song"], for: input)
        let translated = await coordinator.projection
        XCTAssertEqual(translated.currentLine(at: Date(timeIntervalSince1970: 1))?.translations, ["en": "Song"])
    }

    func testPlainLyricsGenerateOnlyMissingTranslations() async throws {
        let coordinator = PlaybackCoordinator(lyricsDisplayOptions: .init(translationLanguage: "en"))
        let connection = await coordinator.connection
        await coordinator.receive(observation("A", at: 1), from: connection)
        let first = await coordinator.projection
        let round = try XCTUnwrap(first.round)
        let content = Lyrics(format: .plain, lines: [
            LyricsLine(index: 0, startTime: 0, text: "风"),
            LyricsLine(index: 1, startTime: 0, text: "去", translations: ["default": "Leave"])
        ])
        await coordinator.applyLyrics(.plain(content), for: round)
        let request = await coordinator.translationInput
        let input = try XCTUnwrap(request)
        XCTAssertEqual(input.requests, [0: "风"])

        await coordinator.applyTranslations([0: "Wind", 1: "Unwanted"], for: input)
        let translated = await coordinator.projection
        guard case let .plain(display) = translated.lyrics else { return XCTFail("Expected plain lyrics") }
        XCTAssertEqual(display.lines.map(\.translations), [["en": "Wind"], ["default": "Leave"]])
        XCTAssertFalse(display.isSynced)
    }

    func testReselectingLyricsKeepsTranslationsForTheSameRoundAndSource() async throws {
        let coordinator = PlaybackCoordinator(lyricsDisplayOptions: .init(translationLanguage: "en"))
        let connection = await coordinator.connection
        await coordinator.receive(observation("A", at: 1), from: connection)
        let first = await coordinator.projection
        let round = try XCTUnwrap(first.round)
        let original = lyrics("风")
        try await coordinator.selectManualLyrics(original, provider: .lrclib, serviceToken: "a", for: round)
        let request = await coordinator.translationInput
        let input = try XCTUnwrap(request)
        await coordinator.applyTranslations([0: "Wind"], for: input)

        try await coordinator.selectManualLyrics(original, provider: .lrclib, serviceToken: "a", for: round)
        let reselected = await coordinator.projection
        XCTAssertEqual(reselected.currentLine(at: .distantPast)?.translations, ["en": "Wind"])

        let replacement = lyrics("光")
        try await coordinator.selectManualLyrics(replacement, provider: .lrclib, serviceToken: "b", for: round)
        await coordinator.applyTranslations([0: "Late result"], for: input)
        let changed = await coordinator.projection
        XCTAssertEqual(changed.lyrics, .timeline(replacement))
    }

    func testRefreshWaitsForTheSameRoundAndRespectsItsBudget() async throws {
        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        await coordinator.receive(observation("A", at: 1), from: connection)
        let first = await coordinator.projection
        let firstRound = try XCTUnwrap(first.round)

        let timedOut = try await coordinator.waitForLyrics(in: firstRound, timeout: .milliseconds(20))
        XCTAssertNil(timedOut)

        let refresh = Task { try await coordinator.waitForLyrics(in: firstRound, timeout: .seconds(1)) }
        await coordinator.applyLyrics(.timeline(lyrics("A line")), for: firstRound)
        let refreshed = try await refresh.value
        XCTAssertEqual(refreshed?.round, firstRound)
        XCTAssertEqual(refreshed?.lyrics, .timeline(lyrics("A line")))

        await coordinator.receive(observation("B", at: 2), from: connection)
        let second = await coordinator.projection
        let secondRound = try XCTUnwrap(second.round)
        let interrupted = Task { try await coordinator.waitForLyrics(in: secondRound, timeout: .seconds(1)) }
        await coordinator.receive(observation("A", at: 3), from: connection)
        let newest = await coordinator.projection
        await coordinator.applyLyrics(.timeline(lyrics("New A line")), for: try XCTUnwrap(newest.round))
        let superseded = try await interrupted.value
        XCTAssertNil(superseded)
    }

    func testColdBootWaitsForAnExplicitIdleObservation() async {
        let previousSession = PlaybackCoordinator()
        let staleConnection = await previousSession.connection
        let staleTrack = observation("Previous session", at: 99)
        await previousSession.receive(staleTrack, from: staleConnection)

        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        await coordinator.receive(staleTrack, from: staleConnection)
        var updates = await coordinator.projections().makeAsyncIterator()

        let initial = await updates.next()
        XCTAssertEqual(initial?.phase, .coldSyncing)
        XCTAssertNil(initial?.track)

        let now = Date(timeIntervalSince1970: 100)
        await coordinator.receive(.unavailable(observedAt: now), from: connection)
        let waiting = await coordinator.projection
        XCTAssertEqual(waiting.phase, .coldSyncing)

        await coordinator.receive(.idle(observedAt: now), from: connection)
        let idle = await updates.next()
        XCTAssertEqual(idle?.phase, .idle)
        XCTAssertNil(idle?.track)
    }

    func testReturningToARejectsResultsFromTheFirstPlayOfA() async throws {
        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        await coordinator.receive(observation("A", at: 1), from: connection)
        let firstA = await coordinator.projection
        let firstRound = try XCTUnwrap(firstA.round)
        await coordinator.applyLyrics(.timeline(lyrics("Old A")), for: firstRound)
        let playing = await coordinator.projection
        XCTAssertEqual(playing.lyrics, .timeline(lyrics("Old A")))

        await coordinator.receive(observation("B", at: 2), from: connection)
        let b = await coordinator.projection
        let bRound = try XCTUnwrap(b.round)
        XCTAssertEqual(b.track?.title, "B")
        XCTAssertEqual(b.lyrics, .loading)

        await coordinator.receive(observation("A", at: 3), from: connection)
        let returning = await coordinator.projection
        let currentRound = try XCTUnwrap(returning.round)
        XCTAssertEqual(currentRound.trackKey, firstRound.trackKey)
        XCTAssertGreaterThan(currentRound.generation, bRound.generation)
        await coordinator.applyLyrics(.timeline(lyrics("Late B")), for: bRound)
        await coordinator.applyLyrics(.timeline(lyrics("Late A")), for: firstRound)
        let stillLoading = await coordinator.projection
        XCTAssertEqual(stillLoading.lyrics, .loading)

        await coordinator.applyLyrics(.timeline(lyrics("Current A")), for: currentRound)
        let current = await coordinator.projection
        XCTAssertEqual(current.lyrics, .timeline(lyrics("Current A")))
    }

    func testSwitchingTransportDiscardsLatePlaybackAndLyricCallbacks() async throws {
        let coordinator = PlaybackCoordinator()
        let apple = await coordinator.connection
        await coordinator.receive(observation("Old Apple track", at: 1), from: apple)
        let initial = await coordinator.projection
        let appleRound = try XCTUnwrap(initial.round)

        let remote = await coordinator.selectSource(.spotifyAppRemote)
        await coordinator.receive(observation("Late Apple track", at: 4), from: apple)
        await coordinator.applyLyrics(.timeline(lyrics("Late Apple lyrics")), for: appleRound)
        let switching = await coordinator.projection
        XCTAssertEqual(switching.phase, .coldSyncing)
        XCTAssertNil(switching.track)

        await coordinator.receive(
            observation("Spotify A", at: 2, platform: .spotify, rawID: "spotify:track:4idA"), from: remote
        )
        let confirmed = await coordinator.projection
        let remoteRound = try XCTUnwrap(confirmed.round)
        let web = await coordinator.selectSource(.spotifyWeb)
        await coordinator.receive(
            observation("Spotify A", at: 3, platform: .spotify, rawID: " 4idA ", source: .spotifyWebPoll), from: web
        )
        await coordinator.receive(observation("Late Spotify B", at: 5, platform: .spotify), from: remote)
        await coordinator.receive(observation("Older Web query", at: 2, platform: .spotify, source: .spotifyWebPoll), from: web)
        await coordinator.applyLyrics(.timeline(lyrics("Old Spotify A")), for: remoteRound)

        let current = await coordinator.projection
        XCTAssertEqual(current.track?.title, "Spotify A")
        XCTAssertEqual(current.lyrics, .loading)
        XCTAssertEqual(current.round?.trackKey, "spotify::spotify:track:4idA")
        XCTAssertEqual(current.round?.trackKey, remoteRound.trackKey)
        XCTAssertGreaterThan(current.round?.generation ?? 0, remoteRound.generation)
    }

    func testSourceChangeCancelsThePreviousListenerAndLookup() async {
        let lookupStarted = expectation(description: "Apple lookup started")
        let lookupCancelled = expectation(description: "Apple lookup cancelled")
        let listenerCancelled = expectation(description: "Apple listener cancelled")
        let coordinator = PlaybackCoordinator(lookup: { _, _ in
            await withTaskCancellationHandler {
                lookupStarted.fulfill()
                try? await Task.sleep(for: .seconds(30))
                return .noMatch
            } onCancel: {
                lookupCancelled.fulfill()
            }
        })
        let observation = observation("A", at: 1)
        await coordinator.selectSource(.appleMusic, observe: {
            AsyncStream { continuation in
                continuation.onTermination = { _ in listenerCancelled.fulfill() }
                continuation.yield(observation)
            }
        })
        await fulfillment(of: [lookupStarted], timeout: 2)

        await coordinator.selectSource(.spotifyAppRemote)
        await fulfillment(of: [lookupCancelled, listenerCancelled], timeout: 2)
        let projection = await coordinator.projection
        XCTAssertEqual(projection.phase, .coldSyncing)
        XCTAssertNil(projection.track)
    }

    func testNewTrackWithInvalidProgressWaitsForAPositionBeforeRendering() async throws {
        let coordinator = PlaybackCoordinator()
        let connection = await coordinator.connection
        await coordinator.receive(observation("A", at: 1), from: connection)
        let a = await coordinator.projection
        await coordinator.applyLyrics(.timeline(lyrics("A line")), for: try XCTUnwrap(a.round))

        await coordinator.receive(observation("B", at: 2, position: .nan), from: connection)
        let b = await coordinator.projection
        let round = try XCTUnwrap(b.round)
        XCTAssertEqual(b.track?.title, "B")
        XCTAssertNil(b.playback?.position)
        XCTAssertEqual(b.lyrics, .loading)
        await coordinator.applyLyrics(.timeline(lyrics("B line")), for: round)

        for (time, invalid) in [(3.0, Double.infinity), (4, -Double.infinity), (5, -1)] {
            await coordinator.receive(observation("B", at: time, position: invalid), from: connection)
            let waiting = await coordinator.projection
            XCTAssertEqual(waiting.round, round)
            XCTAssertNil(waiting.currentLine(at: Date(timeIntervalSince1970: time)))
        }

        await coordinator.receive(observation("B", at: 6), from: connection)
        let recovered = await coordinator.projection
        XCTAssertEqual(recovered.round, round)
        XCTAssertEqual(recovered.currentLine(at: Date(timeIntervalSince1970: 6))?.text, "B line")
    }

    func testTimingSeparatesConfirmationLookupTimelineAndFirstFullscreenLine() async throws {
        let (events, output) = AsyncStream<PlaybackTimingEvent>.makeStream()
        let timelineReady = expectation(description: "B timeline ready")
        let coordinator = PlaybackCoordinator(
            lookup: { track, onlineRequestStarted in
                if track.title == "B" { await onlineRequestStarted() }
                return .timeline(LRCParser.parse("[00:01.00]\(track.title) line"))
            },
            now: { Date(timeIntervalSince1970: 100.125) },
            log: { event in
                output.yield(event)
                if event.kind == .timelineReady, event.trackKey == "apple_music::ephemeral::B" {
                    timelineReady.fulfill()
                }
            }
        )
        let connection = await coordinator.connection
        await coordinator.receive(observation("A", at: 99), from: connection)
        await coordinator.receive(observation("B", at: 100, position: .nan), from: connection)
        await fulfillment(of: [timelineReady], timeout: 2)

        let waiting = await coordinator.projection
        XCTAssertNil(waiting.currentLine(at: Date(timeIntervalSince1970: 100.125)))
        await coordinator.receive(observation("B", at: 100.25), from: connection)
        let projection = await coordinator.projection
        let round = try XCTUnwrap(projection.round)
        let evaluatedAt = Date(timeIntervalSince1970: 100.25)
        let line = try XCTUnwrap(projection.currentLine(at: evaluatedAt))
        let firstDisplay = Date(timeIntervalSince1970: 100.375)
        await coordinator.recordFullscreenRender(line, for: round, evaluatedAt: evaluatedAt, renderedAt: firstDisplay)
        await coordinator.recordFullscreenRender(line, for: round, evaluatedAt: evaluatedAt, renderedAt: firstDisplay)
        output.finish()

        var trace: [PlaybackTimingEvent] = []
        for await event in events where event.generation == round.generation { trace.append(event) }
        XCTAssertEqual(trace.map(\.kind), [
            .trackConfirmed, .lyricsWithdrawn, .lookupStarted, .onlineLookupStarted, .timelineReady, .fullscreenRendered
        ])
        // The player sampled B 125 ms before Lyrika confirmed it. That delay is outside the lookup budget.
        XCTAssertEqual(trace.map(\.timestampMilliseconds), [100_125, 100_125, 100_125, 100_125, 100_125, 100_375])
    }

    func testPlainLyricsAreAvailableWithoutProgressAndDoNotReportTimedRendering() async throws {
        let (events, output) = AsyncStream<PlaybackTimingEvent>.makeStream()
        let coordinator = PlaybackCoordinator(log: { output.yield($0) })
        let connection = await coordinator.connection
        let now = Date(timeIntervalSince1970: 1)
        await coordinator.receive(observation("A", at: 1, position: .nan), from: connection)
        let loading = await coordinator.projection
        let round = try XCTUnwrap(loading.round)
        let line = LyricsLine(index: 0, startTime: 0, text: "Static verse")
        let lyrics = Lyrics(format: .plain, lines: [line], metadata: LyricsMetadata(provider: .lrclib))

        await coordinator.applyLyrics(.plain(lyrics), for: round)
        let active = await coordinator.projection
        XCTAssertEqual(active.lyrics, .plain(lyrics))
        XCTAssertNil(active.currentLine(at: now))

        let progressAt = Date(timeIntervalSince1970: 2)
        await coordinator.receive(observation("A", at: 2), from: connection)
        let withProgress = await coordinator.projection
        XCTAssertNil(withProgress.currentLine(at: progressAt))
        await coordinator.recordFullscreenRender(line, for: round, evaluatedAt: progressAt)
        output.finish()
        var trace: [PlaybackTimingEvent.Kind] = []
        for await event in events { trace.append(event.kind) }
        XCTAssertEqual(trace, [.trackConfirmed])
    }

    private func observation(
        _ title: String, at time: TimeInterval, platform: MusicPlatform = .appleMusic,
        rawID: String? = nil, position: TimeInterval = 2, source: PlaybackSampleSource? = nil
    ) -> PlaybackObservation {
        let key = rawID.flatMap { PlatformTrackKey(platform: platform, rawID: $0) }
        let track = MusicTrack(platform: platform, stableKey: key, ephemeralID: title, title: title, artist: "Artist")
        let state = PlaybackState(
            status: .playing, rawPosition: position, observedAt: Date(timeIntervalSince1970: time),
            source: source ?? (platform == .spotify ? .appRemotePush : .musicKitQueue)
        )
        return .track(track, state)
    }

    private func lyrics(_ line: String) -> Lyrics {
        LRCParser.parse("[00:01.00]\(line)")
    }
}
