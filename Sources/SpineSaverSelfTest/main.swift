import Darwin
import Foundation
import SpineSaverCore

private final class ManualTime: TimeProvider {
    var value: ClockReading
    init(awake: TimeInterval = 0, continuous: TimeInterval = 0) {
        value = ClockReading(
            awake: awake,
            continuous: continuous,
            date: Date(timeIntervalSince1970: 0)
        )
    }
    func reading() -> ClockReading { value }
    func advance(seconds: TimeInterval) {
        value.awake += seconds
        value.continuous += seconds
    }
    func advanceContinuous(_ seconds: TimeInterval) {
        value.continuous += seconds
    }
    /// Awake machine: awake, continuous and the wall clock all move together.
    func advanceAwake(seconds: TimeInterval) {
        advance(seconds: seconds)
        value.date += seconds
    }
    /// Sleeping machine: continuous and the wall clock move, awake does not.
    func advanceAsleep(seconds: TimeInterval) {
        advanceContinuous(seconds)
        value.date += seconds
    }
}

private var failures = 0
private var checks = 0

private func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    checks += 1
    if condition() {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name)")
    }
}

private func equal<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    check(actual == expected, "\(name) — got \(actual), expected \(expected)")
}

private func close(_ actual: Double, _ expected: Double, _ name: String) {
    check(abs(actual - expected) < 0.001, "\(name) — got \(actual), expected \(expected)")
}

private func makeCycle(interval: TimeInterval = 45 * 60) -> (BreakCycle, ManualTime) {
    let time = ManualTime()
    var config = BreakCycleConfiguration.standard
    config.workInterval = interval
    return (BreakCycle(config: config, reading: time.value), time)
}

// 1. Percentage at half and due.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 22.5 * 60)
    equal(cycle.tick(time.value, available: true), [], "half cycle has no reminder")
    equal(cycle.percent, 50, "22m30s is 50%")
    close(cycle.remaining, 22.5 * 60, "remaining at half")
    time.advance(seconds: 22.5 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "due emits one reminder")
    equal(cycle.percent, 100, "due is 100%")
    check(cycle.isDue, "due phase")
}

// 2. One reminder per opportunity.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "first due")
    equal(cycle.tick(time.value, available: true), [], "repeated tick does not repeat")
    time.advance(seconds: 30)
    equal(cycle.tick(time.value, available: true), [], "late tick does not repeat")
}

// 3. Snooze replaces deadline and reminds once.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    _ = cycle.tick(time.value, available: true)
    cycle.snooze(time.value)
    time.advance(seconds: 4 * 60)
    equal(cycle.tick(time.value, available: true), [], "snooze not yet due")
    check(cycle.isSnoozed, "snoozed phase")
    time.advance(seconds: 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "snooze fires once")
    check(cycle.isDue, "snooze ends due")
    equal(cycle.tick(time.value, available: true), [], "snooze does not repeat")
}

// 4. Pause and resume.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    cycle.pause(time.value)
    time.advance(seconds: 5 * 60)
    equal(cycle.tick(time.value, available: true), [], "pause does not remind")
    close(cycle.used, 10 * 60, "pause preserves usage")
    cycle.resume(time.value)
    time.advance(seconds: 60)
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 11 * 60, "resume accumulates")
    time.advance(seconds: 34 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "resume reaches due")
    cycle.pause(time.value)
    equal(cycle.tick(time.value, available: true), [], "paused due does not repeat")
    cycle.resume(time.value)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "resume due reminds once")
}

// 5. Short offscreen preserves, long offscreen resets.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    _ = cycle.tick(time.value, available: false)
    time.advanceContinuous(5 * 60)
    equal(cycle.tick(time.value, available: true), [], "short offscreen no reminder")
    close(cycle.used, 10 * 60, "short offscreen preserves")
    time.advance(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 20 * 60, "returned usage accumulates")
    _ = cycle.tick(time.value, available: false)
    time.advanceContinuous(10 * 60)
    let effects = cycle.tick(time.value, available: true)
    close(cycle.used, 0, "long offscreen resets")
    check(cycle.isCounting, "long offscreen returns to counting")
    check(effects.contains(.dismissReminder), "long offscreen dismisses reminder")
    check(!effects.contains(.reminderDue), "long offscreen does not claim due")
}

// 6. Due + long offscreen never claims rest.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "due before leaving")
    _ = cycle.tick(time.value, available: false)
    time.advanceContinuous(11 * 60)
    let effects = cycle.tick(time.value, available: true)
    close(cycle.used, 0, "due resets after long offscreen")
    equal(cycle.percent, 0, "due reset percent")
    check(!effects.contains(.reminderDue), "due reset no reminder")
    check(!cycle.isResting, "due reset is not a rest claim")
}

// 7. Manual rest finish and cancel.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    cycle.startRest(time.value)
    check(cycle.isResting, "start rest")
    cycle.cancelRest(time.value)
    check(cycle.isCounting, "cancel rest returns to counting")
    close(cycle.used, 10 * 60, "cancel rest restores usage")
    cycle.startRest(time.value)
    cycle.finishRest(time.value)
    check(cycle.isCounting, "finish rest starts a new cycle")
    close(cycle.used, 0, "finish rest resets usage")
}

// 8. Rest from paused stays paused.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 5 * 60)
    _ = cycle.tick(time.value, available: true)
    cycle.pause(time.value)
    cycle.startRest(time.value)
    cycle.finishRest(time.value)
    check(cycle.isPaused, "rest from paused stays paused")
    close(cycle.used, 0, "rest from paused resets usage")
}

// 9. Rest auto-completes and waits for manual start.
do {
    var (cycle, time) = makeCycle()
    cycle.startRest(time.value)
    time.advance(seconds: 2 * 60)
    equal(cycle.tick(time.value, available: true), [.restAutoCompleted], "rest auto-completes once")
    check(cycle.isPaused, "rest auto-complete pauses")
    check(cycle.awaitingNextCycle, "rest auto-complete awaits manual start")
    close(cycle.used, 0, "rest auto-complete resets usage")
    equal(cycle.tick(time.value, available: true), [], "rest auto-complete does not repeat")
    cycle.resume(time.value)
    check(cycle.isCounting, "manual start begins counting")
    check(!cycle.awaitingNextCycle, "manual start clears awaiting")
}

// 9a. Resume prompt opportunity lifecycle and stale callback protection.
do {
    var (cycle, time) = makeCycle()
    var gate = ResumePromptGate()
    check(gate.claim(available: true, awaitingNextCycle: true) == nil, "resume gate starts empty")
    cycle.startRest(time.value)
    time.advance(seconds: 120)
    equal(cycle.tick(time.value, available: false), [.restAutoCompleted], "offscreen rest emits completion")
    gate.recordCompletion()
    check(cycle.isPaused && cycle.awaitingNextCycle && cycle.used == 0, "completion awaits manual start at zero")
    equal(gate.state, .pending(1), "completion creates first opportunity")
    check(gate.claim(available: false, awaitingNextCycle: true) == nil, "unavailable screen defers resume prompt")
    check(gate.claim(available: true, awaitingNextCycle: false) == nil, "nonwaiting state defers resume prompt")
    var config = cycle.config
    config.workInterval = 60 * 60
    let generation = cycle.generation
    equal(cycle.updateConfiguration(config), [], "configuration change preserves waiting")
    check(cycle.generation > generation, "configuration change advances action generation")
    gate.recordCompletion()
    equal(gate.state, .pending(1), "repeated completion does not create opportunity")
    equal(cycle.tick(time.value, available: true), [], "return does not repeat completion")
    equal(gate.claim(available: true, awaitingNextCycle: cycle.awaitingNextCycle), 1, "return claims first opportunity")
    check(gate.isClaimed(1), "claimed opportunity accepts its current identity")
    check(gate.claim(available: true, awaitingNextCycle: true) == nil, "repeated tick cannot claim twice")
    gate.close(1)
    check(!gate.isClaimed(1), "closed opportunity rejects old action")
    gate.recordCompletion()
    equal(gate.state, .closed(1), "closed opportunity never reopens")
    check(gate.claim(available: true, awaitingNextCycle: true) == nil, "closed opportunity cannot be reclaimed")
    time.advance(seconds: 60)
    equal(cycle.tick(time.value, available: true), [], "waiting does not emit work effects")
    close(cycle.used, 0, "waiting does not count screen time")
    check(cycle.isPaused, "waiting remains paused")

    cycle.resume(time.value)
    gate.clear()
    check(cycle.isCounting && !cycle.awaitingNextCycle, "manual start resumes work")
    check(!gate.isClaimed(1), "manual start invalidates old action")
    cycle.startRest(time.value)
    time.advance(seconds: 120)
    equal(cycle.tick(time.value, available: true), [.restAutoCompleted], "new rest emits new completion")
    gate.recordCompletion()
    gate.close(1)
    equal(gate.state, .pending(2), "old dismissal cannot close new opportunity")
    equal(gate.claim(available: true, awaitingNextCycle: cycle.awaitingNextCycle), 2, "new completion gets new identity")
    gate.close(1)
    check(gate.isClaimed(2) && !gate.isClaimed(1), "old action cannot replace new claim")
    gate.clear()
    check(gate.claim(available: true, awaitingNextCycle: true) == nil, "clearing invalidates the new claim")
}

// 10. Interval extension cancels due, shortening reminds.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "due before config change")
    var longer = cycle.config
    longer.workInterval = 60 * 60
    equal(cycle.updateConfiguration(longer), [.dismissReminder], "extension dismisses due reminder")
    check(cycle.isCounting, "extension returns to counting")
    close(cycle.used, 45 * 60, "extension preserves usage")
    equal(cycle.percent, 75, "extension percentage")
    var shorter = cycle.config
    shorter.workInterval = 30 * 60
    equal(cycle.updateConfiguration(shorter), [.reminderDue], "shortening reminds")
    check(cycle.isDue, "shortening due")
    close(cycle.used, 30 * 60, "shortening clamps usage")
}

