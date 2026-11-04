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
    ]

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
