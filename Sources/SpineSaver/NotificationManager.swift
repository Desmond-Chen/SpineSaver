import Foundation
import UserNotifications
import SpineSaverCore

/// UNUserNotificationCenter behind the Core-facing shape the book calls.
private final class UserNotificationCenterScheduler: NotificationCenterScheduling {
    var onError: ((String) -> Void)?

    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    func add(_ submission: NotificationSubmission) {
        let content = UNMutableNotificationContent()
        content.title = submission.title
        content.body = submission.body
        content.categoryIdentifier = submission.category.rawValue
        content.sound = .default
        content.userInfo = Dictionary(
            uniqueKeysWithValues: submission.userInfo.map { (AnyHashable($0.key), $0.value.base) }
        )
        let request = UNNotificationRequest(identifier: submission.identifier, content: content, trigger: nil)
        center.add(request) { [weak self] error in
            guard let error else { return }
            let message = error.localizedDescription
            DispatchQueue.main.async { self?.onError?(message) }
        }
    }

    func fetchPendingIdentifiers(_ completion: @escaping ([String]) -> Void) {
        center.getPendingNotificationRequests { completion($0.map(\.identifier)) }
    }

    func fetchDeliveredIdentifiers(_ completion: @escaping ([String]) -> Void) {
        center.getDeliveredNotifications { completion($0.map(\.request.identifier)) }
    }

