import Foundation

/// Whether macOS reaches the Exchange server for its accounts.
///
/// Why the app needs to know: it writes its copies into Apple Calendar, and macOS sends them on.
/// While macOS has lost the sign-in of an Exchange account, a copy written there stays on this Mac,
/// and macOS does not send it after the sign-in is back. Apple Calendar gives an app no sign of
/// that. So the app reads what the Exchange service of macOS notes in the system log about each
/// attempt to reach the server, and writes into such a calendar only after an attempt that worked.
///
/// The wording of those notes is Apple's and can change with a macOS update. It was read on
/// macOS 26.7 and 27.0. When the app finds no note it can read, it says so and does not guess.
public enum ExchangeReach: Equatable, Sendable {
    /// The service's last attempt got an answer from the server, at this time.
    case reached(Date)
    /// The service's last attempt failed, at this time: signed out, or no line to the server.
    case failed(Date)
    /// Nothing to go by. The text says why, as the end of a sentence.
    case unknown(String)

    public var isReached: Bool {
        if case .reached = self { return true }
        return false
    }
}

/// One note of the Exchange service, reduced to what the check needs.
public struct ExchangeLogEntry: Equatable, Sendable {
    public enum Outcome: String, Equatable, Sendable { case reached, failed }

    public var time: Date
    public var outcome: Outcome
    /// The account the note is about, as the log names it. Nil for a note that names none.
    public var account: String?

    public init(time: Date, outcome: Outcome, account: String? = nil) {
        self.time = time
        self.outcome = outcome
        self.account = account
    }
}

/// What became of something written into an Exchange calendar.
public enum ExchangeDelivery: Equatable, Sendable {
    /// It is known to have reached the server.
    case sent
    /// It cannot be told whether it reached the server: the account failed around the write, or a
    /// copy shows no id from the server long after. It may exist on this Mac only, or be at the
    /// server all the same. The app says so and asks. It does not write anything again by itself.
    case doubtful
    /// Not known yet. A later look may tell.
    case open
}

public enum ExchangeLog {
    public static let executable = "/usr/bin/log"

    /// Notes of the Exchange service only, and of those the ones about reaching the server.
    public static let predicate = #"process == "exchangesyncd" AND (eventMessage CONTAINS "service call" OR eventMessage CONTAINS "EXSProtocolSubscription" OR eventMessage CONTAINS "OAuth token renewal")"#

    /// The log is never read further back than this. A longer stretch takes many seconds to read.
    public static let longestSpan: TimeInterval = 24 * 3600
    /// How far before a write the notes are looked at. The app writes only after an attempt that
    /// worked, which lies a few seconds back and is found within this time.
    public static let spanBeforeWrite: TimeInterval = 120
    /// macOS sends a new event within a few seconds. Only an attempt that worked later than this
    /// after the write says that the account was working when the event went out.
    public static let delayBeforeConfirming: TimeInterval = 3

    public static func arguments(since: Date) -> [String] {
        ["show", "--start", "@\(Int(since.timeIntervalSince1970.rounded(.down)))", "--style", "ndjson", "--predicate", predicate]
    }

    /// What a note says about reaching the server, or nil if it says nothing about that.
    public static func outcome(of message: String) -> ExchangeLogEntry.Outcome? {
        // "#ExchangeSync Sync folder items service call with response (1):" is a call that worked.
        // Any other number is one that did not, such as (-1) while the account is signed out.
        if let call = message.range(of: "service call"),
           let open = message.range(of: "with response (", range: call.upperBound..<message.endIndex) {
            let rest = message[open.upperBound...]
            guard let close = rest.firstIndex(of: ")"), let code = Int(rest[..<close]) else { return nil }
            return code == 1 ? .reached : .failed
        }
        if message.contains("EXSProtocolSubscription") {
            // The line the server keeps open to announce changes.
            if message.contains("failed") { return .failed }
            if message.contains("received events") || message.contains("subscription successful") { return .reached }
            return nil
        }
        if message.contains("OAuth token renewal is NOT successful") { return .failed }
        return nil
    }

