import Foundation
import CalendarSyncCore

enum UtilTests {
    static let all: [TestCase] = [
        TestCase(name: "util: ISO 8601 parsing and formatting", body: iso8601),
        TestCase(name: "util: CalendarDay", body: calendarDay),
        TestCase(name: "util: HTML to text", body: htmlToText),
        TestCase(name: "util: fingerprint ignores irrelevant differences", body: fingerprint),
        TestCase(name: "util: state store round trip and corruption handling", body: stateStore),
        TestCase(name: "util: sync window is day aligned", body: syncWindow),
        TestCase(name: "util: a report line can be shown without its event title", body: reportWithoutTitles),
        TestCase(name: "util: a direction's settings in one line, without the user's own texts", body: settingsLine),
        TestCase(name: "access: the app asks macOS for the calendars by itself only while it has not been asked", body: accessQuestion),
    ]

    /// When the app puts the question for calendar access by itself, as it does at its start.
    @MainActor
    static func accessQuestion() async throws {
        expect(SyncCoordinator.asksForCalendarAccess(usesAppleCalendar: true, access: .notDetermined))
        // Allowed already, or refused: macOS would not ask again.
        expect(!SyncCoordinator.asksForCalendarAccess(usesAppleCalendar: true, access: .granted))
        expect(!SyncCoordinator.asksForCalendarAccess(usesAppleCalendar: true, access: .denied))
        // Calendars that are reached directly need no access to Apple Calendar.
        expect(!SyncCoordinator.asksForCalendarAccess(usesAppleCalendar: false, access: .notDetermined))

        // Made-up calendars never raise the question, whatever this Mac has allowed: a layout check
        // and a test must leave the screen alone.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("calendarsync-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let coordinator = SyncCoordinator(paths: AppPaths(supportDirectory: folder), tokenStorage: InMemoryTokenStorage())
        coordinator.logger.printToStderr = false
        coordinator.logger.fileURL = nil
        coordinator.enterDemoMode(calendars: [], counts: [:], report: nil)
        let allowed = await coordinator.askForCalendarAccessIfNeeded()
        expect(allowed)
        let stillAllowed = await coordinator.requestAppleCalendarAccess()
        expect(stillAllowed)
        expect(!coordinator.logger.entries.contains { $0.message.contains("Asking macOS") })
    }

    static func reportWithoutTitles() async throws {
        let create = "Create copy of \"Team meeting\" @ 2026-11-12T09:00:00Z [0A1B2C3D-4E5F-6071-8293-…] on Google (Base) (from Work calendar (Calendar))"
        let masked = SyncReport.withoutTitle(create)
        expect(masked.hasPrefix("Create copy of #"), masked)
        expect(masked.hasSuffix(" @ 2026-11-12T09:00:00Z [0A1B2C3D-4E5F-6071-8293-…] on Google (Base) (from Work calendar (Calendar))"), masked)
        expect(!masked.contains("Team meeting") && !masked.contains("\""), masked)
        func code(_ line: String) -> String { String(line.drop { $0 != "#" }.prefix(7)) }
        expectEqual(code(masked).count, 7)
        // The same title gives the same code in every kind of line, another title another code.
        let ask = SyncReport.withoutTitle("Ask before deleting \"Team meeting\" @ 2026-11-12T09:00:00Z on Family (its original was deleted)")
        expectEqual(ask, "Ask before deleting \(code(masked)) @ 2026-11-12T09:00:00Z on Family (its original was deleted)")
        expect(code(SyncReport.withoutTitle("Ask before deleting \"Team meetings\" @ 2026-11-12T09:00:00Z on Family (its original was deleted)")) != code(masked))
        // A title may hold quotes and the words that follow a title elsewhere.
        let tricky = SyncReport.withoutTitle("Update copy of \"Call \"Bob\" @ noon on Monday\" @ 2026-11-12T09:00:00Z [X…] on Family (origin changed)")
        expect(tricky.hasPrefix("Update copy of #") && tricky.hasSuffix(" @ 2026-11-12T09:00:00Z [X…] on Family (origin changed)"), tricky)
        expect(!tricky.contains("Bob") && !tricky.contains("noon") && !tricky.contains("Monday"), tricky)
        // A line that names no event stays as it is.
        expectEqual(SyncReport.withoutTitle("Nothing to do"), "Nothing to do")

        // The lines real runs write: created, updated, written back, asked about, deleted.
        let h = Harness()
        h.options.originDeletionPolicy = .ask
        h.options.copyDeletionPolicy = .ask
        let dentist = h.a.add(SyncEvent(title: "Dentist \"urgent\" @ noon", time: h.timed(dayOffset: 2, hour: 10)))
        h.a.add(SyncEvent(title: "Private talk", time: h.timed(dayOffset: 3, hour: 14)))
        var lines = await h.run().actions
        h.a.edit(dentist.id!) { $0.time = h.timed(dayOffset: 2, hour: 11) }
        lines += await h.run().actions
        let talkCopy = h.b.copies.first { $0.title == "Private talk" }!
        h.b.edit(talkCopy.id!) { $0.time = h.timed(dayOffset: 3, hour: 15) }
        lines += await h.run().actions
        h.a.remove(dentist.id!)
        lines += await h.run().actions
        let question = h.state.pendingDeletions.first
        expect(question != nil, "the deleted original should wait for a decision: \(lines)")
        if let question { lines += await h.resolve([question.id: .delete]).actions }
        for kind in ["Create copy of", "Update copy of", "Write ", "Ask before deleting", "Deleted "] {
            expect(lines.contains { $0.hasPrefix(kind) }, "no line starting with \(kind): \(lines)")
        }
        for line in lines {
            let shown = SyncReport.withoutTitle(line)
            expect(shown.contains("#"), shown)
            for word in ["Dentist", "urgent", "noon", "Private", "talk", "\""] { expect(!shown.contains(word), shown) }
        }
    }

