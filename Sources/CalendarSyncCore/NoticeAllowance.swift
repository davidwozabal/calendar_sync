import Foundation

/// What macOS lets the app do with its notifications, as the system's own settings say. The app
/// only reads this. The user sets it under System Settings, Notifications.
///
/// A question the app asks in a notification is lost on the user where macOS shows none, and the
/// app cannot see the screen. So it reads these settings at every start, says in the Sync tab what
/// they come to, and notes them in the log.
public struct NoticeAllowance: Equatable, Sendable {
    public enum Permission: String, Equatable, Sendable {
        /// macOS has not been given an answer to its question whether the app may show them.
        case notAsked
        case denied
        case allowed
    }

    /// How macOS shows a notification of this app on the screen. System Settings calls this the
    /// alert style, and the last two Temporary and Persistent.
    public enum Style: String, Equatable, Sendable {
        /// Not at all.
        case none
        /// For a few seconds.
        case banner
        /// Until the user answers or closes it.
        case alert
    }

    public var permission: Permission
    public var style: Style
    /// Whether macOS keeps the app's notifications in Notification Center.
    public var inCenter: Bool
    public var sound: Bool

    public init(permission: Permission, style: Style = .banner, inCenter: Bool = true, sound: Bool = true) {
        self.permission = permission
        self.style = style
        self.inCenter = inCenter
        self.sound = sound
    }

    /// The lines the app writes into its log about what macOS allows, and about notifications it
    /// hands to macOS, that macOS refuses, or that it takes away again, begin like this after the
    /// time and the level. None of those names an event, so they can be picked out of a log and
    /// passed on. A line about the answer given in a notification names its event and does not
    /// begin like this.
    public static let logPrefix = "Notifications: "

    /// The settings as one line for the log and the reports.
    public var logLine: String {
        switch permission {
        case .notAsked:
            return Self.logPrefix + "macOS has no answer yet to whether CalendarSync may show them, so none is shown"
        case .denied:
            return Self.logPrefix + "macOS does not let CalendarSync show them"
        case .allowed:
            let screen: String
            switch style {
            case .none: screen = "not shown on the screen"
            case .banner: screen = "shown for a few seconds (alert style Temporary)"
            case .alert: screen = "shown until answered (alert style Persistent)"
            }
            return Self.logPrefix + "allowed, \(screen), \(inCenter ? "kept" : "not kept") in Notification Center, sound \(sound ? "on" : "off")"
        }
    }

    /// What the Sync tab says under the switch for notifications, and whether it is a warning.
    public var advice: (text: String, isWarning: Bool) {
        let place = "under System Settings, Notifications, CalendarSync"
        switch permission {
        case .notAsked:
            return ("macOS has no answer yet to whether CalendarSync may show notifications, so none is shown. Show a Test Notification to have macOS ask, or allow them \(place).", true)
        case .denied:
            return ("macOS does not let CalendarSync show notifications. Allow them \(place).", true)
        case .allowed:
            switch style {
            case .none where inCenter:
                return ("macOS shows no notification of CalendarSync on the screen. They only wait in Notification Center. Choose the alert style Temporary or Persistent \(place).", true)
            case .none:
                return ("macOS shows no notification of CalendarSync, on the screen or in Notification Center. Choose the alert style Temporary or Persistent \(place).", true)
            case .banner:
                return ("Each deleted event gets a notification of its own with the same two answers. macOS shows it for a few seconds. With the alert style Persistent \(place) it stays until you answer. Its question stays at the top of this tab either way.", false)
            case .alert:
                return ("Each deleted event gets a notification of its own with the same two answers, and macOS keeps it on the screen until you answer. Its question stays at the top of this tab as well.", false)
            }
        }
    }

    /// What the app says after a test notification.
    ///
    /// - Parameters:
    ///   - refusal: what macOS said if it did not take the notification.
    ///   - listed: whether macOS lists the notification as delivered a moment later.
    public func testResult(refusal: String?, listed: Bool) -> String {
        switch permission {
        case .notAsked:
            return "CalendarSync has asked macOS whether it may show notifications. Answer the question from macOS if it appears, then try again. If none appears, allow them under System Settings, Notifications, CalendarSync."
        case .denied:
            return advice.text
        case .allowed:
            if let refusal { return "macOS did not take the test notification: \(refusal)" }
            if style == .none { return "macOS took the test notification and shows none on the screen. " + (listed ? "It waits in Notification Center. " : "") + "Choose the alert style Temporary or Persistent under System Settings, Notifications, CalendarSync." }
            let hidden = "If you saw none, a Focus is on or the screen is shared"
            if listed { return "macOS took the test notification. \(hidden), and it waits in Notification Center." }
            // Kept in Notification Center by the settings, and not listed there: it was closed
            // within these two seconds, or macOS did not show it at all.
            if inCenter { return "macOS took the test notification and does not list it in Notification Center. If you did not see it or close it yourself, macOS held it back. Look at System Settings, Notifications, CalendarSync, and at Focus." }
            return "macOS took the test notification. \(hidden)."
        }
    }
}

/// The ids of the app's notifications. A question about a deleted event goes by the id of its pair
/// and of the question, `<pair>/<question>`; see `DeletionNotice`. The other notifications begin
/// with a word of their own and a slash, and the app tells them apart by that. So a pair must never
/// be named with one of those words; see `LinkedCalendar.makeId`. A pair's id has the letters a to
/// z only, so the test's id, which has a dot, can never be taken for a question either.
public enum NoticeId {
    /// The note that an answer could not be carried out.
    public static let failurePrefix = "failed/"
    /// A change that may not have reached Exchange.
    public static let doubtfulPrefix = "doubtful/"
    /// A copy Exchange has not confirmed.
    public static let copyPrefix = "copycheck/"
    /// A test notification. Every one gets an id of its own: taking one away and showing another
    /// under the same id at once could lose the new one.
    public static let testPrefix = "calendarsync.test/"
    /// The note that the sync waits for Exchange.
    public static let exchange = "exchange"
    /// The words that no pair's id may be.
    public static let reservedPairIds: Set<String> = ["failed", "doubtful", "copycheck"]
}
