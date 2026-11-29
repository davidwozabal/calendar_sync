import Foundation
import CryptoKit

/// Google Calendar API v3 implementation of `CalendarProvider`.
///
/// Reads use `events.list` with `singleEvents=true` so recurring series arrive as
/// individual instances. Copies get a deterministic id derived from their origin, which
/// makes creation idempotent (a retry yields 409 and we take over the existing event),
/// and carry the `SyncTag` in private extended properties.
public final class GoogleCalendarProvider: CalendarProvider, @unchecked Sendable {
    public let side: Side
    public let displayName: String
    let http: HTTPClient
    public let calendarId: String
    let logger: SyncLogger?

    static let itemFields = "id,iCalUID,status,eventType,summary,description,location,start,end,transparency,visibility,attendees(email,displayName,optional,responseStatus,self,organizer),organizer,reminders,recurringEventId,originalStartTime,updated,created,etag,htmlLink,hangoutLink,conferenceData(entryPoints),extendedProperties"

    public init(http: HTTPClient, calendarId: String, side: Side, displayName: String, logger: SyncLogger? = nil) {
        self.http = http
        self.calendarId = calendarId
        self.side = side
        self.displayName = displayName
        self.logger = logger
    }

    var eventsURL: URL {
        GoogleAccount.baseURL.appendingPathComponent("calendars/\(Self.escape(calendarId))/events")
    }

    func eventURL(_ id: String) -> URL {
        eventsURL.appendingPathComponent(Self.escape(id))
    }

    static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/@#+"))) ?? s
    }

    // MARK: - CalendarProvider

    public func listEvents(in window: DateInterval) async throws -> [SyncEvent] {
        var events: [SyncEvent] = []
        var pageToken: String?
        var pages = 0
        repeat {
            var comps = URLComponents(url: eventsURL, resolvingAgainstBaseURL: false)!
            var items = [
                URLQueryItem(name: "singleEvents", value: "true"),
                URLQueryItem(name: "showDeleted", value: "false"),
                URLQueryItem(name: "timeMin", value: ISO8601.string(window.start)),
                URLQueryItem(name: "timeMax", value: ISO8601.string(window.end)),
                URLQueryItem(name: "maxResults", value: "2500"),
                URLQueryItem(name: "eventTypes", value: "default"),
                URLQueryItem(name: "eventTypes", value: "outOfOffice"),
                URLQueryItem(name: "eventTypes", value: "focusTime"),
                URLQueryItem(name: "fields", value: "nextPageToken,items(\(Self.itemFields))"),
            ]
            if let p = pageToken { items.append(URLQueryItem(name: "pageToken", value: p)) }
            comps.queryItems = items
            comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            let r = try await http.get(comps.url!)
            pages += 1
            for item in r.json["items"].array {
                if let e = GoogleEventMapping.event(from: item), !e.isCancelled { events.append(e) }
            }
            pageToken = r.json["nextPageToken"].string
            if pages > 200 { throw ProviderError.invalidResponse("too many pages") }
        } while pageToken != nil
        return events
    }

    public func getEvent(id: String) async throws -> SyncEvent? {
        do {
            let r = try await http.get(eventURL(id).appendingQuery(["fields": Self.itemFields]))
            guard let e = GoogleEventMapping.event(from: r.json) else { return nil }
            return e.isCancelled ? nil : e
        } catch ProviderError.notFound {
            return nil
        } catch ProviderError.http(let status, _) where status == 410 {
            return nil
        }
    }

    public func createEvent(_ event: SyncEvent) async throws -> SyncEvent {
        var body = GoogleEventMapping.json(for: event, fields: Set(CopyField.allCases), includeTag: true)
        body["status"] = "confirmed"
        let clientId = event.syncTag.map(GoogleEventMapping.deterministicId(for:))
        if let clientId { body["id"] = clientId }
        do {
            let r = try await http.postJSON(eventsURL.appendingQuery(["sendUpdates": "none"]), body)
            guard let created = GoogleEventMapping.event(from: r.json) else { throw ProviderError.invalidResponse("could not parse created event") }
            return created
        } catch ProviderError.http(let status, _) where status == 409 && clientId != nil {
            // The id exists already (earlier crash, or the user deleted the copy, which only
            // marks it cancelled). Take it over.
            logger?.info("Google event \(clientId!) already exists; updating it instead")
            body.removeValue(forKey: "id")
            let r = try await http.putJSON(eventURL(clientId!).appendingQuery(["sendUpdates": "none"]), body)
            guard let updated = GoogleEventMapping.event(from: r.json) else { throw ProviderError.invalidResponse("could not parse updated event") }
            return updated
        }
    }

    public func updateEvent(id: String, with event: SyncEvent, fields: Set<CopyField>) async throws -> SyncEvent {
        let body = GoogleEventMapping.json(for: event, fields: fields, includeTag: event.syncTag != nil)
        let r = try await http.patchJSON(eventURL(id).appendingQuery(["sendUpdates": "none"]), body)
        guard let updated = GoogleEventMapping.event(from: r.json) else { throw ProviderError.invalidResponse("could not parse updated event") }
        return updated
    }

    public func deleteEvent(id: String) async throws {
        do {
            _ = try await http.delete(eventURL(id).appendingQuery(["sendUpdates": "none"]))
        } catch ProviderError.http(let status, _) where status == 410 {
            // Already deleted.
        }
    }

    /// Google knows busy, free and tentative for a normal event, and at most five reminders.
    public func storedForm(of event: SyncEvent) -> SyncEvent {
        var e = event
        if e.availability == .outOfOffice || e.availability == .workingElsewhere { e.availability = .busy }
        e.reminderMinutes = Array(e.reminderMinutes.prefix(5))
        return e
    }
}

