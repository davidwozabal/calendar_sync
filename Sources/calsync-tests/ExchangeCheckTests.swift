import Foundation
import EventKit
import CalendarSyncCore

/// The check that macOS reaches Exchange before the app writes into an Exchange calendar, and what
/// happens to a copy that was written while it could not. See `ExchangeReach`.
enum ExchangeCheckTests {
    static let all: [TestCase] = [
        TestCase(name: "exchange: the notes of the system log are read as reached or failed", body: parsing),
        TestCase(name: "exchange: the last note of each account decides", body: reach),
        TestCase(name: "exchange: a write counts as sent only with a working account before and after", body: delivery),
        TestCase(name: "exchange: a look waits for the note that follows its asking", body: looking),
        TestCase(name: "exchange: a look says so when the log shows nothing or cannot be read", body: lookingBlind),
        TestCase(name: "exchange: the words for a sync that waits", body: gateWords),
        TestCase(name: "exchange: unconfirmed writes are settled by what Apple Calendar shows; a copy without the server's id becomes a question", body: settling),
        TestCase(name: "exchange: writes into a watched calendar are recorded until confirmed", body: recording),
        TestCase(name: "exchange: a copy the user did not find in Outlook is made again", body: remaking),
        TestCase(name: "exchange: making a copy again waits for an edit to be carried over", body: remakeAfterEdit),
        TestCase(name: "exchange: a copy to make again that is gone raises no question", body: remakeMissing),
        TestCase(name: "exchange: a failure while making a copy again leaves no question behind", body: remakeFailure),
        TestCase(name: "exchange: a refused log names the usual reason", body: logRefusal),
        TestCase(name: "marks: what Apple Calendar keeps under other names is read without assuming it is there", body: namedValues),
        TestCase(name: "marks: reading them from a new event that is not saved does no harm", body: marksOfNewEvent),
    ]

    private static func logRefusal() async throws {
        // What the tool says to an account that is not an administrator's, on different versions of macOS.
        let refused = ExchangeLogReader.describeFailure("log: Could not open local log store: Operation not permitted")
        expectEqual(refused, "the system log could not be read, which takes the rights of an administrator on this Mac (log: Could not open local log store: Operation not permitted)")
        expect(ExchangeLogReader.describeFailure("log: Must be admin to run 'show' command").contains("rights of an administrator"))
        expectEqual(ExchangeLogReader.describeFailure("exit status 64"), "the system log could not be read (exit status 64)")
        // As the Sync tab then words it.
        let hold = ExchangeGate.holdMessage(for: .unknown(refused)) ?? ""
        expect(hold.hasPrefix("Could not tell whether macOS reaches Exchange, so nothing was synced: the system log could not be read, which takes the rights of an administrator"), hold)
    }

    /// Stands in for an object of Apple Calendar with a few of its names.
    private final class Marked: NSObject {
        @objc var externalID: String? = "AAMkAD"
        @objc var externalModificationTag: String?
        @objc var syncError: Int = 0
        @objc var isNewItemThatFailedToPut: Bool = true
        @objc var lastSyncEndDate: Date? = Date(timeIntervalSince1970: 1_800_000_000)
        @objc var sourceError: NSError? = NSError(domain: "Sample", code: 7)
        @objc var lastSyncErrorUserInfo: NSDictionary? = ["b": 1, "a": 2]
        @objc var syncToken: Data? = Data([1, 2, 3])
        @objc var odd: NSObject? = NSObject()
        /// Not values: one does something and answers nothing, one takes the place of a plain name.
        var acted = false
        @objc func syncNow() { acted = true }
        @objc var plain: String? = "plain"
        @objc func getPlain() -> String? { acted = true; return "another" }
    }

    private static func namedValues() async throws {
        let object = Marked()
        expectEqual(NamedValue.read("externalID", from: object), .text("AAMkAD"))
        expectEqual(NamedValue.read("externalModificationTag", from: object), .empty)
        expectEqual(NamedValue.read("syncError", from: object), .number(0))
        expectEqual(NamedValue.read("isNewItemThatFailedToPut", from: object), .number(1))
        expectEqual(NamedValue.read("lastSyncEndDate", from: object), .date(Date(timeIntervalSince1970: 1_800_000_000)))
        expectEqual(NamedValue.read("sourceError", from: object), .error(domain: "Sample", code: 7))
        expectEqual(NamedValue.read("lastSyncErrorUserInfo", from: object), .keys(["a", "b"]))
        expectEqual(NamedValue.read("syncToken", from: object), .bytes(3))
        expectEqual(NamedValue.read("odd", from: object), .other("NSObject"))
        // A name this version of macOS does not have is no error, and no answer either.
        expectEqual(NamedValue.read("modifiedProperties", from: object), .notOffered)
        expectEqual(NamedValue.notOffered.isPresent, nil)
        expectEqual(NamedValue.empty.isPresent, false)
        expectEqual(NamedValue.text("x").isPresent, true)
        // What goes into a report: the kind and the size, never the value.
        expectEqual(NamedValue.text("AAMkAD").summary, "text of 6")
        expectEqual(NamedValue.error(domain: "Sample", code: 7).summary, "error Sample 7")
        expectEqual(NamedValue.keys(["a", "b"]).summary, "keys a+b")
        expectEqual(ServerMarks.read(from: object).summary, "server id text of 6, change tag none, sync error 0, failed to put 1, changed fields not offered")
        // A look must never set something off: what answers nothing is not called, and neither is a
        // name that reading by name would swap for another method.
        expectEqual(NamedValue.read("syncNow", from: object), .notPlain)
        expectEqual(NamedValue.read("plain", from: object), .notPlain)
        expect(!object.acted, "a look called something that is not a plain value")
        expectEqual(NamedValue.notPlain.summary, "a not a plain value")
        // The list of names for a report takes names only, and calls nothing either.
        expectEqual(EventKitDiagnostics.offeredNames(of: object),
                    ["externalID", "externalModificationTag", "isNewItemThatFailedToPut", "lastSyncEndDate", "lastSyncErrorUserInfo", "syncError", "syncNow", "syncToken"])
        expect(!object.acted, "listing the names called something")
        object.externalID = ""
        expectEqual(NamedValue.read("externalID", from: object), .empty, "an empty text is nothing")
        object.syncToken = Data()
        expectEqual(NamedValue.read("syncToken", from: object), .empty)
    }

    private static func marksOfNewEvent() async throws {
        // An event that exists in memory only. No calendar is read for this, and none is asked for.
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        let marks = ServerMarks.read(from: event)
        expect(marks.serverId.isPresent != true, "an event that was never saved cannot have the server's id: \(marks.summary)")
        expect(marks.changeTag.isPresent != true, marks.summary)
        // The names read from an account and a calendar must not trip over a calendar either.
        let calendar = EKCalendar(for: .event, eventStore: store)
        for name in EventKitDiagnostics.calendarNames + EventKitDiagnostics.sourceNames { _ = NamedValue.read(name, from: calendar).summary }
        // The line for the log and the report, with the public ids by length and a short print.
        let line = ServerMarks.line(for: event)
        expect(line.hasPrefix("public id ") && line.contains(", event id ") && line.hasSuffix(marks.summary), line)
        _ = EventKitDiagnostics.offeredNames(of: event)
        _ = EventKitDiagnostics.offeredNames(of: calendar)
        // An account that exists in memory only stands in for a real one here.
        let source = (EKSource.self as NSObject.Type).init()
        for name in EventKitDiagnostics.sourceNames { expect(NamedValue.read(name, from: source) != .notPlain, "\(name) of an account is not a plain value on this macOS") }
        _ = EventKitDiagnostics.offeredNames(of: source)
        for name in EventKitDiagnostics.moreEventNames { expect(NamedValue.read(name, from: event) != .notPlain, "\(name) of an event is not a plain value on this macOS") }
    }

    // MARK: - Reading the log

    /// Account ids as the log shows them. Made up.
    private static let work = "11111111-2222-3333-4444-555555555555"
    private static let other = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

