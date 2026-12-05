import ActivityKit
import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import Observation
import OSLog
import WidgetKit

@MainActor
@Observable
final class LyricsLiveActivityService {
    private typealias LyricActivity = Activity<LyricsActivityAttributes>

    private struct Request {
        var forced = false
        var restart = false
        var allowsBackgroundStart = false
    }

    private let coordinator: PlaybackCoordinator
    private let recordEvent: (String, PlaybackProjection?, String) -> Void
    private let settings: LyrikaSettingsStore
    private let planner = LyricWindowPlanner()
    private let logger = Logger(subsystem: "com.lyrika.app", category: "live-activity")
    private let clock = ContinuousClock()
    private var sceneActive = false
    private var fullscreenVisible = false
    private var carPlayConnected = false
    private var interruptedAt: Date?
    private var interruptedKeepAliveRound: PlaybackRound?
    private var recoverySampleAfter: Date?
    private var requireSampleAfter: Date?
    private var pauseStartedAt: Date?
    private var dismissedRound: PlaybackRound?
    private var activity: LyricActivity?
    private var submittedState: LyricsActivityState?
    private var submittedRound: PlaybackRound?
    private var submittedConfirmation: Date?
    private var projection = PlaybackProjection()
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var activityObservation: Task<Void, Never>?
    @ObservationIgnored private var authorizationObservation: Task<Void, Never>?
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private var reconciliation: Task<Void, Never>?
    @ObservationIgnored private var pending: Request?

    private(set) var isEnabled: Bool
    private(set) var systemAllowsActivities = ActivityAuthorizationInfo().areActivitiesEnabled
    private(set) var isActive = false
    var appearance: LyricsActivityAppearance {
        didSet {
            settings.liveActivityAppearance = appearance
            enqueue(forced: true)
        }
    }
    var showsWatchCarPlayBackground: Bool {
        didSet {
            settings.showsWatchCarPlayBackground = showsWatchCarPlayBackground
            enqueue(forced: true)
        }
    }
    var carPlayCompatibility: Bool {
        didSet {
            settings.carPlayCompatibility = carPlayCompatibility
            enqueue(forced: true)
        }
    }
    var carPlayAvoidOverlap: Bool {
        didSet {
            settings.carPlayAvoidOverlap = carPlayAvoidOverlap
            enqueue(forced: true)
        }
    }
    var autoClose: LiveActivityAutoClose {
        didSet {
            settings.defaults.set(autoClose.rawValue, forKey: "lyrika.v1.la.autoHideSeconds")
            enqueue()
        }
    }
    var autoKeepAlive: Bool {
        didSet {
            settings.defaults.set(autoKeepAlive, forKey: "lyrika.v1.la.autoKeepAlive")
            if !autoKeepAlive { interruptedKeepAliveRound = nil }
        }
    }
    var hideInFullscreen: Bool {
        didSet {
            settings.defaults.set(hideInFullscreen, forKey: "lyrika.v1.di.hideInFullScreen")
            enqueue(forced: true)
        }
    }

    var wantsKeepAlive: Bool {
        guard isEnabled, systemAllowsActivities, autoKeepAlive, isActive else { return false }
        if let interruptedKeepAliveRound, projection.round == interruptedKeepAliveRound { return true }
        return interruptedAt == nil && submittedState?.isPlaying == true
            && !projection.isPendingSync && !projection.isReconnecting
    }

