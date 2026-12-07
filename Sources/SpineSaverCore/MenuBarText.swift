import Foundation

public enum MenuBarText {
    /// - Parameter holdRemaining: time left on a timed pause. Only a paused cycle that
    ///   is not awaiting the next cycle reads it; nil or <= 0 is an ordinary pause.
    public static func label(
        phase: BreakPhase,
        percent: Int,
        restRemaining: TimeInterval,
        awaitingNextCycle: Bool,
        holdRemaining: TimeInterval? = nil
    ) -> String {
        switch phase {
        case .resting:
            return "☕ \(clock(restRemaining))"
        case .paused where awaitingNextCycle:
            return "▶ 开始"
        case .paused:
            if let hold = holdRemaining, hold > 0 {
                return "⏸ \(clock(hold))"
            }
            return "⏸"
        case .counting, .due, .snoozed:
            return "● \(clampedPercent(percent))%"
        }
    }

    /// - Parameter holdRemaining: time left on a timed pause. Only a paused cycle that
    ///   is not awaiting the next cycle reads it; nil or <= 0 is an ordinary pause.
    public static func accessibilityLabel(
        phase: BreakPhase,
        percent: Int,
        restRemaining: TimeInterval,
        awaitingNextCycle: Bool,
        holdRemaining: TimeInterval? = nil
    ) -> String {
        switch phase {
        case .resting:
            return "SpineSaver 休息中，剩余 \(spoken(restRemaining))"
        case .paused where awaitingNextCycle:
            return "SpineSaver 休息倒计时已结束，待开始新一轮"
        case .paused:
            if let hold = holdRemaining, hold > 0 {
                return "SpineSaver 暂停倒计时中，剩余 \(spoken(hold))"
            }
            return "SpineSaver 已暂停，未在计时"
        case .counting:
            return "SpineSaver 工作中，本轮进度 \(clampedPercent(percent))%"
        case .due:
            return "SpineSaver 已到点，本轮进度 \(clampedPercent(percent))%"
        case .snoozed:
            return "SpineSaver 已推迟，本轮进度 \(clampedPercent(percent))%"
        }
    }

    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func spoken(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(ceil(seconds)))
        return "\(total / 60) 分 \(total % 60) 秒"
    }

    private static func clampedPercent(_ percent: Int) -> Int {
        min(100, max(0, percent))
    }
}
