import Foundation
import EventKit
import CalendarSyncCore

enum EventKitMappingTests {
    static let all: [TestCase] = [
        TestCase(name: "apple calendar: tag round trip in notes", body: tagRoundTrip),
        TestCase(name: "apple calendar: a copy's marker says which pair made it", body: namespacedMarker),
        TestCase(name: "config: older settings switch to two-way, newer ones are kept", body: configMigration),
        TestCase(name: "config: linked calendars", body: linkedCalendarConfig),
        TestCase(name: "apple calendar: notes without a tag stay as they are", body: plainNotes),
        TestCase(name: "apple calendar: occurrence ids", body: occurrenceIds),
        TestCase(name: "apple calendar: all-day dates", body: allDay),
        TestCase(name: "apple calendar: free/busy limited to what the account supports", body: availability),
    ]

    static func tagRoundTrip() async throws {
        let tag = SyncTag(originSide: .a, originId: "C3D5:0400000082|1793862000")
        let notes = EventKitMapping.composeNotes(description: "Line one\nLine two", tag: tag)!
        expect(notes.hasPrefix("Line one\nLine two\n\n[CalendarSync:a:"), notes)

        let parsed = EventKitMapping.parseNotes(notes)
        expectEqual(parsed.description, "Line one\nLine two")
        expectEqual(parsed.tag?.originSide, .a)
        expectEqual(parsed.tag?.linkKey, tag.linkKey, "a stored tag links to the same origin as the full id")

        // Only a tag.
        let onlyTag = EventKitMapping.composeNotes(description: nil, tag: tag)!
        expectEqual(EventKitMapping.parseNotes(onlyTag).description, nil)
        expectEqual(EventKitMapping.parseNotes(onlyTag).tag?.linkKey, tag.linkKey)

        // A server may reflow the text around the tag.
        let reflowed = "  Line one\r\n\r\n\r\nLine two  \r\n" + EventKitMapping.marker(for: tag) + "\r\n"
        expectEqual(EventKitMapping.parseNotes(reflowed).description, "Line one\n\nLine two")
        expectEqual(EventKitMapping.parseNotes(reflowed).tag?.linkKey, tag.linkKey)

        // The stored key is short enough not to clutter the notes.
        expectEqual(EventKitMapping.marker(for: tag).count, "[CalendarSync:a:]".count + 16)
    }

    static func namespacedMarker() async throws {
        let tag = SyncTag(originSide: .b, originId: "family-event", namespace: "family")
        let notes = EventKitMapping.composeNotes(description: "Bring the belt", tag: tag)!
        expect(notes.contains("[CalendarSync:family:b:"), notes)
        let parsed = EventKitMapping.parseNotes(notes)
        expectEqual(parsed.description, "Bring the belt")
        expectEqual(parsed.tag?.namespace, "family")
        expectEqual(parsed.tag?.originSide, .b)
        expectEqual(parsed.tag?.linkKey, tag.linkKey)

        // The main pair's markers read as before.
        let main = EventKitMapping.parseNotes("[CalendarSync:a:0123456789abcdef]")
        expectEqual(main.tag?.originSide, .a)
        expectEqual(main.tag?.namespace, nil)
        expectEqual(main.tag?.linkKey, "0123456789abcdef")
    }

    static func configMigration() async throws {
        var old = AppConfig()
        old.sync.aToB.allowEditsOnCopy = false
        old.sync.bToA.allowEditsOnCopy = false
        old.google.appleCalendarId = "google"
        var json = try JSONSerialization.jsonObject(with: JSONEncoder.sync.encode(old)) as! [String: Any]
        json.removeValue(forKey: "syncDefaultsVersion")
        json.removeValue(forKey: "linked")
        let migrated = try JSONDecoder.sync.decode(AppConfig.self, from: JSONSerialization.data(withJSONObject: json))
        expect(migrated.sync.aToB.allowEditsOnCopy && migrated.sync.bToA.allowEditsOnCopy)
        expectEqual(migrated.google.appleCalendarId, "google")
        expect(migrated.linked.isEmpty)
        expectEqual(migrated.syncDefaultsVersion, AppConfig.currentSyncDefaultsVersion)

        // A choice made under the current defaults stays, and so do the linked calendars.
        var current = AppConfig()
        current.sync.bToA.allowEditsOnCopy = false
        var family = LinkedCalendar(id: "family", appleCalendarId: "f", appleCalendarName: "Family", toWork: DirectionOptions(), fromWork: DirectionOptions())
        family.fromWork.enabled = false
        family.confirmed = true
        current.linked = [family]
        let reread = try JSONDecoder.sync.decode(AppConfig.self, from: JSONEncoder.sync.encode(current))
        expect(!reread.sync.bToA.allowEditsOnCopy)
        expectEqual(reread.linked, current.linked)

        let fresh = SyncOptions.recommended
        expect(fresh.aToB.allowEditsOnCopy && fresh.bToA.allowEditsOnCopy)
        expectEqual(fresh.bToA.titleMode, .fixed("Busy"))
        expectEqual(fresh.originDeletionPolicy, .ask)
        expectEqual(fresh.copyDeletionPolicy, .ask)

        // A linked calendar's pair has directions of its own and shares everything else.
        let pair = fresh.forLinkedCalendar(toWork: family.effectiveToWork, fromWork: family.effectiveFromWork)
        expect(!pair.aToB.enabled && pair.bToA.enabled && pair.bToA.allowEditsOnCopy)
        expectEqual(pair.bToA.titleMode, .verbatim)
        expectEqual(pair.window, fresh.window)
        expectEqual(pair.copyDeletionPolicy, fresh.copyDeletionPolicy)
    }