// 11. Shortening a counting cycle reminds once.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 20 * 60)
    _ = cycle.tick(time.value, available: true)
    var shorter = cycle.config
    shorter.workInterval = 15 * 60
    equal(cycle.updateConfiguration(shorter), [.reminderDue], "shortened counting reminds")
    check(cycle.isDue, "shortened counting due")
    close(cycle.used, 15 * 60, "shortened counting clamps")
}

// 12. Backward clock does not reduce usage.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 5 * 60)
    _ = cycle.tick(time.value, available: true)
    time.value.awake -= 60
    time.value.continuous -= 60
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 5 * 60, "backward clock preserves usage")
    time.advance(seconds: 60)
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 6 * 60, "clock re-anchors")
}

// 13. Repeated tick does not double count.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 10 * 60, "repeated tick no double count")
    time.advance(seconds: 60)
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 11 * 60, "next tick accumulates")
}

// 14. Restore starts paused.
do {
    let time = ManualTime()
    let cycle = BreakCycle(restoring: .standard, used: 12 * 60, reading: time.value)
    check(cycle.isPaused, "restore starts paused")
    close(cycle.used, 12 * 60, "restore preserves usage")
    equal(cycle.percent, 26, "restore percentage")
}

// 15. Snooze does not survive long offscreen.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "snooze setup due")
    cycle.snooze(time.value)
    _ = cycle.tick(time.value, available: false)
    time.advanceContinuous(11 * 60)
    let effects = cycle.tick(time.value, available: true)
    close(cycle.used, 0, "snooze reset after long offscreen")
    check(cycle.isCounting, "snooze reset phase")
    check(!effects.contains(.reminderDue), "snooze reset no reminder")
}

// 16. Next wake stays reasonable near the deadline.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 44 * 60 + 50)
    _ = cycle.tick(time.value, available: true)
    if let wake = cycle.nextWake(after: time.value) {
        check(wake <= 10.5, "near-deadline wake is not a polling loop")
    } else {
        check(false, "near-deadline wake exists")
    }
}

// 17. Pause interval is not counted after resume.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    cycle.pause(time.value)
    time.advance(seconds: 5 * 60)
    cycle.resume(time.value)
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 10 * 60, "pause interval is not counted")
}

// 18. Rest interval is not counted after finishing rest.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    cycle.startRest(time.value)
    time.advance(seconds: 2 * 60)
    cycle.finishRest(time.value)
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 0, "rest interval is not counted")
}

// 19. Notification action tokens reject a stale session or cycle.
check(CycleToken.matches(sessionID: "session-a", generation: 3, currentSessionID: "session-a", currentGeneration: 3), "matching notification token")
check(!CycleToken.matches(sessionID: "session-b", generation: 3, currentSessionID: "session-a", currentGeneration: 3), "stale notification session rejected")
check(!CycleToken.matches(sessionID: "session-a", generation: 2, currentSessionID: "session-a", currentGeneration: 3), "stale notification generation rejected")

// 20. Cancelled rest restores the original usage without adding rest time.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    cycle.startRest(time.value)
    time.advance(seconds: 2 * 60)
    cycle.cancelRest(time.value)
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 10 * 60, "cancel rest restores without rest time")
}

// 21. Rest snapshot round-trips and abandons on relaunch.
do {
    var (cycle, time) = makeCycle()
    cycle.startRest(time.value)
    if let snapshot = cycle.restSnapshot() {
        check(true, "rest snapshot exists while resting")
        equal(snapshot.duration, 2 * 60, "rest snapshot freezes duration")
        if let data = try? JSONEncoder().encode(snapshot),
           let decoded = try? JSONDecoder().decode(RestSnapshot.self, from: data) {
            equal(decoded, snapshot, "rest snapshot round-trips")
        } else {
            check(false, "rest snapshot round-trips")
        }
        let abandonment = snapshot.abandonment(at: time.value.date.addingTimeInterval(30))
        equal(abandonment.reason, .appRelaunch, "relaunch abandonment reason")
        close(abandonment.elapsedSeconds, 30, "relaunch abandonment elapsed")
    } else {
        check(false, "rest snapshot exists while resting")
    }
    cycle.finishRest(time.value)
    check(cycle.restSnapshot() == nil, "rest snapshot cleared after finish")
}

// 22. Sleep freezes work and completes rest on wake.
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    time.advanceContinuous(30 * 60)
    _ = cycle.tick(time.value, available: true)
    close(cycle.used, 10 * 60, "sleep does not add work time")
}
do {
    var (cycle, time) = makeCycle()
    cycle.startRest(time.value)
    time.advanceContinuous(2 * 60)
    equal(cycle.tick(time.value, available: true), [.restAutoCompleted], "rest completes after sleep")
    check(cycle.isPaused, "rest after sleep pauses")
    check(cycle.awaitingNextCycle, "rest after sleep awaits manual start")
}

// 23. Menu bar labels.
do {
    equal(MenuBarText.label(phase: .counting, percent: 75, restRemaining: 0, awaitingNextCycle: false), "● 75%", "work menu label")
    equal(MenuBarText.label(phase: .resting(startedAt: 0), percent: 0, restRemaining: 97, awaitingNextCycle: false), "☕ 01:37", "rest menu label")
    equal(MenuBarText.label(phase: .paused, percent: 0, restRemaining: 0, awaitingNextCycle: true), "▶ 开始", "awaiting menu label")
    equal(MenuBarText.label(phase: .paused, percent: 0, restRemaining: 0, awaitingNextCycle: false), "⏸", "ordinary pause menu label")
    equal(MenuBarText.label(phase: .counting, percent: 0, restRemaining: 0, awaitingNextCycle: false), "● 0%", "work zero-percent menu label")
    equal(MenuBarText.label(phase: .resting(startedAt: 0), percent: 0, restRemaining: 97, awaitingNextCycle: false), "☕ 01:37", "rest countdown menu label")
    equal(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false), "⏸", "paused forty percent is the pause glyph, not the counting glyph")
    equal(MenuBarText.label(phase: .due, percent: 100, restRemaining: 0, awaitingNextCycle: false), "● 100%", "due menu label")
    equal(MenuBarText.label(phase: .snoozed(until: 10), percent: 80, restRemaining: 0, awaitingNextCycle: false), "● 80%", "snoozed menu label")
    check(MenuBarText.label(phase: .counting, percent: 0, restRemaining: 0, awaitingNextCycle: false).contains("●"), "counting menu label keeps the counting glyph")
    check(!MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false).contains("%"), "ordinary pause menu label has no percent")
    equal(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 90), "⏸ 01:30", "timed pause menu label")
    equal(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 180 * 60), "⏸ 180:00", "timed pause menu label keeps minutes over ninety-nine")
    equal(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 0), "⏸", "expired hold is ordinary pause menu label")
    equal(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: nil), "⏸", "nil hold is ordinary pause menu label")
    equal(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: true, holdRemaining: 90), "▶ 开始", "awaiting menu label ignores hold")
    check(MenuBarText.accessibilityLabel(phase: .resting(startedAt: 0), percent: 0, restRemaining: 97, awaitingNextCycle: false).contains("休息中"), "rest accessibility label")
    check(MenuBarText.accessibilityLabel(phase: .paused, percent: 0, restRemaining: 0, awaitingNextCycle: true).contains("待开始新一轮"), "awaiting accessibility label")
    equal(MenuBarText.accessibilityLabel(phase: .counting, percent: 75, restRemaining: 0, awaitingNextCycle: false), "SpineSaver 工作中，本轮进度 75%", "work accessibility label")
    equal(MenuBarText.accessibilityLabel(phase: .due, percent: 100, restRemaining: 0, awaitingNextCycle: false), "SpineSaver 已到点，本轮进度 100%", "due accessibility label")
    equal(MenuBarText.accessibilityLabel(phase: .snoozed(until: 10), percent: 80, restRemaining: 0, awaitingNextCycle: false), "SpineSaver 已推迟，本轮进度 80%", "snoozed accessibility label")
    equal(MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false), "SpineSaver 已暂停，未在计时", "ordinary pause accessibility label")
    equal(MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 90), "SpineSaver 暂停倒计时中，剩余 1 分 30 秒", "timed pause accessibility label")
    equal(MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 0), "SpineSaver 已暂停，未在计时", "expired hold accessibility label is ordinary pause")
    equal(MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: true, holdRemaining: 90), "SpineSaver 休息倒计时已结束，待开始新一轮", "awaiting accessibility label ignores hold")
    let holds: [TimeInterval?] = [nil, 0, 90]
    for glyph in ["⏸", "●", "☕", "▶"] {
        for hold in holds {
            check(!MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: hold).contains(glyph), "paused accessibility label has no \(glyph) glyph (hold \(String(describing: hold)))")
        }
        check(!MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: true, holdRemaining: 90).contains(glyph), "awaiting accessibility label has no \(glyph) glyph")
    }
    for hold in holds {
        check(!MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: hold).contains("%"), "paused accessibility label has no percent (hold \(String(describing: hold)))")
    }
}

// 24. Settings validation.
do {
    equal(SettingsValidation.clampWorkMinutes(14), 15, "work min clamp")
    equal(SettingsValidation.clampWorkMinutes(121), 120, "work max clamp")
    check(!SettingsValidation.canDecreaseWorkMinutes(15), "work decrease disabled at min")
    check(!SettingsValidation.canIncreaseWorkMinutes(120), "work increase disabled at max")
    equal(SettingsValidation.clampRestMinutes(1), 2, "rest min clamp")
    equal(SettingsValidation.clampRestMinutes(16), 15, "rest max clamp")
    check(!SettingsValidation.canDecreaseRestMinutes(2), "rest decrease disabled at min")
    check(!SettingsValidation.canIncreaseRestMinutes(15), "rest increase disabled at max")
}

// 25. History store JSONL.
do {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("spinesaver-history-\(UUID().uuidString).jsonl")
    let store = HistoryStore(fileURL: url)
    let event = HistoryEvent(occurredAt: Date(timeIntervalSince1970: 0), timeZoneIdentifier: "UTC", kind: .restStarted, reason: "中文")
    try! store.append(event)
    let result = try! store.load()
    equal(result.events, [event], "history store round-trips")
    equal(result.skippedLines, 0, "history store skips no valid lines")
    try! store.deleteAll()
    check(!FileManager.default.fileExists(atPath: url.path), "history store deletes")
}
do {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("spinesaver-history-\(UUID().uuidString).jsonl")
    try! "not-json\n".write(to: url, atomically: true, encoding: .utf8)
    let store = HistoryStore(fileURL: url)
    let result = try! store.load()
    check(result.events.isEmpty, "history store skips malformed")
    equal(result.skippedLines, 1, "history store counts malformed")
    try? FileManager.default.removeItem(at: url)
}

