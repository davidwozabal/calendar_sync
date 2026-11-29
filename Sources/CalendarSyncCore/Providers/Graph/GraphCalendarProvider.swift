import Foundation

/// Microsoft Graph implementation of `CalendarProvider`.
///
/// Reads use `calendarView`, which expands recurring series into occurrences within the
/// window and supports `$expand` of extended properties (the delta endpoint does not).
/// Copies are tagged with one single-value extended property under our own GUID.
public final class GraphCalendarProvider: CalendarProvider, @unchecked Sendable {
    public let side: Side
    public let displayName: String
    let http: HTTPClient
    let calendarId: String?
    let logger: SyncLogger?

    /// MAPI named property that carries the `SyncTag`. One fixed name keeps the mailbox's
    /// named-property quota untouched.
    public static let tagPropertyId = "String {8F4B2C1E-6D3A-4E7F-9B0C-2A5D7E1F3C64} Name CalendarSyncTag"
    public static let preferHeader = "IdType=\"ImmutableId\", outlook.timezone=\"UTC\", outlook.body-content-type=\"text\""

    static let selectFields = [
        "id", "iCalUId", "subject", "bodyPreview", "body", "location", "start", "end", "isAllDay", "showAs",
        "sensitivity", "isCancelled", "isOrganizer", "organizer", "attendees", "responseStatus", "isReminderOn",
        "reminderMinutesBeforeStart", "seriesMasterId", "type", "originalStart", "lastModifiedDateTime",
        "createdDateTime", "changeKey", "webLink", "onlineMeeting", "onlineMeetingUrl", "categories",
    ].joined(separator: ",")

    public init(http: HTTPClient, calendarId: String?, side: Side, displayName: String, logger: SyncLogger? = nil) {
        self.http = http
        self.calendarId = calendarId
        self.side = side
        self.displayName = displayName
        self.logger = logger
    }

    var calendarBase: URL {
        if let id = calendarId, !id.isEmpty {
            return GraphAccount.baseURL.appendingPathComponent("me/calendars/\(id)")
        }
        return GraphAccount.baseURL.appendingPathComponent("me/calendar")
    }

    var expandTag: String { "singleValueExtendedProperties($filter=id eq '\(Self.tagPropertyId)')" }

    // MARK: - CalendarProvider

    public func listEvents(in window: DateInterval) async throws -> [SyncEvent] {
        var url: URL? = calendarBase.appendingPathComponent("calendarView").appendingQuery([
            "startDateTime": ISO8601.string(window.start),
            "endDateTime": ISO8601.string(window.end),
            "$select": Self.selectFields,
            "$expand": expandTag,
            "$top": "250",
        ])
        var events: [SyncEvent] = []
        var pages = 0
        while let u = url {
            let r = try await http.get(u)
            pages += 1
            for item in r.json["value"].array {
                if let e = GraphEventMapping.event(from: item) {
                    if e.isCancelled { continue }
                    events.append(e)
                }
            }
            url = r.json["@odata.nextLink"].string.flatMap(URL.init(string:))
            if pages > 200 { throw ProviderError.invalidResponse("too many pages") }
        }
        return events
    }

    public func getEvent(id: String) async throws -> SyncEvent? {
        let url = GraphAccount.baseURL.appendingPathComponent("me/events/\(id)").appendingQuery([
            "$select": Self.selectFields,
            "$expand": expandTag,
        ])
        do {
            let r = try await http.get(url)
            return GraphEventMapping.event(from: r.json)
        } catch ProviderError.notFound {
            return nil
        } catch ProviderError.http(let status, let message) where status == 400 && message.contains("ErrorInvalidIdMalformed") {
            return nil
        }
    }

    public func createEvent(_ event: SyncEvent) async throws -> SyncEvent {
        var body = GraphEventMapping.json(for: event, fields: Set(CopyField.allCases), includeTag: true)
        body["transactionId"] = UUID().uuidString
        body["responseRequested"] = false
        body["isOnlineMeeting"] = false
        let r = try await http.postJSON(calendarBase.appendingPathComponent("events"), body)
        guard let created = GraphEventMapping.event(from: r.json) else {
            throw ProviderError.invalidResponse("could not parse created event")
        }
        return created
    }

