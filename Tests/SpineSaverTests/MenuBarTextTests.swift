import XCTest
import SpineSaverCore

final class MenuBarTextTests: XCTestCase {
    func testWorkLabel() {
        XCTAssertEqual(MenuBarText.label(phase: .counting, percent: 75, restRemaining: 0, awaitingNextCycle: false), "● 75%")
        XCTAssertEqual(MenuBarText.label(phase: .due, percent: 100, restRemaining: 0, awaitingNextCycle: false), "● 100%")
        XCTAssertEqual(MenuBarText.label(phase: .snoozed(until: 10), percent: 80, restRemaining: 0, awaitingNextCycle: false), "● 80%")
        XCTAssertEqual(MenuBarText.label(phase: .counting, percent: 0, restRemaining: 0, awaitingNextCycle: false), "● 0%")
        XCTAssertEqual(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false), "⏸")
    }

    func testOrdinaryPauseLabelIsNotTheCountingGlyph() {
        let label = MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false)
        XCTAssertEqual(label, "⏸")
        XCTAssertFalse(label.contains("●"))
        XCTAssertFalse(label.contains("%"))
        XCTAssertEqual(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: nil), "⏸")
        XCTAssertEqual(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 0), "⏸")
    }

    func testTimedPauseLabel() {
        XCTAssertEqual(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 90), "⏸ 01:30")
        XCTAssertEqual(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 180 * 60), "⏸ 180:00")
        XCTAssertEqual(MenuBarText.label(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: true, holdRemaining: 90), "▶ 开始")
    }

    func testRestLabel() {
        XCTAssertEqual(MenuBarText.label(phase: .resting(startedAt: 0), percent: 0, restRemaining: 97, awaitingNextCycle: false), "☕ 01:37")
        XCTAssertEqual(MenuBarText.clock(0.1), "00:01")
        XCTAssertEqual(MenuBarText.clock(0), "00:00")
    }

    func testAwaitingLabel() {
        XCTAssertEqual(MenuBarText.label(phase: .paused, percent: 0, restRemaining: 0, awaitingNextCycle: true), "▶ 开始")
        XCTAssertEqual(
            MenuBarText.accessibilityLabel(phase: .paused, percent: 0, restRemaining: 0, awaitingNextCycle: true),
            "SpineSaver 休息倒计时已结束，待开始新一轮"
        )
    }

    func testAccessibility() {
        XCTAssertEqual(
            MenuBarText.accessibilityLabel(phase: .resting(startedAt: 0), percent: 0, restRemaining: 97, awaitingNextCycle: false),
            "SpineSaver 休息中，剩余 1 分 37 秒"
        )
        XCTAssertEqual(
            MenuBarText.accessibilityLabel(phase: .counting, percent: 75, restRemaining: 0, awaitingNextCycle: false),
            "SpineSaver 工作中，本轮进度 75%"
        )
        XCTAssertEqual(
            MenuBarText.accessibilityLabel(phase: .due, percent: 100, restRemaining: 0, awaitingNextCycle: false),
            "SpineSaver 已到点，本轮进度 100%"
        )
        XCTAssertEqual(
            MenuBarText.accessibilityLabel(phase: .snoozed(until: 10), percent: 80, restRemaining: 0, awaitingNextCycle: false),
            "SpineSaver 已推迟，本轮进度 80%"
        )
    }

    func testPauseAccessibilityHasNoGlyph() {
        XCTAssertEqual(
            MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false),
            "SpineSaver 已暂停，未在计时"
        )
        XCTAssertEqual(
            MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 90),
            "SpineSaver 暂停倒计时中，剩余 1 分 30 秒"
        )
        XCTAssertEqual(
            MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: 0),
            "SpineSaver 已暂停，未在计时"
        )
        XCTAssertEqual(
            MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: true, holdRemaining: 90),
            "SpineSaver 休息倒计时已结束，待开始新一轮"
        )
        let holds: [TimeInterval?] = [nil, 0, 90]
        for hold in holds {
            let label = MenuBarText.accessibilityLabel(phase: .paused, percent: 40, restRemaining: 0, awaitingNextCycle: false, holdRemaining: hold)
            for glyph in ["⏸", "●", "☕", "▶"] {
                XCTAssertFalse(label.contains(glyph), "accessibility label copied a glyph: \(label)")
            }
            XCTAssertFalse(label.contains("%"), "accessibility label copied a percent: \(label)")
        }
    }
}
