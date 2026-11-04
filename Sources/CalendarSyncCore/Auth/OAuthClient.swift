import Foundation

public struct OAuthToken: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var scope: String?
    public var idToken: String?
    public var tokenType: String

    public init(accessToken: String, refreshToken: String?, expiresAt: Date, scope: String? = nil, idToken: String? = nil, tokenType: String = "Bearer") {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
        self.idToken = idToken
        self.tokenType = tokenType
    }

    public func isExpiring(within seconds: TimeInterval = 120, now: Date = Date()) -> Bool {
        expiresAt.timeIntervalSince(now) < seconds
    }
}

public enum OAuthError: Error, LocalizedError {
    case stateMismatch
    case missingCode
    case server(String)
    case noRefreshToken
    case invalidTokenResponse(String)

    public var errorDescription: String? {
        switch self {
        case .stateMismatch: return "The sign-in response did not match the request (state mismatch)"
        case .missingCode: return "The sign-in response contained no authorization code"
        case .server(let s): return s
        case .noRefreshToken: return "No refresh token available; please sign in again"
        case .invalidTokenResponse(let s): return "Invalid token response: \(s)"
        }
    }
}

/// Static description of an OAuth 2.0 authorization server + client registration.
public struct OAuthConfig: Codable, Sendable, Equatable {
    public var authorizationEndpoint: URL
    public var tokenEndpoint: URL
    public var revocationEndpoint: URL?
    public var clientId: String
    /// Only Google issues one for desktop apps; it is not actually secret there.
    public var clientSecret: String?
    public var scopes: [String]
    /// Host used in the loopback redirect URI ("127.0.0.1" for Google, "localhost" for Microsoft).
    public var redirectHost: String
    public var extraAuthorizationParameters: [String: String]

    public init(authorizationEndpoint: URL, tokenEndpoint: URL, revocationEndpoint: URL? = nil, clientId: String, clientSecret: String? = nil, scopes: [String], redirectHost: String = "127.0.0.1", extraAuthorizationParameters: [String: String] = [:]) {
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.scopes = scopes
        self.redirectHost = redirectHost
        self.extraAuthorizationParameters = extraAuthorizationParameters
    }
}

/// Authorization-code flow with PKCE for public (native) clients.
public final class OAuthClient: @unchecked Sendable {
    public let config: OAuthConfig
    public let http: HTTPClient
    public var now: () -> Date = { Date() }

    public init(config: OAuthConfig, http: HTTPClient = HTTPClient()) {
        self.config = config
        self.http = http
    }

    public func authorizationURL(redirectURI: URL, state: String, codeChallenge: String) -> URL {
        var params: [String: String?] = [
            "client_id": config.clientId,
            "response_type": "code",
            "redirect_uri": redirectURI.absoluteString,
            "scope": config.scopes.joined(separator: " "),
            "state": state,
            "code_challenge": codeChallenge,
            "code_challenge_method": "S256",
        ]
        for (k, v) in config.extraAuthorizationParameters { params[k] = v }
        return config.authorizationEndpoint.appendingQuery(params)
    }

    public func exchangeCode(_ code: String, redirectURI: URL, codeVerifier: String) async throws -> OAuthToken {
        var params = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI.absoluteString,
            "client_id": config.clientId,
            "code_verifier": codeVerifier,
        ]
        if let secret = config.clientSecret { params["client_secret"] = secret }
        return try await tokenRequest(params, previousRefreshToken: nil)
    }

    public func refresh(_ token: OAuthToken) async throws -> OAuthToken {
        guard let rt = token.refreshToken else { throw OAuthError.noRefreshToken }
        var params = [
            "grant_type": "refresh_token",
            "refresh_token": rt,
            "client_id": config.clientId,
        ]
        if let secret = config.clientSecret { params["client_secret"] = secret }
        // Microsoft requires the scope on refresh to get a token for the same resource.
        params["scope"] = config.scopes.joined(separator: " ")
        return try await tokenRequest(params, previousRefreshToken: rt)
    }

    /// Best effort, single attempt: a failed revocation must not delay signing out.
    public func revoke(_ token: OAuthToken) async {
        guard let endpoint = config.revocationEndpoint else { return }
        let body = FormEncoding.encode(["token": token.refreshToken ?? token.accessToken])
        let oneShot = HTTPClient(session: http.session, tokenProvider: nil, logger: http.logger, maxRetries: 0)
        _ = try? await oneShot.send("POST", endpoint, body: body, contentType: "application/x-www-form-urlencoded")
    }

    private func tokenRequest(_ params: [String: String], previousRefreshToken: String?) async throws -> OAuthToken {
        let body = FormEncoding.encode(params)
        let response: HTTPResponse
        do {
            response = try await http.send("POST", config.tokenEndpoint, body: body, contentType: "application/x-www-form-urlencoded")
        } catch ProviderError.http(_, let message) {
            throw OAuthError.server(message)
        }
        return try Self.parseToken(response.json, previousRefreshToken: previousRefreshToken, now: now())
    }

    static func parseToken(_ j: JSON, previousRefreshToken: String?, now: Date) throws -> OAuthToken {
        if let err = j["error"].string {
            throw OAuthError.server(err + (j["error_description"].string.map { ": \($0)" } ?? ""))
        }
        guard let access = j["access_token"].string else { throw OAuthError.invalidTokenResponse(j.description.prefix(200).description) }
        let expiresIn = j["expires_in"].double ?? 3600
        return OAuthToken(
            accessToken: access,
            refreshToken: j["refresh_token"].string ?? previousRefreshToken,
            expiresAt: now.addingTimeInterval(expiresIn),
            scope: j["scope"].string,
            idToken: j["id_token"].string,
            tokenType: j["token_type"].string ?? "Bearer"
        )
    }
}