/// Conversions between Google event JSON and `SyncEvent`.
public enum GoogleEventMapping {
    public static let tagKeyVersion = "calsync.v"
    public static let tagKeySide = "calsync.src"
    public static let tagKeyOriginId = "calsync.id"
    public static let tagKeySeries = "calsync.series"

    public static func event(from j: JSON) -> SyncEvent? {
        guard let id = j["id"].string else { return nil }
        let cancelled = j["status"].string == "cancelled"
        // Cancelled instances may carry nothing but ids; synthesise a time so they still parse.
        let time = parseTime(j) ?? .timed(start: .distantPast, end: .distantPast, timeZone: nil)
        if !cancelled && parseTime(j) == nil { return nil }

        var e = SyncEvent(id: id, title: j["summary"].string ?? "", time: time)
        e.isCancelled = cancelled
        e.iCalUID = j["iCalUID"].string
        if let d = j["description"].string {
            e.description = HTMLText.looksLikeHTML(d) ? HTMLText.plainText(fromHTML: d) : HTMLText.normalizeWhitespace(d)
            if e.description?.isEmpty == true { e.description = nil }
        }
        e.location = j["location"].string.flatMap { $0.isEmpty ? nil : $0 }
        if j["transparency"].string == "transparent" {
            e.availability = .free
        } else if j["status"].string == "tentative" {
            e.availability = .tentative
        } else if j["eventType"].string == "outOfOffice" {
            e.availability = .outOfOffice
        } else {
            e.availability = .busy
        }
        switch j["visibility"].string {
        case "private": e.sensitivity = .private
        case "confidential": e.sensitivity = .confidential
        default: e.sensitivity = .normal
        }
        if j["organizer"].exists {
            e.organizer = Attendee(name: j["organizer"]["displayName"].string, email: j["organizer"]["email"].string)
            e.isOrganizer = j["organizer"]["self"].bool ?? false
        } else {
            e.isOrganizer = true
        }
        var attendees: [Attendee] = []
        for a in j["attendees"].array {
            let resp = response(from: a["responseStatus"].string)
            if a["self"].bool == true {
                e.myResponse = resp
                if a["organizer"].bool == true { e.isOrganizer = true }
            }
            guard a["resource"].bool != true else { continue }
            attendees.append(Attendee(name: a["displayName"].string, email: a["email"].string, isOptional: a["optional"].bool ?? false, response: resp))
        }
        e.attendees = attendees
        if e.myResponse == nil, e.isOrganizer { e.myResponse = .organizer }
        if j["reminders"]["useDefault"].bool == true {
            e.reminderMinutes = []
        } else {
            e.reminderMinutes = j["reminders"]["overrides"].array.compactMap { $0["minutes"].int }
        }
        e.seriesMasterId = j["recurringEventId"].string
        if let os = j["originalStartTime"]["dateTime"].string {
            e.originalStart = ISO8601.parse(os)
        } else if let od = j["originalStartTime"]["date"].string, let day = CalendarDay(string: od) {
            e.originalStart = day.startDate(in: TimeZone(identifier: "UTC")!)
        }
        e.lastModified = j["updated"].string.flatMap { ISO8601.parse($0) }
        e.created = j["created"].string.flatMap { ISO8601.parse($0) }
        e.etag = j["etag"].string
        e.webLink = j["htmlLink"].string
        e.onlineMeetingURL = j["hangoutLink"].string ?? j["conferenceData"]["entryPoints"].array.first { $0["entryPointType"].string == "video" }?["uri"].string
        e.syncTag = decodeTag(j["extendedProperties"]["private"])
        return e
    }

