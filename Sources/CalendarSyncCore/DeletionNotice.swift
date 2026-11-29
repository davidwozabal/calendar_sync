import Foundation

// What a waiting deletion says to the user. The list in Settings and the notification use the same
// words, so that an answer means the same thing wherever it is given.
extension DeletionCheck {
    /// The event that is still there is a copy, because its original is the one that went.
    public var remainingIsCopy: Bool { entry.kind == .originalGone }

    public var shownTitle: String { entry.title.isEmpty ? "(No title)" : entry.title }

    /// What happened, and what is still there.
    public var explanation: String {
        if !entry.paired {
            return "This copy in \(remainingCalendar) has no original in \(deletedCalendar) any more."
        }
        if remainingIsCopy {
            return "The original in \(deletedCalendar) was deleted. Its copy in \(remainingCalendar) is still there."
        }
        return "The copy in \(deletedCalendar) was deleted. The original in \(remainingCalendar) is still there."
            + (entry.repeats ? " It repeats, and deleting removes this date only." : "")
    }

    /// An answer as its button reads. It always names the event that would be deleted or kept.
    public func label(for decision: DeletionDecision) -> String {
        switch decision {
        case .delete: return remainingIsCopy ? "Delete the Copy" : "Delete the Original"
        case .keep: return remainingIsCopy ? "Keep the Copy" : "Keep the Original"
        }
    }

    /// Day and time of an event, as the waiting deletions show them.
    public static func when(_ time: EventTime, timeZone: TimeZone = .current) -> String {
        let day = Date.FormatStyle(timeZone: timeZone).weekday(.abbreviated).day().month(.abbreviated)
        let clock = Date.FormatStyle(timeZone: timeZone).hour().minute()
        switch time {
        case .allDay(let start, _):
            return start.startDate(in: timeZone).formatted(day) + ", all day"
        case .timed(let start, let end, _):
            return start.formatted(day) + ", " + start.formatted(clock) + " – " + end.formatted(clock)
        }
    }
}

/// One waiting deletion as a notification: what it says, and what it was shown for.
public struct DeletionNotice: Hashable, Sendable {
    /// The question's id. It is the notification's id too, so a newer notice replaces an older one
    /// for the same question instead of standing next to it.
    public var id: String
    public var kind: PendingDeletion.Kind
    public var title: String
    public var subtitle: String
    public var body: String
    public var deleteLabel: String
    public var keepLabel: String
    /// Names the question exactly as this notice shows it: which event, its title and time, and when
    /// the deletion was first seen. An answer counts only while the question still reads like that.
    public var stamp: String

    public init(_ check: DeletionCheck, timeZone: TimeZone = .current) {
        id = check.id
        kind = check.entry.kind
        title = check.shownTitle
        subtitle = DeletionCheck.when(check.entry.time, timeZone: timeZone)
        body = check.explanation
        deleteLabel = check.label(for: .delete)
        keepLabel = check.label(for: .keep)
        stamp = Self.stamp(of: check)
    }

    public static func stamp(of check: DeletionCheck) -> String {
        let e = check.entry
        return Fingerprint.sha256([
            check.id, e.kind.rawValue, e.copyId, e.title, e.time.canonical, e.repeats ? "repeats" : "once",
            check.remainingCalendar, check.deletedCalendar,
            ISO8601.string(e.detectedAt),
        ].joined(separator: "\n"))
    }

    /// Whether an answer given on a notice with `stamp` still applies to `check`. It does not when
    /// the event was renamed or moved since, or when the question is a new one for the same event.
    public static func answer(stampedWith stamp: String?, appliesTo check: DeletionCheck) -> Bool {
        stamp != nil && stamp == Self.stamp(of: check)
    }
}

/// Remembers which questions have been shown as notifications, so that each one is shown once and
/// taken away when its question ends. One question always gets one notice of its own: they are
/// never combined, however many wait.
public struct DeletionNoticeBoard: Sendable {
    public struct Change: Equatable, Sendable {
        /// Notices to show now, earliest event first.
        public var post: [DeletionNotice] = []
        /// Ids of notices to take away, because their question was answered or no longer stands.
        public var withdraw: [String] = []

        public init(post: [DeletionNotice] = [], withdraw: [String] = []) {
            self.post = post
            self.withdraw = withdraw
        }

        public var isEmpty: Bool { post.isEmpty && withdraw.isEmpty }
    }

    /// The stamp of the notice last shown, by question id.
    public private(set) var shown: [String: String] = [:]

    public init() {}

    /// Brings the board in line with the questions that are open now. `showing` is false when
    /// notices are switched off or the system does not allow them; everything shown then goes, and
    /// every open question is shown again once `showing` is true.
    public mutating func update(with checks: [DeletionCheck], showing: Bool, timeZone: TimeZone = .current) -> Change {
        var change = Change()
        let open = showing ? checks : []
        let openIds = Set(open.map(\.id))
        change.withdraw = shown.keys.filter { !openIds.contains($0) }.sorted()
        for id in change.withdraw { shown.removeValue(forKey: id) }
        for check in open {
            let notice = DeletionNotice(check, timeZone: timeZone)
            // Shown already, and it still reads the same.
            if shown[notice.id] == notice.stamp { continue }
            shown[notice.id] = notice.stamp
            change.post.append(notice)
        }
        return change
    }

    /// Forgets that a notice was shown, so that its question is shown again at the next update. For
    /// a notice the system did not accept.
    public mutating func forget(_ id: String) {
        shown.removeValue(forKey: id)
    }
}
