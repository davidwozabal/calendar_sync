import Foundation
import EventKit

/// `CalendarProvider` for a calendar that Apple Calendar already syncs. It needs no developer
/// registration of its own, because macOS holds the account and talks to the server.
///
/// Consequences of going through EventKit: series arrive expanded into occurrences, writes land
/// locally first and reach the server shortly after, ids can change when the server accepts an
/// event, and the tag has to live in the visible notes. The engine is built to cope with all of it.
public final class EventKitCalendarProvider: CalendarProvider, @unchecked Sendable {
    public let side: Side
    public let displayName: String
    private let store: EventKitStore
    private let calendarId: String
    private let logger: SyncLogger?
    private let lock = NSLock()
    private var availabilityMask: EKCalendarEventAvailabilityMask = [.busy, .free, .tentative, .unavailable]

    public init(store: EventKitStore, calendarId: String, side: Side, displayName: String, logger: SyncLogger? = nil) {
        self.store = store
        self.calendarId = calendarId
        self.side = side
        self.displayName = displayName
        self.logger = logger
    }

    private func calendar(in s: EKEventStore) throws -> EKCalendar {
        guard EventKitStore.access == .granted else {
            throw ProviderError.notAuthenticated("CalendarSync may not access Apple Calendar. Allow it under System Settings, Privacy & Security, Calendars.")
        }
        guard let c = s.calendar(withIdentifier: calendarId) else {
            throw ProviderError.invalidResponse("The calendar selected for \(displayName) no longer exists in Apple Calendar. Check its account under System Settings, Internet Accounts.")
        }
        return c
    }

    // MARK: - CalendarProvider

    public func listEvents(in window: DateInterval) async throws -> [SyncEvent] {
        let (events, mask) = try await store.perform { s -> ([SyncEvent], UInt) in
            s.reset()
            s.refreshSourcesIfNecessary()
            let cal = try self.calendar(in: s)
            let predicate = s.predicateForEvents(withStart: window.start, end: window.end, calendars: [cal])
            let mapped = s.events(matching: predicate).compactMap(Self.event(from:)).filter { !$0.isCancelled }
            return (mapped, cal.supportedEventAvailabilities.rawValue)
        }
        lock.lock()
        availabilityMask = EKCalendarEventAvailabilityMask(rawValue: mask)
        lock.unlock()
        return events
    }

    public func relatedEvents(in window: DateInterval) async throws -> [SyncEvent] {
        try await store.perform { s in
            let cal = try self.calendar(in: s)
            let siblings = s.calendars(for: .event).filter {
                $0.calendarIdentifier != cal.calendarIdentifier && $0.source?.sourceIdentifier == cal.source?.sourceIdentifier
            }
            guard !siblings.isEmpty else { return [] }
            let predicate = s.predicateForEvents(withStart: window.start, end: window.end, calendars: siblings)
            return s.events(matching: predicate).compactMap(Self.event(from:)).filter { !$0.isCancelled }
        }
    }

    public func getEvent(id: String) async throws -> SyncEvent? {
        try await store.perform { s in
            _ = try self.calendar(in: s)
            guard let e = self.find(id, in: s), let mapped = Self.event(from: e), !mapped.isCancelled else { return nil }
            return mapped
        }
    }

    public func createEvent(_ event: SyncEvent) async throws -> SyncEvent {
        try await store.perform { s in
            let cal = try self.calendar(in: s)
            let e = EKEvent(eventStore: s)
            e.calendar = cal
            self.apply(event, to: e, fields: Set(CopyField.allCases), calendar: cal, isNew: true)
            try s.save(e, span: .thisEvent, commit: true)
            guard let stored = Self.event(from: e) else { throw ProviderError.invalidResponse("could not read the created event back") }
            if cal.source?.sourceType == .exchange, let identifier = e.eventIdentifier {
                self.noteMarks(ofNewEvent: identifier, atOnce: ServerMarks.line(for: e))
            }
            return stored
        }
    }

    private static let markCounter = MarkCounter()

