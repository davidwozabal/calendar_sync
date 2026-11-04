import Foundation
import Network

public enum LoopbackServerError: Error, LocalizedError {
    case bindFailed(String)
    case timeout
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .bindFailed(let s): return "Could not open the local redirect listener: \(s)"
        case .timeout: return "Timed out waiting for the browser to redirect back"
        case .cancelled: return "Sign-in was cancelled"
        }
    }
}

/// Minimal HTTP/1.1 server bound to the loopback interface that waits for the OAuth
/// redirect (`GET /callback?code=…&state=…`), shows a small confirmation page and
/// returns the query parameters. Listens on both 127.0.0.1 and ::1 because
/// "localhost" may resolve to either.
public final class LoopbackServer: @unchecked Sendable {
    public let path: String
    public private(set) var port: UInt16 = 0
    private var listeners: [NWListener] = []
    private let queue = DispatchQueue(label: "calendarsync.loopback")
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var result: [String: String]?
    private var connections: [NWConnection] = []

    public var successHTML = """
    <!doctype html><html><head><meta charset="utf-8"><title>CalendarSync</title>
    <style>body{font-family:-apple-system,Helvetica,sans-serif;text-align:center;padding:60px;color:#222}</style></head>
    <body><h2>Signed in</h2><p>You can close this window and return to CalendarSync.</p></body></html>
    """
    public var errorHTML = """
    <!doctype html><html><head><meta charset="utf-8"><title>CalendarSync</title></head>
    <body style="font-family:-apple-system,Helvetica,sans-serif;text-align:center;padding:60px"><h2>Sign-in failed</h2><p>%@</p></body></html>
    """

    public init(path: String = "/callback") {
        self.path = path
    }

    deinit { stop() }

    /// Binds to an ephemeral port (or `preferredPort`) and starts accepting connections.
    public func start(preferredPort: UInt16 = 0) throws {
        let v4 = try makeListener(host: .ipv4(.loopback), port: preferredPort)
        let semaphore = DispatchSemaphore(value: 0)
        var failure: String?
        v4.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.port = v4.port?.rawValue ?? 0
                semaphore.signal()
            case .failed(let e):
                failure = e.localizedDescription
                semaphore.signal()
            case .cancelled:
                semaphore.signal()
            default: break
            }
        }
        v4.start(queue: queue)
        if semaphore.wait(timeout: .now() + 5) == .timedOut { v4.cancel(); throw LoopbackServerError.bindFailed("timeout") }
        if let f = failure { throw LoopbackServerError.bindFailed(f) }
        listeners.append(v4)

        // Best effort: also listen on ::1 with the same port.
        if let v6 = try? makeListener(host: .ipv6(.loopback), port: port) {
            v6.stateUpdateHandler = { state in
                if case .failed = state { v6.cancel() }
            }
            v6.start(queue: queue)
            listeners.append(v6)
        }
    }

    public var redirectURI: URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    public func redirectURI(host: String) -> URL {
        URL(string: "http://\(host):\(port)\(path)")!
    }

    /// Waits until the browser hits the callback URL.
    public func waitForCallback(timeout: TimeInterval = 300) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String: String], Error>) in
            lock.lock()
            if let r = result { lock.unlock(); cont.resume(returning: r); return }
            continuation = cont
            lock.unlock()
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(.failure(LoopbackServerError.timeout))
            }
        }
    }

    public func cancel() {
        finish(.failure(LoopbackServerError.cancelled))
        stop()
    }

    public func stop() {
        for l in listeners { l.cancel() }
        listeners.removeAll()
        lock.lock()
        let conns = connections
        connections.removeAll()
        lock.unlock()
        for c in conns { c.cancel() }
    }

    // MARK: - Internals

    private func makeListener(host: NWEndpoint.Host, port: UInt16) throws -> NWListener {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: host, port: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        let listener: NWListener
        do { listener = try NWListener(using: params) } catch { throw LoopbackServerError.bindFailed(error.localizedDescription) }
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        return listener
    }

    private func accept(_ conn: NWConnection) {
        lock.lock(); connections.append(conn); lock.unlock()
        conn.start(queue: queue)
        var buffer = Data()
        func receive() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self else { return }
                if let data { buffer.append(data) }
                if error != nil { conn.cancel(); return }
                if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                    self.handle(requestHead: head, on: conn)
                } else if isComplete || buffer.count > 65536 {
                    conn.cancel()
                } else {
                    receive()
                }
            }
        }
        receive()
    }

    private func handle(requestHead: String, on conn: NWConnection) {
        let requestLine = requestHead.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { respond(conn, status: "400 Bad Request", html: "Bad request"); return }
        let target = String(parts[1])
        guard let comps = URLComponents(string: "http://localhost\(target)"), comps.path == path else {
            respond(conn, status: "404 Not Found", html: "Not found")
            return
        }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] { query[item.name] = item.value ?? "" }
        if let err = query["error"] {
            let desc = query["error_description"] ?? err
            respond(conn, status: "200 OK", html: String(format: errorHTML, HTMLText.html(fromPlainText: desc)))
        } else {
            respond(conn, status: "200 OK", html: successHTML)
        }
        finish(.success(query))
    }

    private func respond(_ conn: NWConnection, status: String, html: String) {
        let body = Data(html.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var data = Data(head.utf8)
        data.append(body)
        conn.send(content: data, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func finish(_ outcome: Result<[String: String], Error>) {
        lock.lock()
        if result != nil && continuation == nil { lock.unlock(); return }
        if case .success(let r) = outcome { result = r }
        let cont = continuation
        continuation = nil
        lock.unlock()
        switch outcome {
        case .success(let r): cont?.resume(returning: r)
        case .failure(let e): cont?.resume(throwing: e)
        }
    }
}
