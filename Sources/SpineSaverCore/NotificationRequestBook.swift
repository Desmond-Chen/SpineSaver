import Foundation

/// A notification the app wants delivered, free of any UserNotifications type
/// so the decisions about it can be tested in Core.
public struct NotificationSubmission: Equatable {
    public enum Category: String, Equatable, CaseIterable {
        case work = "SPINESAVER_BREAK"
        case resume = "SPINESAVER_RESUME"
        case pauseEnded = "SPINESAVER_PAUSE_ENDED"

        /// Every request of this category starts with this, which is what lets
        /// a timed pause withdraw the app's own notifications.
        public var identifierPrefix: String {
            switch self {
            case .work: return "spinesaver-break-"
            case .resume: return "spinesaver-resume-"
            case .pauseEnded: return "spinesaver-pause-ended-"
            }
        }
    }

    public var identifier: String
    public var category: Category
    public var title: String
    public var body: String
    public var userInfo: [String: AnyHashable]

    public init(
        identifier: String,
        category: Category,
        title: String,
        body: String,
        userInfo: [String: AnyHashable]
    ) {
        self.identifier = identifier
        self.category = category
        self.title = title
        self.body = body
        self.userInfo = userInfo
    }
}

/// The center operations the book needs. The app adapts UNUserNotificationCenter;
/// tests use InMemoryNotificationCenter.
public protocol NotificationCenterScheduling: AnyObject {
    func add(_ submission: NotificationSubmission)
    func fetchPendingIdentifiers(_ completion: @escaping ([String]) -> Void)
    func fetchDeliveredIdentifiers(_ completion: @escaping ([String]) -> Void)
    func removePending(identifiers: [String])
    func removeDelivered(identifiers: [String])
}

/// In-memory center. It records every add and removal and keeps the pending
/// and delivered identifier sets, so withdrawal by prefix can be asserted.
public final class InMemoryNotificationCenter: NotificationCenterScheduling {
    public private(set) var added: [NotificationSubmission] = []
    public private(set) var removedPendingIdentifiers: [String] = []
    public private(set) var removedDeliveredIdentifiers: [String] = []
    public var pendingIdentifiers: [String] = []
    public var deliveredIdentifiers: [String] = []

    public init() {}

    public func add(_ submission: NotificationSubmission) {
        added.append(submission)
        pendingIdentifiers.append(submission.identifier)
    }

    public func fetchPendingIdentifiers(_ completion: @escaping ([String]) -> Void) {
        completion(pendingIdentifiers)
    }

    public func fetchDeliveredIdentifiers(_ completion: @escaping ([String]) -> Void) {
        completion(deliveredIdentifiers)
    }

    public func removePending(identifiers: [String]) {
        removedPendingIdentifiers += identifiers
        pendingIdentifiers.removeAll { identifiers.contains($0) }
    }

    public func removeDelivered(identifiers: [String]) {
        removedDeliveredIdentifiers += identifiers
        deliveredIdentifiers.removeAll { identifiers.contains($0) }
    }
}

/// Notification decisions for one app session, and the only place they live:
/// withdrawal of the app's own notifications when a timed pause starts, refusal
/// of a work or resume add after that, and the one-shot pause-ended submit.
/// A banner already on screen is outside this book's reach.
public struct NotificationRequestBook {
    public static let sessionKey = "sessionID"
    public static let generationKey = "generation"
    public static let opportunityKey = "opportunityID"

    private let center: NotificationCenterScheduling
    private let makeIdentifierSuffix: () -> String
    public private(set) var isHoldActive = false
    private var pauseEndedSubmitted: Set<String> = []

    public init(
        center: NotificationCenterScheduling,
        makeIdentifierSuffix: @escaping () -> String = { UUID().uuidString }
    ) {
        self.center = center
        self.makeIdentifierSuffix = makeIdentifierSuffix
    }

    /// True only for this app's own request identifiers, the three category prefixes.
    public static func hasManagedPrefix(_ identifier: String) -> Bool {
        NotificationSubmission.Category.allCases.contains { identifier.hasPrefix($0.identifierPrefix) }
    }

    /// A timed pause just started. Every pending and delivered notification of
    /// this app is withdrawn by prefix, and work or resume adds are refused
    /// until `holdEnded()`.
    public mutating func holdStarted() {
        isHoldActive = true
        let center = self.center
        center.fetchPendingIdentifiers { identifiers in
            center.removePending(identifiers: identifiers.filter(Self.hasManagedPrefix))
        }
        center.fetchDeliveredIdentifiers { identifiers in
            center.removeDelivered(identifiers: identifiers.filter(Self.hasManagedPrefix))
        }
    }

    public mutating func holdEnded() {
        isHoldActive = false
    }

    /// Whether a notification of this category may show as a banner now. Work
    /// and resume go quiet for the whole hold; pause-ended never does.
    public func willPresent(category: NotificationSubmission.Category) -> Bool {
        switch category {
        case .work, .resume: return !isHoldActive
        case .pauseEnded: return true
        }
    }

    /// Refused while a hold is active, so a late authorization callback adds nothing.
    @discardableResult
    public mutating func submitWork(sessionID: String, generation: Int, title: String, body: String) -> Bool {
        guard willPresent(category: .work) else { return false }
        add(.work, title: title, body: body, userInfo: [
            Self.sessionKey: sessionID,
            Self.generationKey: generation
        ])
        return true
    }

    /// Refused while a hold is active, like the work reminder.
    @discardableResult
    public mutating func submitResume(
        sessionID: String,
        generation: Int,
        opportunityID: String,
        title: String,
        body: String
    ) -> Bool {
        guard willPresent(category: .resume) else { return false }
        add(.resume, title: title, body: body, userInfo: [
            Self.sessionKey: sessionID,
            Self.generationKey: generation,
            Self.opportunityKey: opportunityID
        ])
        return true
    }

    /// Once per opportunity: a screen return or a channel switch never adds a
    /// second request for the same pause-ended prompt.
    @discardableResult
    public mutating func submitPauseEnded(
        sessionID: String,
        generation: Int,
        opportunityID: String,
        title: String,
        body: String
    ) -> Bool {
        guard !pauseEndedSubmitted.contains(opportunityID) else { return false }
        pauseEndedSubmitted.insert(opportunityID)
        add(.pauseEnded, title: title, body: body, userInfo: [
            Self.sessionKey: sessionID,
            Self.generationKey: generation,
            Self.opportunityKey: opportunityID
        ])
        return true
    }

    private mutating func add(
        _ category: NotificationSubmission.Category,
        title: String,
        body: String,
        userInfo: [String: AnyHashable]
    ) {
        center.add(NotificationSubmission(
            identifier: category.identifierPrefix + makeIdentifierSuffix(),
            category: category,
            title: title,
            body: body,
            userInfo: userInfo
        ))
    }
}
