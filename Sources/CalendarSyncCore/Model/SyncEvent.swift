import Foundation

/// When an event takes place. All-day events are date ranges with an exclusive end
/// (both Google and Microsoft Graph use that convention). Timed events are absolute
/// instants plus the IANA time zone they were authored in (used for display/writes only).
public enum EventTime: Hashable, Sendable, Codable {
    case allDay(start: CalendarDay, endExclusive: CalendarDay)
    case timed(start: Date, end: Date, timeZone: String?)

    public var isAllDay: Bool {
        if case .allDay = self { return true }
        return false
    }

    /// Start instant. For all-day events this is midnight UTC of the start day, which is
    /// only used for ordering and window checks.
    public var startInstant: Date {
        switch self {
        case .allDay(let s, _): return s.startDate(in: TimeZone(identifier: "UTC")!)
        case .timed(let s, _, _): return s
        }
    }

    public var endInstant: Date {
        switch self {
        case .allDay(_, let e): return e.startDate(in: TimeZone(identifier: "UTC")!)
        case .timed(_, let e, _): return e
        }
    }

    /// Canonical text used for fingerprints and logs.
    public var canonical: String {
        switch self {
        case .allDay(let s, let e): return "allday:\(s)/\(e)"
        case .timed(let s, let e, _): return "timed:\(ISO8601.string(s))/\(ISO8601.string(e))"
        }
    }
}

public enum Availability: String, Codable, Sendable, Hashable, CaseIterable {
    case free, tentative, busy, outOfOffice, workingElsewhere
}

public enum Sensitivity: String, Codable, Sendable, Hashable, CaseIterable {
    case normal, personal, `private`, confidential

    public var isPrivate: Bool { self == .private || self == .confidential }
}

public enum ResponseStatus: String, Codable, Sendable, Hashable {
    case none, organizer, accepted, tentative, declined, notResponded
}

public struct Attendee: Hashable, Codable, Sendable {
    public var name: String?
    public var email: String?
    public var isOptional: Bool
    public var response: ResponseStatus?

    public init(name: String? = nil, email: String? = nil, isOptional: Bool = false, response: ResponseStatus? = nil) {
        self.name = name
        self.email = email
        self.isOptional = isOptional
        self.response = response
    }

    public var displayText: String {
        switch (name, email) {
        case let (n?, e?) where !n.isEmpty && n.lowercased() != e.lowercased(): return "\(n) <\(e)>"
        case let (n?, _) where !n.isEmpty: return n
        case let (_, e?): return e
        default: return "?"
        }
    }
}

/// Metadata stamped onto every copy this app creates, so a copy can always be
/// told apart from a user-authored event and traced back to its origin even if
/// the local state database is lost.
public struct SyncTag: Hashable, Codable, Sendable {
    public static let currentVersion = 1

    public var originSide: Side
    public var originId: String
    public var originSeriesId: String?
    public var version: Int
    /// Which sync pair made the copy: nil for the main pair, otherwise the id of a linked calendar.
    /// The work calendar belongs to several pairs, and each must treat the others' copies as neither
    /// its own events nor its own copies.
    public var namespace: String?

    public init(originSide: Side, originId: String, originSeriesId: String? = nil, version: Int = SyncTag.currentVersion, namespace: String? = nil) {
        self.originSide = originSide
        self.originId = originId
        self.originSeriesId = originSeriesId
        self.version = version
        self.namespace = namespace
    }

    /// Marks an `originId` that holds only the link key of the real id. Tags stored in visible
    /// text (Apple Calendar has no hidden metadata) use the short key to stay unobtrusive.
    public static let hashedPrefix = "key:"

    /// Short, stable value that connects a copy to its origin whichever form the tag has.
    public static func linkKey(forOriginId id: String) -> String {
        String(Fingerprint.sha256("calsync-link|" + id).prefix(16))
    }

    public var linkKey: String {
        originId.hasPrefix(SyncTag.hashedPrefix)
            ? String(originId.dropFirst(SyncTag.hashedPrefix.count))
            : SyncTag.linkKey(forOriginId: originId)
    }
}

/// Provider-independent representation of a single calendar entry. Recurring series
/// are always expanded into their individual instances by the providers, so an
/// instance of a weekly meeting is one `SyncEvent` with `seriesMasterId` set.
public struct SyncEvent: Hashable, Sendable {
    public var id: String?
    public var iCalUID: String?
    public var title: String
    /// Plain text. Providers convert HTML bodies to text on read.
    public var description: String?
    public var location: String?
    public var time: EventTime
    public var availability: Availability
    public var sensitivity: Sensitivity
    public var isCancelled: Bool
    public var isOrganizer: Bool
    public var organizer: Attendee?
    public var attendees: [Attendee]
    public var myResponse: ResponseStatus?
    /// Minutes before start for each reminder; empty means no reminder.
    public var reminderMinutes: [Int]
    public var seriesMasterId: String?
    public var originalStart: Date?
    public var lastModified: Date?
    public var created: Date?
    public var etag: String?
    public var webLink: String?
    public var onlineMeetingURL: String?
    public var categories: [String]
    public var syncTag: SyncTag?

    public init(
        id: String? = nil,
        iCalUID: String? = nil,
        title: String,
        description: String? = nil,
        location: String? = nil,
        time: EventTime,
        availability: Availability = .busy,
        sensitivity: Sensitivity = .normal,
        isCancelled: Bool = false,
        isOrganizer: Bool = true,
        organizer: Attendee? = nil,
        attendees: [Attendee] = [],
        myResponse: ResponseStatus? = nil,
        reminderMinutes: [Int] = [],
        seriesMasterId: String? = nil,
        originalStart: Date? = nil,
        lastModified: Date? = nil,
        created: Date? = nil,
        etag: String? = nil,
        webLink: String? = nil,
        onlineMeetingURL: String? = nil,
        categories: [String] = [],
        syncTag: SyncTag? = nil
    ) {
        self.id = id
        self.iCalUID = iCalUID
        self.title = title
        self.description = description
        self.location = location
        self.time = time
        self.availability = availability
        self.sensitivity = sensitivity
        self.isCancelled = isCancelled
        self.isOrganizer = isOrganizer
        self.organizer = organizer
        self.attendees = attendees
        self.myResponse = myResponse
        self.reminderMinutes = reminderMinutes
        self.seriesMasterId = seriesMasterId
        self.originalStart = originalStart
        self.lastModified = lastModified
        self.created = created
        self.etag = etag
        self.webLink = webLink
        self.onlineMeetingURL = onlineMeetingURL
        self.categories = categories
        self.syncTag = syncTag
    }

    public var isRecurringInstance: Bool { seriesMasterId != nil }
    public var isCopy: Bool { syncTag != nil }

    /// Short one-line description for logs.
    public var summaryLine: String {
        let when: String
        switch time {
        case .allDay(let s, _): when = s.description
        case .timed(let s, _, _): when = ISO8601.string(s)
        }
        return "\"\(title)\" @ \(when)" + (id.map { " [\($0.prefix(24))…]" } ?? "")
    }
}