    private static let timestamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        return f
    }()

    private static let accountPrefix = "EXSEWSSyncProtocol-"

    /// Reads the output of `log show --style ndjson`: one JSON object per line. Lines that are
    /// something else, such as the count at the end, are passed over.
    public static func parse(_ output: String) -> [ExchangeLogEntry] {
        var entries: [ExchangeLogEntry] = []
        for line in output.split(whereSeparator: \.isNewline) {
            guard line.first == "{", let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = object["eventMessage"] as? String, let outcome = outcome(of: message),
                  let stamp = object["timestamp"] as? String, let time = timestamp.date(from: stamp) else { continue }
            let category = object["category"] as? String ?? ""
            let account = category.hasPrefix(accountPrefix) ? String(category.dropFirst(accountPrefix.count)) : nil
            entries.append(ExchangeLogEntry(time: time, outcome: outcome, account: account))
        }
        return entries.sorted { $0.time < $1.time }
    }

    /// The state the notes since `since` leave the accounts in. Each account goes by its last note,
    /// and a note that names no account counts for all of them. With several Exchange accounts on
    /// one Mac the worst one decides, because the log does not say which calendar belongs to which.
    public static func reach(from entries: [ExchangeLogEntry], since: Date) -> ExchangeReach {
        let recent = entries.filter { $0.time >= since }.sorted { $0.time < $1.time }
        guard !recent.isEmpty else { return .unknown("the Exchange service of macOS noted nothing in the system log") }
        let accounts = Set(recent.compactMap(\.account))
        let last: [ExchangeLogEntry]
        if accounts.isEmpty {
            last = [recent.last!]
        } else {
            last = accounts.compactMap { account in recent.last { $0.account == account || $0.account == nil } }
        }
        if let failure = last.filter({ $0.outcome == .failed }).map(\.time).max() { return .failed(failure) }
        return .reached(last.map(\.time).max()!)
    }

    /// What the notes say about something written at `time`. Which account a note is about makes
    /// no difference here: a failure of any of them casts doubt.
    public static func delivery(ofWriteAt time: Date, entries: [ExchangeLogEntry]) -> ExchangeDelivery {
        let earliest = time.addingTimeInterval(-spanBeforeWrite)
        let near = entries.filter { $0.time >= earliest }.sorted { $0.time < $1.time }
        // The last attempt that worked before the write. A failure before it was over by then.
        let lastGood = near.last { $0.outcome == .reached && $0.time <= time }?.time ?? earliest
        let confirming = time.addingTimeInterval(delayBeforeConfirming)
        // In order of time: a failure before the confirmation casts doubt, a failure after it does not.
        for entry in near where entry.time > lastGood {
            if entry.outcome == .failed { return .doubtful }
            if entry.time >= confirming { return .sent }
        }
        return .open
    }
}

public enum ExchangeLogError: Error, LocalizedError {
    case couldNotRun(String)
    case tookTooLong

    public var errorDescription: String? {
        switch self {
        case .couldNotRun(let why): return why
        case .tookTooLong: return "reading the system log took too long"
        }
    }
}

/// Runs the `log` tool of macOS. Reading the system log needs an administrator's account.
public enum ExchangeLogReader {
    /// The notes of the Exchange service since `since`.
    public static func entries(since: Date, timeout: TimeInterval = 40) async throws -> [ExchangeLogEntry] {
        let from = max(since, Date().addingTimeInterval(-ExchangeLog.longestSpan))
        let output = try await run(arguments: ExchangeLog.arguments(since: from), timeout: timeout)
        return ExchangeLog.parse(output)
    }

    private static func run(arguments: [String], timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: ExchangeLog.executable)
                process.arguments = arguments
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: ExchangeLogError.couldNotRun("the system log could not be read (\(error.localizedDescription))"))
                    return
                }
                // Ended from outside if it hangs. The flag tells that apart from an end of its own.
                let expired = Expired()
                let watchdog = DispatchWorkItem {
                    guard process.isRunning else { return }
                    expired.set()
                    process.terminate()
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
                // The error text is short. It is read on the side so that a full pipe cannot stall the tool.
                let errorText = ErrorText()
                let reading = DispatchGroup()
                reading.enter()
                DispatchQueue.global(qos: .utility).async {
                    errorText.set(String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
                    reading.leave()
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                reading.wait()
                watchdog.cancel()
                if expired.value {
                    continuation.resume(throwing: ExchangeLogError.tookTooLong)
                } else if process.terminationStatus != 0 {
                    let first = errorText.value.split(whereSeparator: \.isNewline).first.map(String.init) ?? "exit status \(process.terminationStatus)"
                    continuation.resume(throwing: ExchangeLogError.couldNotRun(describeFailure(first)))
                } else {
                    continuation.resume(returning: String(data: data, encoding: .utf8) ?? "")
                }
            }
        }
    }

    /// What the `log` tool said when it refused, with the usual reason added. It takes the rights
    /// of an administrator to read the system log, and the tool says so in more than one way.
    public static func describeFailure(_ line: String) -> String {
        let lower = line.lowercased()
        if lower.contains("operation not permitted") || lower.contains("must be admin") {
            return "the system log could not be read, which takes the rights of an administrator on this Mac (\(line))"
        }
        return "the system log could not be read (\(line))"
    }

    private final class Expired: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var value: Bool { lock.withLock { flag } }
        func set() { lock.withLock { flag = true } }
    }

    private final class ErrorText: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""
        var value: String { lock.withLock { text } }
        func set(_ new: String) { lock.withLock { text = new } }
    }
}

/// One look at the accounts: asks macOS to contact its servers, then reads what came of it.
public struct ExchangeAccountCheck: Sendable {
    public struct Look: Sendable {
        public var reach: ExchangeReach
        /// Every note read, also from before the look, for settling earlier writes.
        public var entries: [ExchangeLogEntry]
        /// When macOS was asked.
        public var asked: Date
    }