// 26. Screen time ledger.
do {
    let time = ManualTime()
    var ledger = ScreenTimeLedger(reading: time.value)
    _ = ledger.tick(time.value, available: true, isCounting: true)
    time.advance(seconds: 60)
    let first = ledger.tick(time.value, available: true, isCounting: true)
    equal(first.count, 1, "ledger emits one minute")
    close(first[0].seconds, 60, "ledger minute seconds")
    equal(ledger.tick(time.value, available: true, isCounting: true), [], "ledger repeated tick no double")
}
do {
    let time = ManualTime()
    var ledger = ScreenTimeLedger(reading: time.value)
    _ = ledger.tick(time.value, available: true, isCounting: true)
    time.advance(seconds: 30)
    _ = ledger.tick(time.value, available: true, isCounting: true)
    let paused = ledger.tick(time.value, available: true, isCounting: false)
    equal(paused.count, 1, "ledger flushes on pause")
    close(paused[0].seconds, 30, "ledger pause flush seconds")
    time.advance(seconds: 300)
    _ = ledger.tick(time.value, available: true, isCounting: true)
    time.advance(seconds: 60)
    let resumed = ledger.tick(time.value, available: true, isCounting: true)
    equal(resumed.count, 1, "ledger resumes one minute")
    close(resumed[0].seconds, 60, "ledger resume seconds")
}
do {
    let time = ManualTime()
    var ledger = ScreenTimeLedger(reading: time.value)
    _ = ledger.tick(time.value, available: true, isCounting: true)
    time.advanceContinuous(30 * 60)
    equal(ledger.tick(time.value, available: true, isCounting: true), [], "sleep adds no screen time")
}

// 27. History aggregation.
do {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let start = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 23, minute: 59))!
    let end = calendar.date(byAdding: .day, value: 1, to: start)!
    let event = HistoryEvent(occurredAt: start, timeZoneIdentifier: "UTC", kind: .screenTime, screenSeconds: 120)
    let buckets = HistoryAggregator.daily(events: [event], from: start, to: end, calendar: calendar)
    equal(buckets.count, 2, "daily split bucket count")
    close(buckets[0].screenSeconds, 60, "daily split first")
    close(buckets[1].screenSeconds, 60, "daily split second")
}
do {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let start = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 0))!
    let end = calendar.date(byAdding: .day, value: 1, to: start)!
    let event = HistoryEvent(occurredAt: start, timeZoneIdentifier: "America/Los_Angeles", kind: .screenTime, screenSeconds: 24 * 3600)
    let buckets = HistoryAggregator.daily(events: [event], from: start, to: end, calendar: calendar)
    equal(buckets.count, 2, "DST bucket count")
    close(buckets[0].screenSeconds, 23 * 3600, "DST spring first day")
    close(buckets[1].screenSeconds, 3600, "DST spring second day")
}
do {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let start = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1))!
    let end = calendar.date(from: DateComponents(year: 2026, month: 1, day: 3))!
    let buckets = HistoryAggregator.daily(events: [], from: start, to: end, calendar: calendar)
    equal(buckets.count, 3, "empty range bucket count")
    check(buckets.allSatisfy { $0.screenSeconds == 0 }, "empty range zero seconds")
}

// 28. History export.
do {
    let event = HistoryEvent(occurredAt: Date(timeIntervalSince1970: 0), timeZoneIdentifier: "UTC", kind: .restStarted, reason: "中文, \"quoted\"")
    let json = HistoryExporter.json(events: [event], exportedAt: Date(timeIntervalSince1970: 0), timeZone: TimeZone(identifier: "UTC")!)
    let object = try! JSONSerialization.jsonObject(with: json) as! [String: Any]
    equal(object["schemaVersion"] as? Int, 1, "export json schema")
    equal(object["units"] as? String, "seconds", "export json units")
    check((object["events"] as? [[String: Any]])?.count == 1, "export json events")
    let csvData = HistoryExporter.csv(events: [event], exportedAt: Date(timeIntervalSince1970: 0), timeZone: TimeZone(identifier: "UTC")!)
    check(csvData.starts(with: [0xEF, 0xBB, 0xBF]), "export csv UTF-8 BOM")
    check(!json.starts(with: [0xEF, 0xBB, 0xBF]), "export json no BOM")
    let csv = String(decoding: csvData, as: UTF8.self)
    check(csv.contains("# schemaVersion=1"), "export csv metadata")
    check(csv.contains("restStarted"), "export csv kind")
    check(csv.contains("\"中文, \"\"quoted\"\"\""), "export csv escaping")
    let empty = String(decoding: HistoryExporter.csv(events: [], exportedAt: Date(timeIntervalSince1970: 0), timeZone: TimeZone(identifier: "UTC")!), as: UTF8.self)
    check(empty.contains("schemaVersion,id"), "export empty csv header")
    let newlineEvent = HistoryEvent(occurredAt: Date(timeIntervalSince1970: 0), timeZoneIdentifier: "UTC", kind: .restStarted, reason: "line1\nline2")
    let newlineCSV = String(decoding: HistoryExporter.csv(events: [newlineEvent], exportedAt: Date(timeIntervalSince1970: 0), timeZone: TimeZone(identifier: "UTC")!), as: UTF8.self)
    check(newlineCSV.contains("\"line1\nline2\""), "export csv newline quoted")
}

// 29. Rest duration stays frozen for completion.
do {
    var (cycle, time) = makeCycle()
    cycle.startRest(time.value)
    close(cycle.restDuration, 2 * 60, "rest duration frozen at start")
    var longer = cycle.config
    longer.suggestedRestDuration = 10 * 60
    _ = cycle.updateConfiguration(longer)
    close(cycle.restDuration, 2 * 60, "rest duration frozen after config change")
    time.advance(seconds: 2 * 60)
    _ = cycle.tick(time.value, available: true)
    close(cycle.restDuration, 2 * 60, "rest duration frozen after auto complete")
}

// 30. Duration text units (task 4).
do {
    equal(DurationText.compact(seconds: 0), "0 分", "duration zero")
    equal(DurationText.compact(seconds: 59), "1 分", "duration rounds a partial minute")
    equal(DurationText.compact(seconds: 60), "1 分", "duration one minute")
    equal(DurationText.compact(seconds: 2700), "45 分", "duration 45 minutes")
    equal(DurationText.compact(seconds: 3600), "1 小时", "duration whole hour")
    equal(DurationText.compact(seconds: 4800), "1 小时 20 分", "duration hour and minutes")
    equal(DurationText.compact(seconds: -5), "0 分", "duration clamps negative")
    equal(DurationText.axis(seconds: 4800), "80 分", "duration axis keeps minutes")
    equal(DurationText.axis(seconds: 0), "0 分", "duration axis zero")
}

