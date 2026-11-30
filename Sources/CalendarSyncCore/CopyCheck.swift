import Foundation

/// One copy the app asks the user about, because it cannot tell whether Exchange has it as it stands
/// on this Mac; see `SyncState.copiesInDoubt`. The list in Settings and the notification use the
/// same words.
public struct CopyCheck: Identifiable, Hashable, Sendable {
    /// The pair it belongs to: `SyncCoordinator.mainPairId` or the id of a linked calendar.
    public var pairId: String
    /// The key of the copy's original in the pair's records.
    public var key: String
    /// Why the app asks.
    public var doubt: CopyDoubt
    /// The title of the original, as the app last saw it.
    public var title: String
    /// The title the copy carries in its calendar, which the settings may make a different one.
    public var copyTitle: String
    /// The start of the original, as the app last saw it.
    public var start: Date
    /// Its whole time, all day or with both ends. Nil for a pair recorded by an earlier build.
    public var time: EventTime?
    /// The calendar the copy is in, as it reads in the middle of a sentence.
    public var copyCalendar: String

    public var id: String { "\(pairId)/copy/\(key)" }

    public init(pairId: String, key: String, doubt: CopyDoubt = .noId, title: String, copyTitle: String? = nil, start: Date, time: EventTime? = nil, copyCalendar: String) {
        self.pairId = pairId
        self.key = key
        self.doubt = doubt
        self.title = title
        self.copyTitle = copyTitle ?? (title.isEmpty ? "(No title)" : title)
        self.start = start
        self.time = time
        self.copyCalendar = copyCalendar
    }

    public var shownTitle: String { title.isEmpty ? "(No title)" : title }

    /// Day and time of the event, which is what the user looks for in Outlook. A wrong day here
    /// would send them to the wrong place, and "not there" is the answer that makes a second copy.
    public func when(timeZone: TimeZone = .current) -> String {
        if let time { return DeletionCheck.when(time, timeZone: timeZone) }
        // A pair from an earlier build knows the start only, and an all-day event starts at
        // midnight UTC there. A start at that moment is read as all day, and the other reading
        // is named with it.
        let day = Date.FormatStyle(timeZone: timeZone).weekday(.abbreviated).day().month(.abbreviated)
        let clock = Date.FormatStyle(timeZone: timeZone).hour().minute()
        let timed = start.formatted(day) + ", " + start.formatted(clock)
        guard start.timeIntervalSince1970.truncatingRemainder(dividingBy: 86400) == 0 else { return timed }
        let utc = Date.FormatStyle(timeZone: TimeZone(identifier: "UTC")!).weekday(.abbreviated).day().month(.abbreviated)
        return start.formatted(utc) + ", all day (or " + timed + ")"
    }

    /// What the app knows, and where the user can find out more.
    public var explanation: String {
        let what: String
        switch doubt {
        case .noId:
            what = "Exchange has not confirmed this copy in \(copyCalendar). It may be there all the same. Look at that day in Outlook."
        case .change:
            what = "The app could not confirm that Exchange has this copy in \(copyCalendar) as it stands here. Look at that day in Outlook: it should be there at this time."
        }
        let titled = copyTitle == shownTitle ? "" : " There it is titled \"\(copyTitle)\"."
        return what + titled + " Apple Calendar on this Mac shows the copy either way."
    }

    /// An answer as its button reads.
    public static func label(for answer: CopyAnswer) -> String {
        switch answer {
        case .isThere: return "It Is in Outlook"
        case .makeAgain: return "Not in Outlook, Make It Again"
        }
    }

    /// What an answer leads to, for the log.
    public static func consequence(of answer: CopyAnswer) -> String {
        switch answer {
        case .isThere: return "it is in Outlook, so nothing is done"
        case .makeAgain: return "it is not in Outlook, so the next sync makes it again"
        }
    }
}
