import Foundation
import EventKit

/// Checks that run against the real calendars of this Mac. Reports hold counts, dates and hashes
/// only, never event titles or notes, so they can be shared safely.
public enum EventKitDiagnostics {
    private static func short(_ s: String?) -> String {
        guard let s else { return "nil" }
        return String(Fingerprint.sha256(s).prefix(8))
    }

    private static func sourceType(_ t: EKSourceType) -> String {
        switch t {
        case .local: return "local"
        case .exchange: return "exchange"
        case .calDAV: return "caldav"
        case .mobileMe: return "icloud"
        case .subscribed: return "subscribed"
        case .birthdays: return "birthdays"
        @unknown default: return "other"
        }
    }

    private static func maskText(_ m: EKCalendarEventAvailabilityMask) -> String {
        var names: [String] = []
        if m.contains(.busy) { names.append("busy") }
        if m.contains(.free) { names.append("free") }
        if m.contains(.tentative) { names.append("tentative") }
        if m.contains(.unavailable) { names.append("unavailable") }
        return names.isEmpty ? "none" : names.joined(separator: ",")
    }

    /// Read-only survey of every calendar over the sync window.
    public static func survey(store: EventKitStore, window: DateInterval) async throws -> [String] {
        try await store.perform { s in
            s.reset()
            var lines = ["sources: " + s.sources.map { "\"\($0.title)\"(\(sourceType($0.sourceType)))" }.joined(separator: ", ")]
            let defaultId = s.defaultCalendarForNewEvents?.calendarIdentifier
            for c in s.calendars(for: .event) {
                lines.append("")
                lines.append("calendar id=\(c.calendarIdentifier)")
                lines.append("  account=\"\(c.source?.title ?? "?")\" type=\(c.source.map { sourceType($0.sourceType) } ?? "?") title=\"\(c.title)\" writable=\(c.allowsContentModifications) default=\(c.calendarIdentifier == defaultId) availability=\(maskText(c.supportedEventAvailabilities))")
                let events = s.events(matching: s.predicateForEvents(withStart: window.start, end: window.end, calendars: [c]))
                let ids = Set(events.compactMap(\.eventIdentifier))
                let external = events.compactMap(\.calendarItemExternalIdentifier)
                func count(_ f: (EKEvent) -> Bool) -> Int { events.filter(f).count }
                lines.append("  in window: events=\(events.count) distinctIds=\(ids.count) recurring=\(count { $0.hasRecurrenceRules }) detached=\(count { $0.isDetached }) allDay=\(count { $0.isAllDay }) notes=\(count { $0.notes?.isEmpty == false }) attendees=\(count { !($0.attendees ?? []).isEmpty }) iOrganize=\(count { $0.organizer?.isCurrentUser == true }) noOrganizer=\(count { $0.organizer == nil }) alarms=\(count { !($0.alarms ?? []).isEmpty }) floating=\(count { $0.timeZone == nil && !$0.isAllDay }) cancelled=\(count { $0.status == .canceled })")
                lines.append("  external ids: present=\(external.count) distinct=\(Set(external).count)")
                let availability = Dictionary(grouping: events) { String(describing: EventKitMapping.availability(from: $0)) }.mapValues(\.count)
                lines.append("  availability read: \(availability.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
                let modified = events.compactMap(\.lastModifiedDate).max()
                lines.append("  newest modification: \(modified.map(ISO8601.string) ?? "none")")
                let tagged = events.compactMap { EventKitMapping.parseNotes($0.notes).tag }.count
                lines.append("  already tagged as copies: \(tagged)")
                if let sample = events.first?.eventIdentifier {
                    lines.append("  id shape: length=\(sample.count) colons=\(sample.filter { $0 == ":" }.count) externalLength=\(events.first?.calendarItemExternalIdentifier?.count ?? 0)")
                }
            }
            return lines
        }
    }

    /// How much the calendars have in common, and how their events came about. Titles are only
    /// compared, never reported.
    public static func overlap(store: EventKitStore, window: DateInterval) async throws -> [String] {
        try await store.perform { s in
            s.reset()
            struct Info { let label: String; let times: Set<String>; let timesAndTitles: Set<String>; let count: Int }
            func timeKey(_ e: EKEvent) -> String {
                "\(e.isAllDay)|\(Int(e.startDate.timeIntervalSince1970))|\(Int(e.endDate.timeIntervalSince1970))"
            }
            func dayText(_ d: Date) -> String { String(ISO8601.string(d).prefix(10)) }
            var infos: [Info] = []
            var lines: [String] = []
            for c in s.calendars(for: .event) {
                let events = s.events(matching: s.predicateForEvents(withStart: window.start, end: window.end, calendars: [c]))
                guard !events.isEmpty else { continue }
                let label = "\(c.source?.title ?? "?")/\(c.title)"
                infos.append(Info(label: label, times: Set(events.map(timeKey)),
                                  timesAndTitles: Set(events.map { timeKey($0) + "|" + Fingerprint.normalizeText($0.title).lowercased() }),
                                  count: events.count))
                let created = events.compactMap(\.creationDate).sorted()
                var months: [String: Int] = [:]
                for d in created { months[String(ISO8601.string(d).prefix(7)), default: 0] += 1 }
                let recent = months.sorted { $0.key > $1.key }.prefix(6).map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                let modified = events.compactMap(\.lastModifiedDate)
                var modifiedDays: [String: Int] = [:]
                for d in modified { modifiedDays[dayText(d), default: 0] += 1 }
                let newestDays = modifiedDays.sorted { $0.key > $1.key }.prefix(3).map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                lines.append("\(label): \(events.count) events, created \(created.first.map(dayText) ?? "?")..\(created.last.map(dayText) ?? "?"), newest months: \(recent); modified on: \(newestDays)")
            }
            lines.append("")
            lines.append("shared events by pair (sameTime / sameTimeAndTitle):")
            for i in infos.indices {
                for j in infos.indices where j > i {
                    let times = infos[i].times.intersection(infos[j].times).count
                    guard times > 0 else { continue }
                    let both = infos[i].timesAndTitles.intersection(infos[j].timesAndTitles).count
                    lines.append("  \(infos[i].label) [\(infos[i].count)] vs \(infos[j].label) [\(infos[j].count)]: \(times) / \(both)")
                }
            }
            return lines
        }
    }

    /// What two calendars share and what sets those events apart, without titles or notes.
    public static func compare(store: EventKitStore, a: String, b: String, window: DateInterval) async throws -> [String] {
        try await store.perform { s in
            s.reset()
            guard let ca = s.calendar(withIdentifier: a), let cb = s.calendar(withIdentifier: b) else { return ["calendar not found"] }
            func list(_ c: EKCalendar) -> [EKEvent] { s.events(matching: s.predicateForEvents(withStart: window.start, end: window.end, calendars: [c])) }
            func key(_ e: EKEvent) -> String {
                "\(e.isAllDay)|\(Int(e.startDate.timeIntervalSince1970))|\(Int(e.endDate.timeIntervalSince1970))|" + Fingerprint.normalizeText(e.title).lowercased()
            }
            func day(_ d: Date?) -> String { d.map { String(ISO8601.string($0).prefix(10)) } ?? "?" }
            func stats(_ events: [EKEvent]) -> String {
                func n(_ f: (EKEvent) -> Bool) -> Int { events.filter(f).count }
                let availability = Dictionary(grouping: events) { String(describing: EventKitMapping.availability(from: $0)) }.mapValues(\.count)
                return "n=\(events.count) distinctIds=\(Set(events.compactMap(\.eventIdentifier)).count) recurring=\(n { $0.hasRecurrenceRules }) detached=\(n { $0.isDetached }) allDay=\(n { $0.isAllDay }) notes=\(n { $0.notes?.isEmpty == false }) attendees=\(n { !($0.attendees ?? []).isEmpty }) noOrganizer=\(n { $0.organizer == nil }) alarms=\(n { !($0.alarms ?? []).isEmpty }) availability=\(availability.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ","))"
            }
            let ea = list(ca), eb = list(cb)
            let ka = Set(ea.map(key)), kb = Set(eb.map(key))
            let labelA = "\(ca.source?.title ?? "?")/\(ca.title)", labelB = "\(cb.source?.title ?? "?")/\(cb.title)"
            var lines = ["A=\(labelA)  B=\(labelB)"]
            lines.append("  shared, as stored in A: " + stats(ea.filter { kb.contains(key($0)) }))
            lines.append("  shared, as stored in B: " + stats(eb.filter { ka.contains(key($0)) }))
            let onlyA = ea.filter { !kb.contains(key($0)) }, onlyB = eb.filter { !ka.contains(key($0)) }
            lines.append("  only in A: " + stats(onlyA))
            lines.append("  only in B: " + stats(onlyB))
            lines.append("  same external id in both: \(Set(ea.compactMap(\.calendarItemExternalIdentifier)).intersection(eb.compactMap(\.calendarItemExternalIdentifier)).count)")
            for e in onlyA.prefix(12) {
                lines.append("    only in A: start=\(day(e.startDate)) created=\(day(e.creationDate)) modified=\(day(e.lastModifiedDate)) recurring=\(e.hasRecurrenceRules) allDay=\(e.isAllDay) attendees=\((e.attendees ?? []).count)")
            }
            // Possible duplicates among the events that would be copied, for judging the matching rules.
            func nearMatches(_ only: [EKEvent], in others: [EKEvent], label: String) {
                func mapped(_ e: EKEvent) -> SyncEvent? { EventKitCalendarProvider.event(from: e) }
                var reasons: [String: Int] = [:]
                var sameTimeOtherTitle = 0
                var sameTitleOtherDay = 0
                let mappedOthers = others.compactMap(mapped)
                for e in only.compactMap(mapped) {
                    var found = false
                    for other in mappedOthers {
                        if let reason = Transform.alreadyThereReason(origin: e, other: other, timeZone: .current) {
                            reasons[reason, default: 0] += 1
                            found = true
                            break
                        }
                    }
                    if !found, mappedOthers.contains(where: { $0.time.canonical == e.time.canonical }) { sameTimeOtherTitle += 1 }
                    let title = Fingerprint.normalizeText(e.title).lowercased()
                    if !found, mappedOthers.contains(where: { Fingerprint.normalizeText($0.title).lowercased() == title }) { sameTitleOtherDay += 1 }
                }
                lines.append("  near matches for events only in \(label): caught by the rules \(reasons); not caught, same exact time but unrelated title: \(sameTimeOtherTitle); not caught, same title on another day: \(sameTitleOtherDay)")
            }
            nearMatches(onlyA, in: eb, label: "A")
            nearMatches(onlyB, in: ea, label: "B")
            let cutoff = Date().addingTimeInterval(-30 * 86400)
            let recentA = ea.filter { ($0.lastModifiedDate ?? .distantPast) > cutoff }
            lines.append("  A events changed in the last 30 days: \(recentA.count), of which also in B: \(recentA.filter { kb.contains(key($0)) }.count)")
            return lines
        }
    }

    /// Places one clearly named event far in the future on a calendar and watches for `minutes`
    /// whether it appears on any other calendar, which would prove a service mirrors this calendar.
    public static func mirrorTest(store: EventKitStore, calendarId: String, minutes: Int, log: @escaping (String) -> Void) async {
        let provider = EventKitCalendarProvider(store: store, calendarId: calendarId, side: .b, displayName: "mirror test")
        let title = "CalendarSync self-test (safe to delete)"
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let day = cal.date(byAdding: .day, value: 350, to: cal.startOfDay(for: Date()))!
        let base = cal.date(bySettingHour: 4, minute: 0, second: 0, of: day)!
        let window = DateInterval(start: base.addingTimeInterval(-86400), end: base.addingTimeInterval(86400))
        var id: String?
        do {
            _ = try await provider.listEvents(in: window)
            let event = provider.storedForm(of: SyncEvent(title: title, time: .timed(start: base, end: base.addingTimeInterval(1800), timeZone: TimeZone.current.identifier),
                                                          availability: .busy, syncTag: SyncTag(originSide: .a, originId: "calendarsync-mirror-test")))
            id = try await provider.createEvent(event).id
            log("created the test event, watching other calendars for \(minutes) minutes")
            let started = Date()
            var found: Set<String> = []
            while Date().timeIntervalSince(started) < Double(minutes) * 60 {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                let labels = (try? await store.perform { s -> [String] in
                    s.reset()
                    s.refreshSourcesIfNecessary()
                    var result: [String] = []
                    for c in s.calendars(for: .event) where c.calendarIdentifier != calendarId {
                        let events = s.events(matching: s.predicateForEvents(withStart: window.start, end: window.end, calendars: [c]))
                        for e in events where e.title == title {
                            result.append("\(c.source?.title ?? "?")/\(c.title) (tag kept: \(EventKitMapping.parseNotes(e.notes).tag != nil))")
                        }
                    }
                    return result
                }) ?? []
                for label in labels where !found.contains(label) {
                    found.insert(label)
                    log("MIRRORED after \(Int(Date().timeIntervalSince(started) / 60)) min: \(label)")
                }
            }
            log(found.isEmpty ? "RESULT no other calendar received the event in \(minutes) minutes" : "RESULT mirrored to \(found.count) calendar(s)")
        } catch {
            log("FAIL \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
        }
        if let id {
            do {
                try await provider.deleteEvent(id: id)
                log("test event removed")
            } catch {
                log("FAIL could not remove the test event: delete \"\(title)\" by hand, about 350 days from now")
            }
        }
    }

    /// Creates, changes and deletes two clearly named events far in the future on one calendar,
    /// through the same code the sync uses, and watches how the server treats them. They are
    /// removed at the end even if a step fails.
    public static func liveTest(store: EventKitStore, calendarId: String, log: @escaping (String) -> Void) async {
        let provider = EventKitCalendarProvider(store: store, calendarId: calendarId, side: .b, displayName: "self-test")
        let tag = SyncTag(originSide: .a, originId: "calendarsync-self-test")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        // A day of its own per calendar, so that tests running side by side cannot be confused.
        let offset = 300 + (calendarId.utf8.reduce(0) { ($0 + Int($1)) % 40 })
        let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: Date()))!
        let base = cal.date(bySettingHour: 3, minute: 0, second: 0, of: day)!
        let window = DateInterval(start: base.addingTimeInterval(-3 * 86400), end: base.addingTimeInterval(6 * 86400))
        let title = "CalendarSync self-test (safe to delete)"

        func mine(_ list: [SyncEvent]) -> [SyncEvent] { list.filter { $0.syncTag?.linkKey == tag.linkKey } }
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { log("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : ": " + detail)") }

        /// Reports the first time an event with the same time and title shows up on another
        /// calendar, which would mean that some service mirrors this calendar into that one.
        var echoes: [String: Date] = [:]
        let watchStarted = Date()
        func watchForEchoes() async {
            let found = (try? await store.perform { s -> [String] in
                var labels: [String] = []
                for c in s.calendars(for: .event) where c.calendarIdentifier != calendarId {
                    let events = s.events(matching: s.predicateForEvents(withStart: window.start, end: window.end, calendars: [c]))
                    for e in events where (e.title ?? "").hasPrefix(title) {
                        let tagged = EventKitMapping.parseNotes(e.notes).tag != nil
                        labels.append("\(c.source?.title ?? "?")/\(c.title) (tag kept: \(tagged), available: \(EventKitMapping.availability(from: e)))")
                    }
                }
                return labels
            }) ?? []
            for label in found where echoes[label] == nil {
                echoes[label] = Date()
                log("  ECHO +\(Int(Date().timeIntervalSince(watchStarted)))s: the test event also appeared on \(label)")
            }
        }

        /// Polls until `seconds` have passed, reporting each change of id or content.
        func watch(_ label: String, seconds: Int, expected: SyncEvent, id initial: String) async -> SyncEvent? {
            var lastId = initial
            var lastFingerprint = ""
            var latest: SyncEvent?
            let started = Date()
            while Date().timeIntervalSince(started) < Double(seconds) {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await watchForEchoes()
                guard let list = try? await provider.listEvents(in: window) else { continue }
                let match = mine(list).first { Transform.sameSignature($0, expected) } ?? mine(list).first
                guard let e = match else {
                    log("  \(label) +\(Int(Date().timeIntervalSince(started)))s: not in listing")
                    continue
                }
                latest = e
                let t = Int(Date().timeIntervalSince(started))
                if e.id != lastId { log("  \(label) +\(t)s: id changed \(short(lastId)) -> \(short(e.id))"); lastId = e.id! }
                let fp = Fingerprint.content(of: e, includeAttendees: false)
                if fp != lastFingerprint {
                    let diff = Transform.differingFields(actual: e, expected: expected).map(\.rawValue).sorted()
                    log("  \(label) +\(t)s: content \(String(fp.prefix(8))), differs from expected in \(diff), reminders=\(e.reminderMinutes), availability=\(e.availability)")
                    lastFingerprint = fp
                }
            }
            return latest
        }

        var timedId: String?
        var allDayId: String?
        do {
            // 1. A timed event with several lines of notes.
            let timed = provider.storedForm(of: SyncEvent(title: title, description: "Line one\nLine two\n\nThird paragraph with ä ö ü & <angle> \"quotes\"", location: "Test room",
                                                          time: .timed(start: base, end: base.addingTimeInterval(1800), timeZone: TimeZone.current.identifier),
                                                          availability: .free, syncTag: tag))
            _ = try await provider.listEvents(in: window)
            let expected = provider.storedForm(of: timed)
            let created = try await provider.createEvent(expected)
            timedId = created.id
            log("created timed event id=\(short(created.id)) external=\(short(created.iCalUID))")
            check("read-back right after create matches", Transform.differingFields(actual: created, expected: expected).isEmpty)
            let afterSync = await watch("timed", seconds: 240, expected: expected, id: created.id!)
            timedId = afterSync?.id ?? timedId
            check("event still listed after server sync", afterSync != nil)
            if let e = afterSync {
                check("tag survived the server", e.syncTag?.linkKey == tag.linkKey)
                check("time unchanged", e.time.canonical == expected.time.canonical)
                check("title unchanged", e.title == expected.title)
                check("location unchanged", e.location == expected.location)
                check("notes survive normalisation", Fingerprint.normalizeText(e.description) == Fingerprint.normalizeText(expected.description),
                      "\(e.description?.count ?? 0) chars, expected \(expected.description?.count ?? 0)")
                check("availability unchanged", e.availability == expected.availability, "\(e.availability)")
                log("  external id after sync: \(short(e.iCalUID)) | server added reminders: \(e.reminderMinutes)")
            }

            // 2. An update through the field-scoped path.
            if let id = timedId {
                var changed = expected
                changed.title = title + " 2"
                changed.time = .timed(start: base.addingTimeInterval(3600), end: base.addingTimeInterval(5400), timeZone: TimeZone.current.identifier)
                changed.description = "Changed notes"
                let updated = try await provider.updateEvent(id: id, with: changed, fields: Transform.managedFields(options: DirectionOptions()))
                timedId = updated.id ?? timedId
                let afterUpdate = await watch("update", seconds: 45, expected: changed, id: updated.id ?? id)
                timedId = afterUpdate?.id ?? timedId
                check("update visible after server sync", afterUpdate.map { $0.title == changed.title && $0.time.canonical == changed.time.canonical } ?? false)
                check("tag survived the update", afterUpdate?.syncTag?.linkKey == tag.linkKey)
            }

            // 3. A two-day all-day event, the classic source of off-by-one errors.
            let first = CalendarDay(date: base, in: .current).adding(days: 2)
            let allDay = provider.storedForm(of: SyncEvent(title: title + " all-day", time: .allDay(start: first, endExclusive: first.adding(days: 2)), availability: .busy, syncTag: tag))
            let createdAllDay = try await provider.createEvent(allDay)
            allDayId = createdAllDay.id
            check("all-day read-back matches", createdAllDay.time.canonical == allDay.time.canonical, createdAllDay.time.canonical)
            let afterAllDay = await watch("all-day", seconds: 45, expected: allDay, id: createdAllDay.id!)
            allDayId = afterAllDay?.id ?? allDayId
            check("all-day dates survive the server", afterAllDay?.time.canonical == allDay.time.canonical, afterAllDay?.time.canonical ?? "not listed")
        } catch {
            log("FAIL test stopped early: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
        }

        // 4. Cleanup, by tag as well, in case an id changed at the last moment.
        do {
            for id in [timedId, allDayId].compactMap({ $0 }) { try await provider.deleteEvent(id: id) }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            for leftover in mine(try await provider.listEvents(in: window)) { try await provider.deleteEvent(id: leftover.id!) }
            var remaining = -1
            let started = Date()
            while Date().timeIntervalSince(started) < 45 {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let list = mine(try await provider.listEvents(in: window))
                remaining = list.count
                for leftover in list { try await provider.deleteEvent(id: leftover.id!) }
                if remaining == 0, Date().timeIntervalSince(started) > 25 { break }
            }
            check("test events removed", remaining == 0, "\(remaining) left")
            log("echoes seen on other calendars: \(echoes.count)")
        } catch {
            log("FAIL cleanup: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription). Delete events titled \"\(title)\" by hand, about 300 days from now.")
        }
    }
}