    init(coordinator: PlaybackCoordinator, recordEvent: @escaping (String, PlaybackProjection?, String) -> Void) {
        self.coordinator = coordinator
        self.recordEvent = recordEvent
        let settings = LyrikaSettingsStore.current
        self.settings = settings
        let defaults = settings.defaults
        isEnabled = settings.liveLyricsEnabled
        autoKeepAlive = defaults.object(forKey: "lyrika.v1.la.autoKeepAlive") as? Bool ?? true
        hideInFullscreen = defaults.object(forKey: "lyrika.v1.di.hideInFullScreen") as? Bool ?? true
        autoClose = (defaults.object(forKey: "lyrika.v1.la.autoHideSeconds") as? Int)
            .flatMap(LiveActivityAutoClose.init(rawValue:)) ?? .thirtySeconds
        appearance = settings.liveActivityAppearance
        showsWatchCarPlayBackground = settings.showsWatchCarPlayBackground
        carPlayCompatibility = settings.carPlayCompatibility
        carPlayAvoidOverlap = settings.carPlayAvoidOverlap
        observation = Task { [weak self] in
            for await projection in await coordinator.projections() {
                guard let self, !Task.isCancelled else { return }
                self.receive(projection)
            }
        }
        authorizationObservation = Task { [weak self] in
            for await allowed in ActivityAuthorizationInfo().activityEnablementUpdates {
                guard let self, !Task.isCancelled else { return }
                self.systemAllowsActivities = allowed
                self.enqueue()
            }
        }
        enqueue()
    }

