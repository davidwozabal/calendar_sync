import Foundation
import EventKit

/// Pure conversions used by the Apple Calendar connection. EventKit offers no hidden metadata on
/// events, so a copy's tag is a short line at the end of its notes.
public enum EventKitMapping {
    private static let markerPattern = "\\[CalendarSync:(?:([a-z]+):)?([ab]):([0-9a-f]{16})\\]"

    public static func marker(for tag: SyncTag) -> String {
        let pair = tag.namespace.map { $0 + ":" } ?? ""
        return "[CalendarSync:\(pair)\(tag.originSide.rawValue):\(tag.linkKey)]"
    }

    /// Splits stored notes into what the user wrote and the tag.
    public static func parseNotes(_ notes: String?) -> (description: String?, tag: SyncTag?) {
        guard let notes else { return (nil, nil) }
        var text = notes
        var tag: SyncTag?
        if let re = try? NSRegularExpression(pattern: markerPattern) {
            let matches = re.matches(in: text, range: NSRange(text.startIndex..., in: text))
            if let last = matches.last,
               let sideRange = Range(last.range(at: 2), in: text), let side = Side(rawValue: String(text[sideRange])),
               let keyRange = Range(last.range(at: 3), in: text) {
                let namespace = Range(last.range(at: 1), in: text).map { String(text[$0]) }
                tag = SyncTag(originSide: side, originId: SyncTag.hashedPrefix + String(text[keyRange]), namespace: namespace)
            }
            for match in matches.reversed() {
                if let range = Range(match.range, in: text) { text.removeSubrange(range) }
            }
        }
        let description = HTMLText.normalizeWhitespace(text)
        return (description.isEmpty ? nil : description, tag)
    }

    public static func composeNotes(description: String?, tag: SyncTag?) -> String? {
        let body = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (body?.isEmpty == false ? body : nil, tag) {
        case (nil, nil): return nil
        case (let b?, nil): return b
        case (nil, let t?): return marker(for: t)
        case (let b?, let t?): return b + "\n\n" + marker(for: t)
        }
    }

    // MARK: Ids

    /// All occurrences of a series share one `eventIdentifier`. The occurrence date tells them
    /// apart, and it stays the same when a single occurrence is moved.
    public static func eventId(identifier: String, occurrence: Date?) -> String {
        guard let occurrence else { return identifier }
        return "\(identifier)|\(Int(occurrence.timeIntervalSince1970))"
    }

    public static func parseEventId(_ id: String) -> (identifier: String, occurrence: Date?) {
        guard let bar = id.lastIndex(of: "|"), let seconds = TimeInterval(id[id.index(after: bar)...]) else { return (id, nil) }
        return (String(id[..<bar]), Date(timeIntervalSince1970: seconds))
    }

    // MARK: All-day events

    /// EventKit ends an all-day event at the last second of its last day; `EventTime` uses an exclusive end date.
    public static func allDayRange(start: Date, end: Date, timeZone: TimeZone) -> (start: CalendarDay, endExclusive: CalendarDay) {
        let first = CalendarDay(date: start, in: timeZone)
        let last = CalendarDay(date: end, in: timeZone)
        return (first, (last > first ? last : first).adding(days: 1))
    }

    public static func allDayDates(start: CalendarDay, endExclusive: CalendarDay, timeZone: TimeZone) -> (start: Date, end: Date) {
        let last = endExclusive > start ? endExclusive.adding(days: -1) : start
        return (start.startDate(in: timeZone), last.startDate(in: timeZone))
    }

    // MARK: Free/busy

    /// The closest status the calendar can store. A status it cannot store reads back as busy.
    public static func normalized(_ availability: Availability, mask: EKCalendarEventAvailabilityMask) -> Availability {
        switch availability {
        case .free: return mask.contains(.free) ? .free : .busy
        case .tentative: return mask.contains(.tentative) ? .tentative : .busy
        case .outOfOffice: return mask.contains(.unavailable) ? .outOfOffice : .busy
        case .busy, .workingElsewhere: return .busy
        }
    }

    public static func ekAvailability(_ availability: Availability, mask: EKCalendarEventAvailabilityMask) -> EKEventAvailability? {
        guard !mask.isEmpty else { return nil }
        switch normalized(availability, mask: mask) {
        case .free: return .free
        case .tentative: return .tentative
        case .outOfOffice: return .unavailable
        case .busy, .workingElsewhere: return mask.contains(.busy) ? .busy : nil
        }
    }

    public static func availability(from event: EKEvent) -> Availability {
        switch event.availability {
        case .free: return .free
        case .tentative: return .tentative
        case .unavailable: return .outOfOffice
        case .busy: return event.status == .tentative ? .tentative : .busy
        case .notSupported: return event.status == .tentative ? .tentative : .busy
        @unknown default: return .busy
        }
    }

    // MARK: Participants

    static func response(from status: EKParticipantStatus) -> ResponseStatus? {
        switch status {
        case .accepted: return .accepted
        case .declined: return .declined
        case .tentative: return .tentative
        case .pending: return .notResponded
        default: return nil
        }
    }

    static func attendee(from p: EKParticipant) -> Attendee {
        var email: String?
        if p.url.scheme?.lowercased() == "mailto" {
            email = String(p.url.absoluteString.dropFirst("mailto:".count)).removingPercentEncoding
        }
        return Attendee(name: p.name, email: email, isOptional: p.participantRole == .optional, response: response(from: p.participantStatus))
    }
}
