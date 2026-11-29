import Foundation

/// Known authorization servers.
public enum OAuthEndpoints {
    /// Microsoft identity platform (v2.0). `tenant` is "common", "organizations",
    /// "consumers" or a tenant id/domain.
    public static func microsoft(clientId: String, tenant: String = "common") -> OAuthConfig {
        OAuthConfig(
            authorizationEndpoint: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/authorize")!,
            tokenEndpoint: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token")!,
            revocationEndpoint: nil,
            clientId: clientId,
            clientSecret: nil,
            scopes: ["openid", "profile", "offline_access", "User.Read", "Calendars.ReadWrite"],
            // Entra treats http://localhost specially: any port is accepted for native clients.
            redirectHost: "localhost",
            extraAuthorizationParameters: ["response_mode": "query", "prompt": "select_account"]
        )
    }

    /// Google OAuth 2.0 for "Desktop app" clients (loopback redirect, PKCE, offline access).
    public static func google(clientId: String, clientSecret: String?) -> OAuthConfig {
        OAuthConfig(
            authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!,
            revocationEndpoint: URL(string: "https://oauth2.googleapis.com/revoke")!,
            clientId: clientId,
            clientSecret: clientSecret,
            scopes: ["https://www.googleapis.com/auth/calendar.events", "https://www.googleapis.com/auth/calendar.calendarlist.readonly"],
            redirectHost: "127.0.0.1",
            extraAuthorizationParameters: ["access_type": "offline", "prompt": "consent", "include_granted_scopes": "true"]
        )
    }
}