    public func updateEvent(id: String, with event: SyncEvent, fields: Set<CopyField>) async throws -> SyncEvent {
        let body = GraphEventMapping.json(for: event, fields: fields, includeTag: event.syncTag != nil)
        let r = try await http.patchJSON(GraphAccount.baseURL.appendingPathComponent("me/events/\(id)"), body)
        // PATCH responses omit expansions; re-read to get the stored representation incl. tag.
        if let fresh = try await getEvent(id: id) { return fresh }
        guard let updated = GraphEventMapping.event(from: r.json) else {
            throw ProviderError.invalidResponse("could not parse updated event")
        }
        return updated
    }

    public func deleteEvent(id: String) async throws {
        _ = try await http.delete(GraphAccount.baseURL.appendingPathComponent("me/events/\(id)"))
    }

    /// Exchange events hold a single reminder.
    public func storedForm(of event: SyncEvent) -> SyncEvent {
        var e = event
        if let earliest = e.reminderMinutes.min() { e.reminderMinutes = [earliest] }
        return e
    }
}

/// Conversions between Graph event JSON and `SyncEvent`.
public enum GraphEventMapping {
    static let utc = TimeZone(identifier: "UTC")!

    public static func event(from j: JSON) -> SyncEvent? {
        guard let id = j["id"].string else { return nil }
        guard let time = parseTime(j) else { return nil }

        var e = SyncEvent(id: id, title: j["subject"].string ?? "", time: time)
        e.iCalUID = j["iCalUId"].string
        if let content = j["body"]["content"].string {
            let type = j["body"]["contentType"].string?.lowercased() ?? "text"
            e.description = type == "html" || HTMLText.looksLikeHTML(content) ? HTMLText.plainText(fromHTML: content) : HTMLText.normalizeWhitespace(content)
        } else if let preview = j["bodyPreview"].string {
            e.description = HTMLText.normalizeWhitespace(preview)
        }
        if e.description?.isEmpty == true { e.description = nil }
        e.location = j["location"]["displayName"].string.flatMap { $0.isEmpty ? nil : $0 }
        e.availability = availability(from: j["showAs"].string)
        e.sensitivity = Sensitivity(rawValue: j["sensitivity"].string ?? "normal") ?? .normal
        e.isCancelled = j["isCancelled"].bool ?? false
        e.isOrganizer = j["isOrganizer"].bool ?? true
        if j["organizer"]["emailAddress"].exists {
            e.organizer = Attendee(name: j["organizer"]["emailAddress"]["name"].string, email: j["organizer"]["emailAddress"]["address"].string)
        }
        e.attendees = j["attendees"].array.compactMap { a in
            let email = a["emailAddress"]["address"].string
            let name = a["emailAddress"]["name"].string
            guard email != nil || name != nil else { return nil }
            return Attendee(name: name, email: email, isOptional: a["type"].string == "optional", response: response(from: a["status"]["response"].string))
        }
        e.myResponse = response(from: j["responseStatus"]["response"].string)
        if j["isReminderOn"].bool == true, let m = j["reminderMinutesBeforeStart"].int { e.reminderMinutes = [m] }
        e.seriesMasterId = j["seriesMasterId"].string
        e.originalStart = j["originalStart"].string.flatMap { ISO8601.parse($0, defaultTimeZone: utc) }
        e.lastModified = j["lastModifiedDateTime"].string.flatMap { ISO8601.parse($0, defaultTimeZone: utc) }
        e.created = j["createdDateTime"].string.flatMap { ISO8601.parse($0, defaultTimeZone: utc) }
        e.etag = j["changeKey"].string
        e.webLink = j["webLink"].string
        e.onlineMeetingURL = j["onlineMeeting"]["joinUrl"].string ?? j["onlineMeetingUrl"].string
        e.categories = j["categories"].array.compactMap(\.string)
        for p in j["singleValueExtendedProperties"].array where p["id"].string?.caseInsensitiveCompare(GraphCalendarProvider.tagPropertyId) == .orderedSame {
            e.syncTag = decodeTag(p["value"].string)
        }
        return e
    }

