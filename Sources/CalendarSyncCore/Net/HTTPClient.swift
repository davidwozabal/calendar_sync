import Foundation

/// Supplies bearer tokens to `HTTPClient`.
public protocol TokenProvider: AnyObject, Sendable {
    func accessToken(forceRefresh: Bool) async throws -> String
}

public struct HTTPResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let data: Data

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public var json: JSON {
        (try? JSON(data: data)) ?? JSON(nil)
    }

    public var isSuccess: Bool { (200..<300).contains(status) }
}

/// URLSession wrapper with bearer auth, automatic token refresh on 401, and
/// exponential backoff on 429 / 5xx honouring `Retry-After`.
public final class HTTPClient: @unchecked Sendable {
    public let session: URLSession
    public let tokenProvider: TokenProvider?
    public let logger: SyncLogger?
    public var maxRetries: Int
    public var userAgent: String
    public var defaultHeaders: [String: String] = [:]
    /// Injected in tests to avoid real sleeping.
    public var sleeper: (TimeInterval) async -> Void = { secs in
        try? await Task.sleep(nanoseconds: UInt64(max(0, secs) * 1_000_000_000))
    }

    public init(session: URLSession = HTTPClient.makeSession(), tokenProvider: TokenProvider? = nil, logger: SyncLogger? = nil, maxRetries: Int = 5, userAgent: String = "CalendarSync/1.0 (macOS)") {
        self.session = session
        self.tokenProvider = tokenProvider
        self.logger = logger
        self.maxRetries = maxRetries
        self.userAgent = userAgent
    }

