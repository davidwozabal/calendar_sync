import Foundation
import CalendarSyncCore

enum ProviderMappingTests {
    static let all: [TestCase] = [
        TestCase(name: "graph: parse occurrence JSON", body: graphParse),
        TestCase(name: "graph: all-day and cancelled events", body: graphAllDay),
        TestCase(name: "graph: build create payload", body: graphPayload),
        TestCase(name: "graph: tag round trip", body: graphTag),
        TestCase(name: "google: parse event JSON", body: googleParse),
        TestCase(name: "google: all-day, cancelled and tag", body: googleAllDay),
        TestCase(name: "google: build payloads", body: googlePayload),
        TestCase(name: "google: deterministic id is valid", body: googleId),
    ]

    static func json(_ s: String) throws -> JSON { try JSON(data: Data(s.utf8)) }

    static let graphOccurrence = """
    {
      "id": "AAMkAGI2TG93AAA=",
      "iCalUId": "040000008200E00074C5B7101A82E00800000000",
      "subject": "Weekly sync",
      "bodyPreview": "Agenda: things",
      "body": {"contentType": "html", "content": "<html><body><div>Agenda:&nbsp;things</div><div><br></div><div>Second line</div></body></html>"},
      "location": {"displayName": "Room 4.12"},
      "start": {"dateTime": "2026-11-05T09:00:00.0000000", "timeZone": "UTC"},
      "end": {"dateTime": "2026-11-05T10:00:00.0000000", "timeZone": "UTC"},
      "isAllDay": false,
      "showAs": "tentative",
      "sensitivity": "normal",
      "isCancelled": false,
      "isOrganizer": false,
      "organizer": {"emailAddress": {"name": "Alice Example", "address": "alice@example.org"}},
      "attendees": [
        {"type": "required", "status": {"response": "accepted", "time": "2026-11-01T10:00:00Z"}, "emailAddress": {"name": "Bob", "address": "bob@example.org"}},
        {"type": "optional", "status": {"response": "none"}, "emailAddress": {"name": "David", "address": "david@example.org"}}
      ],
      "responseStatus": {"response": "tentativelyAccepted", "time": "2026-11-01T10:00:00Z"},
      "isReminderOn": true,
      "reminderMinutesBeforeStart": 15,
      "seriesMasterId": "AAMkAGI2MASTER=",
      "type": "occurrence",
      "originalStart": "2026-11-05T09:00:00Z",
      "lastModifiedDateTime": "2026-11-02T12:34:56.1234567Z",
      "createdDateTime": "2026-10-01T08:00:00Z",
      "changeKey": "CK1",
      "webLink": "https://outlook.office365.com/owa/?itemid=AAMk",
      "onlineMeeting": {"joinUrl": "https://teams.microsoft.com/l/meetup-join/abc"},
      "categories": ["Blue category"],
      "singleValueExtendedProperties": []
    }
    """

    static func graphParse() async throws {
        let e = GraphEventMapping.event(from: try json(graphOccurrence))!
        expectEqual(e.id, "AAMkAGI2TG93AAA=")
        expectEqual(e.title, "Weekly sync")
        expectEqual(e.description, "Agenda: things\n\nSecond line")
        expectEqual(e.location, "Room 4.12")
        expectEqual(e.time, .timed(start: ISO8601.parse("2026-11-05T09:00:00Z")!, end: ISO8601.parse("2026-11-05T10:00:00Z")!, timeZone: nil))
        expectEqual(e.availability, .tentative)
        expectEqual(e.sensitivity, .normal)
        expect(!e.isOrganizer)
        expectEqual(e.organizer?.email, "alice@example.org")
        expectEqual(e.attendees.count, 2)
        expectEqual(e.attendees[1].isOptional, true)
        expectEqual(e.attendees[0].response, .accepted)
        expectEqual(e.myResponse, .tentative)
        expectEqual(e.reminderMinutes, [15])
        expectEqual(e.seriesMasterId, "AAMkAGI2MASTER=")
        expectEqual(e.lastModified, ISO8601.parse("2026-11-02T12:34:56.1234567Z"))
        expectEqual(e.etag, "CK1")
        expectEqual(e.onlineMeetingURL, "https://teams.microsoft.com/l/meetup-join/abc")
        expect(e.syncTag == nil)
    }

    static func graphAllDay() async throws {
        let s = """
        {"id":"X","subject":"Conference","start":{"dateTime":"2026-11-10T00:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-12T00:00:00.0000000","timeZone":"UTC"},"isAllDay":true,"showAs":"oof","sensitivity":"private","isCancelled":true,"isReminderOn":false,
         "singleValueExtendedProperties":[{"id":"String {8f4b2c1e-6d3a-4e7f-9b0c-2a5d7e1f3c64} Name CalendarSyncTag","value":"1|b|google-id-123|master-1"}]}
        """
        let e = GraphEventMapping.event(from: try json(s))!
        expectEqual(e.time, .allDay(start: CalendarDay(string: "2026-11-10")!, endExclusive: CalendarDay(string: "2026-11-12")!))
        expectEqual(e.availability, .outOfOffice)
        expectEqual(e.sensitivity, .private)
        expect(e.isCancelled)
        expectEqual(e.reminderMinutes, [])
        expectEqual(e.syncTag, SyncTag(originSide: .b, originId: "google-id-123", originSeriesId: "master-1"))
    }