    func removePending(identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func removeDelivered(identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    enum Action: Equatable {
        case rest(sessionID: String, generation: Int)
        case snooze(sessionID: String, generation: Int, minutes: Int)
        case resume(sessionID: String, generation: Int, opportunityID: String)
        case pauseEndedContinue(sessionID: String, generation: Int, opportunityID: String)
        case pauseEndedStay(sessionID: String, generation: Int, opportunityID: String)
    }

    static let categoryIdentifier = NotificationSubmission.Category.work.rawValue
    static let restActionIdentifier = "SPINESAVER_REST"
    /// Legacy action identifier: notifications already delivered with the old
    /// category registration keep their ten-minute meaning. Newly registered
    /// notifications use `snooze5ActionIdentifier`.
    static let snoozeActionIdentifier = "SPINESAVER_SNOOZE"
    static let snooze5ActionIdentifier = "SPINESAVER_SNOOZE_5"
    static let legacySnoozeMinutes = 10
    static let defaultSnoozeMinutes = 5
    static let sessionKey = NotificationRequestBook.sessionKey
    static let generationKey = NotificationRequestBook.generationKey
    static let resumeCategoryIdentifier = NotificationSubmission.Category.resume.rawValue
    static let startNextCycleActionIdentifier = "SPINESAVER_START_NEXT_CYCLE"
    static let opportunityKey = NotificationRequestBook.opportunityKey
    static let pauseEndedCategoryIdentifier = NotificationSubmission.Category.pauseEnded.rawValue
    static let pauseEndedContinueActionIdentifier = "SPINESAVER_PAUSE_ENDED_CONTINUE"
    static let pauseEndedStayActionIdentifier = "SPINESAVER_PAUSE_ENDED_STAY"
    static let workTitle = "起来走一走"
    static let workBody = "也可以喝点水，按需去洗手间。"
    static let resumeTitle = "休息倒计时已结束"

    var onAction: ((Action) -> Void)?
    var onDeliveryError: ((String) -> Void)?

    private var book: NotificationRequestBook
    private let usesSystemCenter: Bool

    override init() {
        usesSystemCenter = !QAEnvironment.fakeNotifications
        let scheduler = usesSystemCenter ? UserNotificationCenterScheduler() : nil
        book = NotificationRequestBook(center: scheduler ?? InMemoryNotificationCenter())
        super.init()
        scheduler?.onError = { [weak self] message in
            self?.onDeliveryError?(message)
        }
    }

    func configure() {
        guard usesSystemCenter else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let rest = UNNotificationAction(
            identifier: Self.restActionIdentifier,
            title: "开始休息",
            options: []
        )
        let snooze = UNNotificationAction(
            identifier: Self.snooze5ActionIdentifier,
            title: "5 分钟后提醒",
            options: []
        )
        let startNext = UNNotificationAction(
            identifier: Self.startNextCycleActionIdentifier,
            title: "开始新一轮",
            options: []
        )
        let pauseEndedContinue = UNNotificationAction(
            identifier: Self.pauseEndedContinueActionIdentifier,
            title: "继续计时",
            options: []
        )
        let pauseEndedStay = UNNotificationAction(
            identifier: Self.pauseEndedStayActionIdentifier,
            title: "保持暂停",
            options: []
        )
        let breakCategory = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [rest, snooze],
            intentIdentifiers: [],
            options: []
        )
        let resumeCategory = UNNotificationCategory(
            identifier: Self.resumeCategoryIdentifier,
            actions: [startNext],
            intentIdentifiers: [],
            options: []
        )
        let pauseEndedCategory = UNNotificationCategory(
            identifier: Self.pauseEndedCategoryIdentifier,
            actions: [pauseEndedContinue, pauseEndedStay],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([breakCategory, resumeCategory, pauseEndedCategory])
    }

    func requestAuthorization() async -> Bool {
        guard usesSystemCenter else { return false }
        return await withCheckedContinuation { [weak self] continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                if let error {
                    DispatchQueue.main.async { [weak self] in
                        self?.onDeliveryError?(error.localizedDescription)
                    }
                }
                continuation.resume(returning: granted)
            }
        }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        guard usesSystemCenter else { return .authorized }
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    /// The hold's effect on notifications is decided in the book, nowhere else.
    func holdStarted() {
        book.holdStarted()
    }

    func holdEnded() {
        book.holdEnded()
    }

    /// The token binds a notification action to the app session and cycle that
    /// produced it, so a notification left in Notification Center cannot mutate
    /// a later cycle after the user has already rested or the app relaunched.
    func deliver(sessionID: String, generation: Int, body: String? = nil) {
        book.submitWork(
            sessionID: sessionID,
            generation: generation,
            title: Self.workTitle,
            body: body ?? Self.workBody
        )
    }

    func deliverResume(sessionID: String, generation: Int, opportunityID: String) {
        book.submitResume(
            sessionID: sessionID,
            generation: generation,
            opportunityID: opportunityID,
            title: Self.resumeTitle,
            body: Self.resumeTitle
        )
    }

    func deliverPauseEnded(sessionID: String, generation: Int, opportunityID: String) {
        book.submitPauseEnded(
            sessionID: sessionID,
            generation: generation,
            opportunityID: opportunityID,
            title: PauseEndedCopy.title,
            body: PauseEndedCopy.body
        )
    }

    static func decodeAction(
        actionIdentifier: String,
        categoryIdentifier: String,
        userInfo: [AnyHashable: Any]
    ) -> Action? {
        if actionIdentifier == UNNotificationDefaultActionIdentifier
            || actionIdentifier == UNNotificationDismissActionIdentifier {
            return nil
        }
        switch actionIdentifier {
        case restActionIdentifier:
            guard categoryIdentifier == Self.categoryIdentifier,
                  let identity = strictIdentity(userInfo) else { return nil }
            return .rest(sessionID: identity.sessionID, generation: identity.generation)
        case snoozeActionIdentifier:
            guard categoryIdentifier == Self.categoryIdentifier,
                  let identity = strictIdentity(userInfo) else { return nil }
            return .snooze(
                sessionID: identity.sessionID,
                generation: identity.generation,
                minutes: legacySnoozeMinutes
            )
        case snooze5ActionIdentifier:
            guard categoryIdentifier == Self.categoryIdentifier,
                  let identity = strictIdentity(userInfo) else { return nil }
            return .snooze(
                sessionID: identity.sessionID,
                generation: identity.generation,
                minutes: defaultSnoozeMinutes
            )
        case startNextCycleActionIdentifier:
            guard categoryIdentifier == resumeCategoryIdentifier else { return nil }
            guard let identity = promptIdentity(userInfo) else { return nil }
            return .resume(
                sessionID: identity.sessionID,
                generation: identity.generation,
                opportunityID: identity.opportunityID
            )
        case pauseEndedContinueActionIdentifier:
            guard categoryIdentifier == pauseEndedCategoryIdentifier,
                  let identity = promptIdentity(userInfo) else { return nil }
            return .pauseEndedContinue(
                sessionID: identity.sessionID,
                generation: identity.generation,
                opportunityID: identity.opportunityID
            )
        case pauseEndedStayActionIdentifier:
            guard categoryIdentifier == pauseEndedCategoryIdentifier,
                  let identity = promptIdentity(userInfo) else { return nil }
            return .pauseEndedStay(
                sessionID: identity.sessionID,
                generation: identity.generation,
                opportunityID: identity.opportunityID
            )
        default:
            return nil
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let category = NotificationSubmission.Category(rawValue: notification.request.content.categoryIdentifier)
        if let category, !book.willPresent(category: category) {
            return []
        }
        return [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        guard let action = Self.decodeAction(
            actionIdentifier: response.actionIdentifier,
            categoryIdentifier: content.categoryIdentifier,
            userInfo: content.userInfo
        ) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onAction?(action)
        }
    }

    private static func strictIdentity(
        _ userInfo: [AnyHashable: Any]
    ) -> (sessionID: String, generation: Int)? {
        guard let sessionID = nonEmptyString(userInfo[sessionKey]),
              let generation = strictGeneration(userInfo[generationKey]) else {
            return nil
        }
        return (sessionID, generation)
    }

    private static func promptIdentity(
        _ userInfo: [AnyHashable: Any]
    ) -> (sessionID: String, generation: Int, opportunityID: String)? {
        guard let sessionID = nonEmptyString(userInfo[sessionKey]),
              let generation = strictGeneration(userInfo[generationKey]),
              let opportunityID = nonEmptyString(userInfo[opportunityKey]) else {
            return nil
        }
        return (sessionID, generation, opportunityID)
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return string
    }

    private static func strictGeneration(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        switch String(cString: number.objCType) {
        case "C", "S", "I", "L", "Q":
            let unsigned = number.uint64Value
            guard unsigned <= UInt64(Int.max) else { return nil }
            return Int(unsigned)
        case "c", "s", "i", "l", "q":
            return number.intValue
        default:
            return nil
        }
    }
}