// 31. Daily timeline rebuild (task 5).
do {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    func utcDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        utc.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }
    let day = utcDate(2026, 11, 1)
    let midnight = utcDate(2026, 11, 1, 0, 0)
    let reference = utcDate(2026, 11, 1, 23, 59)

    let crossMidnight = HistoryEvent(occurredAt: utcDate(2026, 10, 31, 23, 59), timeZoneIdentifier: "UTC", kind: .screenTime, screenSeconds: 120)
    let a = DailyTimeline.segments(events: [crossMidnight], day: day, referenceDate: reference, calendar: utc)
    equal(a.count, 1, "timeline clips a cross-midnight slice")
    close(a[0].start.timeIntervalSince(midnight), 0, "timeline clipped start is midnight")
    close(a[0].duration, 60, "timeline clipped duration is one minute")

    let contiguous = (0..<45).map { index in
        HistoryEvent(occurredAt: utcDate(2026, 11, 1, 9, 0).addingTimeInterval(Double(index) * 60), timeZoneIdentifier: "UTC", kind: .screenTime, screenSeconds: 60)
    }
    let b = DailyTimeline.segments(events: contiguous, day: day, referenceDate: reference, calendar: utc)
    equal(b.count, 1, "timeline merges contiguous slices")
    close(b[0].duration, 45 * 60, "timeline merged duration")

    let gapped = [
        HistoryEvent(occurredAt: utcDate(2026, 11, 1, 9, 0), timeZoneIdentifier: "UTC", kind: .screenTime, screenSeconds: 60),
        HistoryEvent(occurredAt: utcDate(2026, 11, 1, 9, 2), timeZoneIdentifier: "UTC", kind: .screenTime, screenSeconds: 60)
    ]
    equal(DailyTimeline.segments(events: gapped, day: day, referenceDate: reference, calendar: utc).count, 2, "timeline keeps a two-minute gap")

    let completed = [
        HistoryEvent(occurredAt: utcDate(2026, 11, 1, 10, 0), timeZoneIdentifier: "UTC", kind: .restStarted, restSeconds: 120),
        HistoryEvent(occurredAt: utcDate(2026, 11, 1, 10, 2), timeZoneIdentifier: "UTC", kind: .restAutoCompleted, restSeconds: 120)
    ]
    let d = DailyTimeline.segments(events: completed, day: day, referenceDate: reference, calendar: utc)
    equal(d.count, 1, "timeline does not double count a completed rest")
    equal(d[0].kind, TimelineKind.rest, "timeline completed rest kind")
    close(d[0].start.timeIntervalSince(utcDate(2026, 11, 1, 10, 0)), 0, "timeline rest start")
    close(d[0].duration, 120, "timeline rest duration")

    let inProgress = [HistoryEvent(occurredAt: utcDate(2026, 11, 1, 11, 0), timeZoneIdentifier: "UTC", kind: .restStarted, restSeconds: 600)]
    let e = DailyTimeline.segments(events: inProgress, day: day, referenceDate: utcDate(2026, 11, 1, 11, 2), calendar: utc)
    equal(e.count, 1, "timeline shows an in-progress rest")
    close(e[0].duration, 120, "timeline in-progress rest stops at referenceDate")

    let cancelled = [HistoryEvent(occurredAt: utcDate(2026, 11, 1, 12, 0), timeZoneIdentifier: "UTC", kind: .restCancelled, restSeconds: 60)]
    let f = DailyTimeline.segments(events: cancelled, day: day, referenceDate: reference, calendar: utc)
    equal(f.count, 1, "timeline cancelled rest segment")
    equal(f[0].kind, TimelineKind.restCancelled, "timeline cancelled rest kind")
    let fSummary = DailyTimeline.summary(events: cancelled, day: day, calendar: utc)
    close(fSummary.restSeconds, 0, "timeline cancelled rest is not rest seconds")
    equal(fSummary.cancelledRestCount, 1, "timeline cancelled rest count")
    let fHourly = DailyTimeline.hourlyTotals(events: cancelled, day: day, referenceDate: reference, calendar: utc)
    close(fHourly[11].cancelledRestSeconds, 60, "timeline hourly cancelled rest")

    let oneHour = [HistoryEvent(occurredAt: utcDate(2026, 11, 1, 9, 30), timeZoneIdentifier: "UTC", kind: .screenTime, screenSeconds: 3600)]
    let g = DailyTimeline.hourlyTotals(events: oneHour, day: day, referenceDate: reference, calendar: utc)
    equal(g.count, 24, "timeline hourly has 24 buckets")
    close(g[9].workSeconds, 1800, "timeline hourly first half")
    close(g[10].workSeconds, 1800, "timeline hourly second half")

    equal(DailyTimeline.segments(events: [], day: day, referenceDate: reference, calendar: utc).count, 0, "timeline empty segments")
    let h = DailyTimeline.hourlyTotals(events: [], day: day, referenceDate: reference, calendar: utc)
    check(h.count == 24 && h.allSatisfy { $0.workSeconds == 0 && $0.restSeconds == 0 }, "timeline empty hourly")
    let hSummary = DailyTimeline.summary(events: [], day: day, calendar: utc)
    check(hSummary.workSeconds == 0 && hSummary.restSeconds == 0 && hSummary.reminderCount == 0, "timeline empty summary")

    let runningRestOnly = [HistoryEvent(occurredAt: utcDate(2026, 11, 1, 17, 0), timeZoneIdentifier: "UTC", kind: .restStarted, restSeconds: 600)]
    let runningSummary = DailyTimeline.summary(events: runningRestOnly, day: day, calendar: utc)
    close(runningSummary.restSeconds, 0, "timeline summary ignores a rest still running")
    equal(runningSummary.restCount, 0, "timeline summary does not count a running rest")

    var la = Calendar(identifier: .gregorian)
    la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let laDay = la.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 0))!
    let dst = [HistoryEvent(occurredAt: laDay, timeZoneIdentifier: "America/Los_Angeles", kind: .screenTime, screenSeconds: 25 * 3600)]
    let i = DailyTimeline.hourlyTotals(events: dst, day: laDay, referenceDate: laDay.addingTimeInterval(25 * 3600), calendar: la)
    close(i.reduce(0) { $0 + $1.workSeconds }, 25 * 3600, "timeline DST total")
    close(i[1].workSeconds, 2 * 3600, "timeline DST repeated hour merges")
}

// 32. Reminder scenes (task 6).
do {
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    equal(ReminderSceneCatalog.all.count, 6, "scene catalog has six entries")
    equal(Set(ReminderSceneCatalog.all.map(\.id)).count, 6, "scene ids are unique")
    equal(SceneID.allCases.count, 6, "scene id cases")

    var generator = Seeded(state: 42)
    var picker = ReminderScenePicker()
    var picks: [SceneID] = []
    for _ in 0..<50 { picks.append(picker.next(using: &generator).id) }
    var noRepeat = true
    for index in 1..<picks.count where picks[index] == picks[index - 1] { noRepeat = false }
    check(noRepeat, "scene picker never repeats back to back")

    var generatorA = Seeded(state: 7)
    var pickerA = ReminderScenePicker()
    let runA = (0..<12).map { _ in pickerA.next(using: &generatorA).id.rawValue }
    var generatorB = Seeded(state: 7)
    var pickerB = ReminderScenePicker()
    let runB = (0..<12).map { _ in pickerB.next(using: &generatorB).id.rawValue }
    equal(runA, runB, "scene picker is deterministic for a fixed seed")

    var generatorC = Seeded(state: 99)
    var pickerC = ReminderScenePicker(lastID: .walk)
    check(pickerC.next(using: &generatorC).id != .walk, "scene picker avoids the previous scene")

    check(SceneSymbolResolver.resolvedSymbol(for: ReminderSceneCatalog.scene(for: .restroom), isAvailable: { _ in false }) == "figure.walk", "scene symbol falls back when missing")
    check(SceneSymbolResolver.resolvedSymbol(for: ReminderSceneCatalog.scene(for: .restroom), isAvailable: { _ in true }) == "toilet.fill", "scene symbol keeps the real name when available")

    let banned = ["已起身", "已休息", "你完成了", "你已"]
    var copyClean = true
    for scene in ReminderSceneCatalog.all {
        for word in banned where scene.title.contains(word) || scene.detail.contains(word) { copyClean = false }
    }
    check(copyClean, "scene copy never claims a completed action")

    check(ReminderSceneCatalog.fallback.id == .walk, "scene fallback is walk")
    check(ReminderSceneCatalog.scene(for: .breathe).title == "慢慢呼吸三次", "scene lookup by id")
}

// 33. Reminder scene memory (task 11).
do {
    var picker = ReminderScenePicker()
    picker.remember(.restroom)
    equal(picker.lastID, SceneID.restroom, "scene picker remembers a forced scene")
    var generator = SystemRandomNumberGenerator()
    check(picker.next(using: &generator).id != .restroom, "scene picker skips a remembered scene")
    picker.remember(.breathe)
    equal(picker.lastID, SceneID.breathe, "scene picker remember replaces the previous id")
}

// 33b. Default snooze is five minutes (plan task 2).
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "default snooze setup due")
    check(cycle.snooze(time.value), "default snooze accepts while due")
    check(!cycle.snooze(ManualTime().value), "default snooze rejects a fresh non-due cycle")
    time.advance(seconds: 299)
    equal(cycle.tick(time.value, available: true), [], "default snooze not due at 299s")
    check(cycle.isSnoozed, "default snooze still snoozed at 299s")
    time.advance(seconds: 1)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "default snooze fires at 300s")
    check(cycle.isDue, "default snooze ends due")
    equal(cycle.tick(time.value, available: true), [], "default snooze does not repeat")
}

// 34. Custom snooze minutes: 1 and 60 boundaries, plus 21 inside the range (plan task 2; 1...60).
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "custom snooze setup due")
    close(cycle.snooze(time.value, minutes: 1) ?? 0, 60, "custom snooze one minute accepted")
    time.advance(seconds: 59)
    equal(cycle.tick(time.value, available: true), [], "custom one minute not due at 59s")
    check(cycle.isSnoozed, "custom one minute still snoozed at 59s")
    time.advance(seconds: 1)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "custom one minute fires at 60s")

    var (twentyOne, twentyOneTime) = makeCycle()
    twentyOneTime.advance(seconds: 45 * 60)
    equal(twentyOne.tick(twentyOneTime.value, available: true), [.reminderDue], "custom twenty-one setup due")
    equal(twentyOne.snooze(twentyOneTime.value, minutes: 21), 1260, "custom snooze twenty-one minutes accepted")
    twentyOneTime.advance(seconds: 1259)
    equal(twentyOne.tick(twentyOneTime.value, available: true), [], "custom twenty-one not due at 1259s")
    check(twentyOne.isSnoozed, "custom twenty-one still snoozed at 1259s")
    twentyOneTime.advance(seconds: 1)
    equal(twentyOne.tick(twentyOneTime.value, available: true), [.reminderDue], "custom twenty-one fires at 1260s")
    check(twentyOne.isDue, "custom twenty-one ends due")

    var (sixty, sixtyTime) = makeCycle()
    sixtyTime.advance(seconds: 45 * 60)
    equal(sixty.tick(sixtyTime.value, available: true), [.reminderDue], "custom sixty setup due")
    equal(sixty.snooze(sixtyTime.value, minutes: 60), 3600, "custom snooze sixty minutes accepted")
    sixtyTime.advance(seconds: 3599)
    equal(sixty.tick(sixtyTime.value, available: true), [], "custom sixty not due at 3599s")
    check(sixty.isSnoozed, "custom sixty still snoozed at 3599s")
    sixtyTime.advance(seconds: 1)
    equal(sixty.tick(sixtyTime.value, available: true), [.reminderDue], "custom sixty fires at 3600s")
    equal(sixty.tick(sixtyTime.value, available: true), [], "custom sixty does not repeat")
}

// 35. Custom snooze rejections never mutate (plan task 2).
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "rejection setup due")
    let generation = cycle.generation
    check(cycle.snooze(time.value, minutes: 0) == nil, "custom snooze rejects zero")
    check(cycle.snooze(time.value, minutes: 61) == nil, "custom snooze rejects sixty-one")
    check(cycle.snooze(time.value, minutes: -3) == nil, "custom snooze rejects negative")
    check(cycle.isDue, "rejected custom snooze keeps phase due")
    equal(cycle.generation, generation, "rejected custom snooze keeps generation")
    close(cycle.used, 45 * 60, "rejected custom snooze keeps usage")

    var (counting, countingTime) = makeCycle()
    countingTime.advance(seconds: 5 * 60)
    _ = counting.tick(countingTime.value, available: true)
    let countingGeneration = counting.generation
    check(counting.snooze(countingTime.value, minutes: 5) == nil, "non-due cycle rejects snooze")
    check(counting.isCounting, "non-due rejection keeps counting")
    equal(counting.generation, countingGeneration, "non-due rejection keeps generation")
    close(counting.used, 5 * 60, "non-due rejection keeps usage")
}

