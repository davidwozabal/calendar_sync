import Foundation

/// Owns the token for one account: persists it, refreshes it when needed and runs the
/// interactive sign-in through the system browser and a loopback redirect.
public actor OAuthSession: TokenProvider {
    public let name: String
    public let client: OAuthClient
    private let storage: TokenStorage
    private let logger: SyncLogger?
    private var token: OAuthToken?
    private var loaded = false
    private var refreshTask: Task<OAuthToken, Error>?
    private var pendingServer: LoopbackServer?

    public init(name: String, client: OAuthClient, storage: TokenStorage, logger: SyncLogger? = nil) {
        self.name = name
        self.client = client
        self.storage = storage
        self.logger = logger
    }

    private var storageKey: String { "oauth.\(name)" }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let data = try? storage.load(key: storageKey) {
            token = try? JSONDecoder.sync.decode(OAuthToken.self, from: data)
        }
    }

    public var isSignedIn: Bool {
        loadIfNeeded()
        return token?.refreshToken != nil || (token.map { !$0.isExpiring() } ?? false)
    }

    public func currentToken() -> OAuthToken? {
        loadIfNeeded()
        return token
    }

    /// Returns a valid access token, refreshing it when it is about to expire.
    public func accessToken(forceRefresh: Bool = false) async throws -> String {
        loadIfNeeded()
        guard let t = token else { throw ProviderError.notAuthenticated(name) }
        if !forceRefresh && !t.isExpiring() { return t.accessToken }
        return try await refresh().accessToken
    }

    private func refresh() async throws -> OAuthToken {
        if let task = refreshTask { return try await task.value }
        guard let t = token else { throw ProviderError.notAuthenticated(name) }
        let task = Task<OAuthToken, Error> { [client] in
            try await client.refresh(t)
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            store(fresh)
            logger?.debug("Refreshed \(name) token; expires \(ISO8601.string(fresh.expiresAt))")
            return fresh
        } catch {
            logger?.error("Refreshing \(name) token failed: \(error.localizedDescription)")
            if case OAuthError.server(let msg) = error, msg.contains("invalid_grant") {
                // Refresh token revoked/expired: force a new sign-in.
                token = nil
                try? storage.delete(key: storageKey)
                throw ProviderError.notAuthenticated("\(name): session expired, please sign in again")
            }
            throw error
        }
    }

    private func store(_ t: OAuthToken) {
        token = t
        if let data = try? JSONEncoder.sync.encode(t) {
            do { try storage.save(key: storageKey, data: data) } catch { logger?.error("Could not save \(name) token: \(error.localizedDescription)") }
        }
    }

    /// Runs the browser-based sign-in. `openURL` is called with the authorization URL
    /// (the app passes `NSWorkspace.shared.open`).
    @discardableResult
    public func signIn(openURL: @Sendable @escaping (URL) -> Void, timeout: TimeInterval = 300) async throws -> OAuthToken {
        pendingServer?.cancel()
        let server = LoopbackServer()
        try server.start()
        pendingServer = server
        defer { server.stop(); pendingServer = nil }

        let redirect = server.redirectURI(host: client.config.redirectHost)
        let verifier = PKCE.randomVerifier()
        let state = PKCE.randomState()
        let url = client.authorizationURL(redirectURI: redirect, state: state, codeChallenge: PKCE.challenge(for: verifier))
        logger?.info("Opening browser for \(name) sign-in (redirect \(redirect.absoluteString))")
        openURL(url)

        let query = try await server.waitForCallback(timeout: timeout)
        if let err = query["error"] {
            throw OAuthError.server(query["error_description"] ?? err)
        }
        guard query["state"] == state else { throw OAuthError.stateMismatch }
        guard let code = query["code"] else { throw OAuthError.missingCode }
        let t = try await client.exchangeCode(code, redirectURI: redirect, codeVerifier: verifier)
        loaded = true
        store(t)
        logger?.info("Signed in to \(name)")
        return t
    }

    public func cancelSignIn() {
        pendingServer?.cancel()
        pendingServer = nil
    }

    public func signOut() async {
        loadIfNeeded()
        if let t = token { await client.revoke(t) }
        token = nil
        try? storage.delete(key: storageKey)
        logger?.info("Signed out of \(name)")
    }

    /// Installs a token obtained elsewhere (tests, CLI import).
    public func install(_ t: OAuthToken) {
        loaded = true
        store(t)
    }
}