    static func parseTime(_ j: JSON) -> EventTime? {
        if let sd = j["start"]["date"].string, let ed = j["end"]["date"].string,
           let s = CalendarDay(string: sd), let en = CalendarDay(string: ed) {
            return .allDay(start: s, endExclusive: en > s ? en : s.adding(days: 1))
        }
        guard let sdt = j["start"]["dateTime"].string, let edt = j["end"]["dateTime"].string,
              let s = ISO8601.parse(sdt), let en = ISO8601.parse(edt) else { return nil }
        return .timed(start: s, end: max(en, s), timeZone: j["start"]["timeZone"].string)
    }

    static func response(from s: String?) -> ResponseStatus? {
        switch s {
        case "needsAction": return .notResponded
        case "declined": return .declined
        case "tentative": return .tentative
        case "accepted": return .accepted
        default: return nil
        }
    }

    // MARK: Tags and ids

    public static func encodeTag(_ t: SyncTag) -> [String: String] {
        var d = [tagKeyVersion: String(t.version), tagKeySide: t.originSide.rawValue, tagKeyOriginId: t.originId]
        if let s = t.originSeriesId { d[tagKeySeries] = String(s.prefix(1000)) }
        return d
    }

    public static func decodeTag(_ j: JSON) -> SyncTag? {
        guard let sideRaw = j[tagKeySide].string, let side = Side(rawValue: sideRaw),
              let originId = j[tagKeyOriginId].string, !originId.isEmpty else { return nil }
        return SyncTag(originSide: side, originId: originId, originSeriesId: j[tagKeySeries].string, version: j[tagKeyVersion].int ?? 1)
    }

    /// Google event ids must be 5–1024 characters from the base32hex alphabet (a–v, 0–9);
    /// lowercase hex satisfies that.
    public static func deterministicId(for tag: SyncTag) -> String {
        let digest = SHA256.hash(data: Data("calsync|\(tag.originSide.rawValue)|\(tag.originId)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: SyncEvent -> JSON

    public static func json(for e: SyncEvent, fields: Set<CopyField>, includeTag: Bool) -> [String: Any] {
        var o: [String: Any] = [:]
        if fields.contains(.title) { o["summary"] = e.title }
        if fields.contains(.description) { o["description"] = e.description ?? "" }
        if fields.contains(.location) { o["location"] = e.location ?? "" }
        if fields.contains(.time) {
            switch e.time {
            case .allDay(let s, let en):
                o["start"] = ["date": s.description, "dateTime": NSNull(), "timeZone": NSNull()]
                o["end"] = ["date": en.description, "dateTime": NSNull(), "timeZone": NSNull()]
            case .timed(let s, let en, let tz):
                let zone = tz.flatMap { TimeZone(identifier: $0) != nil ? $0 : nil } ?? "UTC"
                o["start"] = ["dateTime": ISO8601.string(s), "timeZone": zone, "date": NSNull()]
                o["end"] = ["dateTime": ISO8601.string(en), "timeZone": zone, "date": NSNull()]
            }
        }
        if fields.contains(.availability) {
            o["transparency"] = e.availability == .free ? "transparent" : "opaque"
            o["status"] = e.availability == .tentative ? "tentative" : "confirmed"
        }
        if fields.contains(.sensitivity) {
            o["visibility"] = e.sensitivity.isPrivate ? "private" : "default"
        }
        if fields.contains(.reminders) {
            o["reminders"] = [
                "useDefault": false,
                "overrides": e.reminderMinutes.prefix(5).map { ["method": "popup", "minutes": $0] },
            ] as [String: Any]
        }
        if includeTag, let tag = e.syncTag {
            o["extendedProperties"] = ["private": encodeTag(tag)]
        }
        return o
    }
}