// 36. Snooze deadline follows the continuous clock, not the date (plan task 2).
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    _ = cycle.tick(time.value, available: true)
    _ = cycle.snooze(time.value, minutes: 1)
    time.value.date += 2 * 3600
    equal(cycle.tick(time.value, available: true), [], "date jump does not end snooze")
    check(cycle.isSnoozed, "date jump keeps snoozed")
    time.advanceContinuous(60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "continuous deadline still fires")
}

// 37. Rest duration change preserves the snooze deadline; work interval change re-evaluates (plan task 2).
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    _ = cycle.tick(time.value, available: true)
    _ = cycle.snooze(time.value, minutes: 5)
    var restChange = cycle.config
    restChange.suggestedRestDuration = 10 * 60
    equal(cycle.updateConfiguration(restChange), [], "rest duration change has no reminder effects")
    check(cycle.isSnoozed, "rest duration change keeps snooze")
    time.advance(seconds: 299)
    equal(cycle.tick(time.value, available: true), [], "rest change keeps deadline at 299s")
    check(cycle.isSnoozed, "rest change still snoozed at 299s")
    time.advance(seconds: 1)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "rest change keeps deadline at 300s")
}
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    _ = cycle.tick(time.value, available: true)
    _ = cycle.snooze(time.value, minutes: 20)
    var longer = cycle.config
    longer.workInterval = 60 * 60
    equal(cycle.updateConfiguration(longer), [.dismissReminder], "work interval extension cancels snooze")
    check(cycle.isCounting, "extension returns to counting")
}
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    _ = cycle.tick(time.value, available: true)
    _ = cycle.snooze(time.value, minutes: 20)
    var shorter = cycle.config
    shorter.workInterval = 30 * 60
    equal(cycle.updateConfiguration(shorter), [.reminderDue], "work interval shortening presents fresh reminder")
    check(cycle.isDue, "shortening returns to due")
    equal(cycle.tick(time.value, available: true), [], "shortened due does not repeat")
}

// 38. Snooze versus the 600-second offscreen threshold (plan task 2).
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "offscreen boundary setup due")
    _ = cycle.snooze(time.value, minutes: 5)
    _ = cycle.tick(time.value, available: false)
    time.advanceContinuous(599.999)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "sub-threshold offscreen lets the snooze deadline fire")
    check(cycle.isDue, "sub-threshold offscreen ends due")
}
do {
    var (cycle, time) = makeCycle()
    time.advance(seconds: 45 * 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "threshold reset setup due")
    _ = cycle.snooze(time.value, minutes: 5)
    _ = cycle.tick(time.value, available: false)
    time.advanceContinuous(600)
    let effects = cycle.tick(time.value, available: true)
    close(cycle.used, 0, "threshold offscreen resets usage")
    check(cycle.isCounting, "threshold offscreen returns to counting")
    check(effects.contains(.dismissReminder), "threshold offscreen dismisses")
    check(!effects.contains(.reminderDue), "threshold offscreen does not remind")
}

// 39. Custom snooze minute parsing (plan task 2).
do {
    equal(SettingsValidation.snoozeMinutesRange, 1...60, "snooze range is one to sixty")
    equal(SettingsValidation.parseSnoozeMinutes(" 007\n"), 7, "parse trims and leading zeros")
    equal(SettingsValidation.parseSnoozeMinutes("5"), 5, "parse five")
    equal(SettingsValidation.parseSnoozeMinutes("1"), 1, "parse one")
    equal(SettingsValidation.parseSnoozeMinutes("60"), 60, "parse sixty")
    equal(SettingsValidation.parseSnoozeMinutes("060"), 60, "parse leading zero sixty")
    let rejected = ["", " ", "\n\t", "0", "00", "61", "061", "-1", "1.5", "1e1", "5分钟", "+5", "５", "1 0", String(repeating: "9", count: 400)]
    for text in rejected {
        check(SettingsValidation.parseSnoozeMinutes(text) == nil, "parse rejects \(text.prefix(8))")
    }
}

// 40. Observed work is independent of the reminder's capped progress.
do {
    var reading = ClockReading(awake: 0, continuous: 0, date: Date(timeIntervalSince1970: 0))
    var config = BreakCycleConfiguration.standard
    config.workInterval = 60
    var cycle = BreakCycle(config: config, reading: reading)
    var ledger = ScreenTimeLedger(reading: reading)
    _ = ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible)
    var slices: [ScreenTimeSlice] = []
    for _ in 0..<3 {
        reading.awake += 60
        reading.continuous += 60
        reading.date += 60
        _ = cycle.tick(reading, available: true)
        slices += ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible)
    }
    equal(cycle.snooze(reading, minutes: 1), 60, "observed work accepts one-minute snooze")
    slices += ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible)
    for _ in 0..<2 {
        reading.awake += 30
        reading.continuous += 30
        reading.date += 30
        _ = cycle.tick(reading, available: true)
        slices += ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible)
    }
    equal(slices.map(\.seconds), [60, 60, 60, 60], "counting60 due120 snoozed60 emit four minutes")
    equal(slices.map(\.startDate.timeIntervalSince1970), [0, 60, 120, 180], "observed work preserves interval timestamps")
    close(slices.reduce(0) { $0 + $1.seconds }, 240, "observed work totals 240 seconds")
    close(cycle.used, 60, "observed work does not grow capped cycle usage")
    equal(cycle.percent, 100, "observed work keeps progress capped at 100 percent")
    reading.continuous += 600
    reading.date += 600
    _ = cycle.tick(reading, available: true)
    equal(ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible), [], "due sleep adds no observed work")
}

// 41. Excluded phases and screen unavailability add no observed work.
for state in ["paused", "resting", "awaiting", "offscreen"] {
    var reading = ClockReading(awake: 0, continuous: 0, date: Date(timeIntervalSince1970: 0))
    var cycle = BreakCycle(reading: reading)
    let available = state != "offscreen"
    switch state {
    case "paused": cycle.pause(reading)
    case "resting": cycle.startRest(reading)
    case "awaiting":
        cycle.startRest(reading)
        reading = ClockReading(awake: 120, continuous: 120, date: reading.date.addingTimeInterval(120))
        _ = cycle.tick(reading, available: true)
        check(cycle.awaitingNextCycle, "observed work exclusion reaches awaiting state")
    default: _ = cycle.tick(reading, available: false)
    }
    var ledger = ScreenTimeLedger(reading: reading)
    _ = ledger.tick(reading, available: available, isCounting: cycle.isObservedWorkEligible)
    reading.awake += 60
    reading.continuous += 60
    reading.date += 60
    _ = cycle.tick(reading, available: available)
    equal(ledger.tick(reading, available: available, isCounting: cycle.isObservedWorkEligible), [], "\(state) emits no observed work")
    equal(ledger.flush(reading: reading), [], "\(state) leaves no observed work remainder")
}

// 42. Exit settles the final eligible interval once without ticking the cycle.
do {
    var reading = ClockReading(awake: 0, continuous: 0, date: Date(timeIntervalSince1970: 0))
    let cycle = BreakCycle(reading: reading)
    var ledger = ScreenTimeLedger(reading: reading)
    _ = ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible)
    reading = ClockReading(awake: 37, continuous: 37, date: reading.date.addingTimeInterval(37))
    equal(ledger.tick(reading, available: false, isCounting: false),
          [ScreenTimeSlice(startDate: Date(timeIntervalSince1970: 0), seconds: 37)],
          "exit settles the last 37 seconds before flush")
    equal(ledger.flush(reading: reading), [], "exit leaves no duplicate remainder")
    reading.awake += 100
    reading.continuous += 100
    reading.date += 100
    equal(ledger.tick(reading, available: false, isCounting: false), [], "repeated exit cannot count stopped time")
    equal(ledger.flush(reading: reading), [], "repeated exit flush remains empty")
}

// 43. History display state (F2 B1): a read failure never renders as the normal empty state.
do {
    equal(HistoryDisplayStateResolver.resolve(hasSnapshot: false, eventCount: 0, readErrorMessage: nil),
          .empty, "no snapshot yet and no failure is normal empty")
    equal(HistoryDisplayStateResolver.resolve(hasSnapshot: true, eventCount: 0, readErrorMessage: nil),
          .empty, "empty successful snapshot is normal empty")
    equal(HistoryDisplayStateResolver.resolve(hasSnapshot: true, eventCount: 3, readErrorMessage: nil),
          .content, "successful snapshot with events is content")
    equal(HistoryDisplayStateResolver.resolve(hasSnapshot: false, eventCount: 0, readErrorMessage: "read error"),
          .readFailureNoSnapshot, "first read failure without a snapshot")
    equal(HistoryDisplayStateResolver.resolve(hasSnapshot: true, eventCount: 3, readErrorMessage: "read error"),
          .content, "read failure over a non-empty snapshot keeps content")
    equal(HistoryDisplayStateResolver.resolve(hasSnapshot: true, eventCount: 0, readErrorMessage: "read error"),
          .staleEmpty, "read failure over an empty snapshot is stale-empty, not normal empty")
    for hasSnapshot in [false, true] {
        for eventCount in [0, 3] {
            let state = HistoryDisplayStateResolver.resolve(
                hasSnapshot: hasSnapshot,
                eventCount: eventCount,
                readErrorMessage: "read error"
            )
            check(state != .empty,
                  "read failure never resolves to normal empty (hasSnapshot \(hasSnapshot), \(eventCount) events) — got \(state)")
        }
    }
}