    static func settingsLine() async throws {
        var d = DirectionOptions()
        expectEqual(d.settingsLine, "title same as original, description on, location on, edits back on, skips declined")
        // A new installation hides private events at work behind a fixed text.
        d = SyncOptions.recommended.bToA
        expectEqual(d.settingsLine, "title fixed text, description off, location off, edits back on, skips free + declined")
        expect(!d.settingsLine.contains("Busy"))
        d.titleMode = .prefix("[Me] ")
        d.ignoreTitlePattern = "secret"
        d.skipDeclined = false
        d.skipFree = false
        d.allowEditsOnCopy = false
        expectEqual(d.settingsLine, "title original with prefix, description off, location off, edits back off, skips nothing, title filter set")
        expect(!d.settingsLine.contains("[Me]") && !d.settingsLine.contains("secret"))
        d.enabled = false
        expectEqual(d.settingsLine, "off")
    }

    static func iso8601() async throws {
        expectEqual(ISO8601.parse("2026-11-04T07:00:00Z"), Date(timeIntervalSince1970: 1_793_775_600))
        expectEqual(ISO8601.parse("2026-11-04T07:00:00.0000000"), Date(timeIntervalSince1970: 1_793_775_600))
        expectEqual(ISO8601.parse("2026-11-04T08:00:00+01:00"), Date(timeIntervalSince1970: 1_793_775_600))
        expectEqual(ISO8601.parse("2026-11-04T08:00:00+0100"), Date(timeIntervalSince1970: 1_793_775_600))
        expect(abs((ISO8601.parse("2026-11-04T07:00:00.123Z")?.timeIntervalSince1970 ?? 0) - 1_793_775_600.123) < 0.001)
        expectEqual(ISO8601.parse("2026-11-04T08:00:00", defaultTimeZone: TimeZone(identifier: "Europe/Vienna")!), Date(timeIntervalSince1970: 1_793_775_600))
        expectEqual(ISO8601.parse("2026-11-04"), Date(timeIntervalSince1970: 1_793_750_400))
        expect(ISO8601.parse("garbage") == nil)
        expect(ISO8601.parse("2026-13-04T07:00:00Z") == nil)
        expectEqual(ISO8601.string(Date(timeIntervalSince1970: 1_793_775_600)), "2026-11-04T07:00:00Z")
        expectEqual(ISO8601.localString(Date(timeIntervalSince1970: 1_793_775_600), in: TimeZone(identifier: "Europe/Vienna")!), "2026-11-04T08:00:00")
    }

