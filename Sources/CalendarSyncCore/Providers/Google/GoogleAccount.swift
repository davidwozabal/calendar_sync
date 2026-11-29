import Foundation

/// A signed-in Google account: lists calendars and creates per-calendar providers.
public final class GoogleAccount: @unchecked Sendable {
    public static let baseURL = URL(string: "https://www.googleapis.com/calendar/v3")!

    public let session: OAuthSession
    public let http: HTTPClient
    let logger: SyncLogger?

    public init(session: OAuthSession, logger: SyncLogger? = nil) {
        self.session = session
        self.logger = logger
        self.http = HTTPClient(tokenProvider: session, logger: logger)
    }

    /// The primary calendar's id is the account's e-mail address, which avoids needing a
    /// separate userinfo scope.
    public func me() async throws -> AccountInfo {
        let r = try await http.get(Self.baseURL.appendingPathComponent("users/me/calendarList/primary"))
        let id = r.json["id"].string ?? ""
        return AccountInfo(displayName: r.json["summary"].string ?? id, email: id)
    }

    public func listCalendars() async throws -> [CalendarInfo] {
        var result: [CalendarInfo] = []
        var pageToken: String?
        repeat {
            let url = Self.baseURL.appendingPathComponent("users/me/calendarList").appendingQuery([
                "minAccessRole": "reader", "showHidden": "false", "maxResults": "250", "pageToken": pageToken,
            ])
            let r = try await http.get(url)
            for c in r.json["items"].array {
                guard let id = c["id"].string else { continue }
                let role = c["accessRole"].string ?? "reader"
                result.append(CalendarInfo(
                    id: id,
                    name: c["summaryOverride"].string ?? c["summary"].string ?? id,
                    isPrimary: c["primary"].bool ?? false,
                    canWrite: role == "owner" || role == "writer",
                    colorHex: c["backgroundColor"].string
                ))
            }
            pageToken = r.json["nextPageToken"].string
        } while pageToken != nil
        return result.sorted { ($0.isPrimary ? 0 : 1, $0.name) < ($1.isPrimary ? 0 : 1, $1.name) }
    }

    public func provider(calendarId: String, side: Side, displayName: String = "Google") -> GoogleCalendarProvider {
        GoogleCalendarProvider(http: http, calendarId: calendarId, side: side, displayName: displayName, logger: logger)
    }
}