    static func parseTime(_ j: JSON) -> EventTime? {
        guard let s = j["start"]["dateTime"].string, let en = j["end"]["dateTime"].string else { return nil }
        let isAllDay = j["isAllDay"].bool ?? false
        if isAllDay {
            guard let sd = CalendarDay(string: s), let ed = CalendarDay(string: en) else { return nil }
            return .allDay(start: sd, endExclusive: ed > sd ? ed : sd.adding(days: 1))
        }
        let stz = timeZone(named: j["start"]["timeZone"].string) ?? utc
        let etz = timeZone(named: j["end"]["timeZone"].string) ?? stz
        guard let start = ISO8601.parse(s, defaultTimeZone: stz), let end = ISO8601.parse(en, defaultTimeZone: etz) else { return nil }
        return .timed(start: start, end: max(end, start), timeZone: nil)
    }

    static func timeZone(named name: String?) -> TimeZone? {
        guard let name else { return nil }
        if name == "UTC" || name == "tzone://Microsoft/Utc" { return utc }
        if let tz = TimeZone(identifier: name) { return tz }
        if let iana = WindowsTimeZones.iana(forWindows: name), let tz = TimeZone(identifier: iana) { return tz }
        return nil
    }

    static func availability(from s: String?) -> Availability {
        switch s {
        case "free": return .free
        case "tentative": return .tentative
        case "oof": return .outOfOffice
        case "workingElsewhere": return .workingElsewhere
        default: return .busy
        }
    }

    static func showAs(_ a: Availability) -> String {
        switch a {
        case .free: return "free"
        case .tentative: return "tentative"
        case .busy: return "busy"
        case .outOfOffice: return "oof"
        case .workingElsewhere: return "workingElsewhere"
        }
    }

    static func response(from s: String?) -> ResponseStatus? {
        switch s {
        case "none": return ResponseStatus.none
        case "organizer": return .organizer
        case "accepted": return .accepted
        case "tentativelyAccepted": return .tentative
        case "declined": return .declined
        case "notResponded": return .notResponded
        default: return nil
        }
    }

    // MARK: Tag encoding (one string: "1|<side>|<originId>|<seriesId>")

    public static func encodeTag(_ t: SyncTag) -> String {
        "\(t.version)|\(t.originSide.rawValue)|\(t.originId)|\(t.originSeriesId ?? "")"
    }

    public static func decodeTag(_ s: String?) -> SyncTag? {
        guard let s else { return nil }
        let parts = s.components(separatedBy: "|")
        guard parts.count >= 3, let v = Int(parts[0]), let side = Side(rawValue: parts[1]), !parts[2].isEmpty else { return nil }
        let series = parts.count > 3 && !parts[3].isEmpty ? parts[3] : nil
        return SyncTag(originSide: side, originId: parts[2], originSeriesId: series, version: v)
    }

    // MARK: SyncEvent -> JSON

    public static func json(for e: SyncEvent, fields: Set<CopyField>, includeTag: Bool) -> [String: Any] {
        var o: [String: Any] = [:]
        if fields.contains(.title) { o["subject"] = e.title }
        if fields.contains(.description) {
            o["body"] = ["contentType": "text", "content": e.description ?? ""]
        }
        if fields.contains(.location) {
            o["location"] = ["displayName": e.location ?? ""]
        }
        if fields.contains(.time) {
            switch e.time {
            case .allDay(let s, let en):
                o["isAllDay"] = true
                o["start"] = ["dateTime": "\(s)T00:00:00", "timeZone": "UTC"]
                o["end"] = ["dateTime": "\(en)T00:00:00", "timeZone": "UTC"]
            case .timed(let s, let en, _):
                o["isAllDay"] = false
                o["start"] = ["dateTime": ISO8601.localString(s, in: utc), "timeZone": "UTC"]
                o["end"] = ["dateTime": ISO8601.localString(en, in: utc), "timeZone": "UTC"]
            }
        }
        if fields.contains(.availability) { o["showAs"] = showAs(e.availability) }
        if fields.contains(.sensitivity) { o["sensitivity"] = e.sensitivity.rawValue }
        if fields.contains(.reminders) {
            if let m = e.reminderMinutes.min() {
                o["isReminderOn"] = true
                o["reminderMinutesBeforeStart"] = m
            } else {
                o["isReminderOn"] = false
            }
        }
        if includeTag, let tag = e.syncTag {
            o["singleValueExtendedProperties"] = [["id": GraphCalendarProvider.tagPropertyId, "value": encodeTag(tag)]]
        }
        return o
    }
}