// 44. Timed pause: a wall-clock deadline on the paused cycle (plan todo 3).
do {
    equal(SettingsValidation.timedPauseMinutesRange, 1...180, "timed pause range is one to one hundred eighty")
    equal(SettingsValidation.parseTimedPauseMinutes(" 0180\n"), 180, "timed pause parse trims and leading zeros")
    equal(SettingsValidation.parseTimedPauseMinutes("1"), 1, "timed pause parse one")
    equal(SettingsValidation.parseTimedPauseMinutes("90"), 90, "timed pause parse ninety")
    equal(SettingsValidation.parseTimedPauseMinutes("180"), 180, "timed pause parse one hundred eighty")
    for text in ["", " ", "0", "181", "-1", "+5", "1.5", "1e2", "15分钟", "１", "1 0", String(repeating: "9", count: 400)] {
        check(SettingsValidation.parseTimedPauseMinutes(text) == nil, "timed pause parse rejects \(text.prefix(8))")
    }
}
do {
    var (cycle, time) = makeCycle()
    time.advanceAwake(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    let generation = cycle.generation
    let deadline = time.value.date.addingTimeInterval(30 * 60)
    equal(cycle.startTimedPause(time.value, minutes: 30), deadline, "timed pause returns the wall-clock deadline")
    check(cycle.isPaused && !cycle.awaitingNextCycle, "timed pause is the paused phase, not a new phase")
    equal(cycle.holdDeadline, deadline, "timed pause stores the deadline")
    equal(cycle.generation, generation + 1, "timed pause advances generation once")
    close(cycle.used, 10 * 60, "timed pause keeps usage")
    time.advanceAsleep(seconds: 10 * 60)
    equal(cycle.tick(time.value, available: true), [], "hold ticks without effects across machine sleep")
    close(cycle.used, 10 * 60, "hold adds no work time")
    check(cycle.isPaused, "hold stays paused")
    close(cycle.holdRemaining(reading: time.value) ?? -1, 20 * 60, "hold remaining follows the wall clock")
    time.advanceAwake(seconds: 20 * 60 + 1)
    check(cycle.expireTimedPause(time.value), "hold expires once the date passes the deadline")
    check(cycle.holdDeadline == nil, "expiry clears the deadline")
    check(cycle.isPaused && !cycle.awaitingNextCycle, "expiry stays paused and does not await the next cycle")
    equal(cycle.generation, generation + 2, "expiry advances generation once")
    check(!cycle.expireTimedPause(time.value), "repeated expiry returns false")
    equal(cycle.generation, generation + 2, "repeated expiry keeps generation")
    equal(cycle.tick(time.value, available: true), [], "expired hold emits no reminder")
    close(cycle.used, 10 * 60, "expired hold keeps usage")
    check(cycle.nextWake(after: time.value) == nil, "expired hold has no wake")
    check(cycle.holdRemaining(reading: time.value) == nil, "expired hold has no remaining time")
    equal(MenuBarText.label(phase: cycle.phase, percent: cycle.percent, restRemaining: 0, awaitingNextCycle: cycle.awaitingNextCycle, holdRemaining: cycle.holdRemaining(reading: time.value)), "⏸", "expired hold menu label is the bare pause glyph")
    cycle.resume(time.value)
    check(cycle.isCounting, "continue after expiry counts")
}
do {
    let time = ManualTime()
    var cycle = BreakCycle(reading: time.value)
    _ = cycle.startTimedPause(time.value, minutes: 180)
    func label() -> String {
        MenuBarText.label(phase: cycle.phase, percent: cycle.percent, restRemaining: 0, awaitingNextCycle: cycle.awaitingNextCycle, holdRemaining: cycle.holdRemaining(reading: time.value))
    }
    equal(label(), "⏸ 180:00", "menu label at the start of a 180-minute hold")
    equal(MenuBarText.accessibilityLabel(phase: cycle.phase, percent: cycle.percent, restRemaining: 0, awaitingNextCycle: false, holdRemaining: cycle.holdRemaining(reading: time.value)), "SpineSaver 暂停倒计时中，剩余 180 分 0 秒", "accessibility label at the start of a 180-minute hold")
    time.value.date += 1
    equal(label(), "⏸ 179:59", "menu label one second into the hold")
    time.value.date += 180 * 60
    check(cycle.expireTimedPause(time.value), "180-minute hold expires by date alone")
    equal(label(), "⏸", "menu label after expiry is the bare pause glyph")
}
do {
    var (resting, time) = makeCycle()
    resting.startRest(time.value)
    let restingGeneration = resting.generation
    check(resting.startTimedPause(time.value, minutes: 15) == nil, "resting cycle rejects timed pause")
    check(resting.isResting && resting.generation == restingGeneration, "rejected timed pause keeps resting and generation")
    for minutes in [0, 181, -5] {
        check(resting.startTimedPause(time.value, minutes: minutes) == nil, "timed pause rejects \(minutes) minutes")
    }
    var (counting, countingTime) = makeCycle()
    countingTime.advanceAwake(seconds: 5 * 60)
    _ = counting.tick(countingTime.value, available: true)
    let generation = counting.generation
    check(counting.startTimedPause(countingTime.value, minutes: 0) == nil, "counting cycle rejects zero minutes")
    check(counting.startTimedPause(countingTime.value, minutes: 181) == nil, "counting cycle rejects 181 minutes")
    check(counting.isCounting && counting.generation == generation && counting.holdDeadline == nil, "rejected minutes leave the cycle unchanged")
    close(counting.used, 5 * 60, "rejected minutes keep usage")
}
do {
    var (cycle, time) = makeCycle()
    _ = cycle.startTimedPause(time.value, minutes: 15)
    let generation = cycle.generation
    let deadline = cycle.holdDeadline
    cycle.startRest(time.value)
    check(!cycle.isResting, "active hold rejects startRest")
    equal(cycle.holdDeadline, deadline, "rejected startRest keeps the deadline")
    equal(cycle.generation, generation, "rejected startRest keeps generation")
    check(cycle.isPaused, "rejected startRest keeps the hold paused")
    time.value.date += 16 * 60
    check(cycle.expireTimedPause(time.value), "hold expires before rest")
    cycle.startRest(time.value)
    check(cycle.isResting, "post-expiry startRest is accepted")
    check(cycle.holdDeadline == nil, "rest after expiry carries no deadline")
}
do {
    var (cycle, time) = makeCycle()
    let first = cycle.startTimedPause(time.value, minutes: 15)
    time.advanceAwake(seconds: 300)
    let generation = cycle.generation
    let second = cycle.startTimedPause(time.value, minutes: 60)
    equal(second, time.value.date.addingTimeInterval(60 * 60), "replacement recomputes the deadline from the confirm instant")
    check(first != second, "replacement moves the deadline")
    equal(cycle.generation, generation + 1, "replacement advances generation once")
    equal(cycle.holdDeadline, second, "replacement stores the new deadline")

    var (due, dueTime) = makeCycle()
    dueTime.advanceAwake(seconds: 45 * 60)
    _ = due.tick(dueTime.value, available: true)
    check(due.isDue, "replacement setup due")
    check(due.startTimedPause(dueTime.value, minutes: 5) != nil, "due cycle accepts a timed pause")
    check(due.isPaused, "timed pause from due is paused")
    equal(due.tick(dueTime.value, available: true), [], "timed pause from due emits no reminder")

    var (snoozed, snoozeTime) = makeCycle()
    snoozeTime.advanceAwake(seconds: 45 * 60)
    _ = snoozed.tick(snoozeTime.value, available: true)
    _ = snoozed.snooze(snoozeTime.value, minutes: 5)
    check(snoozed.isSnoozed, "replacement setup snoozed")
    check(snoozed.startTimedPause(snoozeTime.value, minutes: 5) != nil, "snoozed cycle accepts a timed pause")
    check(snoozed.isPaused, "timed pause from snoozed is paused")
    snoozeTime.advanceAwake(seconds: 10 * 60)
    equal(snoozed.tick(snoozeTime.value, available: true), [], "timed pause from snoozed drops the snooze instead of re-reminding")

    var (waiting, waitingTime) = makeCycle()
    waiting.startRest(waitingTime.value)
    waitingTime.advanceAwake(seconds: 2 * 60)
    _ = waiting.tick(waitingTime.value, available: true)
    check(waiting.awaitingNextCycle, "replacement setup awaiting next cycle")
    check(waiting.startTimedPause(waitingTime.value, minutes: 15) != nil, "awaiting cycle accepts a timed pause")
    check(waiting.isPaused && !waiting.awaitingNextCycle, "timed pause from awaiting clears the waiting state")
}
do {
    var (cycle, time) = makeCycle()
    _ = cycle.startTimedPause(time.value, minutes: 15)
    let generation = cycle.generation
    cycle.clearTimedPause()
    check(cycle.holdDeadline == nil, "cancel clears the deadline")
    equal(cycle.generation, generation + 1, "cancel advances generation once")
    check(cycle.isPaused, "cancel stays paused")
    check(cycle.nextWake(after: time.value) == nil, "cancel leaves no wake")
    equal(MenuBarText.label(phase: cycle.phase, percent: cycle.percent, restRemaining: 0, awaitingNextCycle: cycle.awaitingNextCycle, holdRemaining: cycle.holdRemaining(reading: time.value)), "⏸", "cancelled hold menu label is the bare pause glyph")
    cycle.clearTimedPause()
    equal(cycle.generation, generation + 1, "repeated cancel is a no-op")
}
do {
    let time = ManualTime()
    let deadline = time.value.date.addingTimeInterval(300)
    var restored = BreakCycle(restoring: .standard, used: 600, holdDeadline: deadline, reading: time.value)
    check(restored.isPaused && restored.holdDeadline == deadline, "future deadline restores on the paused cycle")
    close(restored.used, 600, "restored hold keeps usage")
    close(restored.nextWake(after: time.value) ?? -1, 300, "restored hold wakes at its deadline")
    time.value.date += 301
    check(restored.expireTimedPause(time.value), "restored hold expires in process")
    let past = BreakCycle(restoring: .standard, used: 600, holdDeadline: Date(timeIntervalSince1970: -3600), reading: time.value)
    check(past.isPaused && past.holdDeadline == nil, "past deadline restores as an ordinary pause")
    close(past.used, 600, "past deadline keeps usage")
    check(past.nextWake(after: time.value) == nil, "past deadline leaves no wake")
}
do {
    var (cycle, time) = makeCycle(interval: 15 * 60)
    time.advanceAwake(seconds: 14 * 60)
    _ = cycle.tick(time.value, available: true)
    _ = cycle.startTimedPause(time.value, minutes: 30)
    cycle.resume(time.value)
    check(cycle.isCounting && cycle.holdDeadline == nil, "continue clears the deadline")
    time.advanceAwake(seconds: 60)
    equal(cycle.tick(time.value, available: true), [.reminderDue], "continue allows the later work reminder")
}
do {
    var (cycle, time) = makeCycle()
    time.advanceAwake(seconds: 20 * 60)
    _ = cycle.tick(time.value, available: true)
    let deadline = cycle.startTimedPause(time.value, minutes: 30)
    var shorter = cycle.config
    shorter.workInterval = 15 * 60
    equal(cycle.updateConfiguration(shorter), [], "settings change during a hold presents nothing")
    check(cycle.isPaused, "settings change keeps the hold paused")
    equal(cycle.holdDeadline, deadline, "settings change keeps the deadline")
    close(cycle.used, 15 * 60, "settings change may shorten usage")
    equal(cycle.tick(time.value, available: true), [], "shortened hold ticks without a reminder")
    time.value.date += 31 * 60
    check(cycle.expireTimedPause(time.value), "shortened hold still expires by date")
    check(!cycle.awaitingNextCycle, "shortened hold expiry does not await")
    equal(cycle.tick(time.value, available: true), [], "shortened hold expiry presents nothing")
}
do {
    var (cycle, time) = makeCycle()
    _ = cycle.startTimedPause(time.value, minutes: 60)
    close(cycle.nextWake(after: time.value) ?? -1, 3600, "hold wake is the wall-clock distance")
    time.value.date += 3599.5
    time.advanceContinuous(100)
    close(cycle.nextWake(after: time.value) ?? -1, 0.5, "hold wake follows the date, not continuous")
    time.value.date += 0.5
    check(cycle.nextWake(after: time.value) == nil, "hold wake is nil once the date has passed")

    var (behind, behindTime) = makeCycle()
    _ = behind.startTimedPause(behindTime.value, minutes: 60)
    behindTime.advanceContinuous(7200)
    close(behind.nextWake(after: behindTime.value) ?? -1, 3600, "continuous running past the deadline does not end the wake")
    _ = behind.tick(behindTime.value, available: false)
    check(behind.nextWake(after: behindTime.value) == nil, "unavailable screen arms no hold wake")

    var (paused, pausedTime) = makeCycle()
    paused.pause(pausedTime.value)
    check(paused.nextWake(after: pausedTime.value) == nil, "ordinary pause has no wake")
}
do {
    var (cycle, time) = makeCycle()
    time.advanceAwake(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    _ = cycle.startTimedPause(time.value, minutes: 1)
    _ = cycle.tick(time.value, available: false)
    time.advanceAsleep(seconds: 15 * 60)
    equal(cycle.tick(time.value, available: false), [], "offscreen hold tick has no effects")
    check(cycle.expireTimedPause(time.value), "hold expires while unavailable")
    check(cycle.isPaused && !cycle.awaitingNextCycle, "offscreen expiry stays paused")
    close(cycle.used, 10 * 60, "offscreen expiry keeps usage")
    equal(cycle.tick(time.value, available: true), [], "return after a long offscreen hold has no effects")
    check(cycle.isPaused, "a long offscreen gap during a hold does not reset the cycle")

    var (back, backTime) = makeCycle()
    _ = back.startTimedPause(backTime.value, minutes: 10)
    backTime.value.date += 600
    close(back.holdRemaining(reading: backTime.value) ?? -1, 0, "hold remaining clamps at the deadline")
    backTime.value.date -= 300
    close(back.holdRemaining(reading: backTime.value) ?? -1, 300, "clock backward extends a stored hold")
    check(!back.expireTimedPause(backTime.value), "extended hold has not expired")
    backTime.value.date += 301
    check(back.expireTimedPause(backTime.value), "extended hold expires at the stored deadline")
    backTime.value.date -= 1000
    check(back.holdRemaining(reading: backTime.value) == nil, "clock backward cannot revive a cleared hold")
}
do {
    var reading = ClockReading(awake: 0, continuous: 0, date: Date(timeIntervalSince1970: 0))
    var cycle = BreakCycle(reading: reading)
    var ledger = ScreenTimeLedger(reading: reading)
    _ = ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible)
    reading = ClockReading(awake: 37, continuous: 37, date: reading.date.addingTimeInterval(37))
    _ = cycle.tick(reading, available: true)
    close(cycle.used, 37, "ledger hold setup counts 37 seconds")
    equal(cycle.startTimedPause(reading, minutes: 1), reading.date.addingTimeInterval(60), "ledger hold starts after 37 seconds of work")
    equal(ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible).map(\.seconds), [37], "entering the hold settles the 37 seconds once")
    equal(ledger.flush(reading: reading), [], "entering the hold leaves no remainder")
    reading = ClockReading(awake: 37, continuous: 97, date: reading.date.addingTimeInterval(60))
    equal(cycle.tick(reading, available: true), [], "hold adds no cycle effects")
    close(cycle.used, 37, "hold adds no work to the cycle")
    equal(ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible), [], "hold adds no screen time")
    check(cycle.expireTimedPause(reading), "ledger hold expires")
    equal(cycle.tick(reading, available: true), [], "expiry emits no reminder")
    equal(ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible), [], "expiry adds no screen time")
    equal(ledger.flush(reading: reading), [], "expiry leaves no remainder")
    let resumeDate = reading.date
    cycle.resume(reading)
    equal(ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible), [], "continue reopens the ledger at the resume instant")
    reading = ClockReading(awake: 60, continuous: 120, date: resumeDate.addingTimeInterval(23))
    _ = cycle.tick(reading, available: true)
    close(cycle.used, 60, "continue counts from the settled 37 seconds")
    equal(ledger.tick(reading, available: true, isCounting: cycle.isObservedWorkEligible), [], "continue has not reached a full minute")
    let tail = ledger.flush(reading: reading)
    equal(tail.map(\.seconds), [23], "continue settles 23 new seconds")
    equal(tail.map(\.startDate), [resumeDate], "continued seconds start at the resume instant")
    let events = [ScreenTimeSlice(startDate: Date(timeIntervalSince1970: 0), seconds: 37)]
        .map { HistoryEvent(occurredAt: $0.startDate, timeZoneIdentifier: "UTC", kind: .screenTime, screenSeconds: $0.seconds) }
        + tail.map { HistoryEvent(occurredAt: $0.startDate, timeZoneIdentifier: "UTC", kind: .screenTime, screenSeconds: $0.seconds) }
    check(events.allSatisfy { $0.kind == .screenTime }, "a hold and its expiry need no history kind beyond screen time")
    let json = HistoryExporter.json(events: events, exportedAt: reading.date, timeZone: TimeZone(identifier: "UTC")!)
    let object = try! JSONSerialization.jsonObject(with: json) as! [String: Any]
    equal(object["schemaVersion"] as? Int, 1, "export json schema after a timed pause")
}
do {
    var gate = PauseEndedPromptGate()
    check(gate.claim(available: true) == nil, "pause-ended gate starts empty")
    gate.recordExpiry()
    equal(gate.state, .pending(1), "expiry creates the first pause-ended opportunity")
    gate.recordExpiry()
    equal(gate.state, .pending(1), "repeated expiry does not create a second opportunity")
    check(gate.claim(available: false) == nil, "unavailable screen defers the pause-ended prompt")
    equal(gate.claim(available: true), 1, "available screen claims the pause-ended opportunity")
    check(gate.isClaimed(1), "claimed pause-ended opportunity accepts its identity")
    check(gate.claim(available: true) == nil, "repeated claim returns nil")
    gate.close(1)
    check(!gate.isClaimed(1), "stay paused closes the opportunity")
    equal(gate.state, .closed(1), "closed pause-ended opportunity keeps its id")
    gate.recordExpiry()
    equal(gate.state, .closed(1), "closed opportunity never reopens")
    check(gate.claim(available: true) == nil, "closed opportunity cannot be reclaimed")
    gate.clear()
    equal(gate.state, .none, "clear resets the pause-ended gate")
    gate.recordExpiry()
    equal(gate.state, .pending(2), "the next expiry gets a new identity")
    gate.close(1)
    equal(gate.state, .pending(2), "stale close cannot end a newer opportunity")
}
do {
    let center = InMemoryNotificationCenter()
    var counter = 0
    var book = NotificationRequestBook(center: center, makeIdentifierSuffix: { counter += 1; return "r\(counter)" })
    check(NotificationRequestBook.hasManagedPrefix("spinesaver-break-x") && NotificationRequestBook.hasManagedPrefix("spinesaver-resume-x") && NotificationRequestBook.hasManagedPrefix("spinesaver-pause-ended-x"), "managed prefixes are the three request prefixes")
    check(!NotificationRequestBook.hasManagedPrefix("other.app-1") && !NotificationRequestBook.hasManagedPrefix("spinesaver") && !NotificationRequestBook.hasManagedPrefix("spinesaver-break"), "prefix match requires the whole prefix")
    check(book.willPresent(category: .work) && book.willPresent(category: .resume) && book.willPresent(category: .pauseEnded), "without a hold every category may present")
    check(book.submitWork(sessionID: "s", generation: 1, title: "起来走一走", body: "b"), "work submit before a hold is accepted")
    check(book.submitResume(sessionID: "s", generation: 1, opportunityID: "1", title: "t", body: "b"), "resume submit before a hold is accepted")
    equal(center.added.map(\.identifier), ["spinesaver-break-r1", "spinesaver-resume-r2"], "identifiers carry their category prefix")
    equal(center.added.map(\.category), [.work, .resume], "submissions carry their category")
    equal(center.added[0].userInfo[NotificationRequestBook.sessionKey], AnyHashable("s"), "work submission carries the session")
    equal(center.added[0].userInfo[NotificationRequestBook.generationKey], AnyHashable(1), "work submission carries the generation")
    equal(center.added[1].userInfo[NotificationRequestBook.opportunityKey], AnyHashable("1"), "resume submission carries the opportunity id")
    center.deliveredIdentifiers = ["spinesaver-break-r1", "spinesaver-resume-r2", "other.app-9"]
    center.pendingIdentifiers = ["spinesaver-pause-ended-old", "spinesaver-break", "spinesaver", "com.apple.reminder"]
    book.holdStarted()
    equal(center.removedDeliveredIdentifiers, ["spinesaver-break-r1", "spinesaver-resume-r2"], "hold withdrawal removes delivered notifications by prefix")
    equal(center.removedPendingIdentifiers, ["spinesaver-pause-ended-old"], "hold withdrawal removes pending notifications by prefix only")
    equal(center.deliveredIdentifiers, ["other.app-9"], "foreign delivered notifications survive the hold")
    equal(center.pendingIdentifiers, ["spinesaver-break", "spinesaver", "com.apple.reminder"], "unprefixed pending requests survive the hold")
    check(!book.submitWork(sessionID: "s", generation: 2, title: "t", body: "b"), "a callback arriving after the hold started does not add the old work reminder")
    check(!book.submitResume(sessionID: "s", generation: 2, opportunityID: "2", title: "t", body: "b"), "a callback arriving after the hold started does not add the resume prompt")
    equal(center.added.count, 2, "refused submissions never reach the center")
    check(!book.willPresent(category: .work) && !book.willPresent(category: .resume), "a hold suppresses work and resume banners")
    check(book.willPresent(category: .pauseEnded), "a hold keeps the pause-ended banner")
    book.holdEnded()
    check(book.willPresent(category: .work) && book.willPresent(category: .resume), "banners return after the hold ends")
    check(book.submitPauseEnded(sessionID: "s", generation: 3, opportunityID: "7", title: "暂停结束", body: "b"), "pause-ended submits once")
    check(!book.submitPauseEnded(sessionID: "s", generation: 3, opportunityID: "7", title: "暂停结束", body: "b"), "a second screen-return call does not add a second pause-ended request")
    equal(center.added.filter { $0.category == .pauseEnded }.map(\.identifier), ["spinesaver-pause-ended-r3"], "exactly one pause-ended request")
    equal(center.added.last?.userInfo[NotificationRequestBook.opportunityKey], AnyHashable("7"), "pause-ended request carries the opportunity id")
    check(book.submitPauseEnded(sessionID: "s", generation: 5, opportunityID: "8", title: "暂停结束", body: "b"), "a later expiry submits its own request")
    check(book.submitWork(sessionID: "s", generation: 3, title: "t", body: "b"), "work submits again after the hold ends")
    equal(center.added.count, 5, "the book adds exactly the accepted submissions")
}

