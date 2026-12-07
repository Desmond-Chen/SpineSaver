import Foundation

/// The pause-duration panel's rules. `StatusView` renders exactly what these
/// functions return and keeps no second copy of them, so a rule removed here
/// cannot survive in the view, and SelfTest can assert every state without a
/// SwiftUI host.
public enum TimedPausePanel {
    public static let presets: [Int] = [15, 30, 60, 90]
    public static let entryTitle = "暂停一段时间…"
    public static let stayPausedTitle = "改为一直暂停"
    public static let continueTitle = "继续计时"
    public static let startRestTitle = "现在开始休息"
    public static let startNextCycleTitle = "开始新一轮"
    public static let customPlaceholder = "1–180"
    public static let invalidMessage = "请输入 1 到 180 的整数"
    public static let minutesUnit = "分钟"
    public static let holdCountdownTitle = "暂停倒计时"

    /// `resume`, `startRest` and `startNextCycle` describe the paused branch
    /// only: the work branches keep their own rest and snooze rows, so those
    /// three read false there.
    public struct Controls: Equatable {
        public let entry: Bool
        public let editor: Bool
        public let stayPaused: Bool
        public let resume: Bool
        public let startRest: Bool
        public let startNextCycle: Bool
        public let holdRemainingText: String?

        public init(
            entry: Bool,
            editor: Bool,
            stayPaused: Bool,
            resume: Bool,
            startRest: Bool,
            startNextCycle: Bool,
            holdRemainingText: String?
        ) {
            self.entry = entry
            self.editor = editor
            self.stayPaused = stayPaused
            self.resume = resume
            self.startRest = startRest
            self.startNextCycle = startNextCycle
            self.holdRemainingText = holdRemainingText
        }
    }

    /// - Parameter holdRemaining: seconds left on the timed pause, nil or <= 0
    ///   for an ordinary pause.
    public static func controls(
        phase: BreakPhase,
        awaitingNextCycle: Bool,
        holdRemaining: TimeInterval?
    ) -> Controls {
        let hold = (holdRemaining ?? 0) > 0
        switch phase {
        case .resting:
            return Controls(
                entry: false, editor: false, stayPaused: false, resume: false,
                startRest: false, startNextCycle: false, holdRemainingText: nil
            )
        case .counting, .due, .snoozed:
            return Controls(
                entry: true, editor: false, stayPaused: false, resume: false,
                startRest: false, startNextCycle: false, holdRemainingText: nil
            )
        case .paused where awaitingNextCycle:
            return Controls(
                entry: true, editor: false, stayPaused: false, resume: false,
                startRest: false, startNextCycle: true, holdRemainingText: nil
            )
        case .paused where hold:
            return Controls(
                entry: false, editor: true, stayPaused: true, resume: true,
                startRest: false, startNextCycle: false,
                holdRemainingText: MenuBarText.clock(holdRemaining ?? 0)
            )
        case .paused:
            return Controls(
                entry: true, editor: false, stayPaused: false, resume: true,
                startRest: true, startNextCycle: false, holdRemainingText: nil
            )
        }
    }

    public static func progressText(percent: Int) -> String {
        "本轮进度 \(min(100, max(0, percent)))%"
    }

    public static func parseCustomMinutes(_ text: String) -> Int? {
        SettingsValidation.parseTimedPauseMinutes(text)
    }

    public static func accessibilityLabel(
        phase: BreakPhase,
        percent: Int,
        restRemaining: TimeInterval,
        awaitingNextCycle: Bool,
        holdRemaining: TimeInterval?
    ) -> String {
        MenuBarText.accessibilityLabel(
            phase: phase,
            percent: percent,
            restRemaining: restRemaining,
            awaitingNextCycle: awaitingNextCycle,
            holdRemaining: holdRemaining
        )
    }
}