    static func calendarDay() async throws {
        let d = CalendarDay(string: "2026-11-04")!
        expectEqual(d.description, "2026-11-04")
        expectEqual(d.adding(days: 30).description, "2026-12-04")
        expectEqual(d.adding(days: -4).description, "2026-10-31")
        expectEqual(CalendarDay(string: "2026-11-04T00:00:00.0000000")?.description, "2026-11-04")
        expect(CalendarDay(string: "2026-11") == nil)
        expect(CalendarDay(string: "2026-01-31")! < CalendarDay(string: "2026-02-01")!)
        let data = try JSONEncoder().encode([d])
        expectEqual(String(data: data, encoding: .utf8), "[\"2026-11-04\"]")
        expectEqual(try JSONDecoder().decode([CalendarDay].self, from: data), [d])
    }

    static func htmlToText() async throws {
        let html = """
        <html><head><style>p{color:red}</style></head><body>
        <div>Hello&nbsp;<b>World</b></div><p>Second&amp;third &lt;x&gt;</p>
        <ul><li>One</li><li>Two</li></ul><br/>End&#8217;s &#x41;
        </body></html>
        """
        let text = HTMLText.plainText(fromHTML: html)
        expectEqual(text, "Hello World\nSecond&third <x>\n• One\n• Two\n\nEnd’s A")
        expect(HTMLText.looksLikeHTML("<div>x</div>"))
        expect(!HTMLText.looksLikeHTML("a < b and c > d"))
        expectEqual(HTMLText.html(fromPlainText: "a<b\nc"), "a&lt;b<br>\nc")
    }

    static func fingerprint() async throws {
        let t = EventTime.timed(start: Date(timeIntervalSince1970: 1_800_000_000), end: Date(timeIntervalSince1970: 1_800_003_600), timeZone: "Europe/Vienna")
        let e1 = SyncEvent(title: "A  meeting ", description: "x\n\ny", time: t, lastModified: Date(), etag: "1")
        let e2 = SyncEvent(title: "A meeting", description: " x\ny ", time: .timed(start: Date(timeIntervalSince1970: 1_800_000_000), end: Date(timeIntervalSince1970: 1_800_003_600), timeZone: "UTC"), lastModified: Date().addingTimeInterval(99), etag: "2")
        expectEqual(Fingerprint.content(of: e1, includeAttendees: false), Fingerprint.content(of: e2, includeAttendees: false))
        var e3 = e1
        e3.location = "Somewhere"
        expect(Fingerprint.content(of: e1, includeAttendees: false) != Fingerprint.content(of: e3, includeAttendees: false))
    }

    static func stateStore() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("calsync-tests-\(UUID().uuidString)")
        let url = dir.appendingPathComponent("state.json")
        let store = SyncStateStore(url: url)
        var s = SyncState()
        s.upsert(Mapping(originSide: .a, originId: "x", copyId: "y", originFingerprint: "f", copyFingerprint: "g", originStart: Date(timeIntervalSince1970: 1_800_000_000), originTitle: "T", lastSyncedAt: Date(timeIntervalSince1970: 1_800_000_000)))
        s.ignoredOrigins.insert("a:z")
        try store.save(s)
        let loaded = try store.load()
        expectEqual(loaded.mappings, s.mappings)
        expectEqual(loaded.ignoredOrigins, s.ignoredOrigins)

        try "not json".write(to: url, atomically: true, encoding: .utf8)
        expectThrows { try store.load() }
        expect(!FileManager.default.fileExists(atPath: url.path), "corrupt file is moved aside")
        try? FileManager.default.removeItem(at: dir)
    }

    static func syncWindow() async throws {
        let tz = TimeZone(identifier: "Europe/Vienna")!
        let now = ISO8601.parse("2026-11-04T15:30:00Z")!
        let w = SyncWindow(pastDays: 7, futureDays: 60).interval(now: now, timeZone: tz)
        expectEqual(ISO8601.localString(w.start, in: tz), "2026-10-28T00:00:00")
        expectEqual(ISO8601.localString(w.end, in: tz), "2027-01-04T00:00:00")
    }
}