// 45. Pause-duration panel rules (plan todo 4).
do {
    equal(TimedPausePanel.presets, [15, 30, 60, 90], "panel presets are 15, 30, 60 and 90 minutes")
    equal(TimedPausePanel.entryTitle, "暂停一段时间…", "panel entry title")
    equal(TimedPausePanel.stayPausedTitle, "改为一直暂停", "panel stay-paused title")
    equal(TimedPausePanel.continueTitle, "继续计时", "panel continue title")
    equal(TimedPausePanel.startRestTitle, "现在开始休息", "panel start-rest title")
    equal(TimedPausePanel.startNextCycleTitle, "开始新一轮", "panel start-next-cycle title")
    equal(TimedPausePanel.customPlaceholder, "1–180", "panel custom field placeholder")
    equal(TimedPausePanel.invalidMessage, "请输入 1 到 180 的整数", "panel custom field error text")

    let resting = TimedPausePanel.controls(phase: .resting(startedAt: 0), awaitingNextCycle: false, holdRemaining: nil)
    check(
        !resting.entry && !resting.editor && !resting.stayPaused && !resting.resume
            && !resting.startRest && !resting.startNextCycle && resting.holdRemainingText == nil,
        "resting panel has no timed-pause control"
    )

    for phase in [BreakPhase.counting, .due, .snoozed(until: 10)] {
        let work = TimedPausePanel.controls(phase: phase, awaitingNextCycle: false, holdRemaining: nil)
        check(
            work.entry && !work.editor && !work.stayPaused && !work.resume
                && !work.startRest && !work.startNextCycle && work.holdRemainingText == nil,
            "work panel adds the timed-pause entry beside the pause control"
        )
    }

    let ordinary = TimedPausePanel.controls(phase: .paused, awaitingNextCycle: false, holdRemaining: nil)
    check(
        ordinary.entry && ordinary.resume && ordinary.startRest && !ordinary.editor
            && !ordinary.stayPaused && !ordinary.startNextCycle && ordinary.holdRemainingText == nil,
        "ordinary pause panel keeps continue and start-rest and adds the entry"
    )

    let awaiting = TimedPausePanel.controls(phase: .paused, awaitingNextCycle: true, holdRemaining: nil)
    check(
        awaiting.entry && awaiting.startNextCycle && !awaiting.resume && !awaiting.startRest
            && !awaiting.editor && !awaiting.stayPaused && awaiting.holdRemainingText == nil,
        "awaiting-next panel keeps start-next-cycle and adds the entry"
    )

    let hold = TimedPausePanel.controls(phase: .paused, awaitingNextCycle: false, holdRemaining: 90)
    check(
        hold.editor && hold.stayPaused && hold.resume && !hold.startRest && !hold.entry
            && !hold.startNextCycle,
        "active hold panel shows presets, stay-paused and continue and hides start-rest"
    )
    equal(hold.holdRemainingText, "01:30", "active hold panel shows the remaining MM:SS")
    equal(
        TimedPausePanel.controls(phase: .paused, awaitingNextCycle: false, holdRemaining: 180 * 60).holdRemainingText,
        "180:00",
        "active hold panel keeps minutes over ninety-nine"
    )
    let expired = TimedPausePanel.controls(phase: .paused, awaitingNextCycle: false, holdRemaining: 0)
    check(
        expired.entry && expired.startRest && expired.resume && !expired.editor
            && !expired.stayPaused && expired.holdRemainingText == nil,
        "expired hold panel is the ordinary pause panel"
    )
    let awaitingHold = TimedPausePanel.controls(phase: .paused, awaitingNextCycle: true, holdRemaining: 90)
    check(
        awaitingHold.entry && awaitingHold.startNextCycle && !awaitingHold.editor
            && awaitingHold.holdRemainingText == nil,
        "awaiting-next panel ignores a hold"
    )

    equal(TimedPausePanel.progressText(percent: 40), "本轮进度 40%", "panel progress line")
    equal(TimedPausePanel.progressText(percent: 0), "本轮进度 0%", "panel progress line at zero")
    equal(TimedPausePanel.progressText(percent: 140), "本轮进度 100%", "panel progress line clamps")
    check(
        !MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false).contains("%"),
        "menu-bar label for that same paused state has no percent"
    )

    equal(TimedPausePanel.parseCustomMinutes(" 0180 "), 180, "panel custom field accepts a padded 180")
    equal(TimedPausePanel.parseCustomMinutes("15"), 15, "panel custom field accepts 15")
    for text in ["181", "0", "-5", "+5", "1.5", "１", "180分钟", "", " "] {
        check(TimedPausePanel.parseCustomMinutes(text) == nil, "panel custom field rejects \(text.prefix(8))")
    }

    equal(
        TimedPausePanel.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 90),
        "SpineSaver 暂停倒计时中，剩余 1 分 30 秒",
        "hold accessibility label"
    )
    equal(
        TimedPausePanel.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: nil),
        "SpineSaver 已暂停，未在计时",
        "ordinary pause accessibility label"
    )
    equal(
        TimedPausePanel.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: true, holdRemaining: nil),
        "SpineSaver 休息倒计时已结束，待开始新一轮",
        "awaiting-next accessibility label"
    )
}
do {
    var (cycle, time) = makeCycle()
    time.advanceAwake(seconds: 10 * 60)
    _ = cycle.tick(time.value, available: true)
    equal(TimedPausePanel.progressText(percent: cycle.percent), "本轮进度 22%", "panel progress line on a cycle with a non-zero percent")
    cycle.pause(time.value)
    var controls = TimedPausePanel.controls(
        phase: cycle.phase,
        awaitingNextCycle: cycle.awaitingNextCycle,
        holdRemaining: cycle.holdRemaining(reading: time.value)
    )
    check(controls.entry && controls.startRest && controls.resume && !controls.editor, "paused cycle panel offers the entry")

    for minutes in TimedPausePanel.presets {
        let deadline = cycle.startTimedPause(time.value, minutes: minutes)
        equal(deadline, time.value.date.addingTimeInterval(TimeInterval(minutes) * 60), "preset \(minutes) starts a hold of \(minutes) minutes")
        controls = TimedPausePanel.controls(
            phase: cycle.phase,
            awaitingNextCycle: cycle.awaitingNextCycle,
            holdRemaining: cycle.holdRemaining(reading: time.value)
        )
        check(!controls.startRest && controls.editor && controls.stayPaused && controls.resume, "preset \(minutes) hold panel hides start-rest")
    }
    equal(controls.holdRemainingText, "90:00", "preset hold panel shows its own countdown")

    time.advanceAsleep(seconds: 89 * 60 + 30)
    equal(
        TimedPausePanel.controls(
            phase: cycle.phase,
            awaitingNextCycle: cycle.awaitingNextCycle,
            holdRemaining: cycle.holdRemaining(reading: time.value)
        ).holdRemainingText,
        "00:30",
        "hold panel countdown follows the wall clock across machine sleep"
    )
    time.advanceAsleep(seconds: 30)
    check(cycle.expireTimedPause(time.value), "preset hold expires at the wall-clock deadline")
    controls = TimedPausePanel.controls(
        phase: cycle.phase,
        awaitingNextCycle: cycle.awaitingNextCycle,
        holdRemaining: cycle.holdRemaining(reading: time.value)
    )
    check(
        controls.entry && controls.startRest && controls.resume && !controls.editor && !controls.stayPaused,
        "expired preset hold returns to the ordinary pause panel"
    )
    equal(TimedPausePanel.progressText(percent: cycle.percent), "本轮进度 22%", "panel progress line survives the hold")

    let first = cycle.startTimedPause(time.value, minutes: 15)
    time.advanceAsleep(seconds: 60)
    let second = cycle.startTimedPause(time.value, minutes: 15)
    equal(second, time.value.date.addingTimeInterval(15 * 60), "replacing a hold recomputes from the confirm instant")
    check(first != second, "replacing a hold moves the deadline")
}

if failures == 0 {
    print("SELFTEST PASSED (\(checks) checks)")
    exit(0)
} else {
    print("SELFTEST FAILED (\(failures) of \(checks) checks)")
    exit(1)
}
