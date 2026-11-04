import Foundation

/// A signed-in Microsoft 365 account: lists calendars and creates per-calendar providers.
public final class GraphAccount: @unchecked Sendable {
    public static let baseURL = URL(string: "https://graph.microsoft.com/v1.0")!

    public let session: OAuthSession
    public let http: HTTPClient
    let logger: SyncLogger?

    public init(session: OAuthSession, logger: SyncLogger? = nil) {
        self.session = session
        self.logger = logger
        self.http = HTTPClient(tokenProvider: session, logger: logger)
        // ImmutableId: ids survive moves between folders. UTC + text bodies: predictable payloads.
        self.http.defaultHeaders["Prefer"] = GraphCalendarProvider.preferHeader
    }

    public func me() async throws -> AccountInfo {
        let r = try await http.get(Self.baseURL.appendingPathComponent("me").appendingQuery(["$select": "displayName,mail,userPrincipalName"]))
        let j = r.json
        return AccountInfo(displayName: j["displayName"].string ?? "", email: j["mail"].string ?? j["userPrincipalName"].string ?? "")
    }

    public func listCalendars() async throws -> [CalendarInfo] {
        var url: URL? = Self.baseURL.appendingPathComponent("me/calendars").appendingQuery(["$select": "id,name,isDefaultCalendar,canEdit,hexColor,owner", "$top": "100"])
        var result: [CalendarInfo] = []
        while let u = url {
            let r = try await http.get(u)
            for c in r.json["value"].array {
                guard let id = c["id"].string else { continue }
                result.append(CalendarInfo(id: id, name: c["name"].string ?? "Calendar", isPrimary: c["isDefaultCalendar"].bool ?? false, canWrite: c["canEdit"].bool ?? true, colorHex: c["hexColor"].string))
            }
            url = r.json["@odata.nextLink"].string.flatMap(URL.init(string:))
        }
        return result.sorted { ($0.isPrimary ? 0 : 1, $0.name) < ($1.isPrimary ? 0 : 1, $1.name) }
    }

    public func provider(calendarId: String?, side: Side, displayName: String = "Microsoft 365") -> GraphCalendarProvider {
        GraphCalendarProvider(http: http, calendarId: calendarId, side: side, displayName: displayName, logger: logger)
    }
}
