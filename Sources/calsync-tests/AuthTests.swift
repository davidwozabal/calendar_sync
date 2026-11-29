import Foundation
import CalendarSyncCore

/// Scripted URLProtocol so HTTPClient can be tested without the network.
final class StubProtocol: URLProtocol {
    struct Stub { let status: Int; let headers: [String: String]; let body: Data }
    nonisolated(unsafe) static var queue: [Stub] = []
    nonisolated(unsafe) static var requests: [URLRequest] = []
    /// Request bodies arrive as streams inside URLProtocol; captured here per request.
    nonisolated(unsafe) static var bodies: [String] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        } else if let b = request.httpBody {
            body = b
        }
        Self.lock.lock()
        Self.requests.append(request)
        Self.bodies.append(String(decoding: body, as: UTF8.self))
        let stub = Self.queue.isEmpty ? Stub(status: 500, headers: [:], body: Data()) : Self.queue.removeFirst()
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func reset(_ stubs: [Stub]) {
        lock.lock(); queue = stubs; requests = []; bodies = []; lock.unlock()
    }

    static func session() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: cfg)
    }
}

final class FakeTokenProvider: TokenProvider, @unchecked Sendable {
    var current = "t1"
    var refreshes = 0
    func accessToken(forceRefresh: Bool) async throws -> String {
        if forceRefresh { refreshes += 1; current = "t\(refreshes + 1)" }
        return current
    }
}

enum AuthTests {
    static let all: [TestCase] = [
        TestCase(name: "auth: PKCE challenge matches RFC 7636 vector", body: pkce),
        TestCase(name: "auth: authorization URL and token parsing", body: oauthClient),
        TestCase(name: "auth: loopback server receives the redirect", body: loopback),
        TestCase(name: "http: retries 429 honouring Retry-After then succeeds", body: retry),
        TestCase(name: "http: refreshes token once on 401", body: unauthorized),
        TestCase(name: "http: 404 becomes notFound, error messages are parsed", body: errors),
        TestCase(name: "auth: session refreshes expiring token and persists it", body: session),
    ]