    static func linkedCalendarConfig() async throws {
        // Ids are lowercase letters only, because they become part of the marker in a copy's notes.
        expectEqual(LinkedCalendar.makeId(for: "Family", taken: []), "family")
        expectEqual(LinkedCalendar.makeId(for: "DW - CEM 2026", taken: []), "dwcem")
        expectEqual(LinkedCalendar.makeId(for: "Österreich", taken: []), "sterreich")
        expectEqual(LinkedCalendar.makeId(for: "2026", taken: []), "calendar")
        expectEqual(LinkedCalendar.makeId(for: "Family", taken: ["family", "main"]), "familyx")
        let tag = SyncTag(originSide: .b, originId: "event", namespace: LinkedCalendar.makeId(for: "DW - CEM 2026", taken: []))
        expectEqual(EventKitMapping.parseNotes(EventKitMapping.marker(for: tag)).tag?.namespace, "dwcem")

        // Nothing can be written to a read-only calendar, whatever its settings say.
        var holidays = LinkedCalendar(id: "holidays", appleCalendarId: "h", appleCalendarName: "Holidays", readOnly: true,
                                      toWork: DirectionOptions(), fromWork: DirectionOptions())
        expect(!holidays.effectiveFromWork.enabled)
        expect(!holidays.effectiveToWork.allowEditsOnCopy)
        expect(holidays.isActive)
        holidays.toWork.enabled = false
        expect(!holidays.isActive)

        // An entry written by hand may leave out everything but the calendar.
        let minimal = try JSONDecoder.sync.decode(LinkedCalendar.self, from: Data(#"{"id":"x","appleCalendarId":"c"}"#.utf8))
        expect(minimal.toWork.enabled && !minimal.fromWork.enabled && !minimal.confirmed && !minimal.readOnly)
    }

    static func plainNotes() async throws {
        expectEqual(EventKitMapping.parseNotes(nil).description, nil)
        expect(EventKitMapping.parseNotes(nil).tag == nil)
        expect(EventKitMapping.parseNotes("[CalendarSync:x:notavalidtag]").tag == nil)
        expectEqual(EventKitMapping.parseNotes("Bring the [CalendarSync] report").description, "Bring the [CalendarSync] report")
        expectEqual(EventKitMapping.composeNotes(description: nil, tag: nil), nil)
        expectEqual(EventKitMapping.composeNotes(description: "  ", tag: nil), nil)
    }

    static func occurrenceIds() async throws {
        let date = Date(timeIntervalSince1970: 1_793_862_000)
        let id = EventKitMapping.eventId(identifier: "UUID:040000", occurrence: date)
        expectEqual(id, "UUID:040000|1793862000")
        let parsed = EventKitMapping.parseEventId(id)
        expectEqual(parsed.identifier, "UUID:040000")
        expectEqual(parsed.occurrence, date)

        let single = EventKitMapping.parseEventId("UUID:abc@google.com")
        expectEqual(single.identifier, "UUID:abc@google.com")
        expect(single.occurrence == nil)
        expectEqual(EventKitMapping.eventId(identifier: "X", occurrence: nil), "X")
    }

    static func allDay() async throws {
        let vienna = TimeZone(identifier: "Europe/Vienna")!
        // A two-day event across the switch to winter time. EventKit reports the last second of the last day.
        let start = ISO8601.parse("2026-10-24T00:00:00", defaultTimeZone: vienna)!
        let end = ISO8601.parse("2026-10-25T23:59:59", defaultTimeZone: vienna)!
        let range = EventKitMapping.allDayRange(start: start, end: end, timeZone: vienna)
        expectEqual(range.start.description, "2026-10-24")
        expectEqual(range.endExclusive.description, "2026-10-26")

        let dates = EventKitMapping.allDayDates(start: range.start, endExclusive: range.endExclusive, timeZone: vienna)
        expectEqual(ISO8601.localString(dates.start, in: vienna), "2026-10-24T00:00:00")
        expectEqual(ISO8601.localString(dates.end, in: vienna), "2026-10-25T00:00:00")

        // A one-day event must stay one day.
        let oneDay = EventKitMapping.allDayRange(start: start, end: start, timeZone: vienna)
        expectEqual(oneDay.endExclusive.description, "2026-10-25")
        let oneDayDates = EventKitMapping.allDayDates(start: oneDay.start, endExclusive: oneDay.endExclusive, timeZone: vienna)
        expectEqual(oneDayDates.start, oneDayDates.end)
    }

    static func availability() async throws {
        let exchange: EKCalendarEventAvailabilityMask = [.busy, .free, .tentative, .unavailable]
        let google: EKCalendarEventAvailabilityMask = [.busy, .free]
        let none: EKCalendarEventAvailabilityMask = []

        expectEqual(EventKitMapping.normalized(.tentative, mask: exchange), .tentative)
        expectEqual(EventKitMapping.normalized(.outOfOffice, mask: exchange), .outOfOffice)
        expectEqual(EventKitMapping.normalized(.tentative, mask: google), .busy)
        expectEqual(EventKitMapping.normalized(.outOfOffice, mask: google), .busy)
        expectEqual(EventKitMapping.normalized(.free, mask: google), .free)
        expectEqual(EventKitMapping.normalized(.workingElsewhere, mask: exchange), .busy)
        expectEqual(EventKitMapping.normalized(.free, mask: none), .busy)

        expectEqual(EventKitMapping.ekAvailability(.outOfOffice, mask: exchange), .unavailable)
        expectEqual(EventKitMapping.ekAvailability(.tentative, mask: google), .busy)
        expect(EventKitMapping.ekAvailability(.busy, mask: none) == nil)
    }
}
