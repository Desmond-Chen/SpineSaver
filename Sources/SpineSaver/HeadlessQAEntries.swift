import AppKit
import Darwin
import Foundation
import SpineSaverCore

/// QA-only entries that drive a real AppModel headless. A normal launch ignores every key.
@MainActor
enum HeadlessQAEntries {
    static func runIfRequested() {
        guard QAEnvironment.offscreenHold || QAEnvironment.pastHold else { return }
        Task { @MainActor in
            let code = QAEnvironment.offscreenHold ? await offscreenHold() : pastHoldRelaunch()
            exit(code)
        }
        dispatchMain()
    }

    private struct Harness {
        let model: AppModel
        let time: ManualTime
        let activity: WorkspaceActivityMonitor
        let presenter: RecordingPresenter
    }

    private final class Report {
        private(set) var failures = 0

        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            let ok = condition()
            print((ok ? "PASS " : "FAIL ") + name)
            if !ok { failures += 1 }
        }
    }

    final class ManualTime: TimeProvider {
        var value: ClockReading
        init(date: Date) {
            value = ClockReading(awake: 0, continuous: 0, date: date)
        }
        func reading() -> ClockReading { value }
    }

    @MainActor
    final class RecordingPresenter: ReminderPresenting {
        struct PauseEndedRequest: Equatable {
            let sessionID: String
            let generation: Int
            let opportunityID: Int
        }

        private(set) var pauseEndedRequests: [PauseEndedRequest] = []
        private(set) var otherPresentRequests = 0

        var onStartRest: (() -> Void)?
        var onSnooze: ((ReminderPresenter.WorkPromptToken, Int) -> Bool)?
        var onResumeStart: ((ReminderPresenter.ResumePromptToken) -> Void)?
        var onResumeLater: ((ReminderPresenter.ResumePromptToken) -> Void)?
        var onPauseEndedStart: ((ReminderPresenter.PauseEndedPromptToken) -> Void)?
        var onPauseEndedStay: ((ReminderPresenter.PauseEndedPromptToken) -> Void)?

        func show(scene: ReminderScene, token: ReminderPresenter.WorkPromptToken) { otherPresentRequests += 1 }
        func showResume(token: ReminderPresenter.ResumePromptToken) { otherPresentRequests += 1 }
        func updateResumeToken(_ token: ReminderPresenter.ResumePromptToken) {}
        func showPauseEnded(token: ReminderPresenter.PauseEndedPromptToken) {
            pauseEndedRequests.append(
                PauseEndedRequest(
                    sessionID: token.sessionID,
                    generation: token.generation,
                    opportunityID: token.opportunityID
                )
            )
        }
        func updatePauseEndedToken(_ token: ReminderPresenter.PauseEndedPromptToken) {}
        func dismiss() {}
    }

    /// The entries refuse to run against the real defaults or the real
    /// notification center: they need a temp suite, the fake center and a
    /// history path away from the user's file.
    private static func validatedSuite(_ report: Report) -> (name: String, defaults: UserDefaults)? {
        guard let name = QAEnvironment.suiteName, let defaults = UserDefaults(suiteName: name) else {
            report.check(false, "entry needs SPINESAVER_QA_SUITE (a temp suite)")
            return nil
        }
        report.check(QAEnvironment.fakeNotifications, "entry needs SPINESAVER_QA_FAKE_NOTIFICATIONS=1")
        report.check(QAEnvironment.historyPath != nil, "entry needs SPINESAVER_QA_HISTORY_PATH under the temp dir")
        report.check(!QAEnvironment.startCounting, "entry must not set SPINESAVER_QA_START_COUNTING")
        return report.failures == 0 ? (name, defaults) : nil
    }

    private static func makeHarness(date: Date) -> Harness {
        let time = ManualTime(date: date)
        let activity = WorkspaceActivityMonitor()
        let presenter = RecordingPresenter()
        let model = AppModel(time: time, activity: activity, presenter: presenter)
        model.start()
        return Harness(model: model, time: time, activity: activity, presenter: presenter)
    }

    /// Starts every offscreen sequence from the same state: screen available,
    /// idle, counting timer armed. The machine's real display state must not
    /// decide the sequence, so this drives the same `setAvailable` path.
    private static func makeAvailableHarness(date: Date) async -> Harness {
        let harness = makeHarness(date: date)
        harness.activity.setAvailable(true)
        _ = await settle { harness.model.hasArmedTimer }
        return harness
    }

    /// Hands the main actor to the work already queued on it, one main-queue
    /// turn at a time, until `condition` holds. Nothing here waits on a clock.
    private static func settle(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<2_000 where !condition() {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        return condition()
    }

    private static func clearSuite(_ suite: (name: String, defaults: UserDefaults)) {
        suite.defaults.removePersistentDomain(forName: suite.name)
        suite.defaults.synchronize()
    }

    private static func offscreenHold() async -> Int32 {
        let report = Report()
        guard let suite = validatedSuite(report) else { return 1 }
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let holdKey = PreferencesStore.Key.holdDeadline

        // Sequence 1: leave before the deadline, return after it. No tick is
        // injected and no timer is left armed, so the return can only settle
        // through the activity handler.
        do {
            let before = report.failures
            let harness = await makeAvailableHarness(date: base)
            let model = harness.model
            report.check(harness.activity.isAvailable && model.hasArmedTimer, "offscreen hold: starts available with the counting timer armed")
            report.check(model.startTimedPause(minutes: 1), "offscreen hold: one-minute hold accepted")
            report.check(model.hasArmedTimer && model.hasTimedPause, "offscreen hold: the hold rearms the timer while the screen is available")
            let fireDate = model.armedTimerFireDate
            harness.activity.setAvailable(false)
            let cleared = await settle { !model.hasArmedTimer }
            report.check(cleared && fireDate.map { Date() < $0 } == true, "no-timer: leaving disarms the timer through the unavailable callback, ahead of its fire date")
            report.check(model.isPaused && model.hasTimedPause, "offscreen hold: deadline kept while away")
            harness.time.value.date += 120
            harness.time.value.continuous += 120
            report.check(harness.presenter.pauseEndedRequests.isEmpty, "no-prompt-while-past: nothing presented while no callback runs")
            harness.activity.setAvailable(true)
            let shown = await settle { harness.presenter.pauseEndedRequests.count == 1 }
            report.check(shown, "one-show: the return callback presents exactly once")
            report.check(harness.presenter.pauseEndedRequests.count == 1 && harness.presenter.otherPresentRequests == 0, "one-show: no other prompt was requested")
            report.check(model.isPaused && !model.isAwaitingNextCycle && !model.hasTimedPause, "still-paused: the return stays on an ordinary pause")
            report.check(suite.defaults.object(forKey: holdKey) == nil, "offscreen hold: stored deadline cleared by the return")
            if report.failures == before {
                print("OFFSCREEN_HOLD: no-timer, no-prompt-while-past, one-show, still-paused")
            }
        }

        // Sequence 2: the first callback after the deadline runs while the
        // screen is unavailable. It must record once and present nothing.
        do {
            let before = report.failures
            let harness = await makeAvailableHarness(date: base)
            let model = harness.model
            report.check(model.startTimedPause(minutes: 180), "offscreen callback: 180-minute hold accepted")
            let fireDate = model.armedTimerFireDate
            harness.time.value.date += 180 * 60 + 1
            harness.activity.setAvailable(false)
            let settled = await settle { !model.hasTimedPause }
            report.check(settled && fireDate.map { Date() < $0 } == true, "offscreen callback: the flip itself settled the expiry, ahead of the armed timer")
            let recorded = model.pauseEndedOpportunity
            if case .pending(let id) = recorded {
                report.check(true, "one-id-while-unavailable: one opportunity recorded while unavailable")
                report.check(harness.presenter.pauseEndedRequests.isEmpty, "zero-present: nothing presented while unavailable")
                report.check(model.isPaused && !model.isAwaitingNextCycle, "offscreen callback: still paused while unavailable")
                report.check(suite.defaults.object(forKey: holdKey) == nil, "offscreen callback: stored deadline cleared while unavailable")
                harness.activity.setAvailable(true)
                let shown = await settle { harness.presenter.pauseEndedRequests.count == 1 }
                report.check(shown, "same-id-one-show: the return presents once")
                report.check(harness.presenter.pauseEndedRequests.first?.opportunityID == id, "same-id-one-show: the same opportunity id")
                report.check(model.isPaused && harness.presenter.pauseEndedRequests.count == 1, "still-paused: the return stays on an ordinary pause")
            } else {
                report.check(false, "one-id-while-unavailable: one opportunity recorded while unavailable (got \(recorded))")
            }
            if report.failures == before {
                print("OFFSCREEN_CALLBACK: one-id-while-unavailable, zero-present, same-id-one-show, still-paused")
            }
        }

        // Sequence 3: a rejected action keeps a pending opportunity; an accepted
        // startRest consumes it, so it cannot flash when the screen returns.
        do {
            let before = report.failures
            let harness = await makeAvailableHarness(date: base)
            let model = harness.model
            report.check(model.startTimedPause(minutes: 1), "consumption setup: one-minute hold accepted")
            harness.time.value.date += 61
            harness.activity.setAvailable(false)
            let recorded = await settle { model.pauseEndedOpportunity != .none }
            report.check(recorded, "consumption setup: opportunity pending while unavailable")
            let pending = model.pauseEndedOpportunity
            report.check(!model.snooze(minutes: 5, sourceToken: model.workPromptToken), "rejected action: a snooze on a paused cycle is rejected")
            report.check(model.pauseEndedOpportunity == pending, "rejected action does not consume the opportunity")
            model.startRest()
            report.check(model.isResting && model.pauseEndedOpportunity == .none, "accepted startRest consumes the pending opportunity")
            harness.activity.setAvailable(true)
            let returned = await settle { model.hasArmedTimer }
            report.check(returned && harness.presenter.pauseEndedRequests.isEmpty, "consumed opportunity does not flash on return")
            if report.failures == before {
                print("OFFSCREEN_CONSUMPTION: rejected-keeps, accepted-consumes, no-flash")
            }
        }

        clearSuite(suite)
        print(report.failures == 0 ? "OFFSCREEN_HOLD_QA PASSED" : "OFFSCREEN_HOLD_QA FAILED (\(report.failures) checks)")
        return report.failures == 0 ? 0 : 1
    }

    private static func pastHoldRelaunch() -> Int32 {
        let report = Report()
        guard let suite = validatedSuite(report) else { return 1 }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // Seeds the store AppModel is about to read: usage plus a deadline already past the injected clock.
        let seed = PreferencesStore(defaults: suite.defaults)
        seed.saveUsage(600)
        seed.saveHoldDeadline(now.addingTimeInterval(-3600))

        let harness = makeHarness(date: now)
        let model = harness.model
        report.check(model.isPaused && !model.isAwaitingNextCycle && !model.hasTimedPause && !model.cycle.isCounting, "ordinary-pause: a past deadline relaunches as an ordinary pause")
        report.check(model.cycle.used == 600, "usage-kept: the saved usage survives the relaunch (\(model.cycle.used) s)")
        report.check(suite.defaults.object(forKey: PreferencesStore.Key.holdDeadline) == nil, "key-cleared: the past deadline is removed from the store")
        report.check(model.pauseEndedOpportunity == .none, "no-prompt: no pause-ended opportunity recorded")
        report.check(harness.presenter.pauseEndedRequests.isEmpty, "no-prompt: nothing presented")
        if report.failures == 0 {
            print("PAST_HOLD_RELAUNCH: ordinary-pause, usage-kept, key-cleared, no-prompt")
        }
        clearSuite(suite)
        print(report.failures == 0 ? "PAST_HOLD_QA PASSED" : "PAST_HOLD_QA FAILED (\(report.failures) checks)")
        return report.failures == 0 ? 0 : 1
    }
}