    /// One line of `log show --style ndjson`, with the keys the real ones carry.
    private static func line(_ stamp: String, _ message: String, category: String, subsystem: String = "com.apple.exchangesync") -> String {
        let object: [String: Any] = [
            "timezoneName": "", "messageType": "Default", "eventType": "logEvent", "source": NSNull(), "userID": 501,
            "subsystem": subsystem, "category": category, "threadID": 27_077_917,
            "backtrace": ["frames": [["imageOffset": 184_200, "imageUUID": "1E42254B-933F-3B8B-B5B5-05D35766B4D7"]]],
            "processImagePath": "/System/Library/PrivateFrameworks/ExchangeSync.framework/Versions/A/exchangesyncd",
            "timestamp": stamp, "eventMessage": message, "processID": 74913, "machTimestamp": 1_234_567,
        ]
        return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private static func parsing() async throws {
        let sync = "EXSEWSSyncProtocol-\(work)"
        let binding = "ExchangeServiceBinding"
        let output = [
            "Timestamp               Ty Process[PID:TID]",
            line("2026-11-29 08:41:13.775100+0100", "EXSProtocolSubscription failed with valid network connection.", category: sync),
            line("2026-11-29 08:41:27.272000+0100", "#ExchangeSync Sync folder items service call with response (-1): ", category: sync),
            line("2026-11-29 08:42:25.001000+0100", "Account <private> changed", category: "EXSEventKitDataConsumer-\(work)"),
            line("2026-11-29 08:42:32.388000+0100", "#ExchangeSync Sync folder items service call with response (1): ", category: sync),
            line("2026-11-29 08:42:40.000000+0100", "#ExchangeSync Sync folder hierarchy service call with response (1): ", category: sync),
            line("2026-11-29 08:44:31.981000+0100", "EXSProtocolSubscription reports subscription successful.", category: sync),
            line("2026-11-29 08:45:00.000000+0100", "EXSProtocolSubscription received events with 1 folderChanges and 1 folders with itemChanges.", category: sync),
            line("2026-11-29 08:46:00.000000+0100", "#ExchangeSync Delete item service call for \"AAMkADk0\" with response (1): ", category: sync),
            line("2026-11-29 08:47:00.000000+0100", "<EWSExchangeServiceBinding: 0x7aaeb1200> OAuth token renewal is NOT successful.", category: binding, subsystem: "com.apple.ExchangeWebServices"),
            line("2026-11-29 08:47:01.000000+0100", "<EWSExchangeServiceBinding: 0x7aaeb1200> renew OAuth token because it has not been renewed.", category: binding, subsystem: "com.apple.ExchangeWebServices"),
            line("2026-11-29 08:48:00.000000+0100", "<EWSExchangeServiceBinding: 0x7aaeb1200> OAuth token renewal is successful.", category: binding, subsystem: "com.apple.ExchangeWebServices"),
            line("2026-11-29 08:49:00.000000+0100", "#ExchangeSync Sync folder items service call with response (soon): ", category: sync),
            "{\"count\":12,\"finished\":1}",
            "{ not json",
            "",
        ].joined(separator: "\n")
        let entries = ExchangeLog.parse(output)
        expectEqual(entries.map(\.outcome), [.failed, .failed, .reached, .reached, .reached, .reached, .reached, .failed])
        // The time zone in the stamp is taken into account, and so are the fractions of a second.
        guard entries.count == 8, let first = ISO8601.parse("2026-11-29T07:41:13Z"), let third = ISO8601.parse("2026-11-29T07:42:32Z") else { return }
        expect(abs(entries[0].time.timeIntervalSince(first) - 0.775) < 0.002, "\(entries[0].time.timeIntervalSince(first))")
        expect(abs(entries[1].time.timeIntervalSince(entries[0].time) - 13.497) < 0.002, "to a millisecond")
        expect(abs(entries[2].time.timeIntervalSince(third) - 0.388) < 0.002)
        expectEqual(entries.prefix(7).map(\.account), Array(repeating: Optional(work), count: 7))
        expectEqual(entries.last?.account, nil, "a note about the sign-in names no account")

        // Lines out of order come back in order of time.
        let shuffled = ExchangeLog.parse([
            line("2026-11-29 09:00:02.000000+0100", "#ExchangeSync Sync folder items service call with response (1): ", category: sync),
            line("2026-11-29 09:00:01.000000+0100", "EXSProtocolSubscription failed with valid network connection.", category: sync),
        ].joined(separator: "\n"))
        expectEqual(shuffled.map(\.outcome), [.failed, .reached])

        expectEqual(ExchangeLog.outcome(of: "#ExchangeSync Sync folder items service call with response (1):"), .reached)
        expectEqual(ExchangeLog.outcome(of: "#ExchangeSync Sync folder items service call with response (-1):"), .failed)
        expectEqual(ExchangeLog.outcome(of: "#ExchangeSync Sync folder items service call with response (2):"), .failed, "only 1 is known to mean that it worked")
        expectEqual(ExchangeLog.outcome(of: "EXSProtocolSubscription failed without network connection."), .failed)
        expectEqual(ExchangeLog.outcome(of: "pushing items [<private>]"), nil)
        expectEqual(ExchangeLog.outcome(of: "a service call that says nothing more"), nil)

        // What the tool is asked for: a start time in seconds, one JSON object per line, this service only.
        let arguments = ExchangeLog.arguments(since: Date(timeIntervalSince1970: 1_800_000_000.9))
        expectEqual(Array(arguments.prefix(5)), ["show", "--start", "@1800000000", "--style", "ndjson"])
        expect(arguments.last?.contains("process == \"exchangesyncd\"") == true)
    }

    static func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

    private static func reached(_ seconds: TimeInterval, _ account: String? = work) -> ExchangeLogEntry {
        ExchangeLogEntry(time: at(seconds), outcome: .reached, account: account)
    }

    private static func failed(_ seconds: TimeInterval, _ account: String? = work) -> ExchangeLogEntry {
        ExchangeLogEntry(time: at(seconds), outcome: .failed, account: account)
    }

    private static func reach() async throws {
        func verdict(_ entries: [ExchangeLogEntry], since: TimeInterval = -600) -> ExchangeReach {
            ExchangeLog.reach(from: entries, since: at(since))
        }
        if case .unknown = verdict([]) {} else { expect(false, "nothing in the log is not a yes") }
        expectEqual(verdict([reached(-30), failed(-10)]), .failed(at(-10)))
        expectEqual(verdict([failed(-30), reached(-10)]), .reached(at(-10)), "signed in again")
        expectEqual(verdict([failed(-10), reached(-30)]), .failed(at(-10)), "the order of the lines does not matter")
        // What lies further back than asked for does not count, good or bad.
        if case .unknown = verdict([reached(-700)]) {} else { expect(false, "an old success is not a yes") }
        expectEqual(verdict([failed(-700), reached(-10)]), .reached(at(-10)))
        // Two Exchange accounts: the log does not say which calendar belongs to which, so the worse one decides.
        expectEqual(verdict([failed(-40, other), reached(-10)]), .failed(at(-40)))
        expectEqual(verdict([reached(-40, other), reached(-10)]), .reached(at(-10)))
        expectEqual(verdict([failed(-50, other), reached(-40, other), reached(-10)]), .reached(at(-10)))
        // A failed sign-in names no account and counts for every one of them.
        expectEqual(verdict([reached(-40, other), reached(-30), failed(-10, nil)]), .failed(at(-10)))
        expectEqual(verdict([failed(-40, nil), reached(-30, other), reached(-10)]), .reached(at(-10)))
        expectEqual(verdict([reached(-30, nil), failed(-10, nil)]), .failed(at(-10)))
        expect(ExchangeReach.reached(at(0)).isReached && !ExchangeReach.failed(at(0)).isReached && !ExchangeReach.unknown("x").isReached)
    }

    private static func delivery() async throws {
        func outcome(_ entries: [ExchangeLogEntry]) -> ExchangeDelivery {
            ExchangeLog.delivery(ofWriteAt: at(0), entries: entries)
        }
        // The morning of 29 November 2026 as the system log has it: signed out since midnight, a
        // sync at 08:41:26, the password entered a minute later. Those copies never left the Mac.
        let morning = [failed(-193), failed(-12.7), failed(0.8), failed(2.2), failed(14.2), reached(66), reached(68)]
        expectEqual(outcome(morning), .doubtful)
        // An ordinary sync: the account answered before the write, and again a few seconds after it.
        expectEqual(outcome([reached(-7), reached(-6.9), reached(9)]), .sent)
        // An answer that came too soon after the write says nothing about it yet.
        expectEqual(outcome([reached(-7), reached(1)]), .open)
        expectEqual(outcome([reached(-7)]), .open)
        expectEqual(outcome([]), .open, "an unreadable log confirms nothing and condemns nothing")
        // Signed in again before the write: what failed earlier was over by then.
        expectEqual(outcome([failed(-20), reached(-7), reached(9)]), .sent)
        // The account dropped out between the look and the write.
        expectEqual(outcome([reached(-10), failed(-4), reached(9)]), .doubtful)
        expectEqual(outcome([reached(-7), failed(1), reached(9)]), .doubtful)
        expectEqual(outcome([reached(-7), reached(1), failed(2), reached(9)]), .doubtful)
        // No look in the two minutes before the write, and a failure in them.
        expectEqual(outcome([reached(-300), failed(-60), reached(9)]), .doubtful)
        expectEqual(outcome([failed(-300), reached(9)]), .sent, "a failure long before the write is not about it")
        // Once confirmed, a failure later on is a new matter.
        expectEqual(outcome([reached(-7), reached(9), failed(300)]), .sent)
        // Another account failing casts doubt as well.
        expectEqual(outcome([reached(-7), failed(2, other), reached(9)]), .doubtful)
    }

    // MARK: - Looking

    /// A system log and a clock under the test's control. Reading takes time, as the real tool does.
    final class FakeLog: @unchecked Sendable {
        private let lock = NSLock()
        private var time: Date
        private var entries: [ExchangeLogEntry] = []
        private var sinceValues: [Date] = []
        private var refreshCount = 0
        private var readFailure: Error?
        /// What the Exchange service notes each time macOS is asked to refresh, a moment later.
        private var answer: ExchangeLogEntry.Outcome?
        private var answersLeft = Int.max
        private var answerAfterwards: ExchangeLogEntry.Outcome?

        init(start: Date) { time = start }

        var now: Date { lock.withLock { time } }
        var reads: [Date] { lock.withLock { sinceValues } }
        var refreshes: Int { lock.withLock { refreshCount } }

        func add(_ entry: ExchangeLogEntry) { lock.withLock { entries.append(entry) } }
        func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
        func fail(with error: Error?) { lock.withLock { readFailure = error } }
        /// From now on every refresh is answered this way; nil means the service notes nothing.
        func answerRefresh(_ outcome: ExchangeLogEntry.Outcome?) {
            lock.withLock { answer = outcome; answersLeft = .max; answerAfterwards = nil }
        }
        /// The next `count` refreshes are answered one way, all later ones the other way.
        func answerRefresh(_ outcome: ExchangeLogEntry.Outcome, times count: Int, then later: ExchangeLogEntry.Outcome) {
            lock.withLock { answer = outcome; answersLeft = count; answerAfterwards = later }
        }

        func refresh() {
            lock.withLock {
                refreshCount += 1
                if answersLeft == 0 { answer = answerAfterwards; answersLeft = .max }
                if answersLeft != .max { answersLeft -= 1 }
                if let answer { entries.append(ExchangeLogEntry(time: time.addingTimeInterval(0.8), outcome: answer, account: ExchangeCheckTests.work)) }
            }
        }

        func read(since: Date) throws -> [ExchangeLogEntry] {
            try lock.withLock {
                sinceValues.append(since)
                time = time.addingTimeInterval(1.3)
                if let readFailure { throw readFailure }
                return entries.filter { $0.time >= since && $0.time <= time }.sorted { $0.time < $1.time }
            }
        }

        var check: ExchangeAccountCheck {
            ExchangeAccountCheck(refresh: { self.refresh() }, readLog: { try self.read(since: $0) },
                                 sleep: { self.advance($0) }, now: { self.now })
        }
    }

    private static func looking() async throws {
        // The service answers within a second. The look reads once more, so that it sees the end of
        // the round of calls and not its first line.
        var log = FakeLog(start: at(0))
        log.answerRefresh(.reached)
        var look = await log.check.look()
        expectEqual(look.reach, .reached(at(0.8)))
        expectEqual(look.asked, at(0))
        expectEqual(log.refreshes, 1)
        expectEqual(log.reads, [at(-600), at(-600)], "ten minutes back, read twice")

        // Signed out: the same asking brings failed calls, and that is the verdict at once.
        log = FakeLog(start: at(0))
        log.add(reached(-200))
        log.answerRefresh(.failed)
        look = await log.check.look()
        expectEqual(look.reach, .failed(at(0.8)))
        expectEqual(look.entries.count, 2)

        // macOS was asked only a moment ago and does not go to the server again. The look waits a
        // few seconds for a note, then goes by the one from before.
        log = FakeLog(start: at(0))
        log.add(reached(-90))
        look = await log.check.look()
        expectEqual(look.reach, .reached(at(-90)))
        expectEqual(log.reads.count, 6, "it kept reading for about twelve seconds")
        expect(log.now.timeIntervalSince(at(0)) < 16)
        // Had that earlier note been a failure, the answer is no.
        log = FakeLog(start: at(0))
        log.add(reached(-200))
        log.add(failed(-90))
        expectEqual(await log.check.look().reach, .failed(at(-90)))

        // With a write waiting for its confirmation, the log is read from two minutes before it,
        // but never further back than a day.
        log = FakeLog(start: at(0))
        log.answerRefresh(.reached)
        _ = await log.check.look(earliestWrite: at(-3600))
        expectEqual(log.reads.first, at(-3600 - 120))
        log = FakeLog(start: at(0))
        log.answerRefresh(.reached)
        _ = await log.check.look(earliestWrite: at(-5 * 86400))
        expectEqual(log.reads.first, at(-86400))
        log = FakeLog(start: at(0))
        log.answerRefresh(.reached)
        _ = await log.check.look(earliestWrite: at(-30))
        expectEqual(log.reads.first, at(-600), "a recent write does not shorten the look back")
    }

    private static func lookingBlind() async throws {
        // Nothing in the log at all: no yes.
        var log = FakeLog(start: at(0))
        var look = await log.check.look()
        guard case .unknown(let why) = look.reach else { expect(false, "expected no verdict"); return }
        expect(why.contains("noted nothing") && why.contains("10 minutes"), why)
        // A success from longer ago than the look back is read, since a write waits, but is no yes.
        log = FakeLog(start: at(0))
        log.add(reached(-900))
        look = await log.check.look(earliestWrite: at(-1000))
        expectEqual(look.entries.count, 1)
        if case .unknown = look.reach {} else { expect(false, "a success from fifteen minutes ago is not a yes") }
        // The log cannot be read, as for an account that is not an administrator's.
        log = FakeLog(start: at(0))
        log.answerRefresh(.reached)
        log.fail(with: ExchangeLogError.couldNotRun("the system log could not be read (Must be admin to run 'show' command)"))
        look = await log.check.look()
        expectEqual(look.reach, .unknown("the system log could not be read (Must be admin to run 'show' command)"))
        expect(look.entries.isEmpty)
        expectEqual(log.reads.count, 1, "it does not keep trying")
        expectEqual(ExchangeLogError.tookTooLong.errorDescription, "reading the system log took too long")
    }

    private static func gateWords() async throws {
        expectEqual(ExchangeGate.holdMessage(for: .reached(at(0))), nil)
        let signedOut = ExchangeGate.holdMessage(for: .failed(at(0))) ?? ""
        expect(signedOut.hasPrefix("macOS cannot reach Exchange right now, so nothing was synced."), signedOut)
        expect(signedOut.contains("Internet Accounts"))
        expect((ExchangeGate.holdMessage(for: .failed(at(0)), purpose: .change) ?? "").contains("so nothing was changed"))
        expect((ExchangeGate.holdMessage(for: .failed(at(0)), purpose: .preview) ?? "").contains("so Sync Now would wait and write nothing"))
        let blind = ExchangeGate.holdMessage(for: .unknown("the system log could not be read (x)")) ?? ""
        expect(blind.hasPrefix("Could not tell whether macOS reaches Exchange, so nothing was synced: the system log could not be read (x)."), blind)
        expect(blind.contains("Settings, Advanced"), "it says where the check can be switched off")

        expectEqual(ExchangeStatus(.reached(at(-5)), checkedAt: at(0)), .reached(checkedAt: at(0)))
        expectEqual(ExchangeStatus(.failed(at(-5)), checkedAt: at(0)), .unreachable(since: at(-5), checkedAt: at(0)))
        expectEqual(ExchangeStatus(.unknown("x"), checkedAt: at(0)), .unknown(reason: "x", checkedAt: at(0)))
        expect(!ExchangeStatus.notWatched.holdsWrites && !ExchangeStatus.reached(checkedAt: at(0)).holdsWrites)
        expect(ExchangeStatus.unreachable(since: at(0), checkedAt: at(0)).holdsWrites && ExchangeStatus.unknown(reason: "x", checkedAt: at(0)).holdsWrites)
        expect(ExchangeStatus.reached(checkedAt: at(0)).isSameKind(as: .reached(checkedAt: at(9))))
        expect(!ExchangeStatus.reached(checkedAt: at(0)).isSameKind(as: .notWatched))

        // A sync that was not started reads as waiting, not as failed.
        var held = SyncReport(started: at(0))
        held.held = true
        held.fatalError = signedOut
        expectEqual(held.summaryLine, signedOut)
        var broken = SyncReport(started: at(0))
        broken.fatalError = "Could not list events: x"
        expectEqual(broken.summaryLine, "Failed: Could not list events: x")
        var remade = SyncReport(started: at(0))
        remade.remade = 2
        expectEqual(remade.changeSummary, "2 made again")
        expectEqual(remade.changes, 2)
        var total = SyncReport(started: at(0))
        total.merge(remade, label: "Family")
        expectEqual(total.remade, 2)
        expectEqual(total.parts, ["Family: 2 made again"])
    }

    // MARK: - The record of unconfirmed writes

    private static func mapping(_ origin: String, copy: String) -> Mapping {
        Mapping(originSide: .b, originId: origin, copyId: copy, originFingerprint: "f", copyFingerprint: "f",
                originStart: at(86400), originTitle: origin, lastSyncedAt: at(0))
    }

    private static func settling() async throws {
        var state = SyncState()
        state.mappings = [mapping("o1", copy: "c1"), mapping("o2", copy: "c2"), mapping("o3", copy: "c3"), mapping("o4", copy: "c4")]
        // Three new copies and one changed one. The second was written a second after the first,
        // so the first, once it is seen with its id, is no witness for it; see `NeighbourRule`.
        for key in ["b:o1", "b:o3"] { state.noteUnconfirmedCopy(key, at: at(1), isNew: true) }
        state.noteUnconfirmedCopy("b:o2", at: at(2), isNew: true)
        state.noteUnconfirmedCopy("b:o4", at: at(1), isNew: false)
        state.unconfirmedWrites = [UnconfirmedWrite(side: .a, time: at(1), action: "W1"), UnconfirmedWrite(side: .a, time: at(50), action: "W2")]
        expectEqual(state.earliestUnconfirmedWrite, at(1))
        expectEqual(state.unconfirmedCopyIds(on: .a), ["c1", "c2", "c3", "c4"])
        expectEqual(state.waitingNewCopyIds(on: .a), ["c1", "c2", "c3"])
        expect(state.waitingNewCopyIds(on: .b).isEmpty)

        // A look twenty seconds on. The account has been to its server since: one copy carries the
        // server's id, one does not yet, one is gone from the calendar.
        let standing: [String: CopyStanding] = ["c1": .onServer, "c2": .notYet, "c3": .missing, "c4": .onServer]
        let round = [AccountStanding(lastStart: at(10), lastEnd: at(11))]
        func look(_ state: inout SyncState, at time: TimeInterval, reached: Bool = true) -> SyncState.Settlement {
            state.settleUnconfirmed(standing: { standing[$0.copyId] }, accounts: round, reached: reached, now: at(time), doubtAfter: 600)
        }
        let first = look(&state, at: 20)
        expectEqual(first.confirmed, 3, "the copy with the id, the changed copy and the write before the round")
        expectEqual(first.inDoubt, 0)
        expect(first.doubtfulWrites.isEmpty)
        expect(first.noted && first.changedSomething)
        expectEqual(Set(state.unconfirmedCopies.keys), ["b:o2"])
        expectEqual(state.unconfirmedCreates, ["b:o2"])
        expectEqual(state.waitingSince, ["b:o2": at(20)], "its clock starts with the first look that found the account at work")
        expectEqual(state.unconfirmedWrites.map(\.action), ["W2"], "no round since that write")
        // The copy that is gone has nothing left to confirm. Its record is dropped without counting
        // it as arrived, and the app does not ask whether it arrived: the next sync asks about the
        // deletion.
        expect(state.unconfirmedCopies["b:o3"] == nil && state.copiesInDoubt["b:o3"] == nil)
        expect(state.remakesApproved.isEmpty)

        // Nine minutes later nothing has changed: still waiting, and nothing is counted twice.
        let second = look(&state, at: 560)
        expect(!second.changedSomething)
        expectEqual(state.waitingSince["b:o2"], at(20), "the clock is not started again")

        // Ten minutes after it was first seen waiting, with the account at work, it still shows no
        // id. That does not say it is missing at the server, so it is put to the user and nothing
        // is marked to be made again.
        var due = state
        let given = look(&due, at: 620)
        expectEqual(given.inDoubt, 1)
        expectEqual(due.copiesInDoubt, ["b:o2": .noId])
        expect(due.remakesApproved.isEmpty, "only the user's answer makes a copy again")
        expect(due.unconfirmedCopies.isEmpty && due.unconfirmedCreates.isEmpty && due.waitingSince.isEmpty)
        expectEqual(due.copyIdsInDoubt(on: .a), ["c2"])
        expect(due.copyIdsInDoubt(on: .b).isEmpty && due.copyIdsToRemake(on: .a).isEmpty)
        expect(due.hasWritesToSettle)
        // Later looks leave the question as it is, however long it stays open.
        expectEqual(look(&due, at: 5_000).inDoubt, 0)
        expectEqual(due.copiesInDoubt, ["b:o2": .noId])
        expect(due.remakesApproved.isEmpty)

        // The user's two answers. "It is there": the question is over and nothing is made again.
        var there = due
        expect(there.answerCopyInDoubt("b:o2", .isThere))
        expect(there.copiesInDoubt.isEmpty && there.remakesApproved.isEmpty && there.unconfirmedCopies["b:o2"] == nil)
        expect(!there.answerCopyInDoubt("b:o2", .makeAgain), "an answer to a question that is over changes nothing")
        expect(there.remakesApproved.isEmpty)
        // "It is missing": the next sync makes it again.
        var missing = due
        expect(missing.answerCopyInDoubt("b:o2", .makeAgain))
        expect(missing.copiesInDoubt.isEmpty)
        expectEqual(missing.remakesApproved, ["b:o2": .noId])
        expectEqual(missing.copyIdsToRemake(on: .a), ["c2"])
        expect(!missing.answerCopyInDoubt("b:o1", .makeAgain), "no answer for a copy that was never in doubt")
        expectEqual(missing.remakesApproved, ["b:o2": .noId])

        // The id shows up after all, hours later. Then the copy has arrived: the question ends by
        // itself, and so does an answer to make it again.
        let arrived: [String: CopyStanding] = ["c2": .onServer]
        var late = due
        let ended = late.settleUnconfirmed(standing: { arrived[$0.copyId] }, accounts: round, reached: true, now: at(20_000), doubtAfter: 600)
        expectEqual(ended.confirmed, 1)
        expect(late.copiesInDoubt.isEmpty && late.remakesApproved.isEmpty)
        // A question or an answer alone is reason enough for the next look to read the copies.
        var only = SyncState()
        expect(!only.hasWritesToSettle)
        only.copiesInDoubt = ["b:o2": .noId]
        expect(only.hasWritesToSettle)
        only.copiesInDoubt = [:]
        only.remakesApproved = ["b:o2": .noId]
        expect(only.hasWritesToSettle)
        var lateAnswer = missing
        let called = lateAnswer.settleUnconfirmed(standing: { arrived[$0.copyId] }, accounts: round, reached: true, now: at(20_000), doubtAfter: 600)
        expectEqual(called.confirmed, 1)
        expect(lateAnswer.remakesApproved.isEmpty, "a copy that carries the server's id is not made again")
        // A copy in doubt that is gone from the calendar leaves nothing to ask. One the user told
        // the app to make again stays marked: the next sync makes it.
        let gone: [String: CopyStanding] = ["c2": .missing]
        var deleted = due
        expect(deleted.settleUnconfirmed(standing: { gone[$0.copyId] }, accounts: round, reached: true, now: at(20_000), doubtAfter: 600).noted)
        expect(deleted.copiesInDoubt.isEmpty && deleted.remakesApproved.isEmpty)
        var deletedAnswer = missing
        _ = deletedAnswer.settleUnconfirmed(standing: { gone[$0.copyId] }, accounts: round, reached: true, now: at(20_000), doubtAfter: 600)
        expectEqual(deletedAnswer.remakesApproved, ["b:o2": .noId])
        // A look that could not read the copies changes nothing.
        var blind = due
        expect(!blind.settleUnconfirmed(standing: { _ in nil }, accounts: round, reached: true, now: at(20_000), doubtAfter: 600).changedSomething)
        expectEqual(blind.copiesInDoubt, ["b:o2": .noId])

        // A look that finds the account out of reach clears the clock instead. However long the
        // account stays out, nothing is given up meanwhile.
        let down = look(&state, at: 300, reached: false)
        expect(down.noted && down.inDoubt == 0)
        expectEqual(state.waitingSince["b:o2"], nil)
        expect(!look(&state, at: 90_000, reached: false).changedSomething)
        expectEqual(Set(state.unconfirmedCopies.keys), ["b:o2"])
        // Back at work, the copy gets its ten minutes from then on.
        expect(look(&state, at: 90_100).noted)
        expectEqual(state.waitingSince["b:o2"], at(90_100))
        expectEqual(look(&state, at: 90_650).inDoubt, 0)
        let fourth = look(&state, at: 90_700)
        expectEqual(fourth.inDoubt, 1)
        expectEqual(state.copiesInDoubt, ["b:o2": .noId])
        expect(state.unconfirmedCopies.isEmpty && state.unconfirmedCreates.isEmpty && state.waitingSince.isEmpty)
        // A copy the user is asked about that was written again and is in doubt again is not
        // counted as new. Its record is dropped all the same, and that has to reach the file.
        state.noteUnconfirmedCopy("b:o2", at: at(91_000), isNew: true)
        state.waitingSince["b:o2"] = at(91_000)
        let askedAgain = look(&state, at: 91_700)
        expectEqual(askedAgain.inDoubt, 0)
        expect(askedAgain.changedSomething, "the dropped record is saved")
        expect(state.unconfirmedCopies.isEmpty)
        expectEqual(state.copiesInDoubt, ["b:o2": .noId])
        // Nor is one the user has answered already asked about a second time. The app changed
        // that copy meanwhile and the change is not confirmed, so the id no longer calls the
        // answer off.
        var answered = state
        expect(answered.answerCopyInDoubt("b:o2", .makeAgain))
        answered.noteUnconfirmedCopy("b:o2", at: at(92_000), isNew: false)
        answered.waitingSince["b:o2"] = at(92_000)
        let secondTime = look(&answered, at: 92_700)
        expectEqual(secondTime.inDoubt, 0)
        expect(secondTime.changedSomething)
        expect(answered.copiesInDoubt.isEmpty && answered.unconfirmedCopies.isEmpty)
        expectEqual(answered.remakesApproved, ["b:o2": .change])
        // An answer for a new copy that was written anew stays the kind it was.
        var answeredNew = state
        expect(answeredNew.answerCopyInDoubt("b:o2", .makeAgain))
        answeredNew.noteUnconfirmedCopy("b:o2", at: at(92_000), isNew: true)
        answeredNew.waitingSince["b:o2"] = at(92_000)
        expectEqual(look(&answeredNew, at: 92_700).inDoubt, 0)
        expectEqual(answeredNew.remakesApproved, ["b:o2": .noId])

        // A copy that carries the server's id and was changed just as the account failed. The copy
        // is there, but its change may not have left this Mac. The id says nothing about that, so
        // this question does not end by itself: not with the id in view, and not when the account
        // works again.
        var changed = SyncState()
        changed.mappings = [mapping("o5", copy: "c5")]
        changed.noteUnconfirmedCopy("b:o5", at: at(100), isNew: false)
        let present: [String: CopyStanding] = ["c5": .onServer]
        let broken = [AccountStanding(lastStart: at(103), lastEnd: at(104), error: 7)]
        let raised = changed.settleUnconfirmed(standing: { present[$0.copyId] }, accounts: broken, reached: false, now: at(106), doubtAfter: 600)
        expectEqual(raised.inDoubt, 1)
        expectEqual(raised.confirmed, 0)
        expectEqual(changed.copiesInDoubt, ["b:o5": .change])
        expect(changed.unconfirmedCopies.isEmpty && changed.remakesApproved.isEmpty)
        let stillOut = changed.settleUnconfirmed(standing: { present[$0.copyId] }, accounts: broken, reached: false, now: at(700), doubtAfter: 600)
        expect(!stillOut.changedSomething, "nothing is called arrived while the account is out")
        let working = [AccountStanding(lastStart: at(900), lastEnd: at(901))]
        let backAgain = changed.settleUnconfirmed(standing: { present[$0.copyId] }, accounts: working, reached: true, now: at(905), doubtAfter: 600)
        expectEqual(backAgain.confirmed, 0, "a round after the sign-in is back does not send what was written before")
        expectEqual(changed.copiesInDoubt, ["b:o5": .change])
        // The user's word to make it again is not called off by the id either.
        var redo = changed
        expect(redo.answerCopyInDoubt("b:o5", .makeAgain))
        expectEqual(redo.remakesApproved, ["b:o5": .change])
        let kept = redo.settleUnconfirmed(standing: { present[$0.copyId] }, accounts: working, reached: true, now: at(2_000), doubtAfter: 600)
        expect(!kept.changedSomething)
        expectEqual(redo.remakesApproved, ["b:o5": .change])
        // "It is there" ends it, as for any question.
        expect(changed.answerCopyInDoubt("b:o5", .isThere))
        expect(changed.copiesInDoubt.isEmpty && changed.remakesApproved.isEmpty)
        // The same when a look could not read the copy at all and the account failed: no id is
        // known, so the question is of the kind that stays.
        var unread = SyncState()
        unread.mappings = [mapping("o5", copy: "c5")]
        unread.noteUnconfirmedCopy("b:o5", at: at(100), isNew: true)
        expectEqual(unread.settleUnconfirmed(standing: { _ in nil }, accounts: broken, reached: false, now: at(106), doubtAfter: 600).inDoubt, 1)
        expectEqual(unread.copiesInDoubt, ["b:o5": .change])
        // A copy without the server's id that the app changed. After its time the question is about
        // the change: an id that shows up later says that the server has the copy, not that it
        // has the change. So this question does not end by itself either.
        var changedNoId = SyncState()
        changedNoId.mappings = [mapping("o8", copy: "c8")]
        changedNoId.noteUnconfirmedCopy("b:o8", at: at(100), isNew: false)
        let withoutId: [String: CopyStanding] = ["c8": .notYet]
        let sound = [AccountStanding(lastStart: at(110), lastEnd: at(111))]
        let seenWaiting = changedNoId.settleUnconfirmed(standing: { withoutId[$0.copyId] }, accounts: sound, reached: true, now: at(120), doubtAfter: 600)
        expect(seenWaiting.noted && seenWaiting.inDoubt == 0)
        let afterItsTime = changedNoId.settleUnconfirmed(standing: { withoutId[$0.copyId] }, accounts: sound, reached: true, now: at(800), doubtAfter: 600)
        expectEqual(afterItsTime.inDoubt, 1)
        expectEqual(changedNoId.copiesInDoubt, ["b:o8": .change])
        let withId: [String: CopyStanding] = ["c8": .onServer]
        let idShown = changedNoId.settleUnconfirmed(standing: { withId[$0.copyId] }, accounts: sound, reached: true, now: at(9_000), doubtAfter: 600)
        expectEqual(idShown.confirmed, 0)
        expectEqual(changedNoId.copiesInDoubt, ["b:o8": .change])
        // A question for a missing id turns into the kind that stays once a change is in doubt too.
        // With the copy unread it stays the one question it was.
        var turned = SyncState()
        turned.mappings = [mapping("o5", copy: "c5")]
        turned.copiesInDoubt = ["b:o5": .noId]
        turned.noteUnconfirmedCopy("b:o5", at: at(100), isNew: false)
        var seen = turned
        let turn = turned.settleUnconfirmed(standing: { _ in nil }, accounts: broken, reached: false, now: at(106), doubtAfter: 600)
        expectEqual(turn.inDoubt, 0, "it is one question, not two")
        expect(turn.noted)
        expectEqual(turned.copiesInDoubt, ["b:o5": .change])
        expectEqual(turn.confirmed, 0)
        // With the id in view, the question for the missing id is over and the one about the
        // change is raised in its place. Nothing is called arrived.
        let swap = seen.settleUnconfirmed(standing: { present[$0.copyId] }, accounts: broken, reached: false, now: at(106), doubtAfter: 600)
        expectEqual(swap.inDoubt, 1)
        expectEqual(swap.confirmed, 0)
        expectEqual(seen.copiesInDoubt, ["b:o5": .change])

        // An answer to make a copy again can be taken back until a sync has done it. The question
        // is open again, of the kind it was.
        var back = SyncState()
        back.mappings = [mapping("o5", copy: "c5"), mapping("o6", copy: "c6")]
        back.copiesInDoubt = ["b:o5": .noId, "b:o6": .change]
        expect(back.answerCopyInDoubt("b:o5", .makeAgain) && back.answerCopyInDoubt("b:o6", .makeAgain))
        expect(back.withdrawRemake("b:o5") && back.withdrawRemake("b:o6"))
        expectEqual(back.copiesInDoubt, ["b:o5": .noId, "b:o6": .change])
        expect(back.remakesApproved.isEmpty)
        expect(!back.withdrawRemake("b:o5"), "nothing to take back twice")

        // Events that have left the synced days: their questions and answers end, the others stay.
        var old2 = SyncState()
        old2.mappings = [mapping("o5", copy: "c5"), mapping("o6", copy: "c6"), mapping("o7", copy: "c7")]
        old2.mappings[0].originStart = at(-5 * 86400)
        old2.mappings[1].originStart = at(-6 * 86400)
        old2.copiesInDoubt = ["b:o5": .noId, "b:o7": .noId]
        old2.remakesApproved = ["b:o6": .change]
        expect(!old2.dropCopyDoubts(before: at(-10 * 86400)))
        expect(old2.dropCopyDoubts(before: at(0)))
        expectEqual(old2.copiesInDoubt, ["b:o7": .noId])
        expect(old2.remakesApproved.isEmpty)
        expect(!old2.dropCopyDoubts(before: at(0)))
        var empty = SyncState()
        expect(!empty.dropCopyDoubts(before: at(0)))
        // An event that began before the synced days and still runs is still synced, so what is
        // asked or answered about it stays. One that is over goes. A pair recorded by an earlier
        // build knows the start only and goes by that, as above.
        let utc = TimeZone(identifier: "UTC")!
        var running = SyncState()
        running.mappings = [mapping("o5", copy: "c5"), mapping("o6", copy: "c6"), mapping("o7", copy: "c7")]
        for index in 0..<3 { running.mappings[index].originStart = at(-3 * 86400) }
        running.mappings[0].originTime = .timed(start: at(-3 * 86400), end: at(2 * 86400), timeZone: nil)
        running.mappings[1].originTime = .timed(start: at(-3 * 86400), end: at(-2 * 86400), timeZone: nil)
        running.mappings[2].originTime = .allDay(start: CalendarDay(date: at(-3 * 86400), in: utc), endExclusive: CalendarDay(date: at(3 * 86400), in: utc))
        running.copiesInDoubt = ["b:o5": .noId, "b:o6": .noId]
        running.remakesApproved = ["b:o7": .change]
        expect(running.dropCopyDoubts(before: at(0)))
        expectEqual(running.copiesInDoubt, ["b:o5": .noId])
        expectEqual(running.remakesApproved, ["b:o7": .change])
        expect(!running.mappings[0].originEnded(before: at(0)) && running.mappings[0].originEnded(before: at(3 * 86400)))
        expect(running.mappings[1].originEnded(before: at(0)))

        // A write that carries no sign of its own is in doubt when the account fails before a round.
        let failing = [AccountStanding(lastStart: at(60), lastEnd: at(61), error: 7)]
        let fifth = state.settleUnconfirmed(standing: { _ in nil }, accounts: failing, reached: false, now: at(70), doubtAfter: 600)
        expectEqual(fifth.doubtfulWrites, ["W2"])
        expect(state.unconfirmedWrites.isEmpty)

        // A new copy that is written again before it arrived stays a new copy, and its clock runs on.
        var again = SyncState()
        again.mappings = [mapping("o1", copy: "c1")]
        again.noteUnconfirmedCopy("b:o1", at: at(1), isNew: true)
        again.waitingSince["b:o1"] = at(5)
        again.noteUnconfirmedCopy("b:o1", at: at(30), isNew: false)
        expectEqual(again.unconfirmedCreates, ["b:o1"])
        expectEqual(again.waitingSince["b:o1"], at(5))
        expectEqual(again.unconfirmedCopies["b:o1"], at(30))
        // Created anew, as when it is made again: the clock starts over.
        again.noteUnconfirmedCopy("b:o1", at: at(40), isNew: true)
        expectEqual(again.waitingSince["b:o1"], nil)

        // All of it survives a save.
        state.noteUnconfirmedCopy("b:o1", at: at(800), isNew: true)
        state.waitingSince["b:o1"] = at(810)
        state.unconfirmedWrites = [UnconfirmedWrite(side: .a, time: at(3), action: "W3")]
        let reread = try JSONDecoder.sync.decode(SyncState.self, from: JSONEncoder.sync.encode(state))
        expectEqual(reread.unconfirmedCopies, state.unconfirmedCopies)
        expectEqual(reread.unconfirmedCreates, state.unconfirmedCreates)
        expectEqual(reread.waitingSince, state.waitingSince)
        expectEqual(reread.copiesInDoubt, state.copiesInDoubt)
        expectEqual(reread.copiesInDoubt, ["b:o2": .noId])
        var approved = state
        approved.remakesApproved = ["b:o1": .change]
        expectEqual(try JSONDecoder.sync.decode(SyncState.self, from: JSONEncoder.sync.encode(approved)).remakesApproved, ["b:o1": .change])
        expectEqual(reread.unconfirmedWrites, state.unconfirmedWrites)
        // A state saved before these records existed reads as having none.
        let old = try JSONDecoder.sync.decode(SyncState.self, from: Data(#"{ "mappings" : [], "version" : 1 }"#.utf8))
        expect(old.unconfirmedCopies.isEmpty && old.copiesInDoubt.isEmpty && old.unconfirmedWrites.isEmpty && old.unconfirmedCreates.isEmpty && old.waitingSince.isEmpty)
        expect(old.remakesApproved.isEmpty && !old.hasWritesToSettle)
        expectEqual(old.earliestUnconfirmedWrite, nil)
        // The build before this one marked a copy to be made again by itself: one without the
        // server's id, or one whose change was written as the account failed. What it marked is a
        // question now and never a copy to make: making it again is only for the user to say.
        // Which of the two it was is not recorded, so the question is of the kind that only an
        // answer ends. The old mark is not written any more.
        let marked = try JSONDecoder.sync.decode(SyncState.self, from: Data(#"{ "copiesToRemake" : ["b:o1", "b:o2"], "mappings" : [], "version" : 1 }"#.utf8))
        expectEqual(marked.copiesInDoubt, ["b:o1": .change, "b:o2": .change])
        expect(marked.remakesApproved.isEmpty)
        let rewritten = String(decoding: try JSONEncoder.sync.encode(marked), as: UTF8.self)
        expect(!rewritten.contains("copiesToRemake") && rewritten.contains("copiesInDoubt"), rewritten)
        // Both together, as after an update in the middle of things. What the new records say stands.
        let both = try JSONDecoder.sync.decode(SyncState.self, from: Data(#"{ "copiesInDoubt" : { "b:o3" : "noId" }, "copiesToRemake" : ["b:o1", "b:o3", "b:o4"], "mappings" : [], "remakesApproved" : { "b:o4" : "noId" }, "version" : 1 }"#.utf8))
        expectEqual(both.copiesInDoubt, ["b:o1": .change, "b:o3": .noId])
        expectEqual(both.remakesApproved, ["b:o4": .noId])
        // One saved by the build that went by the system log knows unconfirmed copies, but not which
        // of them were new. They count as changed ones: sent once they carry the id and a round followed.
        var earlier = try JSONDecoder.sync.decode(SyncState.self, from: Data(#"{ "mappings" : [], "unconfirmedCopies" : { "b:o1" : "2027-01-15T08:00:01Z" }, "version" : 1 }"#.utf8))
        earlier.mappings = [mapping("o1", copy: "c1")]
        expectEqual(earlier.unconfirmedCopies, ["b:o1": at(1)])
        expectEqual(earlier.settleUnconfirmed(standing: { _ in .onServer }, accounts: round, reached: true, now: at(20), doubtAfter: 600).confirmed, 1)

        // A pair that is gone takes its records along. Removing every copy starts from nothing.
        state.remove(originSide: .b, originId: "o1")
        state.remove(originSide: .b, originId: "o2")
        state.remove(originSide: .b, originId: "o3")
        state.dropRecordsOfForgottenPairs()
        expect(state.copiesInDoubt.isEmpty && state.unconfirmedCopies.isEmpty && state.unconfirmedCreates.isEmpty && state.waitingSince.isEmpty)
        state.copiesInDoubt = ["b:o4": .noId]
        state.remakesApproved = ["b:o4": .noId]
        expect(state.afterReset().copiesInDoubt.isEmpty && state.afterReset().remakesApproved.isEmpty)
        // The same when old pairs are pruned.
        state.noteUnconfirmedCopy("b:o4", at: at(1), isNew: true)
        state.prune(before: at(2 * 86400))
        expect(state.mappings.isEmpty && state.copiesInDoubt.isEmpty && state.remakesApproved.isEmpty && state.unconfirmedCopies.isEmpty && state.unconfirmedCreates.isEmpty)

        // An original that got a new id takes all of its records along.
        var moved = SyncState()
        moved.noteUnconfirmedCopy("b:o1", at: at(1), isNew: true)
        moved.waitingSince["b:o1"] = at(2)
        moved.copiesInDoubt = ["b:o1": .noId]
        moved.remakesApproved = ["b:o1": .change]
        moved.moveRecords(from: "b:o1", to: "b:o9")
        expectEqual(moved.unconfirmedCopies, ["b:o9": at(1)])
        expectEqual(moved.unconfirmedCreates, ["b:o9"])
        expectEqual(moved.waitingSince, ["b:o9": at(2)])
        expectEqual(moved.copiesInDoubt, ["b:o9": .noId])
        expectEqual(moved.remakesApproved, ["b:o9": .change])
    }

    // MARK: - The engine

    private static func recording() async throws {
        let h = Harness()
        h.watched = [.a]
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 1, hour: 10)))
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        let key = Mapping.key(.b, dentist.id!)

        // A preview writes nothing, so there is nothing to record.
        h.options.dryRun = true
        await h.run()
        expect(h.state.unconfirmedCopies.isEmpty && h.state.unconfirmedWrites.isEmpty)
        h.options.dryRun = false

        // Only the copy that went into the watched calendar is recorded, not the one that went out of it.
        let first = await h.run()
        expectEqual(first.created, 2)
        expectEqual(Array(h.state.unconfirmedCopies.keys), [key])
        expect(h.state.unconfirmedWrites.isEmpty)
        let reread = try JSONDecoder.sync.decode(SyncState.self, from: JSONEncoder.sync.encode(h.state))
        expectEqual(reread.unconfirmedCopies, h.state.unconfirmedCopies, "it is in what gets saved")

        // Confirmed, then its original changes: the copy is written again and waits again.
        h.state.unconfirmedCopies = [:]
        h.b.edit(dentist.id!) { $0.title = "Dentist, moved" }
        let second = await h.run()
        expectEqual(second.updated, 1)
        expectEqual(Array(h.state.unconfirmedCopies.keys), [key])

        // An edit on the Google copy of a work event goes back into the watched calendar. That is a
        // change to one of the user's own events there, so it is recorded as such.
        h.state.unconfirmedCopies = [:]
        let copyAtGoogle = h.b.copies.first!
        h.b.edit(copyAtGoogle.id!) { $0.time = h.timed(dayOffset: 1, hour: 12) }
        let third = await h.run()
        expectEqual(third.backPropagated, 1)
        expectEqual(h.a.event(lecture.id!)?.time, h.timed(dayOffset: 1, hour: 12))
        expectEqual(h.state.unconfirmedWrites.map(\.side), [.a])
        expect(h.state.unconfirmedWrites.first?.action.hasPrefix("Write time of") == true, h.state.unconfirmedWrites.first?.action ?? "")
        expect(h.state.unconfirmedCopies.isEmpty, "the copy at Google is in no watched calendar")

        // A copy deleted from the watched calendar is a write there as well.
        h.state.unconfirmedWrites = []
        h.state.unconfirmedCopies = [key: h.now]
        h.b.remove(dentist.id!)
        let fourth = await h.run()
        expectEqual(fourth.deleted, 1)
        expectEqual(h.state.unconfirmedWrites.count, 1)
        expect(h.state.unconfirmedWrites.first?.action.hasPrefix("Delete copy of") == true)
        expect(h.state.unconfirmedCopies.isEmpty, "the pair is gone, and its record with it")

        // The user's answer about a deleted event deletes in the watched calendar too.
        let asking = Harness()
        asking.watched = [.a]
        asking.options.originDeletionPolicy = .ask
        let swim = asking.b.add(SyncEvent(title: "Swimming", time: asking.timed(dayOffset: 3, hour: 17)))
        await asking.run()
        asking.state.unconfirmedCopies = [:]
        asking.b.remove(swim.id!)
        await asking.run()
        expectEqual(asking.state.pendingDeletions.count, 1)
        expect(asking.state.unconfirmedWrites.isEmpty, "asking writes nothing")
        await asking.resolve([asking.state.pendingDeletions[0].id: .delete])
        expect(asking.a.copies.isEmpty)
        expectEqual(asking.state.unconfirmedWrites.map(\.action), ["Delete \"Swimming\" on Exchange"])

        // With no calendar watched nothing is recorded at all.
        let plain = Harness()
        plain.a.add(SyncEvent(title: "Lecture", time: plain.timed(dayOffset: 1, hour: 10)))
        plain.b.add(SyncEvent(title: "Dentist", time: plain.timed(dayOffset: 2, hour: 15)))
        await plain.run()
        expect(plain.state.unconfirmedCopies.isEmpty && plain.state.unconfirmedWrites.isEmpty)
    }

    private static func remaking() async throws {
        let h = Harness()
        h.watched = [.a]
        h.options.originDeletionPolicy = .ask
        h.options.copyDeletionPolicy = .ask
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        let earlier = h.a.copies.first!
        let key = Mapping.key(.b, dentist.id!)
        // The user did not find the copy in Outlook and told the app to make it again.
        h.state.unconfirmedCopies = [:]
        h.state.remakesApproved = [key: .noId]

        // The preview says what a sync would do, and does nothing.
        h.options.dryRun = true
        let preview = await h.run()
        expectEqual(preview.remade, 1)
        expectEqual(preview.changes, 1)
        expect(preview.actions.contains { $0.hasPrefix("Make copy of \"Dentist\"") && $0.contains("again on Exchange") }, preview.actions.joined(separator: " | "))
        expect(h.a.event(earlier.id!) != nil)
        expectEqual(h.state.remakesApproved, [key: .noId])
        h.options.dryRun = false

        h.a.calls = []
        h.b.calls = []
        let report = await h.run()
        expectEqual(report.remade, 1)
        expectEqual(report.created, 0)
        expectEqual(report.changeSummary, "1 made again")
        expect(report.issues.isEmpty)
        // The earlier copy is gone and a new one is in its place: one event, not two.
        expect(h.a.event(earlier.id!) == nil)
        expectEqual(h.a.copies.count, 1)
        let later = h.a.copies.first!
        expect(later.id != earlier.id)
        expectEqual(later.title, "Dentist")
        expectEqual(later.time, dentist.time)
        expectEqual(h.a.calls.filter { !$0.hasPrefix("list") && !$0.hasPrefix("get") }, ["delete:\(earlier.id!)", "create:Dentist"], "first the old one, then the new one")
        // The pair goes on with the new copy, which waits for its own confirmation.
        expectEqual(h.state.mapping(originSide: .b, originId: dentist.id!)?.copyId, later.id)
        expect(h.state.remakesApproved.isEmpty)
        expectEqual(Array(h.state.unconfirmedCopies.keys), [key])
        expectEqual(h.state.unconfirmedWrites.count, 1, "deleting the earlier copy is a write as well")
        // Nothing else was touched: the original, the work event and its copy at Google.
        expect(h.b.calls.allSatisfy { $0.hasPrefix("list") || $0.hasPrefix("get") }, h.b.calls.joined(separator: ","))
        expectEqual(h.b.event(dentist.id!), dentist)
        expect(h.a.event(lecture.id!) != nil)
        expect(h.state.pendingDeletions.isEmpty, "no question about a deleted copy")
        expectEqual(await h.run().changes, 0, "and then it is at rest")

        // The user's word is carried out also while the calendar is not watched, as with the check
        // switched off. An answer that nothing acts on would stand there for good. Nothing is
        // recorded as waiting then, as for any write into a calendar that is not watched.
        h.state.unconfirmedCopies = [:]
        h.state.unconfirmedWrites = []
        h.state.remakesApproved = [key: .noId]
        h.watched = []
        let unwatched = await h.run()
        expectEqual(unwatched.remade, 1)
        expect(h.state.remakesApproved.isEmpty)
        expectEqual(h.a.copies.count, 1)
        expect(h.a.copies.first?.id != later.id)
        expect(h.state.unconfirmedCopies.isEmpty && h.state.unconfirmedWrites.isEmpty)
        expectEqual(await h.run().changes, 0)

        // Each answer belongs to one copy: one for the copy at Google leaves the copy at work alone.
        h.watched = [.a]
        let atWork = h.a.copies.first!.id
        h.state.remakesApproved = [Mapping.key(.a, lecture.id!): .noId]
        let other = await h.run()
        expectEqual(other.remade, 1)
        expectEqual(h.a.copies.first?.id, atWork)
        expectEqual(h.b.copies.count, 1)
        expect(h.state.remakesApproved.isEmpty)

        // When the original is gone, the pair goes the usual way, and the mark goes with it.
        h.state.remakesApproved = [key: .noId]
        h.options.originDeletionPolicy = .deleteCopy
        h.b.remove(dentist.id!)
        let gone = await h.run()
        expectEqual(gone.deleted, 1)
        expectEqual(gone.remade, 0)
        expect(h.a.copies.isEmpty && h.state.remakesApproved.isEmpty)
    }

    private static func remakeAfterEdit() async throws {
        let h = Harness()
        h.watched = [.a]
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let copy = h.a.copies.first!
        h.state.unconfirmedCopies = [:]
        h.state.remakesApproved = [Mapping.key(.b, dentist.id!): .noId]
        // The user moved the copy at work in the meantime. Making it again from the original now
        // would lose that.
        h.a.edit(copy.id!) { $0.time = h.timed(dayOffset: 2, hour: 17) }
        let first = await h.run()
        expectEqual(first.backPropagated, 1)
        expectEqual(first.remade, 0)
        expectEqual(h.b.event(dentist.id!)?.time, h.timed(dayOffset: 2, hour: 17), "the edit reached the original first")
        expectEqual(h.a.copies.first?.id, copy.id)
        let second = await h.run()
        expectEqual(second.remade, 1)
        expectEqual(h.a.copies.count, 1)
        expectEqual(h.a.copies.first?.time, h.timed(dayOffset: 2, hour: 17))
        expect(h.a.copies.first?.id != copy.id)

        // The same when it is the original that changed.
        h.state.remakesApproved = [Mapping.key(.b, dentist.id!): .noId]
        let before = h.a.copies.first!
        h.b.edit(dentist.id!) { $0.title = "Dentist, check-up" }
        let third = await h.run()
        expectEqual(third.updated, 1)
        expectEqual(third.remade, 0)
        expectEqual(h.a.copies.first?.id, before.id)
        expectEqual((await h.run()).remade, 1)
        expectEqual(h.a.copies.first?.title, "Dentist, check-up")
    }

    private static func remakeMissing() async throws {
        let h = Harness()
        h.watched = [.a]
        h.options.copyDeletionPolicy = .ask
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let copy = h.a.copies.first!
        h.state.unconfirmedCopies = [:]
        h.state.remakesApproved = [Mapping.key(.b, dentist.id!): .noId]
        // The user told the app to make it again, and the earlier one is gone from the calendar
        // since. That is no deletion to ask about, and the original is never in question.
        h.a.remove(copy.id!)
        let report = await h.run()
        expectEqual(report.remade, 1)
        expectEqual(report.checksAdded, 0)
        expect(h.state.pendingDeletions.isEmpty)
        expectEqual(h.a.copies.count, 1)
        expect(h.b.event(dentist.id!) != nil)
        expect(h.state.remakesApproved.isEmpty)
        expect(h.state.unconfirmedWrites.isEmpty, "there was no earlier copy to delete")

        // Without the mark, a copy that is gone is the user's deletion and gets its question.
        h.state.unconfirmedCopies = [:]
        h.a.remove(h.a.copies.first!.id!)
        let asked = await h.run()
        expectEqual(asked.checksAdded, 1)
        expectEqual(asked.remade, 0)
    }

    private static func remakeFailure() async throws {
        let h = Harness()
        h.watched = [.a]
        h.options.copyDeletionPolicy = .ask
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let copy = h.a.copies.first!
        let key = Mapping.key(.b, dentist.id!)
        h.state.unconfirmedCopies = [:]
        h.state.remakesApproved = [key: .noId]

        // The earlier copy cannot be deleted: everything stays, and the next run tries again.
        h.a.failAfterListing = ProviderError.http(status: 503, message: "busy")
        let stuck = await h.run()
        expectEqual(stuck.remade, 0)
        expectEqual(stuck.issues.count, 1)
        expect(stuck.issues.first?.message.hasPrefix("could not make the copy again") == true)
        expectEqual(h.a.copies.first?.id, copy.id)
        expectEqual(h.state.remakesApproved, [key: .noId])
        expectEqual(h.state.mapping(originSide: .b, originId: dentist.id!)?.copyId, copy.id)

        // The earlier copy goes, but the new one cannot be written. The pair is forgotten then, so
        // the next run sees an original without a copy, and not a copy the user deleted.
        h.a.failNextCreate = ProviderError.http(status: 503, message: "busy")
        let half = await h.run()
        expectEqual(half.remade, 0)
        expectEqual(half.issues.count, 1)
        expect(h.a.copies.isEmpty)
        expect(h.state.mapping(originSide: .b, originId: dentist.id!) == nil)
        expect(h.state.remakesApproved.isEmpty)
        // The earlier copy was still in that run's listing. The original must not have been taken
        // for an event that is already there, which would leave it out of the sync for good.
        expect(h.state.ignoredOrigins.isEmpty, "\(h.state.ignoredOrigins)")
        expectEqual(half.alreadyOnBoth, 0)
        let healed = await h.run()
        expectEqual(healed.created, 1)
        expectEqual(healed.checksAdded, 0)
        expect(h.state.pendingDeletions.isEmpty)
        expectEqual(h.a.copies.count, 1)
        expectEqual(Array(h.state.unconfirmedCopies.keys), [key])
    }
}
