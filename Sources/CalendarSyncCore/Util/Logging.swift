import Foundation

public enum LogLevel: Int, Comparable, Sendable, Codable {
    case debug = 0, info = 1, warning = 2, error = 3

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    public var label: String {
        switch self {
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .warning: return "WARN"
        case .error: return "ERROR"
        }
    }
}

public struct LogEntry: Sendable, Codable, Identifiable, Hashable {
    public var id: UUID = UUID()
    public var time: Date
    public var level: LogLevel
    public var message: String

    public init(time: Date = Date(), level: LogLevel, message: String) {
        self.time = time
        self.level = level
        self.message = message
    }
}

public protocol SyncLogger: AnyObject, Sendable {
    func log(_ level: LogLevel, _ message: String)
}

public extension SyncLogger {
    func debug(_ m: String) { log(.debug, m) }
    func info(_ m: String) { log(.info, m) }
    func warning(_ m: String) { log(.warning, m) }
    func error(_ m: String) { log(.error, m) }
}

/// Logger that prints to stderr and keeps the most recent entries in memory
/// (the app shows them in its Log tab). Optionally appends to a file.
public final class MemoryLogger: SyncLogger, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: [LogEntry] = []
    public let capacity: Int
    public var minimumLevel: LogLevel
    public var printToStderr: Bool
    public var fileURL: URL?
    public var onEntry: ((LogEntry) -> Void)?

    public init(capacity: Int = 2000, minimumLevel: LogLevel = .debug, printToStderr: Bool = true, fileURL: URL? = nil) {
        self.capacity = capacity
        self.minimumLevel = minimumLevel
        self.printToStderr = printToStderr
        self.fileURL = fileURL
    }

    public func log(_ level: LogLevel, _ message: String) {
        guard level >= minimumLevel else { return }
        let entry = LogEntry(level: level, message: message)
        let line = "\(ISO8601.string(entry.time)) \(level.label) \(message)"
        lock.lock()
        buffer.append(entry)
        if buffer.count > capacity { buffer.removeFirst(buffer.count - capacity) }
        let handler = onEntry
        // Under the lock: two lines written at the same moment would otherwise both start at the
        // end of the file as they found it, and one would overwrite the other.
        if let url = fileURL { appendLine(line, to: url) }
        lock.unlock()
        if printToStderr { FileHandle.standardError.write((line + "\n").data(using: .utf8)!) }
        handler?(entry)
    }

    public var entries: [LogEntry] {
        lock.lock(); defer { lock.unlock() }
        return buffer
    }

    public func clear() {
        lock.lock(); buffer.removeAll(); lock.unlock()
    }

    private func appendLine(_ line: String, to url: URL) {
        let data = (line + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
        }
    }
}