    static func graphPayload() async throws {
        let tag = SyncTag(originSide: .b, originId: "g1")
        var e = SyncEvent(title: "Busy", description: "Line 1\nLine 2", location: "Home",
                          time: .timed(start: ISO8601.parse("2026-11-05T09:30:00Z")!, end: ISO8601.parse("2026-11-05T10:00:00Z")!, timeZone: "Europe/Vienna"),
                          availability: .free, sensitivity: .private, reminderMinutes: [10, 30], syncTag: tag)
        let o = GraphEventMapping.json(for: e, fields: Set(CopyField.allCases), includeTag: true)
        expectEqual(o["subject"] as? String, "Busy")
        expectEqual((o["body"] as? [String: String])?["contentType"], "text")
        expectEqual((o["body"] as? [String: String])?["content"], "Line 1\nLine 2")
        expectEqual((o["location"] as? [String: String])?["displayName"], "Home")
        expectEqual((o["start"] as? [String: String])?["dateTime"], "2026-11-05T09:30:00")
        expectEqual((o["start"] as? [String: String])?["timeZone"], "UTC")
        expectEqual(o["isAllDay"] as? Bool, false)
        expectEqual(o["showAs"] as? String, "free")
        expectEqual(o["sensitivity"] as? String, "private")
        expectEqual(o["isReminderOn"] as? Bool, true)
        expectEqual(o["reminderMinutesBeforeStart"] as? Int, 10)
        let props = o["singleValueExtendedProperties"] as? [[String: String]]
        expectEqual(props?.first?["value"], "1|b|g1|")

        // Field-scoped update touches only time.
        e.time = .allDay(start: CalendarDay(string: "2026-11-06")!, endExclusive: CalendarDay(string: "2026-11-07")!)
        let p = GraphEventMapping.json(for: e, fields: [.time], includeTag: false)
        expectEqual(Set(p.keys), ["isAllDay", "start", "end"])
        expectEqual((p["start"] as? [String: String])?["dateTime"], "2026-11-06T00:00:00")
        expectEqual(p["isAllDay"] as? Bool, true)

        // JSON-encodable
        expect((try? JSON.encode(o)) != nil)
    }

    static func graphTag() async throws {
        let t = SyncTag(originSide: .a, originId: "abc|def", originSeriesId: nil)
        // '|' never appears in real ids, but decoding must not crash on it.
        let decoded = GraphEventMapping.decodeTag(GraphEventMapping.encodeTag(t))
        expect(decoded != nil)
        expectEqual(GraphEventMapping.decodeTag("garbage"), nil)
        expectEqual(GraphEventMapping.decodeTag("1|a|x|"), SyncTag(originSide: .a, originId: "x"))
    }

    static let googleEvent = """
    {
      "id": "abc123_20261105T140000Z",
      "iCalUID": "abc123@google.com",
      "status": "confirmed",
      "eventType": "default",
      "summary": "Dentist",
      "description": "Bring <b>insurance</b> card<br>Second line",
      "location": "Downtown",
      "start": {"dateTime": "2026-11-05T15:00:00+01:00", "timeZone": "Europe/Vienna"},
      "end": {"dateTime": "2026-11-05T16:00:00+01:00", "timeZone": "Europe/Vienna"},
      "transparency": "opaque",
      "visibility": "private",
      "organizer": {"email": "david@example.com", "self": true},
      "attendees": [{"email": "david@example.com", "self": true, "organizer": true, "responseStatus": "accepted"}, {"email": "friend@example.com", "displayName": "Friend", "responseStatus": "needsAction", "optional": true}],
      "reminders": {"useDefault": false, "overrides": [{"method": "popup", "minutes": 30}, {"method": "email", "minutes": 60}]},
      "recurringEventId": "abc123",
      "originalStartTime": {"dateTime": "2026-11-05T15:00:00+01:00", "timeZone": "Europe/Vienna"},
      "updated": "2026-11-02T12:34:56.123Z",
      "created": "2026-10-01T08:00:00.000Z",
      "etag": "\\"333\\"",
      "htmlLink": "https://www.google.com/calendar/event?eid=abc",
      "hangoutLink": "https://meet.google.com/abc-defg-hij"
    }
    """

