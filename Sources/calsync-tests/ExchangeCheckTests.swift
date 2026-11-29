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
        TestCase(name: "exchange: unconfirmed writes are settled against the log and survive a save", body: settling),
        TestCase(name: "exchange: writes into a watched calendar are recorded until confirmed", body: recording),
        TestCase(name: "exchange: a copy that may not have been sent is made again", body: remaking),
        TestCase(name: "exchange: making a copy again waits for an edit to be carried over", body: remakeAfterEdit),
        TestCase(name: "exchange: a copy to make again that is gone raises no question", body: remakeMissing),
        TestCase(name: "exchange: a failure while making a copy again leaves no question behind", body: remakeFailure),
        TestCase(name: "exchange: a sync waits while Exchange cannot be reached, and goes on after", body: coordinatorHolds),
        TestCase(name: "exchange: copies written as the account drops out are made again later", body: coordinatorRace),
        TestCase(name: "exchange: answers and removals wait too, and the check can be switched off", body: coordinatorOtherWrites),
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

    private static func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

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
        state.mappings = [mapping("o1", copy: "c1"), mapping("o2", copy: "c2"), mapping("o3", copy: "c3")]
        state.unconfirmedCopies = ["b:o1": at(1), "b:o2": at(2), "b:o3": at(3)]
        state.unconfirmedWrites = [UnconfirmedWrite(side: .a, time: at(1), action: "W1"), UnconfirmedWrite(side: .a, time: at(2), action: "W2"),
                                   UnconfirmedWrite(side: .a, time: at(3), action: "W3")]
        expectEqual(state.earliestUnconfirmedWrite, at(1))
        func byTime(_ time: Date) -> ExchangeDelivery { time == at(1) ? .sent : time == at(2) ? .doubtful : .open }
        let first = state.settleUnconfirmed(byTime)
        expectEqual(first.confirmed, 2, "one copy and one other write")
        expectEqual(first.toRemake, 1)
        expectEqual(first.doubtfulWrites, ["W2"])
        expect(first.changedSomething)
        expectEqual(state.unconfirmedCopies, ["b:o3": at(3)])
        expectEqual(state.copiesToRemake, ["b:o2"])
        expectEqual(state.unconfirmedWrites.map(\.action), ["W3"])
        expectEqual(state.earliestUnconfirmedWrite, at(3))
        // What is still open stays open, and nothing is counted twice.
        let second = state.settleUnconfirmed(byTime)
        expect(!second.changedSomething)
        expectEqual(state.copiesToRemake, ["b:o2"])
        // A copy already marked that was written again and is doubtful again is not counted as new.
        state.unconfirmedCopies["b:o2"] = at(2)
        expectEqual(state.settleUnconfirmed(byTime).toRemake, 0)
        expectEqual(state.copiesToRemake, ["b:o2"])

        // All of it survives a save.
        let reread = try JSONDecoder.sync.decode(SyncState.self, from: JSONEncoder.sync.encode(state))
        expectEqual(reread.unconfirmedCopies, state.unconfirmedCopies)
        expectEqual(reread.copiesToRemake, state.copiesToRemake)
        expectEqual(reread.unconfirmedWrites, state.unconfirmedWrites)
        // A state saved before these records existed reads as having none.
        let old = try JSONDecoder.sync.decode(SyncState.self, from: Data(#"{ "mappings" : [], "version" : 1 }"#.utf8))
        expect(old.unconfirmedCopies.isEmpty && old.copiesToRemake.isEmpty && old.unconfirmedWrites.isEmpty)
        expectEqual(old.earliestUnconfirmedWrite, nil)

        // A pair that is gone takes its records along. Removing every copy starts from nothing.
        state.remove(originSide: .b, originId: "o2")
        state.remove(originSide: .b, originId: "o3")
        state.dropRecordsOfForgottenPairs()
        expect(state.copiesToRemake.isEmpty && state.unconfirmedCopies.isEmpty)
        state.copiesToRemake = ["b:o1"]
        expect(state.afterReset().copiesToRemake.isEmpty)
        // The same when old pairs are pruned.
        state.unconfirmedCopies = ["b:o1": at(1)]
        state.prune(before: at(2 * 86400))
        expect(state.mappings.isEmpty && state.copiesToRemake.isEmpty && state.unconfirmedCopies.isEmpty)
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
        // The log showed a failure around the write, so the copy was marked.
        h.state.unconfirmedCopies = [:]
        h.state.copiesToRemake = [key]

        // The preview says what a sync would do, and does nothing.
        h.options.dryRun = true
        let preview = await h.run()
        expectEqual(preview.remade, 1)
        expectEqual(preview.changes, 1)
        expect(preview.actions.contains { $0.hasPrefix("Make copy of \"Dentist\"") && $0.contains("again on Exchange") }, preview.actions.joined(separator: " | "))
        expect(h.a.event(earlier.id!) != nil)
        expectEqual(h.state.copiesToRemake, [key])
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
        expect(h.state.copiesToRemake.isEmpty)
        expectEqual(Array(h.state.unconfirmedCopies.keys), [key])
        expectEqual(h.state.unconfirmedWrites.count, 1, "deleting the earlier copy is a write as well")
        // Nothing else was touched: the original, the work event and its copy at Google.
        expect(h.b.calls.allSatisfy { $0.hasPrefix("list") || $0.hasPrefix("get") }, h.b.calls.joined(separator: ","))
        expectEqual(h.b.event(dentist.id!), dentist)
        expect(h.a.event(lecture.id!) != nil)
        expect(h.state.pendingDeletions.isEmpty, "no question about a deleted copy")
        expectEqual(await h.run().changes, 0, "and then it is at rest")

        // While the calendar is not watched, as with the check switched off, a mark is left alone.
        h.state.copiesToRemake = [key]
        h.watched = []
        expectEqual(await h.run().changes, 0)
        expectEqual(h.state.copiesToRemake, [key])
        expectEqual(h.a.copies.first?.id, later.id)

        // A mark for a copy in the other calendar means nothing to this one.
        h.watched = [.a]
        h.state.copiesToRemake = [Mapping.key(.a, lecture.id!)]
        expectEqual(await h.run().changes, 0)

        // When the original is gone, the pair goes the usual way, and the mark goes with it.
        h.state.copiesToRemake = [key]
        h.options.originDeletionPolicy = .deleteCopy
        h.b.remove(dentist.id!)
        let gone = await h.run()
        expectEqual(gone.deleted, 1)
        expectEqual(gone.remade, 0)
        expect(h.a.copies.isEmpty && h.state.copiesToRemake.isEmpty)
    }

    private static func remakeAfterEdit() async throws {
        let h = Harness()
        h.watched = [.a]
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let copy = h.a.copies.first!
        h.state.unconfirmedCopies = [:]
        h.state.copiesToRemake = [Mapping.key(.b, dentist.id!)]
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
        h.state.copiesToRemake = [Mapping.key(.b, dentist.id!)]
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
        h.state.copiesToRemake = [Mapping.key(.b, dentist.id!)]
        // Its first writing never left the Mac, and macOS dropped it. That is no deletion by the
        // user, so there is nothing to ask and the original is never in question.
        h.a.remove(copy.id!)
        let report = await h.run()
        expectEqual(report.remade, 1)
        expectEqual(report.checksAdded, 0)
        expect(h.state.pendingDeletions.isEmpty)
        expectEqual(h.a.copies.count, 1)
        expect(h.b.event(dentist.id!) != nil)
        expect(h.state.copiesToRemake.isEmpty)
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
        h.state.copiesToRemake = [key]

        // The earlier copy cannot be deleted: everything stays, and the next run tries again.
        h.a.failAfterListing = ProviderError.http(status: 503, message: "busy")
        let stuck = await h.run()
        expectEqual(stuck.remade, 0)
        expectEqual(stuck.issues.count, 1)
        expect(stuck.issues.first?.message.hasPrefix("could not make the copy again") == true)
        expectEqual(h.a.copies.first?.id, copy.id)
        expectEqual(h.state.copiesToRemake, [key])
        expectEqual(h.state.mapping(originSide: .b, originId: dentist.id!)?.copyId, copy.id)

        // The earlier copy goes, but the new one cannot be written. The pair is forgotten then, so
        // the next run sees an original without a copy, and not a copy the user deleted.
        h.a.failNextCreate = ProviderError.http(status: 503, message: "busy")
        let half = await h.run()
        expectEqual(half.remade, 0)
        expectEqual(half.issues.count, 1)
        expect(h.a.copies.isEmpty)
        expect(h.state.mapping(originSide: .b, originId: dentist.id!) == nil)
        expect(h.state.copiesToRemake.isEmpty)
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

    // MARK: - The whole sync

    /// A coordinator over simulated calendars, with its files in a temporary folder. The work
    /// calendar belongs to an Exchange account, the other two do not.
    @MainActor
    private final class Setup {
        let coordinator: SyncCoordinator
        let work = FakeProvider(side: .a, name: "Work calendar")
        let base = FakeProvider(side: .b, name: "Google")
        let family = FakeProvider(side: .b, name: "Family")
        let log = FakeLog(start: Date(timeIntervalSince1970: 1_800_000_000))
        let folder: URL

        init() {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("calendarsync-test-\(UUID().uuidString)", isDirectory: true)
            coordinator = SyncCoordinator(paths: AppPaths(supportDirectory: folder), tokenStorage: InMemoryTokenStorage())
            coordinator.logger.printToStderr = false
            coordinator.logger.fileURL = nil
            let calendars = [
                CalendarInfo(id: "work", name: "Calendar", isPrimary: false, canWrite: true, accountName: "Exchange"),
                CalendarInfo(id: "base", name: "Base", isPrimary: true, canWrite: true, accountName: "Google"),
                CalendarInfo(id: "family", name: "Family", isPrimary: false, canWrite: true, accountName: "Google"),
            ]
            coordinator.enterDemoMode(calendars: calendars, counts: [:], report: nil)
            coordinator.updateConfig {
                $0.microsoft.appleCalendarId = "work"
                $0.microsoft.appleCalendarName = "Calendar"
                $0.google.appleCalendarId = "base"
                $0.google.appleCalendarName = "Base"
                $0.sync.bToA.titleMode = .verbatim
            }
            coordinator.addLinkedCalendar(calendars[2])
            let providers = ["work": work, "base": base, "family": family]
            coordinator.appleProviderFactory = { id, _, _ in providers[id]! }
            coordinator.exchangeCalendarLookup = { ["work"] }
            coordinator.exchangeCheck = log.check
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func time(day: Int, hour: Int) -> EventTime {
            let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(day * 86400 + hour * 3600))
            return .timed(start: start, end: start.addingTimeInterval(3600), timeZone: TimeZone.current.identifier)
        }

        var mainState: SyncState { (try? coordinator.stateStore.load()) ?? SyncState() }
        var familyState: SyncState { (try? coordinator.stateStore(forLinked: "family").load()) ?? SyncState() }
        /// What was written into the work calendar, in order.
        var workWrites: [String] { work.calls.filter { !$0.hasPrefix("list") && !$0.hasPrefix("get") } }
    }

    @MainActor
    private static func coordinatorHolds() async throws {
        let s = Setup()
        let c = s.coordinator
        s.base.add(SyncEvent(title: "Dentist", time: s.time(day: 2, hour: 15)))
        s.family.add(SyncEvent(title: "Piano", time: s.time(day: 3, hour: 16)))
        s.work.add(SyncEvent(title: "Lecture", time: s.time(day: 1, hour: 10)))
        expectEqual(c.exchangeStatus, .notWatched, "nothing is known before the first look")

        // Signed out. A preview goes ahead, since it writes nothing, and says that a sync would wait.
        s.log.answerRefresh(.failed)
        let preview = await c.syncNow(dryRun: true)
        expectEqual(preview?.created, 3)
        expect(preview?.held == false && preview?.fatalError == nil)
        expect(preview?.issues.first?.message.contains("so Sync Now would wait and write nothing") == true, preview?.issues.first?.message ?? "")
        expect(c.exchangeStatus.holdsWrites)

        // The sync itself is not started: no calendar is read, let alone written.
        s.work.calls = []
        s.base.calls = []
        s.family.calls = []
        let held = await c.syncNow()
        expect(held?.held == true)
        expect(held?.fatalError?.hasPrefix("macOS cannot reach Exchange right now, so nothing was synced.") == true, held?.fatalError ?? "")
        expectEqual(held?.summaryLine, held?.fatalError, "it reads as waiting, not as failed")
        expectEqual(c.lastError, held?.fatalError)
        expect(s.work.calls.isEmpty && s.base.calls.isEmpty && s.family.calls.isEmpty, "nothing was touched")
        expect(!c.config.setupConfirmed, "a sync that waited is not the first sync")
        expect(s.mainState.mappings.isEmpty)
        if case .unreachable = c.exchangeStatus {} else { expect(false, "\(c.exchangeStatus)") }
        // Not even the copy from work into Google is made, although Google is reachable: what the
        // work calendar shows on this Mac is out of date while its account is signed out.
        expectEqual(s.base.copies.count, 0)

        // The automatic sync waits the same way, every time, without piling anything up.
        let again = await c.syncNow(automatic: true)
        expect(again?.held == true)
        expect(s.work.calls.isEmpty)

        // The log cannot be read: no guess, the sync waits and says why.
        s.log.fail(with: ExchangeLogError.couldNotRun("the system log could not be read (Must be admin to run 'show' command)"))
        let blind = await c.syncNow()
        expect(blind?.held == true)
        expect(blind?.fatalError?.contains("Could not tell whether macOS reaches Exchange") == true)
        expect(blind?.fatalError?.contains("Must be admin") == true)
        if case .unknown = c.exchangeStatus {} else { expect(false, "\(c.exchangeStatus)") }
        expect(s.work.calls.isEmpty)
        s.log.fail(with: nil)

        // Signed in again. The sync runs, and after its writes the account is looked at once more.
        s.log.answerRefresh(.reached)
        let refreshesBefore = s.log.refreshes
        let synced = await c.syncNow()
        expect(synced?.held == false && synced?.fatalError == nil)
        expectEqual(synced?.created, 3)
        expect(synced?.issues.isEmpty == true, synced?.issues.first?.message ?? "")
        expectEqual(s.workWrites, ["create:Dentist", "create:Piano"])
        expectEqual(s.base.copies.map(\.title), ["Lecture"])
        expectEqual(s.log.refreshes - refreshesBefore, 2, "one look before, one after the writes")
        if case .reached = c.exchangeStatus {} else { expect(false, "\(c.exchangeStatus)") }
        expect(c.config.setupConfirmed)
        // Both copies in the work calendar are confirmed as sent, so nothing waits.
        expect(s.mainState.unconfirmedCopies.isEmpty && s.familyState.unconfirmedCopies.isEmpty)
        expectEqual(c.unconfirmedCopies, 0)
        expectEqual(c.copiesToRemake, 0)

        // A run that writes nothing into the work calendar looks once only.
        let quiet = s.log.refreshes
        let unchanged = await c.syncNow(automatic: true)
        expectEqual(unchanged?.changes, 0)
        expectEqual(s.log.refreshes - quiet, 1)
    }

    @MainActor
    private static func coordinatorRace() async throws {
        let s = Setup()
        let c = s.coordinator
        let dentist = s.base.add(SyncEvent(title: "Dentist", time: s.time(day: 2, hour: 15)))
        let piano = s.family.add(SyncEvent(title: "Piano", time: s.time(day: 3, hour: 16)))
        s.work.add(SyncEvent(title: "Lecture", time: s.time(day: 1, hour: 10)))

        // The account answers when the sync looks, and drops out before the look after the writes.
        s.log.answerRefresh(.reached, times: 1, then: .failed)
        let first = await c.syncNow()
        expectEqual(first?.created, 3)
        expect(first?.held == false && first?.fatalError == nil)
        expectEqual(s.workWrites, ["create:Dentist", "create:Piano"])
        let firstCopies = Set(s.work.copies.compactMap(\.id))
        // Both copies in the work calendar may exist on this Mac only. They are marked, and said so.
        expectEqual(s.mainState.copiesToRemake, [Mapping.key(.b, dentist.id!)])
        expectEqual(s.familyState.copiesToRemake, [Mapping.key(.b, piano.id!)])
        expect(s.mainState.unconfirmedCopies.isEmpty && s.familyState.unconfirmedCopies.isEmpty)
        expectEqual(c.copiesToRemake, 2)
        expect(first?.issues.contains { $0.message.hasPrefix("2 copies were written while macOS could not reach Exchange") } == true, first?.issues.map(\.message).joined(separator: " | ") ?? "")
        if case .unreachable = c.exchangeStatus {} else { expect(false, "\(c.exchangeStatus)") }
        // The copy that went the other way, into Google, is fine and stays out of it.
        expectEqual(s.base.copies.map(\.title), ["Lecture"])

        // Still signed out ten minutes later: the sync waits, and the marks stay.
        s.work.calls = []
        s.log.advance(600)
        let held = await c.syncNow(automatic: true)
        expect(held?.held == true)
        expect(s.work.calls.isEmpty)
        expectEqual(c.copiesToRemake, 2)
        // A preview in that state shows what the next sync would do.
        let preview = await c.syncNow(dryRun: true)
        expectEqual(preview?.remade, 2)
        expectEqual(preview?.created, 0)
        expect(s.work.calls.allSatisfy { $0.hasPrefix("list") || $0.hasPrefix("get") })

        // Signed in again: each of the two is made again, one new event for one old one.
        s.work.calls = []
        s.log.advance(600)
        s.log.answerRefresh(.reached)
        let healed = await c.syncNow(automatic: true)
        expect(healed?.held == false && healed?.fatalError == nil)
        expectEqual(healed?.remade, 2)
        expectEqual(healed?.created, 0)
        expect(healed?.issues.isEmpty == true, healed?.issues.map(\.message).joined(separator: " | ") ?? "")
        expectEqual(s.work.copies.map(\.title).sorted(), ["Dentist", "Piano"])
        expect(Set(s.work.copies.compactMap(\.id)).isDisjoint(with: firstCopies), "new events, the earlier ones are gone")
        expectEqual(s.workWrites.filter { $0.hasPrefix("delete") }.count, 2)
        expectEqual(s.workWrites.filter { $0.hasPrefix("create") }.sorted(), ["create:Dentist", "create:Piano"])
        // The account answered after these writes, so now they are confirmed and nothing waits.
        expectEqual(c.copiesToRemake, 0)
        expectEqual(c.unconfirmedCopies, 0)
        expect(s.mainState.unconfirmedWrites.isEmpty && s.familyState.unconfirmedWrites.isEmpty)
        expectEqual(c.exchangeStatus.holdsWrites, false)
        // The originals and the work event were never touched.
        expectEqual(s.base.origins.map(\.title), ["Dentist"])
        expectEqual(s.family.origins.map(\.title), ["Piano"])
        expectEqual(s.work.origins.map(\.title), ["Lecture"])
        let rest = await c.syncNow(automatic: true)
        expectEqual(rest?.changes, 0)
        expect(c.deletionChecks.isEmpty, "no question was raised anywhere along the way")
    }

    @MainActor
    private static func coordinatorOtherWrites() async throws {
        let s = Setup()
        let c = s.coordinator
        let swim = s.base.add(SyncEvent(title: "Swimming", time: s.time(day: 3, hour: 17)))
        let lecture = s.work.add(SyncEvent(title: "Lecture", time: s.time(day: 1, hour: 10)))
        s.log.answerRefresh(.reached)
        await c.syncNow()
        expectEqual(s.work.copies.count, 1)

        // An edit on the Google copy of a work event is written into the work calendar just as the
        // account drops out. A change to one of the user's own events cannot be made again, so the
        // app names it.
        s.log.advance(600)
        let copyAtGoogle = s.base.copies.first!
        s.base.edit(copyAtGoogle.id!) { $0.time = s.time(day: 1, hour: 12) }
        s.log.answerRefresh(.reached, times: 1, then: .failed)
        let edited = await c.syncNow()
        expectEqual(edited?.backPropagated, 1)
        expectEqual(s.work.event(lecture.id!)?.time, s.time(day: 1, hour: 12))
        let warning = edited?.issues.first { $0.message.hasPrefix("may not have reached Exchange") }
        expect(warning?.message.contains("\"Lecture\"") == true, edited?.issues.map(\.message).joined(separator: " | ") ?? "")
        expect(s.mainState.unconfirmedWrites.isEmpty, "said once, not on every sync")
        expectEqual(c.copiesToRemake, 0)

        // The original of the copy at work is deleted. The question arises once Exchange answers again.
        s.log.advance(600)
        s.log.answerRefresh(.reached)
        s.base.remove(swim.id!)
        await c.syncNow()
        expectEqual(c.deletionChecks.count, 1)
        // Signed out when the user answers: the copy at work stays, and so does the question.
        s.log.advance(600)
        s.log.answerRefresh(.failed)
        s.work.calls = []
        let refused = await c.decide(c.deletionChecks[0], .delete)
        expect(refused?.hasPrefix("macOS cannot reach Exchange right now, so nothing was changed.") == true, refused ?? "nil")
        expectEqual(c.deletionChecks.count, 1)
        expect(s.work.calls.isEmpty)
        expectEqual(s.work.copies.count, 1)
        // Removing all copies waits as well, and so does unlinking a calendar that has copies at work.
        let removal = await c.removeAllCopies()
        expect(removal?.held == true)
        expect(removal?.fatalError?.contains("so nothing was changed") == true)
        expectEqual(s.work.copies.count, 1)
        expect(s.work.calls.isEmpty)

        // Signed in: the answer is carried out.
        s.log.advance(600)
        s.log.answerRefresh(.reached)
        expectEqual(await c.decide(c.deletionChecks[0], .delete), nil)
        expect(s.work.copies.isEmpty)
        expect(c.deletionChecks.isEmpty)

        // The check switched off: nothing is looked at, nothing waits, nothing is recorded.
        s.base.add(SyncEvent(title: "Judo", time: s.time(day: 4, hour: 18)))
        c.updateConfig { $0.checkExchange = false }
        s.log.answerRefresh(.failed)
        let before = s.log.refreshes
        let unchecked = await c.syncNow()
        expectEqual(unchecked?.created, 1)
        expect(unchecked?.held == false)
        expectEqual(s.log.refreshes, before)
        expectEqual(c.exchangeStatus, .notWatched)
        expect(s.mainState.unconfirmedCopies.isEmpty)

        // A setup without any Exchange calendar is never held up either.
        c.updateConfig { $0.checkExchange = true }
        c.exchangeCalendarLookup = { [] }
        s.base.add(SyncEvent(title: "Choir", time: s.time(day: 5, hour: 19)))
        let elsewhere = await c.syncNow()
        expectEqual(elsewhere?.created, 1)
        expectEqual(s.log.refreshes, before)
        expectEqual(c.exchangeStatus, .notWatched)
    }
}