    public static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 300
        cfg.waitsForConnectivity = false
        cfg.httpCookieAcceptPolicy = .never
        return URLSession(configuration: cfg)
    }

    @discardableResult
    public func send(_ method: String, _ url: URL, headers: [String: String] = [:], body: Data? = nil, contentType: String? = "application/json", acceptNotFound: Bool = false) async throws -> HTTPResponse {
        var attempt = 0
        var refreshedOnce = false
        while true {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            for (k, v) in defaultHeaders { request.setValue(v, forHTTPHeaderField: k) }
            for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
            if let body {
                request.httpBody = body
                if let ct = contentType { request.setValue(ct, forHTTPHeaderField: "Content-Type") }
            }
            if let tp = tokenProvider {
                let token = try await tp.accessToken(forceRefresh: false)
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }

            let data: Data
            let http: HTTPURLResponse
            do {
                let (d, r) = try await session.data(for: request)
                guard let h = r as? HTTPURLResponse else { throw ProviderError.invalidResponse("not an HTTP response") }
                data = d; http = h
            } catch let e as ProviderError {
                throw e
            } catch {
                let ns = error as NSError
                let transient = ns.domain == NSURLErrorDomain && [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost, NSURLErrorNotConnectedToInternet, NSURLErrorDNSLookupFailed, NSURLErrorCannotFindHost].contains(ns.code)
                if transient && attempt < maxRetries {
                    attempt += 1
                    let delay = backoff(attempt: attempt, retryAfter: nil)
                    logger?.warning("\(method) \(url.path): \(ns.localizedDescription); retrying in \(Int(delay))s")
                    await sleeper(delay)
                    continue
                }
                throw ProviderError.network(error)
            }

            var hdrs: [String: String] = [:]
            for (k, v) in http.allHeaderFields { if let ks = k as? String, let vs = v as? String { hdrs[ks] = vs } }
            let response = HTTPResponse(status: http.statusCode, headers: hdrs, data: data)
            logger?.debug("\(method) \(url.absoluteString.prefix(160)) → \(http.statusCode)")

            switch http.statusCode {
            case 200..<300:
                return response
            case 401 where tokenProvider != nil && !refreshedOnce:
                refreshedOnce = true
                logger?.info("401 from \(url.host ?? ""); refreshing token and retrying")
                _ = try await tokenProvider!.accessToken(forceRefresh: true)
                continue
            case 404 where acceptNotFound:
                return response
            case 404:
                throw ProviderError.notFound
            case 410:
                throw ProviderError.http(status: 410, message: errorMessage(response))
            case 429, 500, 502, 503, 504:
                if attempt < maxRetries {
                    attempt += 1
                    let retryAfter = parseRetryAfter(response.header("Retry-After"))
                    let delay = backoff(attempt: attempt, retryAfter: retryAfter)
                    logger?.warning("\(method) \(url.path) → \(http.statusCode); retrying in \(Int(delay))s (\(attempt)/\(maxRetries))")
                    await sleeper(delay)
                    continue
                }
                if http.statusCode == 429 { throw ProviderError.rateLimited(retryAfter: parseRetryAfter(response.header("Retry-After"))) }
                throw ProviderError.http(status: http.statusCode, message: errorMessage(response))
            case 403:
                // Google reports per-user rate limits as 403 with a reason; treat those as retryable.
                let msg = errorMessage(response)
                if msg.contains("rateLimitExceeded") || msg.contains("userRateLimitExceeded") || msg.contains("quotaExceeded") {
                    if attempt < maxRetries {
                        attempt += 1
                        let delay = backoff(attempt: attempt, retryAfter: nil)
                        logger?.warning("\(method) \(url.path) → 403 rate limit; retrying in \(Int(delay))s")
                        await sleeper(delay)
                        continue
                    }
                    throw ProviderError.rateLimited(retryAfter: nil)
                }
                throw ProviderError.http(status: 403, message: msg)
            default:
                throw ProviderError.http(status: http.statusCode, message: errorMessage(response))
            }
        }
    }

    public func get(_ url: URL, headers: [String: String] = [:], acceptNotFound: Bool = false) async throws -> HTTPResponse {
        try await send("GET", url, headers: headers, body: nil, contentType: nil, acceptNotFound: acceptNotFound)
    }

    public func postJSON(_ url: URL, _ object: Any, headers: [String: String] = [:]) async throws -> HTTPResponse {
        try await send("POST", url, headers: headers, body: try JSON.encode(object))
    }

    public func patchJSON(_ url: URL, _ object: Any, headers: [String: String] = [:]) async throws -> HTTPResponse {
        try await send("PATCH", url, headers: headers, body: try JSON.encode(object))
    }

    public func putJSON(_ url: URL, _ object: Any, headers: [String: String] = [:]) async throws -> HTTPResponse {
        try await send("PUT", url, headers: headers, body: try JSON.encode(object))
    }

    public func delete(_ url: URL, headers: [String: String] = [:]) async throws -> HTTPResponse {
        try await send("DELETE", url, headers: headers, body: nil, contentType: nil, acceptNotFound: true)
    }

    // MARK: - Helpers

    func backoff(attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        if let ra = retryAfter { return min(ra, 120) + Double.random(in: 0...1) }
        let base = min(pow(2.0, Double(attempt - 1)), 32)
        return base + Double.random(in: 0...1)
    }

    func parseRetryAfter(_ value: String?) -> TimeInterval? {
        guard let v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        if let secs = TimeInterval(v) { return secs }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let d = f.date(from: v) { return max(0, d.timeIntervalSinceNow) }
        return nil
    }

    func errorMessage(_ r: HTTPResponse) -> String {
        let j = r.json
        if let m = j["error"]["message"].string {
            let code = j["error"]["code"].string ?? j["error"]["errors"][0]["reason"].string ?? ""
            return code.isEmpty ? m : "\(code): \(m)"
        }
        if let e = j["error"].string {
            return e + (j["error_description"].string.map { ": \($0)" } ?? "")
        }
        return String(data: r.data.prefix(300), encoding: .utf8) ?? "HTTP \(r.status)"
    }
}

public extension URL {
    /// Appends query items, percent-encoding values.
    func appendingQuery(_ items: [String: String?]) -> URL {
        var comps = URLComponents(url: self, resolvingAgainstBaseURL: false)!
        var existing = comps.queryItems ?? []
        for (k, v) in items.sorted(by: { $0.key < $1.key }) {
            guard let v else { continue }
            existing.append(URLQueryItem(name: k, value: v))
        }
        comps.queryItems = existing.isEmpty ? nil : existing
        // '+' must be encoded in values, otherwise it is read as a space by some servers.
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return comps.url!
    }
}

public enum FormEncoding {
    public static func encode(_ params: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = params.sorted(by: { $0.key < $1.key }).map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }
}