/// Windows -> IANA time zone names for the zones Graph commonly reports.
public enum WindowsTimeZones {
    static let map: [String: String] = [
        "W. Europe Standard Time": "Europe/Berlin", "Central Europe Standard Time": "Europe/Budapest",
        "Central European Standard Time": "Europe/Warsaw", "Romance Standard Time": "Europe/Paris",
        "GMT Standard Time": "Europe/London", "Greenwich Standard Time": "Atlantic/Reykjavik",
        "E. Europe Standard Time": "Europe/Chisinau", "FLE Standard Time": "Europe/Kiev", "GTB Standard Time": "Europe/Bucharest",
        "Russian Standard Time": "Europe/Moscow", "Turkey Standard Time": "Europe/Istanbul", "Israel Standard Time": "Asia/Jerusalem",
        "Eastern Standard Time": "America/New_York", "Central Standard Time": "America/Chicago",
        "Mountain Standard Time": "America/Denver", "Pacific Standard Time": "America/Los_Angeles",
        "Alaskan Standard Time": "America/Anchorage", "Hawaiian Standard Time": "Pacific/Honolulu",
        "Atlantic Standard Time": "America/Halifax", "US Eastern Standard Time": "America/Indianapolis",
        "US Mountain Standard Time": "America/Phoenix", "Canada Central Standard Time": "America/Regina",
        "SA Pacific Standard Time": "America/Bogota", "SA Western Standard Time": "America/La_Paz",
        "E. South America Standard Time": "America/Sao_Paulo", "Argentina Standard Time": "America/Buenos_Aires",
        "Pacific SA Standard Time": "America/Santiago", "Central America Standard Time": "America/Guatemala",
        "Mexico Standard Time": "America/Mexico_City", "Central Standard Time (Mexico)": "America/Mexico_City",
        "India Standard Time": "Asia/Calcutta", "China Standard Time": "Asia/Shanghai", "Tokyo Standard Time": "Asia/Tokyo",
        "Korea Standard Time": "Asia/Seoul", "Singapore Standard Time": "Asia/Singapore", "Taipei Standard Time": "Asia/Taipei",
        "SE Asia Standard Time": "Asia/Bangkok", "Arabian Standard Time": "Asia/Dubai", "Arab Standard Time": "Asia/Riyadh",
        "Pakistan Standard Time": "Asia/Karachi", "West Asia Standard Time": "Asia/Tashkent", "Iran Standard Time": "Asia/Tehran",
        "AUS Eastern Standard Time": "Australia/Sydney", "AUS Central Standard Time": "Australia/Darwin",
        "W. Australia Standard Time": "Australia/Perth", "Cen. Australia Standard Time": "Australia/Adelaide",
        "E. Australia Standard Time": "Australia/Brisbane", "Tasmania Standard Time": "Australia/Hobart",
        "New Zealand Standard Time": "Pacific/Auckland", "South Africa Standard Time": "Africa/Johannesburg",
        "Egypt Standard Time": "Africa/Cairo", "W. Central Africa Standard Time": "Africa/Lagos",
        "E. Africa Standard Time": "Africa/Nairobi", "Morocco Standard Time": "Africa/Casablanca",
        "UTC": "UTC", "Coordinated Universal Time": "UTC",
    ]

    public static func iana(forWindows name: String) -> String? {
        map[name]
    }
}