    private final class MarkCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
    }

    /// Writes into the log what Apple Calendar notes about a new event's standing with Exchange: at
    /// once, and again over the next minute and a half, when macOS should have sent it. This only
    /// observes. It shows whether those notes tell a sent event from an unsent one, which the app
    /// cannot see through the public interface. The later looks go through a connection of their
    /// own, so that they read what macOS holds at that moment and stay out of the sync's way. The
    /// lines hold no title.
    private func noteMarks(ofNewEvent identifier: String, atOnce: String) {
        guard let logger else { return }
        let number = Self.markCounter.next()
        logger.info("Exchange mark \(number), at once: \(atOnce)")
        Task.detached {
            var waited: UInt64 = 0
            for seconds: UInt64 in [3, 10, 30, 90] {
                try? await Task.sleep(nanoseconds: (seconds - waited) * 1_000_000_000)
                waited = seconds
                let line = await EventKitObserver.shared.look { s in s.event(withIdentifier: identifier).map { ServerMarks.line(for: $0) } }
                logger.info("Exchange mark \(number), after \(seconds) s: \(line ?? "not found under its id")")
            }
        }
    }

    public func updateEvent(id: String, with event: SyncEvent, fields: Set<CopyField>) async throws -> SyncEvent {
        try await store.perform { s in
            let cal = try self.calendar(in: s)
            guard let e = self.find(id, in: s) else { throw ProviderError.notFound }
            self.apply(event, to: e, fields: fields, calendar: cal, isNew: false)
            if e.hasChanges { try s.save(e, span: .thisEvent, commit: true) }
            guard let stored = Self.event(from: e) else { throw ProviderError.invalidResponse("could not read the updated event back") }
            return stored
        }
    }

    public func deleteEvent(id: String) async throws {
        try await store.perform { s in
            _ = try self.calendar(in: s)
            if let e = self.find(id, in: s) { try s.remove(e, span: .thisEvent, commit: true) }
        }
    }

    /// EventKit has no public way to set "private", and each account supports its own statuses.
    public func storedForm(of event: SyncEvent) -> SyncEvent {
        lock.lock()
        let mask = availabilityMask
        lock.unlock()
        var e = event
        e.sensitivity = .normal
        e.availability = EventKitMapping.normalized(e.availability, mask: mask)
        return e
    }

    // MARK: - Lookup

    private func find(_ id: String, in s: EKEventStore) -> EKEvent? {
        let (identifier, occurrence) = EventKitMapping.parseEventId(id)
        guard let first = s.event(withIdentifier: identifier), first.calendar?.calendarIdentifier == calendarId else { return nil }
        guard let occurrence else { return first }
        // `event(withIdentifier:)` returns the first occurrence of a series. A moved occurrence can
        // be some way from its original date, so the search range is generous.
        let days: TimeInterval = 40 * 24 * 3600
        let predicate = s.predicateForEvents(withStart: occurrence.addingTimeInterval(-days), end: occurrence.addingTimeInterval(days), calendars: [first.calendar])
        return s.events(matching: predicate).first {
            $0.eventIdentifier == identifier && abs($0.occurrenceDate.timeIntervalSince(occurrence)) < 1
        }
    }

    // MARK: - Reading

    static func event(from e: EKEvent) -> SyncEvent? {
        guard let identifier = e.eventIdentifier, let start = e.startDate, let end = e.endDate else { return nil }
        let isOccurrence = e.hasRecurrenceRules || e.isDetached
        let id = EventKitMapping.eventId(identifier: identifier, occurrence: isOccurrence ? e.occurrenceDate : nil)

        let time: EventTime
        if e.isAllDay {
            let range = EventKitMapping.allDayRange(start: start, end: end, timeZone: .current)
            time = .allDay(start: range.start, endExclusive: range.endExclusive)
        } else {
            time = .timed(start: start, end: max(start, end), timeZone: e.timeZone?.identifier)
        }

        var event = SyncEvent(id: id, title: e.title ?? "", time: time)
        let notes = EventKitMapping.parseNotes(e.notes)
        event.description = notes.description
        event.syncTag = notes.tag
        event.iCalUID = e.calendarItemExternalIdentifier
        event.location = e.location.flatMap { $0.isEmpty ? nil : $0 }
        event.availability = EventKitMapping.availability(from: e)
        event.isCancelled = e.status == .canceled

        let organizerIsMe = e.organizer?.isCurrentUser ?? true
        event.isOrganizer = organizerIsMe
        event.organizer = e.organizer.map(EventKitMapping.attendee(from:))
        let people = (e.attendees ?? []).filter { $0.participantType == .person || $0.participantType == .unknown }
        event.attendees = people.map(EventKitMapping.attendee(from:))
        if let me = (e.attendees ?? []).first(where: { $0.isCurrentUser }) {
            event.myResponse = EventKitMapping.response(from: me.participantStatus)
        }
        if organizerIsMe, event.myResponse == nil { event.myResponse = .organizer }

        event.reminderMinutes = (e.alarms ?? []).compactMap { $0.absoluteDate == nil ? Int((-$0.relativeOffset / 60).rounded()) : nil }.filter { $0 >= 0 }
        if isOccurrence {
            event.seriesMasterId = identifier
            event.originalStart = e.occurrenceDate
        }
        event.lastModified = e.lastModifiedDate
        event.created = e.creationDate
        event.webLink = e.url?.absoluteString
        return event
    }

    // MARK: - Writing

    private func apply(_ source: SyncEvent, to e: EKEvent, fields: Set<CopyField>, calendar: EKCalendar, isNew: Bool) {
        if fields.contains(.title) { e.title = source.title }
        if fields.contains(.location) { e.location = source.location }
        if fields.contains(.time) {
            switch source.time {
            case .allDay(let start, let endExclusive):
                let dates = EventKitMapping.allDayDates(start: start, endExclusive: endExclusive, timeZone: .current)
                e.isAllDay = true
                e.startDate = dates.start
                e.endDate = dates.end
            case .timed(let start, let end, let zone):
                e.isAllDay = false
                if isNew || e.timeZone == nil { e.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current }
                e.startDate = start
                e.endDate = end
            }
        }
        if fields.contains(.availability),
           let availability = EventKitMapping.ekAvailability(source.availability, mask: calendar.supportedEventAvailabilities) {
            e.availability = availability
        }
        if fields.contains(.reminders) {
            e.alarms = source.reminderMinutes.isEmpty ? nil : source.reminderMinutes.map { EKAlarm(relativeOffset: TimeInterval(-60 * $0)) }
        }

        // The notes hold both the description and the tag. Rewriting them is avoided unless one of
        // those changes, because that would replace an original's formatted body with plain text.
        let current = EventKitMapping.parseNotes(e.notes)
        let description = fields.contains(.description) ? source.description : current.description
        let tag = source.syncTag ?? current.tag
        if fields.contains(.description) || tag?.linkKey != current.tag?.linkKey {
            let composed = EventKitMapping.composeNotes(description: description, tag: tag)
            if composed != e.notes { e.notes = composed }
        }
    }
}