    deinit {
        observation?.cancel()
        activityObservation?.cancel()
        authorizationObservation?.cancel()
        wake?.cancel()
        reconciliation?.cancel()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled { interruptedKeepAliveRound = nil }
        settings.liveLyricsEnabled = enabled
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadControls(ofKind: PlaybackControlKind.live)
        }
        if enabled { dismissedRound = nil }
        enqueue(forced: true)
    }

    func setSceneActive(_ active: Bool) {
        guard sceneActive != active else { return }
        sceneActive = active
        if active {
            systemAllowsActivities = ActivityAuthorizationInfo().areActivitiesEnabled
            enqueue()
        }
    }

    func setFullscreenVisible(_ visible: Bool) {
        guard fullscreenVisible != visible else { return }
        fullscreenVisible = visible
        enqueue(forced: true)
    }

    func setCarPlayConnected(_ connected: Bool) {
        guard connected != carPlayConnected else { return }
        carPlayConnected = connected
        enqueue(forced: true)
    }

    func setInterrupted(_ interrupted: Bool) {
        guard interrupted != (interruptedAt != nil) else { return }
        if interrupted {
            if wantsKeepAlive { interruptedKeepAliveRound = projection.round }
            interruptedAt = .now
            recoverySampleAfter = nil
        } else {
            let now = Date()
            recoverySampleAfter = now
            requireSampleAfter = now
            interruptedAt = nil
        }
        enqueue(forced: true)
    }

    func refresh(forceRestart: Bool = false, allowsBackgroundStart: Bool = false) async {
        receive(await coordinator.projection)
        dismissedRound = nil
        enqueue(forced: true, restart: forceRestart, allowsBackgroundStart: allowsBackgroundStart)
        await reconciliation?.value
    }

    private func receive(_ new: PlaybackProjection) {
        let old = projection
        guard new.revision >= old.revision else { return }
        projection = new
        if new.round != old.round {
            interruptedKeepAliveRound = nil
        }
        if old.round != new.round || old.phase != new.phase || old.track != new.track || old.playback != new.playback
            || old.lyrics != new.lyrics || old.isPendingSync != new.isPendingSync
            || old.isReconnecting != new.isReconnecting || old.trackOffsetSeconds != new.trackOffsetSeconds
            || old.globalDelayMS != new.globalDelayMS
            || (requireSampleAfter != nil && old.lastConfirmedAt != new.lastConfirmedAt) {
            enqueue()
        }
    }

    private func enqueue(forced: Bool = false, restart: Bool = false, allowsBackgroundStart: Bool = false) {
        let previous = pending ?? Request()
        pending = Request(
            forced: previous.forced || forced,
            restart: previous.restart || restart,
            allowsBackgroundStart: previous.allowsBackgroundStart || allowsBackgroundStart
        )
        guard reconciliation == nil else { return }
        reconciliation = Task { [weak self] in
            while let self, let request = self.pending, !Task.isCancelled {
                self.pending = nil
                await self.reconcile(request)
            }
            self?.reconciliation = nil
        }
    }

    private func reconcile(_ request: Request) async {
        wake?.cancel()
        let running = LyricActivity.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        if activity == nil, let existing = running.first {
            submittedState = existing.content.state
            attach(existing)
        }
        for duplicate in running where duplicate.id != activity?.id {
            await duplicate.end(nil, dismissalPolicy: .immediate)
        }
        guard isEnabled, systemAllowsActivities else {
            await endActivity()
            return
        }
        let now = Date()
        let projection = self.projection
        let canStart = sceneActive || request.allowsBackgroundStart
        if let previous = submittedState, let end = previous.staleDate, now > end.addingTimeInterval(0.25),
           projection.round == submittedRound || submittedRound == nil,
           (projection.lastConfirmedAt ?? .distantPast) <= (submittedConfirmation ?? previous.windowStartDate) {
            requireSampleAfter = max(requireSampleAfter ?? .distantPast, submittedConfirmation ?? previous.windowStartDate)
        }
        if let threshold = requireSampleAfter, let observedAt = projection.lastConfirmedAt, observedAt > threshold {
            requireSampleAfter = nil
        }

        var appearance = self.appearance
        appearance.islandHidden = fullscreenVisible && hideInFullscreen
        appearance.showsSupplementalArtwork = showsWatchCarPlayBackground ? nil : false
        appearance.applyCarPlay(
            connected: carPlayConnected, compatibility: carPlayCompatibility, avoidsOverlap: carPlayAvoidOverlap
        )
        let awaitingRecovery = recoverySampleAfter.map { (projection.lastConfirmedAt ?? .distantPast) <= $0 } ?? false
        guard let state = planner.plan(
            projection, at: now, appearance: appearance,
            interruptedAt: interruptedAt ?? (awaitingRecovery ? recoverySampleAfter : nil),
            waitingForFreshSample: requireSampleAfter != nil
        ) else {
            if submittedRound != nil { await endActivity() }
            return
        }
        if state.isPaused && state.degraded == .normal {
            pauseStartedAt = pauseStartedAt ?? max(projection.playback?.observedAt ?? now, recoverySampleAfter ?? .distantPast)
        } else {
            pauseStartedAt = nil
        }
        let closeDate = pauseStartedAt.flatMap { autoClose.deadline(after: $0) }
        if let closeDate, closeDate <= now {
            await endActivity()
            return
        }
        if request.restart && canStart && state.degraded == .normal { await endActivity() }
        guard isEnabled, systemAllowsActivities else { return }
        guard let current = activity else {
            guard canStart, let round = projection.round, dismissedRound != round,
                  state.isPlaying || (request.forced && state.isPaused) else { return }
            do {
                let current = try LyricActivity.request(
                    attributes: LyricsActivityAttributes(sessionID: UUID().uuidString),
                    content: ActivityContent(state: state, staleDate: state.staleDate), pushType: nil
                )
                attach(current)
                didSubmit(state, projection: projection, event: "request")
                schedule(at: closeDate ?? state.nextUpdateDate(after: now))
            } catch {
                let problem = error as NSError
                logger.error("event=la_request_failed domain=\(problem.domain, privacy: .public) code=\(problem.code)")
            }
            return
        }
        if !request.forced, recoverySampleAfter == nil,
           let previous = submittedState, shouldKeep(previous, insteadOf: state, at: now) {
            schedule(at: closeDate ?? previous.nextUpdateDate(after: now))
            return
        }
        await current.update(ActivityContent(state: state, staleDate: state.staleDate))
        guard activity?.id == current.id else { return }
        didSubmit(state, projection: projection, event: "update")
        schedule(at: closeDate ?? state.nextUpdateDate(after: now))
    }

    private func shouldKeep(_ old: LyricsActivityState, insteadOf new: LyricsActivityState, at date: Date) -> Bool {
        guard old.generation == new.generation, old.playbackRoundID == new.playbackRoundID, old.trackKey == new.trackKey,
              old.title == new.title, old.artist == new.artist,
              old.degraded == new.degraded, old.placeholder == new.placeholder, old.isPaused == new.isPaused,
              old.appearance == new.appearance, old.isPlaying == new.isPlaying else { return false }
        if !new.isPlaying { return old.slots == new.slots }

        // Lookahead recomputes early. Retain an identical schedule when its end cannot advance yet.
        guard date < old.windowEndDate, new.windowEndDate <= old.windowEndDate else { return false }
        func currentAndNext(_ state: LyricsActivityState, at instant: Date) -> [String?] {
            let view = state.display(at: instant)
            return [view.current?.text, view.current?.translation, view.next?.text, view.next?.translation]
        }
        let oldDate = old.appearance.usesLockScreenTimerMasks ? date : old.windowStartDate
        // A seek or offset edit can alter future slots even when the current line still matches.
        guard old.slots.count == new.slots.count else { return false }
        let sameSchedule = zip(old.slots, new.slots).allSatisfy { before, after in
            before.lineIndex == after.lineIndex && before.text == after.text && before.translation == after.translation
                && (after.start == 0 || abs(old.windowStartDate.addingTimeInterval(before.start)
                    .timeIntervalSince(new.windowStartDate.addingTimeInterval(after.start))) < 0.01)
                && abs(old.windowStartDate.addingTimeInterval(before.end)
                    .timeIntervalSince(new.windowStartDate.addingTimeInterval(after.end))) < 0.01
        }
        return sameSchedule && currentAndNext(old, at: oldDate) == currentAndNext(new, at: date)
    }

    private func attach(_ current: LyricActivity) {
        activity = current
        isActive = true
        activityObservation?.cancel()
        activityObservation = Task { [weak self] in
            var wasStale = false
            if current.activityState == .stale {
                self?.recordStale(current)
                wasStale = true
            }
            for await value in current.activityStateUpdates {
                guard let self, !Task.isCancelled, self.activity?.id == current.id else { return }
                if value == .stale, !wasStale { self.recordStale(current) }
                wasStale = value == .stale
                if value == .ended || value == .dismissed {
                    self.dismissedRound = self.projection.round
                    self.clearActivity()
                    return
                }
            }
        }
    }

    private func recordStale(_ current: LyricActivity) {
        guard activity?.id == current.id else { return }
        let state = current.content.state
        let matchingProjection = projection.round?.id == state.playbackRoundID ? projection : nil
        recordEvent("la_stale_triggered", matchingProjection, "generation=\(state.generation)")
    }

    private func didSubmit(_ state: LyricsActivityState, projection: PlaybackProjection, event: String) {
        submittedState = state
        submittedRound = projection.round
        submittedConfirmation = projection.lastConfirmedAt
        if let recoverySampleAfter, let observedAt = projection.lastConfirmedAt, observedAt > recoverySampleAfter {
            self.recoverySampleAfter = nil
            interruptedKeepAliveRound = nil
        }
        let staleAt = state.staleDate?.timeIntervalSince1970 ?? 0
        let detail = "\(event) state=\(state.degraded.rawValue) generation=\(state.generation) slots=\(state.slots.count) staleAt=\(staleAt)"
        logger.info("event=la_update_submitted detail=\(detail, privacy: .public)")
        recordEvent("la_update_submitted", projection, detail)
    }

    private func schedule(at date: Date?) {
        guard let date else { return }
        let clock = self.clock
        let instant = clock.now.advanced(by: .seconds(max(0, date.timeIntervalSinceNow)))
        wake = Task { [weak self] in
            do { try await clock.sleep(until: instant) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.enqueue()
        }
    }

    private func endActivity() async {
        let current = activity
        clearActivity()
        await current?.end(nil, dismissalPolicy: .immediate)
    }

    private func clearActivity() {
        activityObservation?.cancel()
        activityObservation = nil
        wake?.cancel()
        activity = nil
        isActive = false
        submittedState = nil
        submittedRound = nil
        submittedConfirmation = nil
        interruptedKeepAliveRound = nil
    }
}