    /// Asks macOS to bring its accounts up to date with their servers.
    public var refresh: @Sendable () async -> Void
    public var readLog: @Sendable (_ since: Date) async throws -> [ExchangeLogEntry]
    public var sleep: @Sendable (TimeInterval) async -> Void
    public var now: @Sendable () -> Date
    /// A note this old still counts when asking brought no new one, as happens when macOS was asked
    /// only a moment ago.
    public var lookback: TimeInterval = 600
    /// How long to wait for the service to note what came of the asking. It usually takes a second.
    public var patience: TimeInterval = 12
    /// The service notes its first result about a second after being asked.
    public var firstWait: TimeInterval = 1
    /// A round of calls takes a moment. The verdict should rest on its end.
    public var settleWait: TimeInterval = 1.5

    public init(refresh: @escaping @Sendable () async -> Void,
                readLog: @escaping @Sendable (_ since: Date) async throws -> [ExchangeLogEntry] = { try await ExchangeLogReader.entries(since: $0) },
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.refresh = refresh
        self.readLog = readLog
        self.sleep = sleep
        self.now = now
    }

    /// - Parameter earliestWrite: the oldest write that still waits for its confirmation. The log is
    ///   read from there, so that the result can settle it.
    public func look(earliestWrite: Date? = nil) async -> Look {
        let asked = now()
        await refresh()
        var from = asked.addingTimeInterval(-lookback)
        if let earliestWrite { from = min(from, earliestWrite.addingTimeInterval(-ExchangeLog.spanBeforeWrite)) }
        from = max(from, asked.addingTimeInterval(-ExchangeLog.longestSpan))
        var entries: [ExchangeLogEntry] = []
        do {
            while true {
                await sleep(firstWait)
                entries = try await readLog(from)
                // The clocks of the log and of the app are the same, but a note can be stamped a
                // moment before the app took its time.
                if entries.contains(where: { $0.time >= asked.addingTimeInterval(-0.5) }) {
                    await sleep(settleWait)
                    entries = try await readLog(from)
                    break
                }
                if now().timeIntervalSince(asked) >= patience { break }
            }
        } catch {
            let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return Look(reach: .unknown(why), entries: [], asked: asked)
        }
        var reach = ExchangeLog.reach(from: entries, since: asked.addingTimeInterval(-lookback))
        if case .unknown(let why) = reach {
            reach = .unknown(why + " in the last \(Int(lookback / 60)) minutes")
        }
        return Look(reach: reach, entries: entries, asked: asked)
    }
}

/// What the app knows about the Exchange accounts its calendars belong to, for showing it.
public enum ExchangeStatus: Equatable, Sendable {
    /// No calendar of the sync belongs to an Exchange account, or the check is switched off.
    case notWatched
    /// macOS reached Exchange when the app last looked.
    case reached(checkedAt: Date)
    /// macOS could not reach Exchange: the account is signed out, or there is no line to the server.
    case unreachable(since: Date, checkedAt: Date)
    /// The app could not tell.
    case unknown(reason: String, checkedAt: Date)

    public init(_ reach: ExchangeReach, checkedAt: Date) {
        switch reach {
        case .reached: self = .reached(checkedAt: checkedAt)
        case .failed(let since): self = .unreachable(since: since, checkedAt: checkedAt)
        case .unknown(let reason): self = .unknown(reason: reason, checkedAt: checkedAt)
        }
    }

    /// Writing into an Exchange calendar has to wait.
    public var holdsWrites: Bool {
        switch self {
        case .notWatched, .reached: return false
        case .unreachable, .unknown: return true
        }
    }

    /// The same kind of state, whatever the times. A change of kind is worth a line in the log.
    public func isSameKind(as other: ExchangeStatus) -> Bool {
        switch (self, other) {
        case (.notWatched, .notWatched), (.reached, .reached), (.unreachable, .unreachable), (.unknown, .unknown): return true
        default: return false
        }
    }
}

/// The words for a sync or a change that has to wait.
public enum ExchangeGate {
    public enum Purpose: Sendable {
        /// A sync that was not started.
        case sync
        /// A single change the user asked for, such as an answer about a deleted event.
        case change
        /// A preview, which writes nothing and went ahead.
        case preview
    }

    /// Why nothing may be written now, or nil if writing may go ahead.
    public static func holdMessage(for reach: ExchangeReach, purpose: Purpose = .sync) -> String? {
        let consequence: String
        switch purpose {
        case .sync: consequence = "so nothing was synced"
        case .change: consequence = "so nothing was changed"
        case .preview: consequence = "so Sync Now would wait and write nothing"
        }
        switch reach {
        case .reached:
            return nil
        case .failed:
            return "macOS cannot reach Exchange right now, \(consequence). If the Exchange account asks for its password, sign in under System Settings, Internet Accounts. The next sync tries again."
        case .unknown(let reason):
            return "Could not tell whether macOS reaches Exchange, \(consequence): \(reason). The next sync tries again. The check can be switched off under Settings, Advanced."
        }
    }
}