    static func googleParse() async throws {
        let e = GoogleEventMapping.event(from: try json(googleEvent))!
        expectEqual(e.id, "abc123_20261105T140000Z")
        expectEqual(e.title, "Dentist")
        expectEqual(e.description, "Bring insurance card\nSecond line")
        expectEqual(e.location, "Downtown")
        expectEqual(e.time, .timed(start: ISO8601.parse("2026-11-05T14:00:00Z")!, end: ISO8601.parse("2026-11-05T15:00:00Z")!, timeZone: "Europe/Vienna"))
        expectEqual(e.availability, .busy)
        expectEqual(e.sensitivity, .private)
        expect(e.isOrganizer)
        expectEqual(e.myResponse, .accepted)
        expectEqual(e.attendees.count, 2)
        expectEqual(e.attendees[1].isOptional, true)
        expectEqual(e.reminderMinutes, [30, 60])
        expectEqual(e.seriesMasterId, "abc123")
        expectEqual(e.originalStart, ISO8601.parse("2026-11-05T14:00:00Z"))
        expectEqual(e.lastModified, ISO8601.parse("2026-11-02T12:34:56.123Z"))
        expectEqual(e.onlineMeetingURL, "https://meet.google.com/abc-defg-hij")
        expect(e.syncTag == nil)
    }

    static func googleAllDay() async throws {
        let s = """
        {"id":"allday1","status":"tentative","summary":"Holiday","start":{"date":"2026-12-24"},"end":{"date":"2026-12-27"},"transparency":"transparent","reminders":{"useDefault":true},
         "extendedProperties":{"private":{"calsync.v":"1","calsync.src":"a","calsync.id":"AAMk=","calsync.series":"AAMaster="}}}
        """
        let e = GoogleEventMapping.event(from: try json(s))!
        expectEqual(e.time, .allDay(start: CalendarDay(string: "2026-12-24")!, endExclusive: CalendarDay(string: "2026-12-27")!))
        expectEqual(e.availability, .free)
        expectEqual(e.reminderMinutes, [])
        expectEqual(e.syncTag, SyncTag(originSide: .a, originId: "AAMk=", originSeriesId: "AAMaster="))

        let cancelled = GoogleEventMapping.event(from: try json("{\"id\":\"x_1\",\"status\":\"cancelled\",\"recurringEventId\":\"x\"}"))!
        expect(cancelled.isCancelled)
    }

    static func googlePayload() async throws {
        let tag = SyncTag(originSide: .a, originId: "AAMk=")
        let e = SyncEvent(title: "Weekly sync", description: "Agenda", location: nil,
                          time: .timed(start: ISO8601.parse("2026-11-05T09:00:00Z")!, end: ISO8601.parse("2026-11-05T10:00:00Z")!, timeZone: nil),
                          availability: .tentative, sensitivity: .normal, reminderMinutes: [], syncTag: tag)
        let o = GoogleEventMapping.json(for: e, fields: Set(CopyField.allCases), includeTag: true)
        expectEqual(o["summary"] as? String, "Weekly sync")
        expectEqual(o["description"] as? String, "Agenda")
        expectEqual(o["location"] as? String, "")
        let start = o["start"] as? [String: Any]
        expectEqual(start?["dateTime"] as? String, "2026-11-05T09:00:00Z")
        expectEqual(start?["timeZone"] as? String, "UTC")
        expect(start?["date"] is NSNull)
        expectEqual(o["transparency"] as? String, "opaque")
        expectEqual(o["status"] as? String, "tentative")
        expectEqual(o["visibility"] as? String, "default")
        let rem = o["reminders"] as? [String: Any]
        expectEqual(rem?["useDefault"] as? Bool, false)
        expectEqual((rem?["overrides"] as? [[String: Any]])?.count, 0)
        let priv = (o["extendedProperties"] as? [String: Any])?["private"] as? [String: String]
        expectEqual(priv?["calsync.src"], "a")
        expectEqual(priv?["calsync.id"], "AAMk=")
        expect((try? JSON.encode(o)) != nil)

        let allDay = SyncEvent(title: "x", time: .allDay(start: CalendarDay(string: "2026-11-06")!, endExclusive: CalendarDay(string: "2026-11-07")!))
        let p = GoogleEventMapping.json(for: allDay, fields: [.time], includeTag: false)
        expectEqual(Set(p.keys), ["start", "end"])
        expectEqual((p["start"] as? [String: Any])?["date"] as? String, "2026-11-06")
        expect((p["start"] as? [String: Any])?["dateTime"] is NSNull)
    }

    static func googleId() async throws {
        let id = GoogleEventMapping.deterministicId(for: SyncTag(originSide: .a, originId: "AAMkAGI2TG93AAA="))
        expectEqual(id.count, 64)
        expect(id.allSatisfy { "0123456789abcdefghijklmnopqrstuv".contains($0) })
        expectEqual(id, GoogleEventMapping.deterministicId(for: SyncTag(originSide: .a, originId: "AAMkAGI2TG93AAA=")))
        expect(id != GoogleEventMapping.deterministicId(for: SyncTag(originSide: .b, originId: "AAMkAGI2TG93AAA=")))
    }
}