    static func pkce() async throws {
        expectEqual(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let v = PKCE.randomVerifier()
        expectEqual(v.count, 43)
        expect(v.allSatisfy { "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".contains($0) })
    }

    static func oauthClient() async throws {
        let cfg = OAuthEndpoints.microsoft(clientId: "client-123", tenant: "contoso.onmicrosoft.com")
        let client = OAuthClient(config: cfg)
        let url = client.authorizationURL(redirectURI: URL(string: "http://localhost:5555/callback")!, state: "st", codeChallenge: "ch")
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        expectEqual(comps.host, "login.microsoftonline.com")
        expectEqual(comps.path, "/contoso.onmicrosoft.com/oauth2/v2.0/authorize")
        let q = Dictionary(uniqueKeysWithValues: comps.queryItems!.map { ($0.name, $0.value ?? "") })
        expectEqual(q["client_id"], "client-123")
        expectEqual(q["redirect_uri"], "http://localhost:5555/callback")
        expectEqual(q["code_challenge_method"], "S256")
        expectEqual(q["response_mode"], "query")
        expect(q["scope"]!.contains("Calendars.ReadWrite"))

        let g = OAuthEndpoints.google(clientId: "g", clientSecret: "s")
        let gurl = OAuthClient(config: g).authorizationURL(redirectURI: URL(string: "http://127.0.0.1:1/callback")!, state: "s", codeChallenge: "c")
        expect(gurl.absoluteString.contains("access_type=offline"))
        expect(gurl.absoluteString.contains("prompt=consent"))
        // Must stay identical to the scopes listed in docs/SETUP-google.md.
        expect(gurl.absoluteString.contains("calendar.events"))
        expect(gurl.absoluteString.contains("calendar.calendarlist.readonly"))
        expect(!gurl.absoluteString.contains("calendar.readonly"))

        // Token exchange through the stubbed network.
        StubProtocol.reset([.init(status: 200, headers: ["Content-Type": "application/json"], body: Data("""
        {"access_token":"AT","refresh_token":"RT","expires_in":3599,"scope":"a b","token_type":"Bearer"}
        """.utf8))])
        let stubbed = OAuthClient(config: cfg, http: HTTPClient(session: StubProtocol.session()))
        let token = try await stubbed.exchangeCode("code", redirectURI: URL(string: "http://localhost:1/callback")!, codeVerifier: "v")
        expectEqual(token.accessToken, "AT")
        expectEqual(token.refreshToken, "RT")
        expect(token.expiresAt.timeIntervalSinceNow > 3000)
        let body = StubProtocol.bodies[0]
        expect(body.contains("grant_type=authorization_code"))
        expect(body.contains("code_verifier=v"))
        expect(!body.contains("client_secret"), "Microsoft public client must not send a secret")

        // Refresh keeps the old refresh token if none is returned; errors surface.
        StubProtocol.reset([.init(status: 200, headers: [:], body: Data("{\"access_token\":\"AT2\",\"expires_in\":60}".utf8))])
        let refreshed = try await stubbed.refresh(token)
        expectEqual(refreshed.refreshToken, "RT")
        expectEqual(refreshed.accessToken, "AT2")

        StubProtocol.reset([.init(status: 400, headers: [:], body: Data("{\"error\":\"invalid_grant\",\"error_description\":\"expired\"}".utf8))])
        do {
            _ = try await stubbed.refresh(token)
            expect(false, "expected an error")
        } catch OAuthError.server(let msg) {
            expect(msg.contains("invalid_grant"))
        }
    }

    static func loopback() async throws {
        let server = LoopbackServer()
        try server.start()
        expect(server.port > 0)
        let port = server.port
        let waiter = Task { try await server.waitForCallback(timeout: 10) }
        try await Task.sleep(nanoseconds: 50_000_000)
        // The browser hits a stray URL first (favicon), then the real redirect.
        let (_, r404) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/favicon.ico")!)
        expectEqual((r404 as? HTTPURLResponse)?.statusCode, 404)
        let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/callback?code=abc%2Bdef&state=xyz&session_state=1")!)
        expectEqual((response as? HTTPURLResponse)?.statusCode, 200)
        expect(String(decoding: data, as: UTF8.self).contains("Signed in"))
        let query = try await waiter.value
        expectEqual(query["code"], "abc+def")
        expectEqual(query["state"], "xyz")
        server.stop()
    }

    static func retry() async throws {
        StubProtocol.reset([
            .init(status: 429, headers: ["Retry-After": "3"], body: Data()),
            .init(status: 503, headers: [:], body: Data()),
            .init(status: 200, headers: [:], body: Data("{\"ok\":true}".utf8)),
        ])
        let client = HTTPClient(session: StubProtocol.session())
        var sleeps: [TimeInterval] = []
        client.sleeper = { secs in sleeps.append(secs) }
        let r = try await client.get(URL(string: "https://example.test/x")!)
        expectEqual(r.status, 200)
        expectEqual(r.json["ok"].bool, true)
        expectEqual(sleeps.count, 2)
        expect(sleeps[0] >= 3 && sleeps[0] < 4.5, "Retry-After honoured: \(sleeps[0])")
        expect(sleeps[1] >= 2 && sleeps[1] < 3.5, "exponential backoff: \(sleeps[1])")

        // Gives up after maxRetries.
        StubProtocol.reset(Array(repeating: .init(status: 429, headers: [:], body: Data()), count: 10))
        client.maxRetries = 2
        do {
            _ = try await client.get(URL(string: "https://example.test/x")!)
            expect(false, "expected rate limit error")
        } catch ProviderError.rateLimited { }
        expectEqual(StubProtocol.requests.count, 3)
    }

    static func unauthorized() async throws {
        StubProtocol.reset([
            .init(status: 401, headers: [:], body: Data()),
            .init(status: 200, headers: [:], body: Data("{}".utf8)),
        ])
        let tp = FakeTokenProvider()
        let client = HTTPClient(session: StubProtocol.session(), tokenProvider: tp)
        let r = try await client.get(URL(string: "https://example.test/me")!)
        expectEqual(r.status, 200)
        expectEqual(tp.refreshes, 1)
        expectEqual(StubProtocol.requests.count, 2)
        expectEqual(StubProtocol.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer t1")
        expectEqual(StubProtocol.requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer t2")

        // A second 401 is an error, not an endless loop.
        StubProtocol.reset([.init(status: 401, headers: [:], body: Data()), .init(status: 401, headers: [:], body: Data("{\"error\":{\"code\":\"InvalidAuthenticationToken\",\"message\":\"bad\"}}".utf8))])
        do {
            _ = try await client.get(URL(string: "https://example.test/me")!)
            expect(false, "expected error")
        } catch ProviderError.http(let status, let message) {
            expectEqual(status, 401)
            expect(message.contains("InvalidAuthenticationToken"))
        }
    }

    static func errors() async throws {
        StubProtocol.reset([.init(status: 404, headers: [:], body: Data())])
        let client = HTTPClient(session: StubProtocol.session())
        do {
            _ = try await client.get(URL(string: "https://example.test/x")!)
            expect(false, "expected notFound")
        } catch ProviderError.notFound { }

        StubProtocol.reset([.init(status: 404, headers: [:], body: Data())])
        let r = try await client.delete(URL(string: "https://example.test/x")!)
        expectEqual(r.status, 404, "delete tolerates 404")

        StubProtocol.reset([.init(status: 403, headers: [:], body: Data("{\"error\":{\"errors\":[{\"domain\":\"usageLimits\",\"reason\":\"forbiddenForServiceAccounts\"}],\"code\":403,\"message\":\"Nope\"}}".utf8))])
        do {
            _ = try await client.get(URL(string: "https://example.test/x")!)
            expect(false)
        } catch ProviderError.http(let status, let message) {
            expectEqual(status, 403)
            expect(message.contains("Nope"))
        }
    }

    static func session() async throws {
        let cfg = OAuthEndpoints.google(clientId: "g", clientSecret: "s")
        StubProtocol.reset([.init(status: 200, headers: [:], body: Data("{\"access_token\":\"NEW\",\"expires_in\":3600}".utf8))])
        let client = OAuthClient(config: cfg, http: HTTPClient(session: StubProtocol.session()))
        let storage = InMemoryTokenStorage()
        let s = OAuthSession(name: "test", client: client, storage: storage)
        await s.install(OAuthToken(accessToken: "OLD", refreshToken: "RT", expiresAt: Date().addingTimeInterval(30)))
        let t = try await s.accessToken()
        expectEqual(t, "NEW")
        let saved = try storage.load(key: "oauth.test")
        expect(saved != nil)
        let decoded = try JSONDecoder.sync.decode(OAuthToken.self, from: saved!)
        expectEqual(decoded.accessToken, "NEW")
        expectEqual(decoded.refreshToken, "RT", "refresh token carried over")
        let body = StubProtocol.bodies[0]
        expect(body.contains("client_secret=s"), "Google desktop clients send the (non-secret) secret")

        // Second call within validity: no network.
        StubProtocol.reset([])
        let t2 = try await s.accessToken()
        expectEqual(t2, "NEW")
        expectEqual(StubProtocol.requests.count, 0)

        let fresh = OAuthSession(name: "test", client: client, storage: storage)
        expect(await fresh.isSignedIn, "token loads from storage")
        await fresh.signOut()
        expect(!(await fresh.isSignedIn))
    }
}
