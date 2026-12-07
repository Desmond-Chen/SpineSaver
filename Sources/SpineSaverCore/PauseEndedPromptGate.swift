import Foundation

/// One in-memory presentation opportunity per expired timed pause, with the
/// same rules as ResumePromptGate: close consumes the opportunity, and a
/// settings or channel change never creates another one.
public struct PauseEndedPromptGate {
    public enum State: Equatable {
        case none
        case pending(Int)
        case claimed(Int)
        case closed(Int)
    }

    public private(set) var state: State = .none
    private var lastOpportunityID = 0

    public init() {}

    /// Call only when an in-process deadline has just been settled. A relaunch
    /// that reads an already-past deadline never calls this. Repeated delivery
    /// while an opportunity is live or closed cannot reopen it.
    public mutating func recordExpiry() {
        guard state == .none else { return }
        lastOpportunityID += 1
        state = .pending(lastOpportunityID)
    }

    /// An unavailable screen leaves the opportunity pending; the return
    /// callback claims that same id.
    public mutating func claim(available: Bool) -> Int? {
        guard available, case .pending(let id) = state else { return nil }
        state = .claimed(id)
        return id
    }

    /// A callback must still belong to the currently presented opportunity.
    public func isClaimed(_ opportunityID: Int) -> Bool {
        state == .claimed(opportunityID)
    }

    /// Stay paused closes the opportunity. A stale id cannot close a newer one.
    public mutating func close(_ opportunityID: Int) {
        guard state == .pending(opportunityID) || state == .claimed(opportunityID) else { return }
        state = .closed(opportunityID)
    }

    /// Continue, a replaced hold or a new cycle invalidates the old opportunity.
    /// The ID counter intentionally survives clearing within this app session.
    public mutating func clear() {
        state = .none
    }
}

/// Shipped copy of the pause-ended prompt. The mini panel and the system
/// notification read the same two strings.
public enum PauseEndedCopy {
    public static let title = "暂停结束"
    public static let body = "暂停时间已到。可以继续计时，也可以保持暂停。"
}
