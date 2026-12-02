import Foundation
import EventKit
import CalendarSyncCore

/// The check that goes by what Apple Calendar itself notes: when an account last came back from its
/// server, and whether an event carries the server's id. It needs no administrator.
enum ExchangeWatchTests {
    static let all: [TestCase] = [
        TestCase(name: "watch: an account that came back lately, without an error, reaches its server", body: reachRules),
        TestCase(name: "watch: a new copy has arrived when it carries the server's id", body: deliveryRules),
        TestCase(name: "watch: a look asks macOS and waits for the account to come back", body: looking),
        TestCase(name: "watch: waiting for a copy to arrive keeps asking and gives up in time", body: waitingForCopies),
        TestCase(name: "watch: the account's and an event's notes are read without assuming they are there", body: standingReaders),
        TestCase(name: "gate: the first new copy goes ahead, the next ones wait until one has arrived", body: gateSteps),
        TestCase(name: "gate: the engine holds new copies back and makes them in a later run", body: engineHeldBack),
        TestCase(name: "watch: a sync waits while Exchange cannot be reached, and goes on after", body: coordinatorHolds),
        TestCase(name: "watch: when the server takes nothing, two copies wait, no more are made, and the app asks", body: coordinatorSilentFailure),
        TestCase(name: "watch: copies written as the account drops out are made again only on the user's word", body: coordinatorRace),
        TestCase(name: "watch: one copy that lags does not hold up the others, and is never made again by the app itself", body: coordinatorStraggler),
        TestCase(name: "neighbours: a copy seen with the id soon after is a witness for those written up to a minute before it", body: neighbourRules),
        TestCase(name: "neighbours: a witness spares a question once, and nothing else", body: neighbourSettling),
        TestCase(name: "neighbours: in a batch, the copy whose id never shows is not asked about", body: coordinatorNeighbours),
        TestCase(name: "neighbours: copies written as the account drops out are asked about, whatever their neighbours show", body: coordinatorNeighboursOutage),
        TestCase(name: "neighbours: an outage, a change, an earlier build or a report-only start never spare a question", body: coordinatorNeighbourLimits),
        TestCase(name: "watch: what the build before marked to be made again is a question after the update", body: coordinatorEarlierMarks),
        TestCase(name: "watch: a change written as the account drops out stays a question until the user answers", body: coordinatorChangeInDoubt),
        TestCase(name: "watch: a copy the user is asked about does not open the way for new copies", body: coordinatorAskedCopyKeepsGate),
        TestCase(name: "watch: an answer waits for a running sync, can be taken back, and is carried out with the check off", body: coordinatorAnswerRules),
        TestCase(name: "watch: a copy of an event that is over is not asked about", body: coordinatorPastEventNotAsked),
        TestCase(name: "watch: a later look confirms what waited, and only the next sync makes what was held back", body: coordinatorFollowUp),
        TestCase(name: "watch: a new copy the user deletes is asked about, not made again", body: coordinatorDeletedCopy),
        TestCase(name: "watch: a wait is not cut short in a task that was cancelled", body: pauseInCancelledTask),
        TestCase(name: "watch: answers and removals wait too, and the check can be switched off", body: coordinatorOtherWrites),
        TestCase(name: "log: lines written at the same moment all reach the file", body: logLines),
    ]

    private static func at(_ seconds: TimeInterval) -> Date { ExchangeCheckTests.at(seconds) }

    // MARK: - The rules

    private static func reachRules() async throws {
        let asked = at(100)
        func reach(_ accounts: [AccountStanding], now: TimeInterval = 101) -> ExchangeReach {
            ExchangeWatch.reach(accounts, asked: asked, now: at(now), recent: 300)
        }
        let fresh = AccountStanding(lastStart: at(100.2), lastEnd: at(100.6))
        expectEqual(reach([fresh]), .reached(at(100.6)), "it came back after the asking")
        // Asking brought no new round, as happens when macOS was asked a moment ago. A round from two
        // minutes back still counts, one from six minutes back does not.
        expectEqual(reach([AccountStanding(lastStart: at(-20), lastEnd: at(-19))]), .reached(at(-19)))
        expectEqual(reach([AccountStanding(lastStart: at(-260), lastEnd: at(-259))]), .failed(at(-259)))
        // The last round ended in an error: signed out, or no line to the server.
        expectEqual(reach([AccountStanding(lastStart: at(100.2), lastEnd: at(100.6), error: 7)]), .failed(at(100.6)))
        expectEqual(reach([AccountStanding(lastStart: at(100.2), lastEnd: nil, error: 7)]), .failed(at(100.2)))
        // It never went to its server at all.
        expectEqual(reach([AccountStanding()]), .failed(asked))
        // It set out when asked and has not come back by the end of the look. An earlier round does
        // not make up for that, however recent.
        expectEqual(reach([AccountStanding(lastStart: at(100.2), lastEnd: at(-900))], now: 150), .failed(at(100.2)))
        expectEqual(reach([AccountStanding(lastStart: at(100.2), lastEnd: at(40))], now: 150), .failed(at(100.2)))
        expectEqual(reach([AccountStanding(lastStart: at(40), lastEnd: at(41), isSyncing: true)], now: 150), .failed(at(40)))
        // With two accounts the worse one decides.
        let older = AccountStanding(lastStart: at(-50), lastEnd: at(-49))
        expectEqual(reach([fresh, older]), .reached(at(-49)))
        expectEqual(reach([fresh, AccountStanding(lastStart: at(-900), lastEnd: at(-899))]), .failed(at(-899)))
        expectEqual(reach([fresh, AccountStanding(lastStart: at(90), lastEnd: at(91), error: 3)]), .failed(at(91)))
        // Nothing to go by is no yes.
        guard case .unknown(let none) = reach([]) else { expect(false, "expected no verdict"); return }
        expect(none.contains("names no account"), none)
        guard case .unknown(let missing) = reach([fresh, AccountStanding(offered: false)]) else { expect(false, "expected no verdict"); return }
        expect(missing.contains("this version of macOS does not show"), missing)
        // What the user is told then.
        let hold = ExchangeGate.holdMessage(for: reach([AccountStanding(offered: false)])) ?? ""
        expect(hold.hasPrefix("Could not tell whether macOS reaches Exchange, so nothing was synced: this version of macOS does not show"), hold)

        expect(AccountStanding(lastStart: at(5), lastEnd: at(4)).isUnderWay)
        expect(AccountStanding(lastStart: at(5), lastEnd: nil).isUnderWay)
        expect(!AccountStanding(lastStart: at(5), lastEnd: at(6)).isUnderWay)
        expect(!AccountStanding().isUnderWay)
        expect(AccountStanding(lastStart: at(5), lastEnd: at(6), isSyncing: true).isUnderWay)
    }

    private static func deliveryRules() async throws {
        let written = at(100)
        let roundAfter = [AccountStanding(lastStart: at(105), lastEnd: at(106))]
        let roundBefore = [AccountStanding(lastStart: at(99), lastEnd: at(99.5))]
        let sameSecond = [AccountStanding(lastStart: at(100.5), lastEnd: at(100.9))]
        let failing = [AccountStanding(lastStart: at(105), lastEnd: at(106), error: 7)]
        func delivery(_ kind: ExchangeWatch.Kind, _ standing: CopyStanding?, _ accounts: [AccountStanding], reached: Bool = true,
                      waiting: Date? = nil, now: TimeInterval = 110) -> ExchangeDelivery {
            ExchangeWatch.delivery(of: kind, written: written, standing: standing, accounts: accounts, reached: reached,
                                   waitingSince: waiting, now: at(now), doubtAfter: 600)
        }
        // A new copy: the server's id is the proof, whatever the account says.
        expectEqual(delivery(.newCopy, .onServer, roundBefore), .sent)
        expectEqual(delivery(.newCopy, .onServer, failing, reached: false), .sent)
        expectEqual(delivery(.newCopy, .onServer, []), .sent)
        // Without the id it waits. A round of the account after it proves nothing: macOS sent some
        // copies in the round after they were written and others only minutes later.
        expectEqual(delivery(.newCopy, .notYet, roundAfter), .open)
        expectEqual(delivery(.newCopy, .notYet, roundAfter, waiting: at(105), now: 700), .open)
        expectEqual(delivery(.newCopy, .notYet, roundAfter, waiting: at(105), now: 705), .doubtful, "ten minutes with the account at work")
        // While the account does not work, time proves nothing either.
        expectEqual(delivery(.newCopy, .notYet, failing, reached: false, waiting: at(105), now: 90_000), .open)
        // Gone from the calendar: nothing is left to confirm, and it is never a reason to make the
        // copy again. Whether the user deleted it is for the next sync to ask.
        expectEqual(delivery(.newCopy, .missing, roundAfter, waiting: at(105), now: 705), .sent)
        expectEqual(delivery(.newCopy, .missing, failing, reached: false), .sent)
        // Where macOS does not show the id, the account's rounds are all there is to go by.
        expectEqual(delivery(.newCopy, .unknown, roundAfter), .sent)
        expectEqual(delivery(.newCopy, .unknown, roundBefore), .open)
        expectEqual(delivery(.newCopy, .unknown, failing, reached: false), .doubtful)
        expectEqual(delivery(.newCopy, nil, roundAfter), .sent)

        // A changed copy carried the id before, so the account's rounds speak for the change.
        expectEqual(delivery(.changedCopy, .onServer, roundAfter), .sent)
        expectEqual(delivery(.changedCopy, .onServer, roundBefore), .open)
        expectEqual(delivery(.changedCopy, .onServer, sameSecond), .open, "a round in the second of the write may have set out before it")
        expectEqual(delivery(.changedCopy, .onServer, failing, reached: false), .doubtful)
        expectEqual(delivery(.changedCopy, .missing, roundBefore), .sent, "gone since, so there is nothing left to confirm")
        // Changed before it ever arrived: it waits like a new one.
        expectEqual(delivery(.changedCopy, .notYet, roundAfter), .open)
        expectEqual(delivery(.changedCopy, .notYet, roundAfter, waiting: at(105), now: 705), .doubtful)

        // A change to one of the user's own events, or a deletion.
        expectEqual(delivery(.other, nil, roundAfter), .sent)
        expectEqual(delivery(.other, nil, roundBefore), .open)
        expectEqual(delivery(.other, nil, failing, reached: false), .doubtful)
        expectEqual(delivery(.other, nil, []), .open)
        expectEqual(delivery(.other, nil, [AccountStanding(offered: false)]), .open)
        expectEqual(delivery(.other, nil, [AccountStanding(lastStart: at(105), lastEnd: at(99))]), .open, "set out and not back yet")
        // With two accounts each has to have made its round.
        expectEqual(delivery(.other, nil, roundAfter + roundBefore), .open)
        expectEqual(delivery(.other, nil, roundAfter + roundAfter), .sent)
    }

    // MARK: - An account under the test's control

    /// Stands in for an Exchange account as Apple Calendar shows it, and for the server behind one
    /// calendar. Time is the test's: sleeping moves the clock.
    final class FakeExchange: @unchecked Sendable {
        enum Mood {
            /// Asked, it goes to its server and comes back.
            case working
            /// It comes back with this error, as when it is signed out.
            case failing(Int)
            /// It sets out and does not come back.
            case silent
            /// Asking brings no round at all.
            case deaf
        }

        private let lock = NSLock()
        private var time: Date
        private var account: AccountStanding
        private var mood = Mood.working
        private var switchAfter: (rounds: Int, mood: Mood)?
        private var delivers = true
        private var stuck = Set<String>()
        private var stuckTitles = Set<String>()
        private var arrived = Set<String>()
        private var offered = true
        private var refreshCount = 0
        private let calendar: FakeProvider?
        /// Calendars of other accounts, such as Google's. Their events carry their own server's id
        /// from the start, as they do on a real Mac.
        var others: [FakeProvider] = []

        /// The account's last round lies two minutes before `start`.
        init(start: Date, calendar: FakeProvider? = nil) {
            time = start
            account = AccountStanding(lastStart: start.addingTimeInterval(-120), lastEnd: start.addingTimeInterval(-119))
            self.calendar = calendar
        }

        var now: Date { lock.withLock { time } }
        var refreshes: Int { lock.withLock { refreshCount } }
        var standing: AccountStanding { lock.withLock { account } }

        func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
        func be(_ new: Mood) { lock.withLock { mood = new; switchAfter = nil } }
        /// The next `rounds` askings are answered as now, all later ones the other way.
        func be(_ later: Mood, afterRounds rounds: Int) { lock.withLock { switchAfter = (rounds, later) } }
        /// False: the rounds come back fine and the server still takes nothing, which no note shows.
        func deliver(_ on: Bool) { lock.withLock { delivers = on } }
        /// These events never reach the server.
        func stick(_ ids: [String]) { lock.withLock { stuck.formUnion(ids) } }
        /// Events with these titles never reach the server, whatever id they get.
        func stick(titled titles: [String]) { lock.withLock { stuckTitles.formUnion(titles) } }
        func unstick() { lock.withLock { stuck = []; stuckTitles = [] } }
        func show(_ on: Bool) { lock.withLock { offered = on } }
        func set(_ standing: AccountStanding) { lock.withLock { account = standing } }

        func refresh() {
            lock.withLock {
                refreshCount += 1
                if let change = switchAfter {
                    if change.rounds == 0 { mood = change.mood; switchAfter = nil } else { switchAfter = (change.rounds - 1, change.mood) }
                }
                let start = time.addingTimeInterval(0.25)
                switch mood {
                case .deaf:
                    return
                case .silent:
                    account.lastStart = start
                case .failing(let code):
                    account.lastStart = start
                    account.lastEnd = start.addingTimeInterval(0.5)
                    account.error = code
                case .working:
                    account.lastStart = start
                    account.lastEnd = start.addingTimeInterval(0.5)
                    account.error = 0
                    // The round takes along what waits in the calendar.
                    if delivers, let calendar {
                        for event in calendar.all where !stuckTitles.contains(event.title) {
                            if let id = event.id, !stuck.contains(id) { arrived.insert(id) }
                        }
                    }
                }
            }
        }

        func accounts() -> [AccountStanding] { lock.withLock { offered ? [account] : [AccountStanding(offered: false)] } }

        func copies(_ ids: [String]) -> [String: CopyStanding] {
            lock.withLock {
                var result: [String: CopyStanding] = [:]
                for id in ids {
                    if !offered { result[id] = .unknown }
                    else if calendar?.event(id) != nil { result[id] = arrived.contains(id) ? .onServer : .notYet }
                    else if others.contains(where: { $0.event(id) != nil }) { result[id] = .onServer }
                    else { result[id] = .missing }
                }
                return result
            }
        }

        var watch: ExchangeWatch {
            ExchangeWatch(refresh: { self.refresh() }, accounts: { _ in self.accounts() }, copies: { self.copies($0) },
                          sleep: { self.advance($0) }, now: { self.now })
        }
    }

    private static func looking() async throws {
        // The account goes to its server when asked and is back within the second.
        var exchange = FakeExchange(start: at(0))
        var look = await exchange.watch.look(calendars: ["work"])
        expectEqual(look.reach, .reached(at(0.75)))
        expectEqual(look.asked, at(0))
        expectEqual(look.accounts, [AccountStanding(lastStart: at(0.25), lastEnd: at(0.75))])
        expectEqual(exchange.refreshes, 1)
        expectEqual(exchange.now, at(1), "one look at the notes was enough")

        // Signed out: the round comes back with an error, and that is the verdict at once.
        exchange = FakeExchange(start: at(0))
        exchange.be(.failing(7))
        look = await exchange.watch.look(calendars: ["work"])
        expectEqual(look.reach, .failed(at(0.75)))
        expectEqual(exchange.now, at(1))

        // macOS was asked only a moment ago and does not go again. The look waits a few seconds,
        // then goes by the round from two minutes back.
        exchange = FakeExchange(start: at(0))
        exchange.be(.deaf)
        look = await exchange.watch.look(calendars: ["work"])
        expectEqual(look.reach, .reached(at(-119)))
        expectEqual(exchange.now, at(12), "it kept looking for twelve seconds")
        // Had that round been long ago, the answer is no.
        exchange = FakeExchange(start: at(0))
        exchange.be(.deaf)
        exchange.set(AccountStanding(lastStart: at(-1200), lastEnd: at(-1199)))
        expectEqual(await exchange.watch.look(calendars: ["work"]).reach, .failed(at(-1199)))

        // It sets out and does not come back: it gets more time, and then the answer is no, also
        // with a good round just before.
        exchange = FakeExchange(start: at(0))
        exchange.be(.silent)
        look = await exchange.watch.look(calendars: ["work"])
        expectEqual(look.reach, .failed(at(0.25)))
        expectEqual(exchange.now, at(46), "the time a round gets to come back")

        // A round that takes twenty seconds is waited for.
        exchange = FakeExchange(start: at(0))
        let slow = exchange
        var watch = exchange.watch
        watch.sleep = { seconds in
            slow.advance(seconds)
            if slow.now >= at(20), slow.standing.isUnderWay { slow.set(AccountStanding(lastStart: at(0.25), lastEnd: at(19.5))) }
        }
        exchange.be(.silent)
        look = await watch.look(calendars: ["work"])
        expectEqual(look.reach, .reached(at(19.5)))
        expectEqual(exchange.now, at(20))

        // Where macOS does not show the notes, there is nothing to wait for and no verdict.
        exchange = FakeExchange(start: at(0))
        exchange.show(false)
        look = await exchange.watch.look(calendars: ["work"])
        if case .unknown = look.reach {} else { expect(false, "\(look.reach)") }
        expectEqual(exchange.now, at(1))
    }

    private static func waitingForCopies() async throws {
        let work = FakeProvider(side: .a, name: "Work calendar")
        let copy = work.add(SyncEvent(title: "Dentist", time: .timed(start: at(86400), end: at(90000), timeZone: "UTC")))
        // The server takes it with the round the waiting asks for.
        var exchange = FakeExchange(start: at(0), calendar: work)
        expect(await exchange.watch.waitForAny(of: [copy.id!]))
        expectEqual(exchange.refreshes, 1)
        expectEqual(exchange.now, at(2))
        // It takes nothing: the waiting asks again every ten seconds and gives up after 45.
        exchange = FakeExchange(start: at(0), calendar: work)
        exchange.deliver(false)
        expect(!(await exchange.watch.waitForAny(of: [copy.id!])))
        expectEqual(exchange.refreshes, 5)
        expectEqual(exchange.now, at(46))
        // One of several is enough, and an event that is gone does not count.
        exchange = FakeExchange(start: at(0), calendar: work)
        exchange.stick([copy.id!])
        let second = work.add(SyncEvent(title: "Piano", time: .timed(start: at(86400), end: at(90000), timeZone: "UTC")))
        expect(await exchange.watch.waitForAny(of: [copy.id!, second.id!]))
        expect(!(await exchange.watch.waitForAny(of: [copy.id!, "no such event"])))
        // Nothing to wait for is no yes.
        let before = exchange.refreshes
        expect(!(await exchange.watch.waitForAny(of: [])))
        expectEqual(exchange.refreshes, before)
    }

    /// Stands in for an account or an event of Apple Calendar with the names the check reads.
    private final class Noted: NSObject {
        @objc var lastSyncStartDate: Date?
        @objc var lastSyncEndDate: Date?
        @objc var lastSyncError: Int = 0
        @objc var isSyncing: Bool = false
        @objc var externalID: String?
    }

    /// An event whose id is not a text, which is not what the app knows.
    private final class NotedOddly: NSObject {
        @objc var externalID: Int = 5
    }

    /// The same with the error as an object, as another version of macOS might have it.
    private final class NotedOtherwise: NSObject {
        @objc var lastSyncStartDate: Date? = Date(timeIntervalSince1970: 1_800_000_000)
        @objc var lastSyncEndDate: Date? = Date(timeIntervalSince1970: 1_800_000_001)
        @objc var lastSyncError: NSError?
    }

    private static func standingReaders() async throws {
        let account = Noted()
        expectEqual(ExchangeWatch.standing(ofAccount: account), AccountStanding(), "never been to its server")
        account.lastSyncStartDate = at(5)
        account.lastSyncEndDate = at(6)
        expectEqual(ExchangeWatch.standing(ofAccount: account), AccountStanding(lastStart: at(5), lastEnd: at(6)))
        account.lastSyncError = 7
        account.isSyncing = true
        expectEqual(ExchangeWatch.standing(ofAccount: account), AccountStanding(lastStart: at(5), lastEnd: at(6), error: 7, isSyncing: true))
        // No error is nothing there, an error is its number, and a number of 0 inside an error
        // object is still an error.
        let other = NotedOtherwise()
        expectEqual(ExchangeWatch.standing(ofAccount: other).error, 0)
        other.lastSyncError = NSError(domain: "Sample", code: 401)
        expectEqual(ExchangeWatch.standing(ofAccount: other).error, 401)
        other.lastSyncError = NSError(domain: "Sample", code: 0)
        expect(ExchangeWatch.standing(ofAccount: other).error != 0)
        expect(!ExchangeWatch.standing(ofAccount: other).isSyncing, "a name that is missing reads as no")
        // An object without these names: nothing to tell, and no guess.
        expectEqual(ExchangeWatch.standing(ofAccount: NSObject()), AccountStanding(offered: false))

        let event = Noted()
        expectEqual(ExchangeWatch.standing(ofEvent: event), .notYet)
        event.externalID = ""
        expectEqual(ExchangeWatch.standing(ofEvent: event), .notYet)
        event.externalID = "AAMkAD"
        expectEqual(ExchangeWatch.standing(ofEvent: event), .onServer)
        expectEqual(ExchangeWatch.standing(ofEvent: NSObject()), .unknown)
        expectEqual(ExchangeWatch.standing(ofEvent: NotedOddly()), .unknown, "only a text counts as the server's id")

        // The real classes of this macOS, on objects that exist in memory only: an account that has
        // never synced, and an event that was never saved.
        let source = (EKSource.self as NSObject.Type).init()
        let real = ExchangeWatch.standing(ofAccount: source)
        expect(real.offered, "this macOS does not offer the account's notes")
        expectEqual(real.lastEnd, nil)
        expectEqual(real.error, 0)
        expectEqual(ExchangeWatch.standing(ofEvent: EKEvent(eventStore: EKEventStore())), .notYet)
    }

    // MARK: - The gate

    /// Answers the gate's question whether a copy has arrived, from a list, and notes what was asked.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [Bool]
        private var asked: [[String]] = []
        init(_ answers: [Bool] = []) { self.answers = answers }
        var calls: [[String]] { lock.withLock { asked } }
        func confirm(_ ids: [String]) -> Bool {
            lock.withLock {
                asked.append(ids)
                return answers.isEmpty ? false : answers.removeFirst()
            }
        }
        var gate: CreateGate { CreateGate(confirm: { self.confirm($0) }) }
        func gate(waiting: [String], asked: [String] = [], limit: Int = 2) -> CreateGate {
            CreateGate(waiting: waiting, asked: asked, limit: limit, confirm: { self.confirm($0) })
        }
    }

    private static func gateSteps() async throws {
        // The first goes ahead unasked. The second waits for it, and once it has arrived the rest follow.
        var script = Script([true])
        var gate = script.gate
        expect(await gate.mayCreate())
        expect(script.calls.isEmpty)
        gate.created("c1")
        expect(await gate.mayCreate())
        expectEqual(script.calls, [["c1"]])
        expect(gate.opened)
        gate.created("c2")
        expect(await gate.mayCreate())
        expect(await gate.mayCreate())
        expectEqual(script.calls.count, 1, "once one has arrived nothing more is asked")

        // The first does not arrive: one more may go, and then no more.
        script = Script([false, false])
        gate = script.gate
        expect(await gate.mayCreate())
        gate.created("c1")
        expect(await gate.mayCreate())
        gate.created("c2")
        expect(!(await gate.mayCreate()))
        expect(!(await gate.mayCreate()))
        expectEqual(script.calls, [["c1"], ["c1", "c2"]], "and it does not wait again for every further copy")
        expect(!gate.opened)

        // The first one lags and the second arrives: that shows the account works.
        script = Script([false, true])
        gate = script.gate
        _ = await gate.mayCreate()
        gate.created("c1")
        expect(await gate.mayCreate())
        gate.created("c2")
        expect(await gate.mayCreate())
        expect(gate.opened)

        // Copies still waiting from an earlier sync count. Two of them: nothing new until one arrives.
        script = Script([false])
        gate = script.gate(waiting: ["x", "y"])
        expect(!(await gate.mayCreate()))
        expectEqual(script.calls, [["x", "y"]])
        // One of them: one more may go.
        script = Script([false, false])
        gate = script.gate(waiting: ["x"])
        expect(await gate.mayCreate())
        gate.created("c1")
        expect(!(await gate.mayCreate()))
        expectEqual(script.calls, [["x"], ["x", "c1"]])
        // One of them, and it arrives while the gate waits: all clear.
        script = Script([true])
        gate = script.gate(waiting: ["x"])
        expect(await gate.mayCreate())
        expect(gate.opened)
        // A limit of one: a single copy at risk, never two.
        script = Script([false])
        gate = script.gate(waiting: [], limit: 1)
        expect(await gate.mayCreate())
        gate.created("c1")
        expect(!(await gate.mayCreate()))

        // A copy the user is asked about counts towards the limit, and the gate does not wait for
        // it once more: the first new copy goes ahead at once.
        script = Script()
        gate = script.gate(waiting: [], asked: ["q1"])
        expect(await gate.mayCreate())
        expect(script.calls.isEmpty)
        gate.created("c2")
        expect(!(await gate.mayCreate()), "two without confirmation, and no more")
        expectEqual(script.calls, [["c2"]], "only the new copy is waited for")
        // The new copy arrives, and the rest follow.
        script = Script([true])
        gate = script.gate(waiting: [], asked: ["q1"])
        expect(await gate.mayCreate())
        gate.created("c2")
        expect(await gate.mayCreate())
        expect(gate.opened)
        // Two questions open: nothing new, and no wait either.
        script = Script([true])
        gate = script.gate(waiting: [], asked: ["q1", "q2"])
        expect(!(await gate.mayCreate()))
        expect(!(await gate.mayCreate()))
        expect(script.calls.isEmpty)
        // One question and one copy that still waits from before: no more unless that copy shows
        // its id.
        script = Script([false])
        gate = script.gate(waiting: ["w1"], asked: ["q1"])
        expect(!(await gate.mayCreate()))
        expectEqual(script.calls, [["w1"]])
        script = Script([true])
        gate = script.gate(waiting: ["w1"], asked: ["q1"])
        expect(await gate.mayCreate())
        expect(gate.opened)
        // A copy named in both lists counts once.
        script = Script([false])
        gate = script.gate(waiting: ["w1"], asked: ["w1"])
        expect(await gate.mayCreate())
        expectEqual(script.calls, [["w1"]])
        // A copy the user is asked about never opens the gate. One whose change is in doubt carried
        // the server's id all along, so its id says nothing about whether the account sends now.
        // Here every answer would be yes if that copy were among those asked for.
        let carriesId = CreateGate(waiting: [], asked: ["q1"], confirm: { $0.contains("q1") })
        expect(await carriesId.mayCreate())
        carriesId.created("c1")
        expect(!(await carriesId.mayCreate()), "the new copy shows no id, and the asked one does not count for it")
        expect(!carriesId.opened)
        let waitingToo = CreateGate(waiting: ["w1"], asked: ["q1"], confirm: { $0.contains("q1") })
        expect(!(await waitingToo.mayCreate()))
        expect(!waitingToo.opened)
    }

    private static func engineHeldBack() async throws {
        let h = Harness()
        h.watched = [.a]
        for (index, title) in ["Dentist", "Piano", "Choir", "Judo"].enumerated() {
            h.b.add(SyncEvent(title: title, time: h.timed(dayOffset: index + 1, hour: 15)))
        }
        h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 1, hour: 10)))

        // A preview does not ask the gate: it shows everything a sync would do in the end.
        var script = Script()
        h.gates = [.a: script.gate]
        h.options.dryRun = true
        let preview = await h.run()
        expectEqual(preview.created, 5)
        expectEqual(preview.deferred, 0)
        expect(script.calls.isEmpty)
        h.options.dryRun = false

        // The server takes nothing. Two copies are written into the watched calendar, the other two
        // are held back. The copy that goes the other way is not held up by any of this.
        let first = await h.run()
        expectEqual(first.created, 3)
        expectEqual(first.deferred, 2)
        expectEqual(first.changeSummary, "3 created, 2 waiting for Exchange")
        expect(first.issues.isEmpty, "holding back is no error")
        expectEqual(h.a.copies.map(\.title).sorted(), ["Dentist", "Piano"], "the earliest two")
        expectEqual(h.b.copies.map(\.title), ["Lecture"])
        expectEqual(script.calls.count, 2)
        expectEqual(h.state.mappings.count, 3)
        expectEqual(h.state.unconfirmedCreates.count, 2)
        expectEqual(h.state.waitingNewCopyIds(on: .a), h.a.copies.compactMap(\.id).sorted())
        expectEqual(h.logger.lines.filter { $0.contains("have not reached the server yet") }.count, 1, "said once, not for every copy")

        // The next sync knows the two that wait. They still have not arrived, so nothing is added.
        script = Script()
        h.gates = [.a: script.gate(waiting: h.state.waitingNewCopyIds(on: .a))]
        let second = await h.run()
        expectEqual(second.created, 0)
        expectEqual(second.deferred, 2)
        expectEqual(h.a.copies.count, 2)
        expectEqual(script.calls.count, 1)

        // A copy the user told the app to make again is a new copy too: the earlier one stays until
        // it may be made.
        let dentist = h.b.origins.first { $0.title == "Dentist" }!
        let key = Mapping.key(.b, dentist.id!)
        let earlier = h.state.mapping(originSide: .b, originId: dentist.id!)!.copyId
        h.state.forgetUnconfirmedCopy(key)
        h.state.remakesApproved = [key: .noId]
        script = Script()
        h.gates = [.a: script.gate(waiting: ["w1", "w2"])]
        let stuck = await h.run()
        expectEqual(stuck.remade, 0)
        expectEqual(stuck.deferred, 3)
        expect(h.a.event(earlier) != nil)
        expectEqual(h.state.remakesApproved, [key: .noId])

        // The account takes copies again: the one is made again and the rest follow, each once.
        script = Script([true])
        h.gates = [.a: script.gate]
        let third = await h.run()
        expectEqual(third.remade, 1)
        expectEqual(third.created, 2)
        expectEqual(third.deferred, 0)
        expectEqual(h.a.copies.map(\.title).sorted(), ["Choir", "Dentist", "Judo", "Piano"])
        expect(h.a.event(earlier) == nil)
        expectEqual(await h.run().changes, 0)

        // Without a gate, as for a calendar that is not watched, nothing is held back.
        let plain = Harness()
        for index in 1...4 { plain.b.add(SyncEvent(title: "Event \(index)", time: plain.timed(dayOffset: index, hour: 9))) }
        let all = await plain.run()
        expectEqual(all.created, 4)
        expectEqual(all.deferred, 0)

        var report = SyncReport(started: at(0))
        report.merge(first, label: "Family")
        expectEqual(report.deferred, 2)
        expectEqual(report.changes, 3, "a copy held back is no change")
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
        let exchange: FakeExchange
        let folder: URL

        init() {
            exchange = FakeExchange(start: Date(timeIntervalSince1970: 1_800_000_000), calendar: work)
            exchange.others = [base, family]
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
            coordinator.exchangeWatch = exchange.watch
            // The further looks run on a real clock. A test calls them itself.
            coordinator.followUpDelays = []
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
        var workCopyTitles: [String] { work.copies.map(\.title).sorted() }

        /// Lets a sync that was queued behind a look run to its end: waits until the coordinator has
        /// been idle for a moment.
        func settle() async {
            var idle = 0
            for _ in 0..<5000 where idle < 25 {
                try? await Task.sleep(nanoseconds: 1_000_000)
                idle = coordinator.isSyncing ? 0 : idle + 1
            }
        }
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
        s.exchange.be(.failing(7))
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

        // The account sets out and does not come back, as without a line to the server: the same.
        s.exchange.be(.silent)
        s.exchange.advance(900)
        let offline = await c.syncNow()
        expect(offline?.held == true)
        expect(offline?.fatalError?.hasPrefix("macOS cannot reach Exchange right now") == true)
        expect(s.work.calls.isEmpty)

        // This macOS does not show the notes: no guess, the sync waits and says why.
        s.exchange.be(.working)
        s.exchange.show(false)
        let blind = await c.syncNow()
        expect(blind?.held == true)
        expect(blind?.fatalError?.contains("Could not tell whether macOS reaches Exchange") == true)
        expect(blind?.fatalError?.contains("this version of macOS does not show") == true, blind?.fatalError ?? "")
        expect(blind?.fatalError?.contains("Settings, Advanced") == true, "it says where the check can be switched off")
        if case .unknown = c.exchangeStatus {} else { expect(false, "\(c.exchangeStatus)") }
        expect(s.work.calls.isEmpty)
        s.exchange.show(true)

        // Signed in again. The sync runs. The first copy at work goes ahead, the second waits until
        // the first is seen on the server, and after the writes the app looks once more.
        let refreshesBefore = s.exchange.refreshes
        let synced = await c.syncNow()
        expect(synced?.held == false && synced?.fatalError == nil)
        expectEqual(synced?.created, 3)
        expectEqual(synced?.deferred, 0)
        expect(synced?.issues.isEmpty == true, synced?.issues.first?.message ?? "")
        expectEqual(s.workWrites, ["create:Dentist", "create:Piano"])
        expectEqual(s.base.copies.map(\.title), ["Lecture"])
        expectEqual(s.exchange.refreshes - refreshesBefore, 3, "one look before, one for the first copy, one after the writes")
        if case .reached = c.exchangeStatus {} else { expect(false, "\(c.exchangeStatus)") }
        expect(c.config.setupConfirmed)
        // Both copies in the work calendar carry the server's id by now, so nothing waits.
        expect(s.mainState.unconfirmedCopies.isEmpty && s.familyState.unconfirmedCopies.isEmpty)
        expect(s.mainState.unconfirmedCreates.isEmpty && s.familyState.unconfirmedCreates.isEmpty)
        expectEqual(c.unconfirmedCopies, 0)
        expectEqual(c.copiesToRemake, 0)

        // A run that writes nothing into the work calendar looks once only.
        let quiet = s.exchange.refreshes
        let unchanged = await c.syncNow(automatic: true)
        expectEqual(unchanged?.changes, 0)
        expectEqual(s.exchange.refreshes - quiet, 1)
        // And with nothing waiting, a later look has nothing to do.
        expect(!(await c.lookAtWaitingWrites()))
        expectEqual(s.exchange.refreshes - quiet, 1)
    }

    @MainActor
    private static func coordinatorSilentFailure() async throws {
        let s = Setup()
        let c = s.coordinator
        let dentist = s.base.add(SyncEvent(title: "Dentist", time: s.time(day: 2, hour: 15)))
        for (index, title) in ["Piano", "Choir", "Judo"].enumerated() {
            s.family.add(SyncEvent(title: title, time: s.time(day: 3 + index, hour: 16)))
        }
        s.work.add(SyncEvent(title: "Lecture", time: s.time(day: 1, hour: 10)))

        // The account answers every look, without an error, and the server still takes nothing. No
        // note shows that. Only the copies themselves do: they never get the server's id.
        s.exchange.deliver(false)
        let first = await c.syncNow()
        expect(first?.held == false && first?.fatalError == nil)
        expectEqual(first?.created, 3, "two at work and the one into Google")
        expectEqual(first?.deferred, 2)
        expectEqual(s.workWrites, ["create:Dentist", "create:Piano"], "two copies at risk, and no more")
        expect(first?.summaryLine.contains("2 waiting for Exchange") == true, first?.summaryLine ?? "")
        expect(first?.issues.isEmpty == true)
        expectEqual(c.unconfirmedCopies, 2)
        expectEqual(c.copiesToRemake, 0)
        let firstCopies = Set(s.work.copies.compactMap(\.id))
        // Their clock runs from the look after the writes, which found the account at work.
        expectEqual(s.mainState.waitingSince.count, 1)
        expectEqual(s.familyState.waitingSince.count, 1)

        // Five minutes on, the automatic sync: the two still wait, so nothing new is written.
        s.work.calls = []
        s.exchange.advance(300)
        let second = await c.syncNow(automatic: true)
        expectEqual(second?.created, 0)
        expectEqual(second?.deferred, 2)
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expectEqual(c.unconfirmedCopies, 2)

        // Ten minutes after they were first seen waiting they still show no id. Whether they are
        // at the server cannot be told from here, so the app does not make them again: each
        // becomes a question to the user. Nothing is written, and with two questions open nothing
        // new goes into the work calendar.
        s.work.calls = []
        s.exchange.advance(400)
        let third = await c.syncNow(automatic: true)
        expectEqual(third?.remade, 0)
        expectEqual(third?.created, 0)
        expectEqual(third?.deferred, 2)
        expect(third?.issues.contains { $0.message.hasPrefix("Exchange has not confirmed 2 copies.") } == true, third?.issues.map(\.message).joined(separator: " | ") ?? "")
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expectEqual(Set(s.work.copies.compactMap(\.id)), firstCopies, "the two copies are the events they were")
        expectEqual(c.copyChecks.map(\.title), ["Dentist", "Piano"], "earliest event first")
        expectEqual(c.copyChecks.map(\.pairId), [SyncCoordinator.mainPairId, "family"])
        expectEqual(c.copyChecks.map(\.copyCalendar), ["the work calendar", "the work calendar"])
        expectEqual(c.copiesToRemake, 0)
        expectEqual(c.unconfirmedCopies, 0, "they wait for the user now, not for a later look")
        expect(s.mainState.remakesApproved.isEmpty && s.familyState.remakesApproved.isEmpty)

        // However long the questions stay open, nothing is made again and nothing new is written
        // there. It is said once, not with every sync.
        s.exchange.advance(3600)
        let fourth = await c.syncNow(automatic: true)
        expectEqual(fourth?.remade, 0)
        expectEqual(fourth?.created, 0)
        expectEqual(fourth?.deferred, 2)
        expect(fourth?.issues.isEmpty == true, fourth?.issues.map(\.message).joined(separator: " | ") ?? "")
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expectEqual(c.copyChecks.count, 2)
        // A later look has nothing to wait for, so it asks macOS nothing.
        let asked = s.exchange.refreshes
        expect(!(await c.lookAtWaitingWrites()))
        expectEqual(s.exchange.refreshes, asked)

        // The user looks at Outlook. The first copy is there after all: nothing is done with it.
        guard c.copyChecks.count == 2 else { return }
        expectEqual(c.answer(c.copyChecks[0], .isThere), nil)
        expectEqual(c.copyChecks.map(\.title), ["Piano"])
        expectEqual(c.copiesToRemake, 0)
        // The second is not there: the next sync makes it again.
        let piano = c.copyChecks[0]
        expectEqual(c.answer(piano, .makeAgain), nil)
        expect(c.copyChecks.isEmpty)
        expectEqual(c.copiesToRemake, 1)
        expectEqual(s.familyState.remakesApproved.count, 1)
        expect(s.mainState.remakesApproved.isEmpty)
        expect(s.workWrites.isEmpty, "an answer writes nothing into a calendar")
        // An answer to a question that is over changes nothing.
        expectEqual(c.answer(piano, .makeAgain), nil)
        expectEqual(c.answer(piano, .isThere), nil)
        expectEqual(c.copiesToRemake, 1)
        expect(c.logger.entries.contains { $0.message.contains("Answer for the copy of \"Piano\" in the work calendar: it is not in Outlook") })

        // The server takes copies again, except the two from before. The one the user did not find
        // is made again, one new event for the old one, and the rest follow. The one the user saw
        // in Outlook stays the event it was.
        let earlierPiano = s.work.copies.first { $0.title == "Piano" }!.id!
        let earlierDentist = s.work.copies.first { $0.title == "Dentist" }!.id!
        s.work.calls = []
        s.exchange.deliver(true)
        s.exchange.stick(Array(firstCopies))
        s.exchange.advance(300)
        let healed = await c.syncNow(automatic: true)
        expect(healed?.held == false && healed?.fatalError == nil)
        expectEqual(healed?.remade, 1)
        expectEqual(healed?.created, 2)
        expectEqual(healed?.deferred, 0)
        expect(healed?.issues.isEmpty == true, healed?.issues.map(\.message).joined(separator: " | ") ?? "")
        expectEqual(s.workWrites, ["delete:\(earlierPiano)", "create:Piano", "create:Choir", "create:Judo"])
        expectEqual(s.workCopyTitles, ["Choir", "Dentist", "Judo", "Piano"])
        expectEqual(s.work.copies.first { $0.title == "Dentist" }?.id, earlierDentist)
        expectEqual(c.unconfirmedCopies, 0)
        expectEqual(c.copiesToRemake, 0)
        expect(c.copyChecks.isEmpty)
        // The originals and the work event were never touched, and no question was raised.
        expectEqual(s.base.origins.map(\.title), ["Dentist"])
        expectEqual(s.base.event(dentist.id!), dentist)
        expectEqual(s.family.origins.map(\.title).sorted(), ["Choir", "Judo", "Piano"])
        expectEqual(s.work.origins.map(\.title), ["Lecture"])
        expect(c.deletionChecks.isEmpty)
        expectEqual(await c.syncNow(automatic: true)?.changes, 0)
    }

    @MainActor
    private static func coordinatorRace() async throws {
        let s = Setup()
        let c = s.coordinator
        s.base.add(SyncEvent(title: "Dentist", time: s.time(day: 2, hour: 15)))
        s.family.add(SyncEvent(title: "Piano", time: s.time(day: 3, hour: 16)))
        s.family.add(SyncEvent(title: "Choir", time: s.time(day: 4, hour: 16)))
        s.work.add(SyncEvent(title: "Lecture", time: s.time(day: 1, hour: 10)))

        // The account answers when the sync looks, and is signed out a moment later.
        s.exchange.be(.failing(7), afterRounds: 1)
        let first = await c.syncNow()
        expect(first?.held == false && first?.fatalError == nil)
        expectEqual(s.workWrites, ["create:Dentist", "create:Piano"])
        expectEqual(first?.deferred, 1)
        let firstCopies = Set(s.work.copies.compactMap(\.id))
        // The look after the writes finds the account failing. The two copies wait: they may still
        // go out when it is back.
        if case .unreachable = c.exchangeStatus {} else { expect(false, "\(c.exchangeStatus)") }
        expectEqual(c.unconfirmedCopies, 2)
        expectEqual(c.copiesToRemake, 0)
        expect(s.mainState.waitingSince.isEmpty && s.familyState.waitingSince.isEmpty, "their clock does not run while the account is out")
        // The copy that went the other way, into Google, is fine and stays out of it.
        expectEqual(s.base.copies.map(\.title), ["Lecture"])

        // Still signed out an hour later: the sync waits, and nothing is given up.
        s.work.calls = []
        s.exchange.advance(3600)
        let held = await c.syncNow(automatic: true)
        expect(held?.held == true)
        expect(s.work.calls.isEmpty)
        expectEqual(c.unconfirmedCopies, 2)
        expectEqual(c.copiesToRemake, 0)

        // Signed in again, but macOS does not send what was written while it was out. The sync
        // sees the two still waiting and writes nothing new at work.
        s.exchange.be(.working)
        s.exchange.stick(Array(firstCopies))
        s.exchange.advance(600)
        let back = await c.syncNow(automatic: true)
        expect(back?.held == false)
        expectEqual(back?.created, 0)
        expectEqual(back?.deferred, 1)
        expect(s.workWrites.isEmpty)
        expectEqual(s.mainState.waitingSince.count + s.familyState.waitingSince.count, 2, "now their clock runs")

        // Ten minutes with the account at work and they still show no id. The app asks, and makes
        // nothing again by itself: it cannot tell these two from a copy that is at the server and
        // only never showed its id.
        s.exchange.advance(600)
        let asking = await c.syncNow(automatic: true)
        expect(asking?.held == false && asking?.fatalError == nil)
        expectEqual(asking?.remade, 0)
        expectEqual(asking?.created, 0)
        expectEqual(asking?.deferred, 1)
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expectEqual(c.copyChecks.map(\.title), ["Dentist", "Piano"])
        expectEqual(c.copiesToRemake, 0)
        expectEqual(Set(s.work.copies.compactMap(\.id)), firstCopies)

        // The user does not find them in Outlook and says so for both. Each is made again, one new
        // event for one old one, and this time they arrive. The third copy follows.
        for check in c.copyChecks { expectEqual(c.answer(check, .makeAgain), nil) }
        expectEqual(c.copiesToRemake, 2)
        expect(c.copyChecks.isEmpty)
        s.exchange.advance(600)
        let healed = await c.syncNow(automatic: true)
        expect(healed?.held == false && healed?.fatalError == nil)
        expectEqual(healed?.remade, 2)
        expectEqual(healed?.created, 1)
        expectEqual(healed?.deferred, 0)
        expectEqual(s.workCopyTitles, ["Choir", "Dentist", "Piano"])
        expect(Set(s.work.copies.compactMap(\.id)).isDisjoint(with: firstCopies), "new events, the earlier ones are gone")
        expectEqual(s.workWrites.filter { $0.hasPrefix("delete") }.count, 2)
        expectEqual(c.copiesToRemake, 0)
        expectEqual(c.unconfirmedCopies, 0)
        expect(s.mainState.unconfirmedWrites.isEmpty && s.familyState.unconfirmedWrites.isEmpty, "the two deletions are confirmed by the round after them")
        expectEqual(c.exchangeStatus.holdsWrites, false)
        expectEqual(s.base.origins.map(\.title), ["Dentist"])
        expectEqual(s.family.origins.map(\.title).sorted(), ["Choir", "Piano"])
        expectEqual(s.work.origins.map(\.title), ["Lecture"])
        expectEqual(await c.syncNow(automatic: true)?.changes, 0)
        expect(c.deletionChecks.isEmpty, "no question was raised anywhere along the way")
    }

    @MainActor
    private static func coordinatorStraggler() async throws {
        let s = Setup()
        let c = s.coordinator
        for (index, title) in ["Piano", "Choir", "Judo", "Swimming"].enumerated() {
            s.family.add(SyncEvent(title: title, time: s.time(day: 2 + index, hour: 16)))
        }
        // The server takes every copy but the first, which lags behind, as one of sixteen did on
        // the first real sync. The second copy shows that the account works, and the rest follow.
        // The work calendar is empty, so the first copy made there goes by the id "a-1".
        s.exchange.stick(["a-1"])
        let report = await c.syncNow()
        expectEqual(report?.created, 4)
        expectEqual(report?.deferred, 0)
        expectEqual(s.workCopyTitles, ["Choir", "Judo", "Piano", "Swimming"])
        expectEqual(c.unconfirmedCopies, 1, "only the one that lags still waits")
        let lagging = s.familyState.waitingNewCopyIds(on: .a)
        expectEqual(lagging.count, 1)
        expect(report?.issues.isEmpty == true)

        // It arrives a little later, and a later look sees that. Nothing is made again.
        s.exchange.unstick()
        s.exchange.advance(20)
        expect(!(await c.lookAtWaitingWrites()))
        expectEqual(c.unconfirmedCopies, 0)
        expectEqual(c.copiesToRemake, 0)
        expect(c.copyChecks.isEmpty)
        expect(s.work.event(lagging[0]) != nil)

        // Its id never shows, as with the copy of 30 November 2026 that was at the server all
        // along. Here it is the only copy of its sync, so no other copy speaks for it. After ten
        // minutes the app asks about it. It writes nothing.
        let t = Setup()
        let d = t.coordinator
        t.family.add(SyncEvent(title: "Piano", time: t.time(day: 2, hour: 16)))
        t.exchange.stick(["a-1"])
        await d.syncNow()
        expectEqual(d.unconfirmedCopies, 1)
        t.exchange.advance(300)
        expectEqual(await d.syncNow(automatic: true)?.changes, 0)
        t.exchange.advance(400)
        t.work.calls = []
        let again = await d.syncNow(automatic: true)
        expectEqual(again?.remade, 0)
        expectEqual(again?.changes, 0)
        expect(t.workWrites.isEmpty, t.workWrites.joined(separator: ","))
        expectEqual(d.copyChecks.map(\.title), ["Piano"])
        expectEqual(d.unconfirmedCopies, 0)
        expectEqual(d.copiesToRemake, 0)
        expectEqual(t.workCopyTitles, ["Piano"])
        // What the question says.
        guard let check = d.copyChecks.first else { return }
        expectEqual(check.id, "family/copy/\(check.key)")
        expectEqual(check.shownTitle, "Piano")
        expect(check.explanation.hasPrefix("Exchange has not confirmed this copy in the work calendar. It may be there all the same."), check.explanation)
        expect(check.explanation.contains("Look at that day in Outlook."), check.explanation)
        expectEqual(CopyCheck.label(for: .isThere), "It Is in Outlook")
        expectEqual(CopyCheck.label(for: .makeAgain), "Not in Outlook, Make It Again")
        expectEqual(CopyCheck(pairId: "p", key: "k", title: "", start: at(0), copyCalendar: "x").shownTitle, "(No title)")
        // Day and both times, as the deleted events show them.
        let utc = TimeZone(identifier: "UTC")!
        expectEqual(check.time, t.family.origins.first { $0.title == "Piano" }?.time)
        expectEqual(check.when(timeZone: utc), DeletionCheck.when(check.time!, timeZone: utc))
        expect(check.when(timeZone: utc).contains(" – "), check.when(timeZone: utc))
        expectEqual(check.doubt, .noId)
        expectEqual(check.copyTitle, "Piano")

        // One open question does not stop new copies, and does not hold them up: the next one goes
        // ahead at once, and its id shows that the account works. It was made long after the copy
        // in question, so it says nothing about the moment that one was written.
        t.family.add(SyncEvent(title: "Swimming", time: t.time(day: 6, hour: 16)))
        t.exchange.advance(600)
        t.work.calls = []
        let more = await d.syncNow(automatic: true)
        expectEqual(more?.created, 1)
        expectEqual(more?.deferred, 0)
        expectEqual(more?.remade, 0)
        expectEqual(t.workWrites, ["create:Swimming"])
        expectEqual(d.copyChecks.map(\.title), ["Piano"], "the question stays as it is")
        expectEqual(d.unconfirmedCopies, 0)

        // The user sees the copy in Outlook and says so. That is the end of it: the copy stays the
        // event it was, and nothing is ever written for it.
        let pianoId = t.work.copies.first { $0.title == "Piano" }!.id!
        expectEqual(d.answer(check, .isThere), nil)
        expect(d.copyChecks.isEmpty)
        t.exchange.advance(600)
        t.work.calls = []
        expectEqual(await d.syncNow(automatic: true)?.changes, 0)
        expect(t.workWrites.isEmpty)
        expectEqual(t.work.copies.first { $0.title == "Piano" }?.id, pianoId)
        expectEqual(t.workCopyTitles, ["Piano", "Swimming"])

        // A question also ends by itself when the id shows up after all, however late. And if the
        // user had already said "make it again", that is called off: a copy that carries the
        // server's id is there.
        let u = Setup()
        let e = u.coordinator
        u.family.add(SyncEvent(title: "Piano", time: u.time(day: 2, hour: 16)))
        u.family.add(SyncEvent(title: "Choir", time: u.time(day: 3, hour: 16)))
        u.exchange.stick(["a-1", "a-2"])
        await e.syncNow()
        u.exchange.advance(700)
        await e.syncNow(automatic: true)
        expectEqual(e.copyChecks.map(\.title), ["Piano", "Choir"])
        guard e.copyChecks.count == 2 else { return }
        expectEqual(e.answer(e.copyChecks[1], .makeAgain), nil)
        expectEqual(e.copiesToRemake, 1)
        expectEqual(e.copyChecks.map(\.title), ["Piano"])
        u.exchange.unstick()
        u.exchange.advance(7200)
        u.work.calls = []
        let late = await e.syncNow(automatic: true)
        expectEqual(late?.remade, 0)
        expectEqual(late?.changes, 0)
        expect(u.workWrites.isEmpty, u.workWrites.joined(separator: ","))
        expect(e.copyChecks.isEmpty)
        expectEqual(e.copiesToRemake, 0)
        expectEqual(u.workCopyTitles, ["Choir", "Piano"])
        expect(e.logger.entries.contains { $0.message == "2 earlier writes into an Exchange calendar have reached the server" })
    }

    // MARK: - Neighbours

    private static func neighbourRules() async throws {
        let rule = NeighbourRule()
        func speaks(_ written: TimeInterval, _ witnesses: [TimeInterval], rule: NeighbourRule = rule) -> Bool {
            rule.speaks(for: at(written), witnesses: witnesses.map(at))
        }
        // 1 December 2026: one copy at second 17, twenty-four at second 21, three of them without id.
        expect(speaks(21, [17, 21]), "the others of its second")
        expect(speaks(17, [21]), "the first copy, by those that followed it")
        expect(speaks(100, [100]), "written in the same second")
        expect(speaks(100, [160]), "a minute later still counts")
        expect(!speaks(100, [161]), "more than a minute later says nothing about that moment")
        expect(!speaks(100, [99]) && !speaks(100, [40, 99]), "a witness written before the copy does not count: the account may have dropped out in between")
        expect(!speaks(100, [700, 4000]), "a copy that arrived much later does not speak for an earlier one")
        expect(!speaks(100, []), "no witness, no word")
        expect(speaks(100, [190], rule: NeighbourRule(span: 90)) && !speaks(100, [191], rule: NeighbourRule(span: 90)))
        // A witness is a copy seen with the id soon after it was written.
        expect(rule.isWitness(written: at(100), seenAt: at(100)) && rule.isWitness(written: at(100), seenAt: at(700)))
        expect(!rule.isWitness(written: at(100), seenAt: at(701)), "an id that turns up later says that it got there, not when")
        expect(!rule.isWitness(written: at(100), seenAt: at(99)), "the clock was set back in between")
        // It is kept for a week.
        let week: TimeInterval = 7 * 86400
        expect(rule.keeps(at(100), at: at(100)) && rule.keeps(at(100), at: at(100 + week)))
        expect(!rule.keeps(at(100), at: at(101 + week)))
        expect(!rule.keeps(at(100), at: at(99)), "one from the future: the clock was set back")
        // The second copy of a sync goes ahead when the first has shown no id for `copyPatience`.
        // It has to be near enough to be the witness of the first.
        let watch = ExchangeWatch(refresh: {}, accounts: { _ in [] }, copies: { _ in [:] })
        expect(watch.neighbours.span >= watch.copyPatience + 10, "\(watch.neighbours.span) against \(watch.copyPatience)")
        expect(watch.neighbours.span <= 120, "kept short: it stands for one moment of the account")
        expectEqual(watch.neighbours, NeighbourRule(span: 60, seenWithin: 600, keep: week))
    }

    private static func neighbourSettling() async throws {
        func pair(_ origin: String, copy: String, side: Side = .b) -> Mapping {
            Mapping(originSide: side, originId: origin, copyId: copy, originFingerprint: "f", copyFingerprint: "f",
                    originStart: at(86400), originTitle: origin, lastSyncedAt: at(0))
        }
        let round = [AccountStanding(lastStart: at(10), lastEnd: at(11))]
        func look(_ state: inout SyncState, at time: TimeInterval, reached: Bool = true, standing shown: [String: CopyStanding],
                  rule: NeighbourRule = NeighbourRule(), others: [Side: [Date]] = [:]) -> SyncState.Settlement {
            state.settleUnconfirmed(standing: { shown[$0.copyId] }, accounts: round, reached: reached, now: at(time), doubtAfter: 600,
                                    rule: rule, otherWitnesses: others)
        }
        var fresh = SyncState()
        fresh.mappings = [pair("o1", copy: "c1"), pair("o2", copy: "c2"), pair("o3", copy: "c3")]
        fresh.noteUnconfirmedCopy("b:o1", at: at(1), isNew: true)
        fresh.noteUnconfirmedCopy("b:o2", at: at(1), isNew: true)
        // A copy the app changed, which shows no id either.
        fresh.noteUnconfirmedCopy("b:o3", at: at(1), isNew: false)
        let none: [String: CopyStanding] = ["c1": .notYet, "c2": .notYet, "c3": .notYet]
        let first: [String: CopyStanding] = ["c1": .onServer, "c2": .notYet, "c3": .notYet]

        // Two new copies written in the same second. The look after the sync sees one of them
        // with the server's id. That one has arrived, and it is a witness from here on: the
        // account was sending when it was written. Nothing is decided about the other yet. It
        // still has the chance to show its own id, which is the better proof.
        var state = fresh
        let seen = look(&state, at: 7, standing: first)
        expectEqual(seen.confirmed, 1)
        expect(seen.spokenFor == 0 && seen.inDoubt == 0)
        // Kept with the time to a fraction of a second, which here is the whole second.
        expectEqual(state.witnesses, [ArrivalWitness(side: .a, written: at(1), instant: at(1).timeIntervalSince1970)])
        expectEqual(Set(state.unconfirmedCopies.keys), ["b:o2", "b:o3"])
        expectEqual(look(&state, at: 300, standing: first).spokenFor, 0, "its time is not up")
        expectEqual(state.waitingWithoutId(standing: { first[$0.copyId] }, on: [.a], now: at(300), rule: NeighbourRule()),
                    SyncState.WaitingWithoutId(waiting: 1, withWitness: 1), "for a report: the new copy that waits, not the changed one")
        // Its time is up. It is not asked about, and nothing is left on record for it. The
        // changed copy is a question whatever is on record: a witness, like an id, says that the
        // server has the copy, not that it has the change.
        let settled = look(&state, at: 607, standing: first)
        expectEqual(settled.spokenForKeys, ["b:o2"])
        expectEqual(settled.inDoubt, 1)
        expectEqual(settled.confirmed, 0, "it is not called confirmed: no id was seen")
        expect(settled.changedSomething)
        expectEqual(state.copiesInDoubt, ["b:o3": .change])
        expect(state.unconfirmedCopies.isEmpty && state.unconfirmedCreates.isEmpty && state.waitingSince.isEmpty)
        expect(state.remakesApproved.isEmpty && state.ownProofOnly.isEmpty)
        expect(state.waitingNewCopyIds(on: .a).isEmpty)
        expectEqual(state.copyIdsInDoubt(on: .a), ["c3"])

        // No copy shows the id, so there is no witness, and both are asked about.
        var alone = fresh
        _ = look(&alone, at: 7, standing: none)
        let asked = look(&alone, at: 607, standing: none)
        expectEqual(asked.spokenFor, 0)
        expectEqual(asked.inDoubt, 3)
        expectEqual(alone.copiesInDoubt, ["b:o1": .noId, "b:o2": .noId, "b:o3": .change])
        expect(alone.witnesses.isEmpty)
        // A question that is open never ends on the word of another copy. The id of the first
        // shows up later: its own question ends by that, the other one's stays. A copy that was
        // asked about is no witness either.
        let later = look(&alone, at: 900, standing: first)
        expectEqual(later.confirmed, 1)
        expectEqual(later.spokenFor, 0)
        expectEqual(alone.copiesInDoubt, ["b:o2": .noId, "b:o3": .change])
        expect(alone.witnesses.isEmpty)
        // Not even on a witness that another pair hands in.
        expectEqual(look(&alone, at: 1000, standing: first, others: [.a: [at(1)]]).spokenFor, 0)
        expectEqual(alone.copiesInDoubt["b:o2"], .noId)
        // The user looked in Outlook and did not find the copy. That stands: while the answer
        // waits for the next sync, and after it was taken back.
        expect(alone.answerCopyInDoubt("b:o2", .makeAgain))
        expectEqual(look(&alone, at: 1100, standing: first, others: [.a: [at(1)]]).spokenFor, 0)
        expectEqual(alone.remakesApproved, ["b:o2": .noId], "the answer stands")
        expect(alone.withdrawRemake("b:o2"))
        expectEqual(look(&alone, at: 1200, standing: first, others: [.a: [at(1)]]).spokenFor, 0)
        expectEqual(alone.copiesInDoubt["b:o2"], .noId, "the question stays open for the user")
        expect(alone.ownProofOnly.isEmpty, "a question needs no mark: only its own id or the answer ends it anyway")

        // The id has to be seen soon after the copy was written. One that turns up later says
        // that the copy got there, not when. Here it is seen 601 seconds after.
        var late = fresh
        _ = look(&late, at: 20, standing: none)
        let tooLate = look(&late, at: 602, standing: first)
        expectEqual(tooLate.confirmed, 1)
        expect(late.witnesses.isEmpty)
        expectEqual(look(&late, at: 620, standing: first).inDoubt, 2)
        expectEqual(late.copiesInDoubt["b:o2"], .noId)
        // Seen a second earlier, it is a witness.
        var inTime = fresh
        _ = look(&inTime, at: 20, standing: none)
        _ = look(&inTime, at: 601, standing: first)
        expectEqual(inTime.witnesses.count, 1)
        expectEqual(look(&inTime, at: 620, standing: first).spokenForKeys, ["b:o2"])

        // Only a witness written in the same second or up to a minute later counts.
        func twoCopies(first: TimeInterval, second: TimeInterval) -> SyncState {
            var state = SyncState()
            state.mappings = [pair("o1", copy: "c1"), pair("o2", copy: "c2")]
            state.noteUnconfirmedCopy("b:o1", at: at(first), isNew: true)
            state.noteUnconfirmedCopy("b:o2", at: at(second), isNew: true)
            return state
        }
        /// The first copy shows its id at once, the second never. Whether the second is spared.
        func spared(witness: TimeInterval, copy: TimeInterval, rule: NeighbourRule = NeighbourRule()) -> Bool {
            var state = twoCopies(first: witness, second: copy)
            let shown: [String: CopyStanding] = ["c1": .onServer, "c2": .notYet]
            let start = max(witness, copy) + 5
            _ = look(&state, at: start, standing: shown, rule: rule)
            let due = look(&state, at: start + 600, standing: shown, rule: rule)
            expectEqual(due.spokenFor + due.inDoubt, 1, "decided one way or the other")
            return due.spokenForKeys == ["b:o2"] && state.copiesInDoubt.isEmpty
        }
        expect(spared(witness: 100, copy: 100))
        expect(spared(witness: 160, copy: 100), "the witness was written a minute after the copy")
        expect(!spared(witness: 161, copy: 100))
        expect(!spared(witness: 100, copy: 101), "the copy was written after the witness")
        expect(!spared(witness: 100, copy: 104))
        expect(spared(witness: 190, copy: 100, rule: NeighbourRule(span: 90)))
        expect(!spared(witness: 191, copy: 100, rule: NeighbourRule(span: 90)))

        // A witness found by a look speaks from the next look on. Here the first copy is seen
        // with its id at the very look at which the second one's time is up.
        var same = twoCopies(first: 100, second: 100)
        _ = look(&same, at: 100, standing: ["c1": .notYet, "c2": .notYet])
        let both = look(&same, at: 700, standing: ["c1": .onServer, "c2": .notYet])
        expectEqual(both.confirmed, 1)
        expectEqual(both.spokenFor, 0)
        expectEqual(same.copiesInDoubt, ["b:o2": .noId])
        expectEqual(same.witnesses.count, 1)
        // Copies of one second make one witness.
        var twins = twoCopies(first: 100, second: 100)
        _ = look(&twins, at: 105, standing: ["c1": .onServer, "c2": .onServer])
        expectEqual(toTheSecond(twins.witnesses), [ArrivalWitness(side: .a, written: at(100))])
        // A copy the account's round speaks for, without its id being seen, is no witness. Neither
        // is a copy the app changed.
        var unseen = twoCopies(first: 1, second: 1)
        let byRound = unseen.settleUnconfirmed(standing: { _ in nil }, accounts: round, reached: true, now: at(20), doubtAfter: 600)
        expectEqual(byRound.confirmed, 2)
        expect(unseen.witnesses.isEmpty)
        var allSeen = fresh
        allSeen.noteUnconfirmedCopy("b:o3", at: at(3), isNew: false)
        expectEqual(look(&allSeen, at: 20, standing: ["c1": .onServer, "c2": .onServer, "c3": .onServer]).confirmed, 3)
        expectEqual(toTheSecond(allSeen.witnesses), [ArrivalWitness(side: .a, written: at(1))], "the two new copies, not the one changed at second 3")

        // A look that finds the account out of reach while a new copy waits: it may be one
        // written just as the account dropped out. From then on it has no witness and is none.
        var outage = fresh
        _ = look(&outage, at: 7, standing: none)
        let out = look(&outage, at: 30, reached: false, standing: none)
        expect(out.noted && out.spokenFor == 0)
        expectEqual(outage.ownProofOnly, ["b:o1", "b:o2"], "the new copies, not the changed one")
        expect(outage.waitingSince.isEmpty, "and their clock starts over")
        // The account is back and the first copy shows its id, well within the time. It has
        // arrived. It is no witness.
        let back = look(&outage, at: 60, standing: first)
        expectEqual(back.confirmed, 1)
        expect(outage.witnesses.isEmpty)
        expectEqual(outage.ownProofOnly, ["b:o2"], "the mark goes when the copy stops waiting")
        // The other one is asked about, whatever witness is on record.
        let afterOutage = look(&outage, at: 660, standing: first, others: [.a: [at(1)]])
        expectEqual(afterOutage.spokenFor, 0)
        expectEqual(afterOutage.inDoubt, 2)
        expectEqual(outage.copiesInDoubt, ["b:o2": .noId, "b:o3": .change])
        expect(outage.ownProofOnly.isEmpty)
        // A copy that shows its id at the look that finds the account out of reach has arrived.
        // It is no witness: when it was sent is not known.
        var seenWhileOut = fresh
        let whileOut = look(&seenWhileOut, at: 7, reached: false, standing: first)
        expectEqual(whileOut.confirmed, 1)
        expect(seenWhileOut.witnesses.isEmpty)
        expectEqual(seenWhileOut.ownProofOnly, ["b:o2"])

        // The same note for a look that settles nothing, such as the one before a preview.
        var noted = fresh
        _ = look(&noted, at: 7, standing: none)
        expect(noted.noteOutOfReach())
        expectEqual(noted.ownProofOnly, ["b:o1", "b:o2"])
        expect(noted.waitingSince.isEmpty)
        expect(!noted.noteOutOfReach(), "nothing new to note")
        expectEqual(Set(noted.unconfirmedCopies.keys), ["b:o1", "b:o2", "b:o3"], "nothing is settled by it")
        expect(noted.copiesInDoubt.isEmpty)
        var idle = SyncState()
        idle.mappings = fresh.mappings
        idle.copiesInDoubt = ["b:o1": .noId]
        expect(!idle.noteOutOfReach() && idle.ownProofOnly.isEmpty)
        expectEqual(idle.copiesInDoubt, ["b:o1": .noId])

        // The app changes a new copy that still waits. The time on record is now that of the
        // change, and macOS may send the copy only because of it. It is asked about, also with a
        // witness that fits the new time.
        var changed = fresh
        changed.noteUnconfirmedCopy("b:o2", at: at(40), isNew: false)
        expectEqual(changed.ownProofOnly, ["b:o2"])
        expect(changed.unconfirmedCreates.contains("b:o2"), "it is still a new copy, which its own id settles")
        expectEqual(changed.unconfirmedCopies["b:o2"], at(40))
        _ = look(&changed, at: 45, standing: first)
        let afterChange = look(&changed, at: 645, standing: first, others: [.a: [at(40), at(1)]])
        expectEqual(afterChange.spokenFor, 0)
        expectEqual(changed.copiesInDoubt["b:o2"], .noId)
        // And it is no witness.
        var changedWitness = fresh
        changedWitness.noteUnconfirmedCopy("b:o1", at: at(3), isNew: false)
        expectEqual(look(&changedWitness, at: 7, standing: first).confirmed, 1)
        expect(changedWitness.witnesses.isEmpty)
        // A change to a copy that is not new marks nothing.
        var plain = SyncState()
        plain.mappings = fresh.mappings
        plain.noteUnconfirmedCopy("b:o3", at: at(1), isNew: false)
        plain.noteUnconfirmedCopy("b:o3", at: at(2), isNew: false)
        expect(plain.ownProofOnly.isEmpty)

        // A copy the app made again because the user did not find the earlier one in Outlook.
        var remade = fresh
        remade.settleByOwnProofOnly("b:o2")
        remade.settleByOwnProofOnly("b:o3")
        remade.settleByOwnProofOnly("b:nothing")
        expectEqual(remade.ownProofOnly, ["b:o2"], "only a new copy that waits")
        _ = look(&remade, at: 7, standing: first)
        expectEqual(look(&remade, at: 607, standing: first).spokenFor, 0)
        expectEqual(remade.copiesInDoubt["b:o2"], .noId)
        // An event made anew starts without the mark.
        var anew = fresh
        anew.settleByOwnProofOnly("b:o2")
        anew.noteUnconfirmedCopy("b:o2", at: at(50), isNew: true)
        expect(anew.ownProofOnly.isEmpty)

        // Witnesses count for the calendar they were written into. One on the other side of the
        // pair says nothing, whether this pair keeps it or another pair hands it in.
        var sides = SyncState()
        sides.mappings = [pair("o1", copy: "c1"), pair("w1", copy: "g1", side: .a)]
        sides.noteUnconfirmedCopy("b:o1", at: at(1), isNew: true)
        sides.noteUnconfirmedCopy("a:w1", at: at(1), isNew: true)
        _ = look(&sides, at: 7, standing: ["c1": .notYet, "g1": .onServer])
        expectEqual(toTheSecond(sides.witnesses), [ArrivalWitness(side: .b, written: at(1))])
        let crossed = look(&sides, at: 607, standing: ["c1": .notYet, "g1": .onServer], others: [.b: [at(1)]])
        expectEqual(crossed.spokenFor, 0)
        expectEqual(sides.copiesInDoubt, ["b:o1": .noId])
        // Another pair's witness in the same calendar does count.
        var shared = SyncState()
        shared.mappings = [pair("o1", copy: "c1")]
        shared.noteUnconfirmedCopy("b:o1", at: at(1), isNew: true)
        _ = look(&shared, at: 7, standing: ["c1": .notYet])
        expectEqual(look(&shared, at: 607, standing: ["c1": .notYet], others: [.a: [at(30)]]).spokenForKeys, ["b:o1"])

        // A witness is kept for a week. One from the future goes at once: the clock was set back.
        let week: TimeInterval = 7 * 86400
        var old = SyncState()
        old.mappings = [pair("o1", copy: "c1")]
        old.witnesses = [ArrivalWitness(side: .a, written: at(100)), ArrivalWitness(side: .a, written: at(50_000_000))]
        old.noteUnconfirmedCopy("b:o1", at: at(100), isNew: true)
        expect(look(&old, at: 100 + week, standing: ["c1": .notYet]).noted)
        expectEqual(old.witnesses, [ArrivalWitness(side: .a, written: at(100))])
        let afterAWeek = look(&old, at: 700 + week, standing: ["c1": .notYet])
        expectEqual(afterAWeek.spokenFor, 0, "too old to be used")
        expect(old.witnesses.isEmpty)
        expectEqual(old.copiesInDoubt, ["b:o1": .noId])

        // The mark travels with the records of its copy and goes when they go.
        var moved = SyncState()
        moved.mappings = [pair("o9", copy: "c1")]
        moved.noteUnconfirmedCopy("b:o1", at: at(1), isNew: true)
        moved.settleByOwnProofOnly("b:o1")
        moved.moveRecords(from: "b:o1", to: "b:o9")
        expectEqual(moved.ownProofOnly, ["b:o9"])
        moved.mappings = []
        moved.dropRecordsOfForgottenPairs()
        expect(moved.ownProofOnly.isEmpty && moved.unconfirmedCopies.isEmpty)
        var pruned = fresh
        pruned.settleByOwnProofOnly("b:o1")
        pruned.prune(before: at(2 * 86400))
        expect(pruned.mappings.isEmpty && pruned.unconfirmedCopies.isEmpty && pruned.ownProofOnly.isEmpty)

        // Both are saved with the state.
        var saved = fresh
        _ = look(&saved, at: 7, standing: first)
        saved.settleByOwnProofOnly("b:o2")
        let data = try JSONEncoder.sync.encode(saved)
        let again = try JSONDecoder.sync.decode(SyncState.self, from: data)
        expectEqual(again.witnesses, saved.witnesses)
        expectEqual(again.ownProofOnly, ["b:o2"])
        saved.ownProofOnly = []
        let unmarked = try JSONDecoder.sync.decode(SyncState.self, from: JSONEncoder.sync.encode(saved))
        expect(unmarked.ownProofOnly.isEmpty, "a file of this build is read as it is")
        // A file of the build before has neither. That build did not record what its looks found,
        // so the new copies that wait in it are asked about as before, whatever shows up later.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder.sync.encode(saved)) as! [String: Any]
        json.removeValue(forKey: "witnesses")
        json.removeValue(forKey: "ownProofOnly")
        var older = try JSONDecoder.sync.decode(SyncState.self, from: JSONSerialization.data(withJSONObject: json))
        expectEqual(older.ownProofOnly, ["b:o2"], "the new copy that waits, not the changed one")
        expect(older.witnesses.isEmpty)
        expectEqual(look(&older, at: 607, standing: first, others: [.a: [at(1)]]).spokenFor, 0)
        expectEqual(older.copiesInDoubt["b:o2"], .noId)

        // What a report counts.
        var report = fresh
        _ = look(&report, at: 7, standing: first)
        report.mappings += [pair("o4", copy: "c4"), pair("o5", copy: "c5"), pair("o6", copy: "c6")]
        report.noteUnconfirmedCopy("b:o4", at: at(1), isNew: true)
        report.settleByOwnProofOnly("b:o4")
        report.copiesInDoubt["b:o5"] = .noId
        report.noteUnconfirmedCopy("b:o6", at: at(500), isNew: true)
        let shown: [String: CopyStanding] = ["c2": .notYet, "c3": .notYet, "c4": .notYet, "c5": .notYet, "c6": .notYet]
        expectEqual(report.waitingWithoutId(standing: { shown[$0.copyId] }, on: [.a], now: at(600), rule: NeighbourRule()),
                    SyncState.WaitingWithoutId(waiting: 3, withWitness: 1, ownProofOnly: 1, asked: 1))
        expectEqual(report.waitingWithoutId(standing: { shown[$0.copyId] }, on: [.b], now: at(600), rule: NeighbourRule()), SyncState.WaitingWithoutId())
    }

    @MainActor
    private static func coordinatorNeighbours() async throws {
        // As on 1 December 2026: several copies in one sync, and the id of one never shows on this
        // Mac although the server has it. The others are seen with theirs right after the sync,
        // so the account was sending when that one waited to be sent. After its ten minutes the
        // app does not ask about it. From the notes alone this case cannot be told from a server
        // that refused that one copy and took the others: that is the limit of the rule.
        let s = Setup()
        let c = s.coordinator
        for (index, title) in ["Piano", "Choir", "Judo"].enumerated() {
            s.family.add(SyncEvent(title: title, time: s.time(day: 2 + index, hour: 16)))
        }
        s.exchange.stick(["a-1"])
        let first = await c.syncNow()
        expectEqual(first?.created, 3)
        expectEqual(c.unconfirmedCopies, 1)
        // The second copy went ahead after the wait for the first. The look after the sync saw it
        // and the third with the id: they are the witnesses.
        guard let written = s.familyState.unconfirmedCopies.values.first else { return expect(false, "nothing waits") }
        let witnesses = s.familyState.witnesses
        expect(!witnesses.isEmpty && witnesses.allSatisfy { $0.side == .a }, "\(witnesses)")
        let gaps = witnesses.map { $0.written.timeIntervalSince(written) }
        expect(gaps.allSatisfy { $0 > 40 && $0 <= 60 }, "written after the wait for the first, within a minute of it: \(gaps)")
        // Before its time is up nothing is decided, and the report says how things stand.
        s.exchange.advance(300)
        expectEqual(await c.syncNow(automatic: true)?.changes, 0)
        expectEqual(c.unconfirmedCopies, 1)
        var standing = await c.neighbourReport()
        expectEqual(standing, SyncState.WaitingWithoutId(waiting: 1, withWitness: 1))
        s.exchange.advance(400)
        s.work.calls = []
        let due = await c.syncNow(automatic: true)
        expectEqual(due?.changes, 0)
        expectEqual(due?.remade, 0)
        expect(due?.issues.isEmpty == true, due?.issues.map(\.message).joined(separator: " | ") ?? "")
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expect(c.copyChecks.isEmpty, "no question")
        expectEqual(c.unconfirmedCopies, 0)
        expectEqual(c.copiesToRemake, 0)
        expect(s.familyState.unconfirmedCopies.isEmpty && s.familyState.copiesInDoubt.isEmpty && s.familyState.ownProofOnly.isEmpty)
        expectEqual(s.workCopyTitles, ["Choir", "Judo", "Piano"])
        expect(c.logger.entries.contains { $0.message == SyncCoordinator.neighbourMessage(1) }, "the log says what was assumed, and why")
        let named = c.logger.entries.map(\.message).filter { $0.hasPrefix(SyncCoordinator.neighbourNote) }
        expect(named.count == 1 && named.first?.hasPrefix("\(SyncCoordinator.neighbourNote) \"Piano\", which starts 20") == true,
               "and names the copy: \(named)")
        expect(!c.logger.entries.contains { $0.message.hasPrefix("Exchange has not confirmed") })
        expect(!c.logger.entries.contains { $0.message.contains("have reached the server") && $0.message.hasPrefix("3 ") }, "it is not counted as confirmed")
        standing = await c.neighbourReport()
        expectEqual(standing, SyncState.WaitingWithoutId())
        // Nothing holds new copies back afterwards.
        s.family.add(SyncEvent(title: "Swimming", time: s.time(day: 6, hour: 16)))
        s.exchange.advance(600)
        let more = await c.syncNow(automatic: true)
        expectEqual(more?.created, 1)
        expectEqual(more?.deferred, 0)

        // The same sync, with the rule's minute set to the very distance between the copy and its
        // nearest witness, and to a second less.
        func asksAboutTheFirst(spanLess less: TimeInterval) async -> Bool {
            let k = Setup()
            for (index, title) in ["Piano", "Choir", "Judo"].enumerated() {
                k.family.add(SyncEvent(title: title, time: k.time(day: 2 + index, hour: 16)))
            }
            k.exchange.stick(["a-1"])
            await k.coordinator.syncNow()
            guard let made = k.familyState.unconfirmedCopies.values.first,
                  let nearest = k.familyState.witnesses.map({ $0.written.timeIntervalSince(made) }).min() else { expect(false, "no witness"); return true }
            k.coordinator.exchangeWatch.neighbours.span = nearest - less
            k.exchange.advance(700)
            await k.coordinator.syncNow(automatic: true)
            return k.coordinator.copyChecks.map(\.title) == ["Piano"]
        }
        expect(!(await asksAboutTheFirst(spanLess: 0)), "a witness exactly that much later counts")
        expect(await asksAboutTheFirst(spanLess: 1), "one written a second beyond does not")

        // The witness may belong to another pair: both write into the same work calendar,
        // through the same account. Here the main pair's copy lacks the id and Family's, written
        // after it, is seen with its id.
        let t = Setup()
        let d = t.coordinator
        t.base.add(SyncEvent(title: "Dentist", time: t.time(day: 2, hour: 15)))
        t.family.add(SyncEvent(title: "Piano", time: t.time(day: 3, hour: 16)))
        t.exchange.stick(["a-1"])
        await d.syncNow()
        expectEqual(t.workWrites, ["create:Dentist", "create:Piano"])
        expectEqual(t.mainState.unconfirmedCopies.count, 1)
        expect(t.familyState.unconfirmedCopies.isEmpty)
        expect(t.mainState.witnesses.isEmpty && t.familyState.witnesses.count == 1, "the witness is on the other pair's record")
        t.exchange.advance(700)
        await d.syncNow(automatic: true)
        expect(d.copyChecks.isEmpty)
        expect(t.mainState.unconfirmedCopies.isEmpty && t.mainState.copiesInDoubt.isEmpty)
        expectEqual(d.unconfirmedCopies, 0)

        // The other way round: the first copy is seen with its id, and the one written after it
        // never shows one. A witness written before the copy does not count, since the account may
        // have dropped out between the two. The app asks.
        let r = Setup()
        let q = r.coordinator
        r.base.add(SyncEvent(title: "Dentist", time: r.time(day: 2, hour: 15)))
        r.family.add(SyncEvent(title: "Piano", time: r.time(day: 3, hour: 16)))
        r.exchange.stick(["a-2"])
        await q.syncNow()
        expectEqual(r.workWrites, ["create:Dentist", "create:Piano"])
        guard let witness = r.mainState.witnesses.first?.written, let after = r.familyState.unconfirmedCopies.values.first else {
            return expect(false, "the first copy is no witness, or the second does not wait")
        }
        expect(after > witness && after.timeIntervalSince(witness) < 10, "written seconds after the witness")
        r.exchange.advance(700)
        await q.syncNow(automatic: true)
        expectEqual(q.copyChecks.map(\.title), ["Piano"])
        expect(!q.logger.entries.contains { $0.message == SyncCoordinator.neighbourMessage(1) })

        // Both pairs have a copy without the id at the same look. The main pair's was written
        // before the witness and is spared. Family's second was written after it and is asked about.
        let y = Setup()
        let m = y.coordinator
        y.base.add(SyncEvent(title: "Dentist", time: y.time(day: 2, hour: 15)))
        y.family.add(SyncEvent(title: "Piano", time: y.time(day: 3, hour: 16)))
        y.family.add(SyncEvent(title: "Choir", time: y.time(day: 4, hour: 16)))
        y.exchange.stick(["a-1", "a-3"])
        await m.syncNow()
        expectEqual(y.workWrites, ["create:Dentist", "create:Piano", "create:Choir"])
        expectEqual(m.unconfirmedCopies, 2)
        y.exchange.advance(700)
        await m.syncNow(automatic: true)
        expectEqual(m.copyChecks.map(\.title), ["Choir"])
        expect(y.mainState.unconfirmedCopies.isEmpty && y.mainState.copiesInDoubt.isEmpty)
        expect(m.logger.entries.contains { $0.message == SyncCoordinator.neighbourMessage(1) })

        // A copy in another calendar says nothing about this one, although it was written in the
        // same second and is seen with its server's id. Here the Google calendar is watched too.
        let x = Setup()
        let h = x.coordinator
        h.exchangeCalendarLookup = { ["work", "base"] }
        x.base.add(SyncEvent(title: "Dentist", time: x.time(day: 2, hour: 15)))
        x.work.add(SyncEvent(title: "Lecture", time: x.time(day: 1, hour: 10)))
        x.exchange.stick(["a-2"])
        let both = await h.syncNow()
        expectEqual(both?.created, 2)
        expectEqual(x.workWrites, ["create:Dentist"])
        expectEqual(x.base.copies.map(\.title), ["Lecture"])
        expectEqual(x.work.copies.first?.id, "a-2")
        guard let dentistWritten = x.mainState.unconfirmedCopies.values.first else { return expect(false, "the work copy does not wait") }
        expectEqual(x.mainState.witnesses.map(\.side), [.b], "the copy in the Google calendar is a witness, for that calendar")
        expectEqual(x.mainState.witnesses.first?.written, dentistWritten, "written in the same second")
        x.exchange.advance(700)
        await h.syncNow(automatic: true)
        expectEqual(h.copyChecks.map(\.title), ["Dentist"])
        expect(!h.logger.entries.contains { $0.message == SyncCoordinator.neighbourMessage(1) })

        // The same across pairs: Family's copy of a work event goes into the Family calendar, which
        // is watched here too, in the second the main pair writes its copy into the work calendar.
        // Family's is seen with its id. It is a witness for the Family calendar and says nothing
        // about the work calendar.
        let z = Setup()
        let n = z.coordinator
        n.exchangeCalendarLookup = { ["work", "family"] }
        n.updateDirectionOptions(pairId: "family", intoWork: false) { $0.enabled = true }
        z.base.add(SyncEvent(title: "Dentist", time: z.time(day: 2, hour: 15)))
        z.work.add(SyncEvent(title: "Lecture", time: z.time(day: 1, hour: 10)))
        z.exchange.stick(["a-2"])
        await n.syncNow()
        expectEqual(z.workWrites, ["create:Dentist"])
        expectEqual(z.family.copies.map(\.title), ["Lecture"])
        guard let dentistMade = z.mainState.unconfirmedCopies.values.first else { return expect(false, "the work copy does not wait") }
        expectEqual(toTheSecond(z.familyState.witnesses), [ArrivalWitness(side: .b, written: dentistMade)], "Family's copy, written in the same second")
        expect(z.mainState.witnesses.isEmpty)
        z.exchange.advance(700)
        await n.syncNow(automatic: true)
        expectEqual(n.copyChecks.map(\.title), ["Dentist"])
        expect(!n.logger.entries.contains { $0.message == SyncCoordinator.neighbourMessage(1) })

        // Two copies and neither shows the id: there is no witness, and both are asked about. Then
        // the id of one shows up after all. Its own question ends by that. The other one's stays:
        // a question that is open is the user's, and a copy that was asked about is no witness.
        let u = Setup()
        let e = u.coordinator
        u.family.add(SyncEvent(title: "Piano", time: u.time(day: 2, hour: 16)))
        u.family.add(SyncEvent(title: "Choir", time: u.time(day: 3, hour: 16)))
        u.exchange.stick(["a-1", "a-2"])
        await e.syncNow()
        u.exchange.advance(700)
        await e.syncNow(automatic: true)
        expectEqual(e.copyChecks.map(\.title), ["Piano", "Choir"])
        standing = await e.neighbourReport()
        expectEqual(standing, SyncState.WaitingWithoutId(asked: 2))
        u.exchange.unstick()
        u.exchange.stick(["a-1"])
        u.exchange.advance(600)
        u.work.calls = []
        await e.syncNow(automatic: true)
        expectEqual(e.copyChecks.map(\.title), ["Piano"])
        expect(u.workWrites.isEmpty, u.workWrites.joined(separator: ","))
        expect(u.familyState.witnesses.isEmpty)
        expect(!e.logger.entries.contains { $0.message == SyncCoordinator.neighbourMessage(1) })

        // The user did not find a copy in Outlook, and the app makes it again. Why the first one
        // was missing is not known, so the new one is not left to a neighbour: when it shows no id
        // either, the app asks again, although a copy written right after it is seen with its id.
        let v = Setup()
        let f = v.coordinator
        v.family.add(SyncEvent(title: "Piano", time: v.time(day: 2, hour: 16)))
        v.exchange.stick(titled: ["Piano"])
        await f.syncNow()
        v.exchange.advance(700)
        await f.syncNow(automatic: true)
        guard let unfound = f.copyChecks.first else { return expect(false, "no question to answer") }
        expectEqual(f.answer(unfound, .makeAgain), nil)
        v.family.add(SyncEvent(title: "Judo", time: v.time(day: 4, hour: 16)))
        v.exchange.advance(600)
        v.work.calls = []
        let redone = await f.syncNow(automatic: true)
        expectEqual(redone?.remade, 1)
        expectEqual(redone?.created, 1)
        expectEqual(v.workWrites, ["delete:a-1", "create:Piano", "create:Judo"])
        expectEqual(f.unconfirmedCopies, 1)
        expectEqual(v.familyState.ownProofOnly.count, 1, "the copy made again is settled by its own id or the user")
        expectEqual(v.familyState.witnesses.count, 1, "the other new copy is a witness, written after it")
        standing = await f.neighbourReport()
        expectEqual(standing, SyncState.WaitingWithoutId(waiting: 1, ownProofOnly: 1))
        v.exchange.advance(700)
        await f.syncNow(automatic: true)
        expectEqual(f.copyChecks.map(\.title), ["Piano"])
        expect(!f.logger.entries.contains { $0.message == SyncCoordinator.neighbourMessage(1) })
    }

    @MainActor
    private static func coordinatorNeighboursOutage() async throws {
        // The case the rule must not get wrong. The first copy arrives and shows its id, which
        // opens the way for the others. A moment later macOS has lost the sign-in, and the other
        // two are written into a calendar that sends nothing. They stay on this Mac for good.
        let s = Setup()
        let c = s.coordinator
        for (index, title) in ["Piano", "Choir", "Judo"].enumerated() {
            s.family.add(SyncEvent(title: title, time: s.time(day: 2 + index, hour: 16)))
        }
        // The look before the sync and the wait for the first copy find the account at work.
        s.exchange.be(.failing(7), afterRounds: 2)
        let first = await c.syncNow()
        expectEqual(first?.created, 3)
        expectEqual(s.workWrites, ["create:Piano", "create:Choir", "create:Judo"])
        // The look after the writes finds the account failing while the two stand without an id.
        if case .unreachable = c.exchangeStatus {} else { expect(false, "\(c.exchangeStatus)") }
        expectEqual(c.unconfirmedCopies, 2)
        expectEqual(s.familyState.ownProofOnly.count, 2, "from here on only their own id or the user settles them")
        expect(s.familyState.witnesses.isEmpty, "the first copy carries its id, but it was seen with the account out of reach")

        // Signed in again. macOS does not send what was written while it was out.
        s.exchange.be(.working)
        s.exchange.stick(["a-2", "a-3"])
        s.exchange.advance(900)
        await c.syncNow(automatic: true)
        expectEqual(c.unconfirmedCopies, 2)
        let standing = await c.neighbourReport()
        expectEqual(standing, SyncState.WaitingWithoutId(waiting: 2, ownProofOnly: 2))
        // Ten minutes with the account at work. The app asks about both.
        s.exchange.advance(700)
        s.work.calls = []
        let asking = await c.syncNow(automatic: true)
        expectEqual(asking?.remade, 0)
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expectEqual(c.copyChecks.map(\.title), ["Choir", "Judo"])
        expect(!c.logger.entries.contains { $0.message.contains("count as arrived") || $0.message.contains("counts as arrived") })
        // However often the app looks, the questions stay until the user answers.
        s.exchange.advance(3600)
        await c.syncNow(automatic: true)
        expectEqual(c.copyChecks.count, 2)
        // The user does not find them in Outlook, and they are made again.
        for check in c.copyChecks { expectEqual(c.answer(check, .makeAgain), nil) }
        s.exchange.advance(600)
        let healed = await c.syncNow(automatic: true)
        expectEqual(healed?.remade, 2)
        expectEqual(s.workCopyTitles, ["Choir", "Judo", "Piano"])
        expectEqual(c.unconfirmedCopies, 0)
        expect(s.familyState.ownProofOnly.isEmpty, "nothing is left on record")
        expect(s.familyState.witnesses.isEmpty, "a copy made again is no witness")

        // The same, and no look ever sees the account fail: the rounds come back fine and the
        // server takes nothing of the two. The first copy is a witness this time. It was written
        // before the two, so it does not speak for them, and the app asks about both.
        let t = Setup()
        let d = t.coordinator
        for (index, title) in ["Piano", "Choir", "Judo"].enumerated() {
            t.family.add(SyncEvent(title: title, time: t.time(day: 2 + index, hour: 16)))
        }
        t.exchange.stick(["a-2", "a-3"])
        await d.syncNow()
        expectEqual(t.workWrites, ["create:Piano", "create:Choir", "create:Judo"])
        expectEqual(d.unconfirmedCopies, 2)
        expectEqual(t.familyState.witnesses.count, 1)
        expect(t.familyState.ownProofOnly.isEmpty)
        t.exchange.advance(700)
        await d.syncNow(automatic: true)
        expectEqual(d.copyChecks.map(\.title), ["Choir", "Judo"])
        expect(!d.logger.entries.contains { $0.message.contains("count as arrived") || $0.message.contains("counts as arrived") })
    }

    @MainActor
    private static func coordinatorNeighbourLimits() async throws {
        /// Three Family events go into the work calendar. The first copy's id never shows, the
        /// other two are seen with theirs and are its witnesses.
        func batch() async -> Setup {
            let s = Setup()
            for (index, title) in ["Piano", "Choir", "Judo"].enumerated() {
                s.family.add(SyncEvent(title: title, time: s.time(day: 2 + index, hour: 16)))
            }
            s.exchange.stick(["a-1"])
            await s.coordinator.syncNow()
            expectEqual(s.coordinator.unconfirmedCopies, 1)
            expect(!s.familyState.witnesses.isEmpty && s.familyState.ownProofOnly.isEmpty)
            return s
        }
        /// Whether the app asks about the first copy once its time is up with the account at work.
        func asksAboutTheFirst(_ s: Setup) async -> Bool {
            s.exchange.advance(900)
            await s.coordinator.syncNow(automatic: true)
            s.exchange.advance(700)
            s.work.calls = []
            await s.coordinator.syncNow(automatic: true)
            expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
            return s.coordinator.copyChecks.map(\.title) == ["Piano"]
        }
        let plain = await batch()
        expect(!(await asksAboutTheFirst(plain)), "left alone, the copy is not asked about")

        // A preview finds the account out of reach while the copy waits. A preview settles
        // nothing, and the outage is noted all the same: the copy is asked about.
        let p = await batch()
        p.exchange.be(.failing(7))
        let preview = await p.coordinator.syncNow(dryRun: true)
        expect(preview?.issues.first?.message.contains("so Sync Now would wait and write nothing") == true, preview?.issues.first?.message ?? "")
        expectEqual(p.familyState.ownProofOnly.count, 1)
        expect(p.familyState.waitingSince.isEmpty, "and its clock starts over")
        expectEqual(p.coordinator.unconfirmedCopies, 1, "nothing is settled by it")
        var standing = await p.coordinator.neighbourReport()
        expectEqual(standing, SyncState.WaitingWithoutId(waiting: 1, ownProofOnly: 1))
        p.exchange.be(.working)
        expect(await asksAboutTheFirst(p))

        // So does an answer, or the removal of a calendar, that has to wait for the account.
        let r = await batch()
        r.exchange.be(.failing(7))
        let hold = await r.coordinator.removeLinkedCalendar("family")
        expect(hold?.contains("macOS cannot reach Exchange") == true, hold ?? "nil")
        expectEqual(r.familyState.ownProofOnly.count, 1)
        r.exchange.be(.working)
        expect(await asksAboutTheFirst(r))

        // The app started only to write a report, as for a preview file. The app proper may be
        // running beside it, so it reads the records and never writes them, whatever it finds.
        let o = await batch()
        let file = o.coordinator.stateStore(forLinked: "family").url
        let before = try Data(contentsOf: file)
        o.coordinator.observesOnly = true
        o.exchange.be(.failing(7))
        _ = await o.coordinator.syncNow(dryRun: true)
        expectEqual(try Data(contentsOf: file), before)
        standing = await o.coordinator.neighbourReport()
        expectEqual(standing, SyncState.WaitingWithoutId(waiting: 1, withWitness: 1), "the report says what is on record")
        expectEqual(try Data(contentsOf: file), before)
        o.coordinator.observesOnly = false

        // This macOS stops showing the notes. Nothing can be told then, and nothing is decided.
        // What waited through that is asked about once the notes are back.
        let b = await batch()
        b.exchange.show(false)
        b.exchange.advance(900)
        await b.coordinator.syncNow(automatic: true)
        expect(b.coordinator.copyChecks.isEmpty)
        expectEqual(b.coordinator.unconfirmedCopies, 1)
        b.exchange.show(true)
        expect(await asksAboutTheFirst(b))

        // The app changes the copy while it waits, because its original was moved. The copy is
        // asked about: macOS may have sent it only because of the change, at another time.
        let g = await batch()
        guard let piano = g.family.origins.first(where: { $0.title == "Piano" })?.id else { return expect(false, "no original") }
        g.family.edit(piano) { $0.time = g.time(day: 2, hour: 18) }
        g.exchange.advance(120)
        g.work.calls = []
        let update = await g.coordinator.syncNow(automatic: true)
        expectEqual(update?.updated, 1)
        expectEqual(g.workWrites, ["update:a-1"])
        expectEqual(g.familyState.ownProofOnly.count, 1)
        expect(await asksAboutTheFirst(g))
        expectEqual(g.coordinator.copyChecks.first?.doubt, .noId)

        // The records come from the build before, which kept no witnesses and did not record what
        // its looks found. Two copies wait in them. One shows its id soon after the update. It
        // has arrived, and it is no witness: the other one is asked about, as that build would have.
        let l = Setup()
        l.family.add(SyncEvent(title: "Piano", time: l.time(day: 2, hour: 16)))
        l.family.add(SyncEvent(title: "Choir", time: l.time(day: 3, hour: 16)))
        l.exchange.stick(["a-1", "a-2"])
        await l.coordinator.syncNow()
        expectEqual(l.coordinator.unconfirmedCopies, 2)
        let records = l.coordinator.stateStore(forLinked: "family").url
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: records)) as! [String: Any]
        expect(json["witnesses"] != nil && json["ownProofOnly"] != nil, "this build writes both")
        json.removeValue(forKey: "witnesses")
        json.removeValue(forKey: "ownProofOnly")
        try JSONSerialization.data(withJSONObject: json).write(to: records)
        l.exchange.unstick()
        l.exchange.stick(["a-1"])
        l.exchange.advance(20)
        expect(await l.coordinator.lookAtWaitingWrites())
        expectEqual(l.coordinator.unconfirmedCopies, 1)
        expect(l.familyState.witnesses.isEmpty, "seen within the time, but it waited under the build before")
        l.exchange.advance(700)
        await l.coordinator.syncNow(automatic: true)
        expectEqual(l.coordinator.copyChecks.map(\.title), ["Piano"])
    }

    @MainActor
    private static func coordinatorEarlierMarks() async throws {
        let s = Setup()
        let c = s.coordinator
        let dentist = s.base.add(SyncEvent(title: "Dentist", time: s.time(day: 2, hour: 15)))
        // The copy is at the server and its id never showed here.
        s.exchange.stick(["a-1"])
        await c.syncNow()
        expectEqual(c.unconfirmedCopies, 1)
        let copy = s.work.copies.first!.id!
        let key = Mapping.key(.b, dentist.id!)

        // The build before this one gave it ten minutes and then marked it to be made again by the
        // next sync. Its records are on the disk when the new build starts.
        var state = s.mainState
        state.forgetUnconfirmedCopy(key)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder.sync.encode(state)) as! [String: Any]
        json["copiesToRemake"] = [key]
        json.removeValue(forKey: "copiesInDoubt")
        json.removeValue(forKey: "remakesApproved")
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: c.stateStore.url, options: [.atomic])
        expectEqual(s.mainState.copiesInDoubt, [key: .change])
        expect(s.mainState.remakesApproved.isEmpty)

        // The new build reads the mark as a question, and its syncs leave the copy alone.
        c.refreshStateSummary()
        expectEqual(c.copyChecks.map(\.title), ["Dentist"])
        expectEqual(c.copiesToRemake, 0)
        s.work.calls = []
        s.exchange.advance(900)
        let report = await c.syncNow()
        expectEqual(report?.remade, 0)
        expectEqual(report?.changes, 0)
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expectEqual(s.work.copies.map(\.id), [copy])
        expectEqual(c.copyChecks.map(\.title), ["Dentist"])
        expectEqual(c.copyChecks.first?.doubt, .change)
        // Why the earlier build marked it is not on record: for a missing id, or for a change
        // written as the account failed. So the question does not end by itself when the copy
        // shows the server's id. Only an answer ends it.
        s.exchange.unstick()
        s.exchange.advance(900)
        expectEqual(await c.syncNow()?.changes, 0)
        expectEqual(c.copyChecks.map(\.title), ["Dentist"])
        expect(!c.logger.entries.contains { $0.message.contains("have reached the server") })
        // The preview says the same: nothing would be made again.
        let preview = await c.syncNow(dryRun: true)
        expectEqual(preview?.remade, 0)
        expectEqual(preview?.changes, 0)
        // And the old mark is gone from the file once the state has been saved again.
        guard !c.copyChecks.isEmpty else { return expect(false, "no question to answer") }
        expectEqual(c.answer(c.copyChecks[0], .isThere), nil)
        let saved = try String(contentsOf: c.stateStore.url, encoding: .utf8)
        expect(!saved.contains("copiesToRemake"), "the old mark is not written again")
        expect(s.mainState.copiesInDoubt.isEmpty && s.mainState.remakesApproved.isEmpty)
        expectEqual(await c.syncNow()?.changes, 0)
        expectEqual(s.work.copies.map(\.id), [copy])
    }

    @MainActor
    private static func coordinatorChangeInDoubt() async throws {
        let s = Setup()
        let c = s.coordinator
        let dentist = s.base.add(SyncEvent(title: "Dentist", time: s.time(day: 2, hour: 15)))
        await c.syncNow()
        let copy = s.work.copies.first!.id!
        expectEqual(c.unconfirmedCopies, 0, "the copy carries the server's id")

        // The original moves. The app writes the new time into the copy at work, and a moment
        // later macOS has lost the sign-in.
        s.exchange.advance(600)
        s.base.edit(dentist.id!) { $0.time = s.time(day: 2, hour: 17) }
        s.exchange.be(.failing(7), afterRounds: 1)
        let moved = await c.syncNow()
        expectEqual(moved?.updated, 1)
        expectEqual(s.work.event(copy)?.time, s.time(day: 2, hour: 17))
        // The copy is at the server, with its id. Whether its new time got there cannot be told,
        // and the id says nothing about it. So the app asks, with the words for this case.
        expectEqual(c.copyChecks.map(\.title), ["Dentist"])
        expectEqual(c.copyChecks.first?.doubt, .change)
        expect(c.copyChecks.first?.explanation.hasPrefix("The app could not confirm that Exchange has this copy in the work calendar as it stands here. Look at that day in Outlook: it should be there at this time.") == true,
               c.copyChecks.first?.explanation ?? "")
        expect(moved?.issues.contains { $0.message.hasPrefix("Exchange has not confirmed 1 copy.") } == true, moved?.issues.map(\.message).joined(separator: " | ") ?? "")
        expectEqual(c.copiesToRemake, 0)
        expectEqual(c.unconfirmedCopies, 0)

        // Signed in again. A round after that does not send what was written before, so neither a
        // look nor a sync ends the question, and nothing is called arrived.
        s.exchange.be(.working)
        s.exchange.advance(600)
        s.work.calls = []
        let said = c.logger.entries.count
        let back = await c.syncNow(automatic: true)
        expectEqual(back?.changes, 0)
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expectEqual(c.copyChecks.map(\.title), ["Dentist"])
        s.exchange.advance(3600)
        expectEqual(await c.syncNow(automatic: true)?.changes, 0)
        expectEqual(c.copyChecks.count, 1)
        expect(!c.logger.entries.dropFirst(said).contains { $0.message.contains("have reached the server") })

        // Outlook still shows the old time, and the user says so. The copy carries the server's
        // id, and that does not call the answer off: the copy is made again, one for one.
        guard !c.copyChecks.isEmpty else { return expect(false, "no question to answer") }
        expectEqual(c.answer(c.copyChecks[0], .makeAgain), nil)
        expectEqual(c.copyRemakes.map(\.title), ["Dentist"])
        expectEqual(c.copyRemakes.first?.doubt, .change)
        s.exchange.advance(600)
        s.work.calls = []
        let redone = await c.syncNow(automatic: true)
        expectEqual(redone?.remade, 1)
        expectEqual(s.workWrites, ["delete:\(copy)", "create:Dentist"])
        expectEqual(s.work.copies.count, 1)
        expectEqual(s.work.copies.first?.time, s.time(day: 2, hour: 17))
        expect(c.copyChecks.isEmpty && c.copyRemakes.isEmpty)
        expectEqual(c.unconfirmedCopies, 0)
        expectEqual(await c.syncNow(automatic: true)?.changes, 0)
        expectEqual(s.base.event(dentist.id!)?.time, s.time(day: 2, hour: 17), "the original was never touched")
    }

    @MainActor
    private static func coordinatorAskedCopyKeepsGate() async throws {
        let s = Setup()
        let c = s.coordinator
        let dentist = s.base.add(SyncEvent(title: "Dentist", time: s.time(day: 2, hour: 15)))
        await c.syncNow()
        let copy = s.work.copies.first!.id!
        // A change to that copy is in doubt, as in the test before. The copy carries the server's id.
        s.exchange.advance(600)
        s.base.edit(dentist.id!) { $0.time = s.time(day: 2, hour: 17) }
        s.exchange.be(.failing(7), afterRounds: 1)
        await c.syncNow()
        expectEqual(c.copyChecks.first?.doubt, .change)

        // The account answers every look again, and the server takes nothing: no new copy gets an
        // id. Five new events wait in the other calendar.
        s.exchange.be(.working)
        s.exchange.deliver(false)
        s.exchange.advance(600)
        for (index, title) in ["Piano", "Choir", "Judo", "Chess", "Swim"].enumerated() {
            s.base.add(SyncEvent(title: title, time: s.time(day: 3, hour: 9 + index)))
        }
        s.work.calls = []
        let held = await c.syncNow(automatic: true)
        // The id of the copy in question must not pass for a sign that the account sends. With one
        // question open, one new copy is written and then no more.
        expectEqual(s.workWrites.filter { $0.hasPrefix("create") }.count, 1, s.workWrites.joined(separator: ","))
        expectEqual(held?.created, 1)
        expectEqual(held?.deferred, 4)
        expectEqual(s.work.copies.count, 2)
        expect(s.work.copies.contains { $0.id == copy })
        expectEqual(c.copyChecks.count, 1)
        // The next sync finds one copy waiting and one in question: nothing new.
        s.work.calls = []
        s.exchange.advance(300)
        let still = await c.syncNow(automatic: true)
        expectEqual(still?.created, 0)
        expectEqual(still?.deferred, 4)
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))

        // The server takes copies again. The one that waited arrives, and a new copy that shows
        // its id opens the way for the rest. The question stays, since nothing has answered it.
        s.exchange.deliver(true)
        s.exchange.advance(300)
        s.work.calls = []
        let healed = await c.syncNow(automatic: true)
        expectEqual(healed?.created, 4)
        expectEqual(healed?.deferred, 0)
        expectEqual(s.work.copies.count, 6)
        expectEqual(c.copyChecks.map(\.title), ["Dentist"])
        expectEqual(c.copyChecks.first?.doubt, .change)
        expectEqual(c.unconfirmedCopies, 0)
    }

    @MainActor
    private static func coordinatorAnswerRules() async throws {
        let s = Setup()
        let c = s.coordinator
        // Copies from Family carry a fixed title at work here, and one of the events lasts all day.
        c.updateDirectionOptions(pairId: "family", intoWork: true) { $0.titleMode = .fixed("Busy") }
        let day = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3 * 86400)
        let allDay = EventTime.allDay(start: CalendarDay(date: day, in: .current), endExclusive: CalendarDay(date: day.addingTimeInterval(86400), in: .current))
        s.family.add(SyncEvent(title: "School trip", time: allDay))
        s.family.add(SyncEvent(title: "Piano", time: s.time(day: 4, hour: 16)))
        s.exchange.stick(["a-1", "a-2"])
        await c.syncNow()
        s.exchange.advance(700)
        await c.syncNow(automatic: true)
        expectEqual(c.copyChecks.map(\.title), ["School trip", "Piano"])

        // The question shows what to look for in Outlook: the right day, no clock time for an event
        // that lasts all day, and the title the copy carries there.
        guard c.copyChecks.count == 2 else { return }
        let trip = c.copyChecks[0]
        let utc = TimeZone(identifier: "UTC")!
        expectEqual(trip.time, allDay)
        expectEqual(trip.when(), DeletionCheck.when(allDay))
        expect(trip.when().hasSuffix(", all day"), trip.when())
        expectEqual(trip.copyTitle, "Busy")
        expectEqual(trip.shownTitle, "School trip")
        expect(trip.explanation.contains("There it is titled \"Busy\"."), trip.explanation)
        expect(!CopyCheck(pairId: "p", key: "k", title: "Trip", start: at(0), copyCalendar: "x").explanation.contains("titled"))
        // A pair recorded by an earlier build knows the start only. A start at midnight UTC is
        // read as all day, with the other reading next to it.
        let midnight = Date(timeIntervalSince1970: 20_791 * 86_400)
        let earlier = CopyCheck(pairId: "p", key: "k", title: "Trip", start: midnight, copyCalendar: "x")
        expect(earlier.when(timeZone: utc).contains(", all day (or "), earlier.when(timeZone: utc))
        let timed = CopyCheck(pairId: "p", key: "k", title: "Trip", start: midnight.addingTimeInterval(15 * 3600), copyCalendar: "x")
        expect(!timed.when(timeZone: utc).contains("all day"), timed.when(timeZone: utc))

        // While a sync runs, an answer is refused and nothing changes.
        var slow = s.exchange.watch
        let refresh = slow.refresh
        slow.refresh = {
            try? await Task.sleep(nanoseconds: 150_000_000)
            await refresh()
        }
        c.exchangeWatch = slow
        let running = Task { await c.syncNow(automatic: true) }
        for _ in 0..<3000 where !c.isSyncing { try? await Task.sleep(nanoseconds: 1_000_000) }
        expect(c.isSyncing)
        expectEqual(c.answer(trip, .makeAgain), SyncCoordinator.busyMessage)
        expectEqual(c.withdraw(trip), SyncCoordinator.busyMessage)
        _ = await running.value
        await s.settle()
        c.exchangeWatch = s.exchange.watch
        expectEqual(c.copyChecks.count, 2)
        expectEqual(c.copiesToRemake, 0)

        // "Make it again" can be taken back until a sync has done it. The question is open again.
        expectEqual(c.answer(trip, .makeAgain), nil)
        expectEqual(c.copyRemakes.map(\.title), ["School trip"])
        expectEqual(c.copyChecks.map(\.title), ["Piano"])
        guard !c.copyRemakes.isEmpty else { return }
        expectEqual(c.withdraw(c.copyRemakes[0]), nil)
        expect(c.copyRemakes.isEmpty)
        expectEqual(c.copyChecks.map(\.title), ["School trip", "Piano"])
        s.exchange.advance(600)
        s.work.calls = []
        expectEqual(await c.syncNow(automatic: true)?.remade, 0)
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expectEqual(c.withdraw(trip), nil, "nothing left to take back")
        expectEqual(c.copyChecks.count, 2)

        // The check is switched off after the answer. The user's word is carried out all the same,
        // so that it does not stand there for good, and the other question stays open.
        guard c.copyChecks.count == 2 else { return }
        expectEqual(c.answer(c.copyChecks[0], .makeAgain), nil)
        c.updateConfig { $0.checkExchange = false }
        s.work.calls = []
        let off = await c.syncNow()
        expectEqual(off?.remade, 1)
        expect(c.copyRemakes.isEmpty)
        expectEqual(s.workWrites.filter { $0.hasPrefix("create") }, ["create:Busy"])
        expectEqual(s.workWrites.filter { $0.hasPrefix("delete") }, ["delete:a-1"])
        expectEqual(c.copyChecks.map(\.title), ["Piano"])
        c.updateConfig { $0.checkExchange = true }

        // An event that began before the synced days and still runs is still synced, so its
        // question stays where the user can answer it.
        var state = s.familyState
        let index = state.mappings.firstIndex { $0.originTitle == "Piano" }!
        let longAgo = Date().addingTimeInterval(-40 * 86_400)
        state.mappings[index].originStart = longAgo
        state.mappings[index].originTime = .timed(start: longAgo, end: Date().addingTimeInterval(2 * 86_400), timeZone: nil)
        try c.stateStore(forLinked: "family").save(state)
        c.refreshStateSummary()
        expectEqual(c.copyChecks.map(\.title), ["Piano"])
        // An event that has left the synced days: its question is over. It is not shown any more,
        // and the next look takes it off the record, so it cannot hold new copies back.
        state.mappings[index].originTime = .timed(start: longAgo, end: longAgo.addingTimeInterval(3600), timeZone: nil)
        try c.stateStore(forLinked: "family").save(state)
        c.refreshStateSummary()
        expect(c.copyChecks.isEmpty)
        expectEqual(s.familyState.copiesInDoubt.count, 1)
        s.exchange.advance(600)
        await c.syncNow(automatic: true)
        expect(s.familyState.copiesInDoubt.isEmpty)
        expect(c.copyChecks.isEmpty)
    }

    @MainActor
    private static func coordinatorPastEventNotAsked() async throws {
        let s = Setup()
        let c = s.coordinator
        s.base.add(SyncEvent(title: "Dentist", time: s.time(day: 2, hour: 15)))
        s.exchange.stick(["a-1"])
        await c.syncNow()
        expectEqual(c.unconfirmedCopies, 1)
        expectEqual(s.mainState.waitingSince.count, 1)
        // The record says the event was over long ago, as for a copy that still waits when its
        // event has left the synced days.
        var state = s.mainState
        let longAgo = Date().addingTimeInterval(-40 * 86_400)
        state.mappings[0].originStart = longAgo
        state.mappings[0].originTime = .timed(start: longAgo, end: longAgo.addingTimeInterval(3600), timeZone: nil)
        try c.stateStore.save(state)
        // Its time to show the id runs out. A question about it would be over at once, so none is
        // raised: nothing is said, nothing is shown, and nothing is left to hold new copies back.
        s.exchange.advance(700)
        let later = await c.syncNow(automatic: true)
        expect(later?.issues.contains { $0.message.hasPrefix("Exchange has not confirmed") } != true, later?.issues.map(\.message).joined(separator: " | ") ?? "")
        expect(!c.logger.entries.contains { $0.message.hasPrefix("Exchange has not confirmed") })
        expect(c.copyChecks.isEmpty)
        expect(s.mainState.copiesInDoubt.isEmpty && s.mainState.unconfirmedCopies.isEmpty)
        expectEqual(c.unconfirmedCopies, 0)
    }

    @MainActor
    private static func coordinatorFollowUp() async throws {
        let s = Setup()
        let c = s.coordinator
        for (index, title) in ["Piano", "Choir", "Judo", "Swimming"].enumerated() {
            s.family.add(SyncEvent(title: title, time: s.time(day: 2 + index, hour: 16)))
        }
        s.exchange.deliver(false)
        let first = await c.syncNow()
        expectEqual(first?.created, 2)
        expectEqual(first?.deferred, 2)
        expectEqual(c.unconfirmedCopies, 2)

        // A look while the server still takes nothing: they go on waiting, and nothing else happens.
        s.work.calls = []
        s.base.calls = []
        s.family.calls = []
        s.exchange.advance(20)
        expect(await c.lookAtWaitingWrites())
        expectEqual(c.unconfirmedCopies, 2)

        // The server takes them, and the next look sees the ids. A look only looks: it reads and
        // writes no calendar, and it starts no sync. What was held back is for the next sync, which
        // runs under its usual conditions.
        s.exchange.deliver(true)
        s.exchange.advance(60)
        let before = s.exchange.refreshes
        expect(!(await c.lookAtWaitingWrites()))
        expectEqual(s.exchange.refreshes - before, 1)
        expectEqual(c.unconfirmedCopies, 0)
        await s.settle()
        expect(s.work.calls.isEmpty && s.base.calls.isEmpty && s.family.calls.isEmpty, "no calendar was touched")
        expectEqual(s.workCopyTitles, ["Choir", "Piano"])
        expect(!c.isSyncing)

        let next = await c.syncNow(automatic: true)
        expectEqual(next?.created, 2)
        expectEqual(next?.deferred, 0)
        expectEqual(s.workCopyTitles, ["Choir", "Judo", "Piano", "Swimming"])
        expectEqual(c.unconfirmedCopies, 0)

        // The looks the app schedules by itself after a sync: one copy lags, and arrives before
        // the first of them, which then finds it and ends the looking.
        let t = Setup()
        for (index, title) in ["Piano", "Choir", "Judo"].enumerated() {
            t.family.add(SyncEvent(title: title, time: t.time(day: 2 + index, hour: 16)))
        }
        t.exchange.stick(["a-1"])
        t.coordinator.followUpDelays = [0.05, 0.05, 0.05]
        await t.coordinator.syncNow()
        expectEqual(t.coordinator.unconfirmedCopies, 1)
        let asked = t.exchange.refreshes
        t.exchange.unstick()
        for _ in 0..<400 where t.coordinator.unconfirmedCopies > 0 { try? await Task.sleep(nanoseconds: 5_000_000) }
        expectEqual(t.coordinator.unconfirmedCopies, 0, "a scheduled look confirmed it")
        await t.settle()
        try? await Task.sleep(nanoseconds: 200_000_000)
        expectEqual(t.exchange.refreshes - asked, 1, "and with nothing left waiting the other looks are not made")
        expectEqual(t.workCopyTitles, ["Choir", "Judo", "Piano"])
    }

    @MainActor
    private static func coordinatorDeletedCopy() async throws {
        let s = Setup()
        let c = s.coordinator
        c.updateConfig { $0.sync.copyDeletionPolicy = .ask }
        s.family.add(SyncEvent(title: "Piano", time: s.time(day: 2, hour: 16)))
        s.family.add(SyncEvent(title: "Choir", time: s.time(day: 3, hour: 16)))
        // The server takes nothing, so both copies wait without an id.
        s.exchange.deliver(false)
        await c.syncNow()
        expectEqual(s.workCopyTitles, ["Choir", "Piano"])
        expectEqual(c.unconfirmedCopies, 2)

        // The user deletes one of them at work. That is a deletion like any other: the app asks.
        let piano = s.work.copies.first { $0.title == "Piano" }!
        s.work.remove(piano.id!)
        s.exchange.advance(300)
        await c.syncNow(automatic: true)
        expectEqual(c.deletionChecks.count, 1)
        expectEqual(c.unconfirmedCopies, 1, "the record of the copy that is gone was dropped")

        // Ten minutes on, the app asks about the copy that still waits, and writes nothing. The
        // deleted one is no part of that: it stays gone, and its own question stays open.
        s.work.calls = []
        s.exchange.advance(400)
        let later = await c.syncNow(automatic: true)
        expectEqual(later?.remade, 0)
        expectEqual(later?.created, 0)
        expectEqual(s.workCopyTitles, ["Choir"])
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))
        expectEqual(c.deletionChecks.count, 1)
        expectEqual(c.copyChecks.map(\.title), ["Choir"])
        expectEqual(c.copiesToRemake, 0)
        // The server takes it after all. Its question ends by itself, and the rest stays that way.
        s.exchange.deliver(true)
        s.exchange.advance(900)
        await c.syncNow(automatic: true)
        expectEqual(s.workCopyTitles, ["Choir"])
        expectEqual(c.deletionChecks.count, 1)
        expect(c.copyChecks.isEmpty)
        expectEqual(c.unconfirmedCopies, 0)
        expect(s.workWrites.isEmpty, s.workWrites.joined(separator: ","))

        // A copy the user is asked about and then deletes at work: the question about its arrival
        // ends, and the deletion is asked about like any other.
        let t = Setup()
        let d = t.coordinator
        d.updateConfig { $0.sync.copyDeletionPolicy = .ask }
        t.family.add(SyncEvent(title: "Judo", time: t.time(day: 2, hour: 16)))
        t.exchange.stick(["a-1"])
        await d.syncNow()
        t.exchange.advance(700)
        await d.syncNow(automatic: true)
        expectEqual(d.copyChecks.map(\.title), ["Judo"])
        t.work.remove(t.work.copies.first!.id!)
        t.exchange.advance(600)
        t.work.calls = []
        let gone = await d.syncNow(automatic: true)
        expectEqual(gone?.remade, 0)
        expectEqual(gone?.created, 0)
        expect(d.copyChecks.isEmpty)
        expectEqual(d.deletionChecks.count, 1)
        expect(t.workWrites.isEmpty, t.workWrites.joined(separator: ","))
    }

    private static func pauseInCancelledTask() async throws {
        // A sync can run inside a task that gets cancelled. Its waits must still take their time,
        // or every loop that waits for the account would spin.
        let task = Task { () -> TimeInterval in
            let start = Date()
            await ExchangeWatch.pause(0.2)
            return Date().timeIntervalSince(start)
        }
        task.cancel()
        let took = await task.value
        expect(took >= 0.18, "the wait took \(took) s")
    }

    @MainActor
    private static func coordinatorOtherWrites() async throws {
        let s = Setup()
        let c = s.coordinator
        let swim = s.base.add(SyncEvent(title: "Swimming", time: s.time(day: 3, hour: 17)))
        let lecture = s.work.add(SyncEvent(title: "Lecture", time: s.time(day: 1, hour: 10)))
        await c.syncNow()
        expectEqual(s.work.copies.count, 1)
        expectEqual(c.unconfirmedCopies, 0)

        // An edit on the Google copy of a work event is written into the work calendar. A change to
        // one of the user's own events carries no sign of its own, so the account's next round
        // speaks for it.
        s.exchange.advance(600)
        var copyAtGoogle = s.base.copies.first!
        s.base.edit(copyAtGoogle.id!) { $0.time = s.time(day: 1, hour: 12) }
        let fine = await c.syncNow()
        expectEqual(fine?.backPropagated, 1)
        expect(fine?.issues.isEmpty == true, fine?.issues.map(\.message).joined(separator: " | ") ?? "")
        expect(s.mainState.unconfirmedWrites.isEmpty, "confirmed by the round after the write")

        // The same again, just as the account drops out. That cannot be made again, so the app names it.
        s.exchange.advance(600)
        copyAtGoogle = s.base.copies.first!
        s.base.edit(copyAtGoogle.id!) { $0.time = s.time(day: 1, hour: 14) }
        s.exchange.be(.failing(7), afterRounds: 1)
        let edited = await c.syncNow()
        expectEqual(edited?.backPropagated, 1)
        expectEqual(s.work.event(lecture.id!)?.time, s.time(day: 1, hour: 14))
        let warning = edited?.issues.first { $0.message.hasPrefix("may not have reached Exchange") }
        expect(warning?.message.contains("\"Lecture\"") == true, edited?.issues.map(\.message).joined(separator: " | ") ?? "")
        expectEqual(c.doubtfulWrites.count, 1)
        expect(s.mainState.unconfirmedWrites.isEmpty, "said once, not on every sync")
        expectEqual(c.copiesToRemake, 0)

        // The original of the copy at work is deleted. The question arises once Exchange answers again.
        s.exchange.advance(600)
        s.exchange.be(.working)
        s.base.remove(swim.id!)
        await c.syncNow()
        expectEqual(c.deletionChecks.count, 1)
        // Signed out when the user answers: the copy at work stays, and so does the question.
        s.exchange.advance(600)
        s.exchange.be(.failing(7))
        s.work.calls = []
        let refused = await c.decide(c.deletionChecks[0], .delete)
        expect(refused?.hasPrefix("macOS cannot reach Exchange right now, so nothing was changed.") == true, refused ?? "nil")
        expectEqual(c.deletionChecks.count, 1)
        expect(s.work.calls.isEmpty)
        expectEqual(s.work.copies.count, 1)
        // Removing all copies waits as well.
        let removal = await c.removeAllCopies()
        expect(removal?.held == true)
        expect(removal?.fatalError?.contains("so nothing was changed") == true)
        expectEqual(s.work.copies.count, 1)
        expect(s.work.calls.isEmpty)

        // Signed in: the answer is carried out.
        s.exchange.advance(600)
        s.exchange.be(.working)
        expectEqual(await c.decide(c.deletionChecks[0], .delete), nil)
        expect(s.work.copies.isEmpty)
        expect(c.deletionChecks.isEmpty)

        // The check switched off: nothing is looked at, nothing waits, nothing is recorded, and no
        // copy is held back.
        for (index, title) in ["Judo", "Yoga", "Chess"].enumerated() {
            s.base.add(SyncEvent(title: title, time: s.time(day: 4 + index, hour: 18)))
        }
        c.updateConfig { $0.checkExchange = false }
        s.exchange.be(.failing(7))
        let before = s.exchange.refreshes
        let unchecked = await c.syncNow()
        expectEqual(unchecked?.created, 3)
        expectEqual(unchecked?.deferred, 0)
        expect(unchecked?.held == false)
        expectEqual(s.exchange.refreshes, before)
        expectEqual(c.exchangeStatus, .notWatched)
        expect(s.mainState.unconfirmedCopies.isEmpty)

        // A setup without any Exchange calendar is never held up either.
        c.updateConfig { $0.checkExchange = true }
        c.exchangeCalendarLookup = { [] }
        s.base.add(SyncEvent(title: "Choir", time: s.time(day: 8, hour: 19)))
        let elsewhere = await c.syncNow()
        expectEqual(elsewhere?.created, 1)
        expectEqual(s.exchange.refreshes, before)
        expectEqual(c.exchangeStatus, .notWatched)
    }

    // MARK: - The log file

    private static func logLines() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("calendarsync-log-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        let logger = MemoryLogger(capacity: 10, minimumLevel: .info, printToStderr: false, fileURL: url)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<300 { group.addTask { logger.info("line \(index)") } }
        }
        let lines = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline)
        expectEqual(lines.count, 300)
        expectEqual(Set(lines.map { $0.split(separator: " ").last.map(String.init) ?? "" }).count, 300, "every line whole, none written over another")
    }
}

/// Witnesses as they would be without the fraction of the second, for comparing them by side and second.
func toTheSecond(_ witnesses: [ArrivalWitness]) -> [ArrivalWitness] {
    witnesses.map { ArrivalWitness(side: $0.side, written: $0.written) }
}

// MARK: - What the second review of the neighbour rule found

extension ExchangeWatchTests {
    static let reviewed: [TestCase] = [
        TestCase(name: "neighbours: a copy made again is settled by its own id, also when the first try to write it fails", body: remadeAfterFailedCreate),
        TestCase(name: "neighbours: an account that fails while a sync waits for its first copy leaves that copy to its own id", body: outageWhileGateWaits),
        TestCase(name: "neighbours: the wait for a copy reads an error or a round that does not come back as failing", body: failingRule),
        TestCase(name: "neighbours: the engine marks its waiting copies as soon as the gate saw the account fail", body: engineNotesGateOutage),
        TestCase(name: "neighbours: an outage seen while one pair waits marks the copies of the pair before it", body: outageMarksEarlierPairs),
        TestCase(name: "neighbours: those marks are on file at once, should the app quit during the sync", body: outageMarksOnFileAtOnce),
        TestCase(name: "neighbours: a round that does not come back while a sync waits counts as a failure", body: silentWhileGateWaits),
        TestCase(name: "neighbours: only a copy written after it speaks for a copy, also within one second", body: orderWithinASecond),
        TestCase(name: "neighbours: the copy written last in its second has no witness in a real sync", body: lastOfTheSecond),
        TestCase(name: "neighbours: a waiting copy changed while its calendar is not watched is left to its own id", body: changedWhileNotWatched),
        TestCase(name: "neighbours: after the clock was set back, no time on record speaks for a copy", body: clockSetBack),
        TestCase(name: "neighbours: the log names a copy counted as arrived also at log level Warning", body: neighbourLinesAtWarning),
        TestCase(name: "neighbours: once the gate has opened, an outage can leave more copies, and each is asked about", body: gateOpenedThenOutage),
        TestCase(name: "neighbours: three copies of one second without the id, each named and none asked about", body: threeOfABatch),
        TestCase(name: "neighbours: an original with a new id while its copy waits marks the copy", body: originNewIdWhileWaiting),
        TestCase(name: "neighbours: removing all copies and answering about a deletion note an outage", body: otherLooksNoteOutage),
        TestCase(name: "neighbours: a restart between the looks changes nothing", body: restartBetweenLooks),
        TestCase(name: "neighbours: a start that only reports writes nothing, also when it asks for a sync", body: reportOnlySync),
        TestCase(name: "notifications: no calendar's questions take the id of another notification", body: noticeIds),
    ]

    /// Counts the askings of a scripted account, and those that came back with an error.
    private final class Askings: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var errors = 0
        func next() -> Int { lock.withLock { count += 1; return count } }
        func noteError() { lock.withLock { errors += 1 } }
        var failed: Int { lock.withLock { errors } }
    }

    /// Three events of the linked calendar go into the work calendar. The first copy's id never shows.
    @MainActor
    private static func batchOfThree() async -> Setup {
        let s = Setup()
        for (index, title) in ["E1", "E2", "E3"].enumerated() {
            s.family.add(SyncEvent(title: title, time: s.time(day: 2 + index, hour: 16)))
        }
        s.exchange.stick(["a-1"])
        await s.coordinator.syncNow()
        return s
    }

    @MainActor
    private static func spared(_ c: SyncCoordinator, _ count: Int = 1) -> Bool {
        c.logger.entries.contains { $0.message == SyncCoordinator.neighbourMessage(count) }
    }

    @MainActor
    private static func remadeAfterFailedCreate() async throws {
        let v = Setup()
        let f = v.coordinator
        v.family.add(SyncEvent(title: "E1", time: v.time(day: 2, hour: 16)))
        v.exchange.stick(titled: ["E1"])
        await f.syncNow()
        v.exchange.advance(700)
        await f.syncNow(automatic: true)
        guard let unfound = f.copyChecks.first else { return expect(false, "no question to answer") }
        expectEqual(f.answer(unfound, .makeAgain), nil)
        // The old copy is deleted, and writing the new one fails once.
        v.work.failNextCreate = ProviderError.invalidResponse("test")
        v.exchange.advance(600)
        let failed = await f.syncNow(automatic: true)
        expectEqual(failed?.remade, 0)
        expectEqual(v.familyState.mappings.count, 0, "the pair is gone with the old copy")
        expectEqual(v.familyState.remakesUnwritten.keys.sorted(), [Mapping.key(.b, v.family.origins[0].id!)], "what says that the next copy is one made again")
        expectEqual(v.familyState.remakesUnwritten.values.first, v.time(day: 2, hour: 16).startInstant, "with the original's start")
        // It stays when the records of forgotten pairs are dropped, as at the end of every run:
        // its pair is gone by design until the new copy is written.
        var cleaned = v.familyState
        cleaned.unconfirmedCopies["b:other"] = at(0)
        cleaned.dropRecordsOfForgottenPairs()
        expectEqual(cleaned.unconfirmedCopies.count, 0, "the cleaning ran")
        expectEqual(cleaned.remakesUnwritten, v.familyState.remakesUnwritten)
        // And it goes with the pairs of its days.
        var pruned = v.familyState
        pruned.prune(before: v.time(day: 2, hour: 16).startInstant)
        expectEqual(pruned.remakesUnwritten.count, 1, "its day is still kept")
        pruned.prune(before: v.time(day: 3, hour: 0).startInstant)
        expectEqual(pruned.remakesUnwritten.count, 0, "dropped with the pairs of its days")
        // The next sync finds an original without a copy and writes one. A second new copy follows
        // it and arrives, which would be a witness for it.
        v.family.add(SyncEvent(title: "E2", time: v.time(day: 4, hour: 16)))
        v.exchange.advance(600)
        let redone = await f.syncNow(automatic: true)
        expectEqual(redone?.created, 2)
        expectEqual(v.familyState.remakesUnwritten, [:], "used up by the copy written now")
        expectEqual(v.familyState.ownProofOnly.count, 1, "the copy made again is settled by its own id or your answer only")
        v.exchange.advance(700)
        await f.syncNow(automatic: true)
        expectEqual(f.copyChecks.map(\.title), ["E1"], "asked about again")
        expect(!spared(f), "not counted as arrived")
    }

    @MainActor
    private static func outageWhileGateWaits() async throws {
        let s = Setup()
        let c = s.coordinator
        for index in 0..<3 { s.family.add(SyncEvent(title: "E\(index + 1)", time: s.time(day: 2 + index, hour: 16))) }
        // The first copy is written while the sign-in is lost, so it never reaches the server.
        s.exchange.stick(titled: ["E1"])
        // Asking 1 is the look before the sync: the account works. Askings 2 to 5 fall into the
        // wait for the first copy and come back with an error. From asking 6 on, still inside that
        // wait, the account works again, and no look sees that it failed.
        let exchange = s.exchange
        let askings = Askings()
        c.exchangeWatch = ExchangeWatch(refresh: {
            let n = askings.next()
            if n == 2 { exchange.be(.failing(7)) }
            if n == 6 { exchange.be(.working) }
            exchange.refresh()
            if exchange.standing.error != 0 { askings.noteError() }
        }, accounts: { _ in exchange.accounts() }, copies: { exchange.copies($0) }, sleep: { exchange.advance($0) }, now: { exchange.now })
        let first = await c.syncNow()
        expectEqual(first?.created, 3)
        expect(askings.failed > 0, "the account failed during the wait")
        expect(c.exchangeStatus.holdsWrites == false, "no look saw it fail")
        expect(c.logger.entries.contains { $0.message == SyncCoordinator.outageInWaitMessage }, "the log says so")
        let state = s.familyState
        expectEqual(c.unconfirmedCopies, 1)
        expectEqual(state.ownProofOnly.count, 1, "the copy written before the failure")
        s.exchange.advance(700)
        s.work.calls = []
        await c.syncNow(automatic: true)
        expectEqual(c.copyChecks.map(\.title), ["E1"], "a copy written while the account failed is asked about")
        expect(!spared(c))
        expectEqual(s.workWrites, [], "nothing is written about it")
    }

    private static func failingRule() async throws {
        let now = at(1000)
        let patience = ExchangeWatch(refresh: {}, accounts: { _ in [] }, copies: { _ in [:] }).waitRoundPatience
        expectEqual(patience, 8)
        func failing(_ account: AccountStanding, asked: TimeInterval = 990) -> Bool {
            ExchangeWatch.failing([account], asked: at(asked), now: now, patience: patience)
        }
        expect(!failing(AccountStanding(lastStart: at(990.2), lastEnd: at(991))), "a round that came back")
        expect(!failing(AccountStanding(lastStart: at(990.2), lastEnd: at(991), isSyncing: true)), "came back, though the flag is still up")
        expect(failing(AccountStanding(lastStart: at(990.2), lastEnd: at(991), error: 7)), "an error")
        expect(!failing(AccountStanding(lastStart: at(995), lastEnd: at(900)), asked: 994.8), "out for five seconds")
        expect(failing(AccountStanding(lastStart: at(991), lastEnd: at(900)), asked: 990.8), "out for nine seconds")
        expect(failing(AccountStanding(lastStart: at(950), lastEnd: at(900))), "out for fifty seconds")
        expect(failing(AccountStanding(lastStart: at(900), lastEnd: at(950), isSyncing: true)), "only the flag, for ten seconds since the asking")
        expect(!failing(AccountStanding(lastStart: at(900), lastEnd: at(950), isSyncing: true), asked: 995), "only the flag, for five seconds")
        expect(!failing(AccountStanding(lastStart: at(900), lastEnd: at(950))), "asked, and no round set out: as a look takes it")
        expect(!failing(AccountStanding(offered: false, error: 7)), "no notes, nothing to tell")
        expect(ExchangeWatch.failing([AccountStanding(lastStart: at(990.2), lastEnd: at(991)), AccountStanding(lastStart: at(990.2), lastEnd: at(991), error: 1)],
                                     asked: at(990), now: now, patience: patience), "one of two accounts failing")
    }

    private static func orderWithinASecond() async throws {
        func pair(_ origin: String, copy: String) -> Mapping {
            Mapping(originSide: .b, originId: origin, copyId: copy, originFingerprint: "f", copyFingerprint: "f",
                    originStart: at(864000), originTitle: origin, lastSyncedAt: at(0))
        }
        let round = [AccountStanding(lastStart: at(104), lastEnd: at(104.5))]
        // Two copies written in second 100, the first at 100.2 and the second at 100.7.
        func run(seen: String) -> (spared: [String], asked: [String]) {
            var state = SyncState()
            state.mappings = [pair("o1", copy: "c1"), pair("o2", copy: "c2")]
            state.noteUnconfirmedCopy("b:o1", at: at(100), isNew: true, instant: at(100.2))
            state.noteUnconfirmedCopy("b:o2", at: at(100), isNew: true, instant: at(100.7))
            let shown: [String: CopyStanding] = seen == "c1" ? ["c1": .onServer, "c2": .notYet] : ["c1": .notYet, "c2": .onServer]
            _ = state.settleUnconfirmed(standing: { shown[$0.copyId] }, accounts: round, reached: true, now: at(105), doubtAfter: 600)
            let due = state.settleUnconfirmed(standing: { shown[$0.copyId] }, accounts: round, reached: true, now: at(706), doubtAfter: 600)
            return (due.spokenForKeys, state.copiesInDoubt.keys.sorted())
        }
        let later = run(seen: "c2")
        expectEqual(later.spared, ["b:o1"], "the copy written after it, in the same second, speaks for it")
        expectEqual(later.asked, [])
        let earlier = run(seen: "c1")
        expectEqual(earlier.spared, [], "the copy written before it does not, though in the same second")
        expectEqual(earlier.asked, ["b:o2"])
        // The precise times go with the record and leave with it.
        var state = SyncState()
        state.mappings = [pair("o1", copy: "c1")]
        state.noteUnconfirmedCopy("b:o1", at: at(100), isNew: true, instant: at(100.2))
        let saved = try JSONEncoder().encode(state)
        let read = try JSONDecoder().decode(SyncState.self, from: saved)
        expectEqual(read.writeInstants["b:o1"], at(100.2).timeIntervalSince1970)
        // A test build kept the notes of copies made again as a plain list. Such a file is read,
        // and nothing else in it is lost.
        var listed = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        listed["remakesUnwritten"] = ["b:o9"]
        let fromList = try JSONDecoder().decode(SyncState.self, from: JSONSerialization.data(withJSONObject: listed))
        expectEqual(fromList.remakesUnwritten, ["b:o9": .distantFuture])
        expectEqual(fromList.mappings.count, 1)
        expectEqual(fromList.writeInstants["b:o1"], at(100.2).timeIntervalSince1970)
        listed["remakesUnwritten"] = [String]()
        expectEqual(try JSONDecoder().decode(SyncState.self, from: JSONSerialization.data(withJSONObject: listed)).remakesUnwritten, [:])
        state.moveRecords(from: "b:o1", to: "b:o9")
        expectEqual(state.writeInstants.keys.sorted(), ["b:o9"])
        state.forgetUnconfirmedCopy("b:o9")
        expectEqual(state.writeInstants, [:])
    }

    @MainActor
    private static func lastOfTheSecond() async throws {
        let s = Setup()
        let c = s.coordinator
        for index in 0..<6 { s.family.add(SyncEvent(title: "E\(index + 1)", time: s.time(day: 2 + index, hour: 16))) }
        // The copy written last never reaches the server, every other one does. The clock moves on
        // a little with every reading, as a real one does.
        s.exchange.stick(titled: ["E6"])
        let exchange = s.exchange
        c.exchangeWatch = ExchangeWatch(refresh: { exchange.refresh() }, accounts: { _ in exchange.accounts() }, copies: { exchange.copies($0) },
                                        sleep: { exchange.advance($0) }, now: { exchange.advance(0.001); return exchange.now })
        await c.syncNow()
        expectEqual(s.workWrites.last, "create:E6", "written last")
        let state = s.familyState
        guard let written = state.unconfirmedCopies.values.first else { return expect(false, "nothing waits") }
        expect(state.witnesses.contains { Int($0.written.timeIntervalSince1970) == Int(written.timeIntervalSince1970) }, "a witness of the same second")
        s.exchange.advance(700)
        await c.syncNow(automatic: true)
        expectEqual(c.copyChecks.map(\.title), ["E6"], "no copy written after it arrived, so it is asked about")
        expect(!spared(c))
    }

    @MainActor
    private static func changedWhileNotWatched() async throws {
        let g = await batchOfThree()
        expectEqual(g.familyState.ownProofOnly.count, 0)
        guard let first = g.family.origins.first(where: { $0.title == "E1" })?.id else { return expect(false, "no original") }
        // The check is switched off under Advanced, and the app changes the waiting copy meanwhile.
        g.coordinator.updateConfig { $0.checkExchange = false }
        g.family.edit(first) { $0.time = g.time(day: 2, hour: 18) }
        g.exchange.advance(120)
        g.work.calls = []
        let update = await g.coordinator.syncNow(automatic: true)
        expectEqual(update?.updated, 1)
        expectEqual(g.familyState.ownProofOnly.count, 1, "marked although nobody watched")
        g.coordinator.updateConfig { $0.checkExchange = true }
        g.exchange.advance(900)
        await g.coordinator.syncNow(automatic: true)
        g.exchange.advance(700)
        await g.coordinator.syncNow(automatic: true)
        expectEqual(g.coordinator.copyChecks.map(\.title), ["E1"])
        expect(!spared(g.coordinator))
    }

    @MainActor
    private static func clockSetBack() async throws {
        // The state alone: a time after now says the clock went back, and then every time goes.
        var state = SyncState()
        state.mappings = [Mapping(originSide: .b, originId: "o1", copyId: "c1", originFingerprint: "f", copyFingerprint: "f",
                                  originStart: at(864000), originTitle: "o1", lastSyncedAt: at(0))]
        state.noteUnconfirmedCopy("b:o1", at: at(5000), isNew: true)
        state.witnesses = [ArrivalWitness(side: .a, written: at(4990), instant: at(4990).timeIntervalSince1970)]
        expect(!state.isAhead(of: at(5000)) && !state.isAhead(of: at(4999.5)), "within a second is the same time")
        expect(state.isAhead(of: at(4980)))
        var onlyWitness = SyncState()
        onlyWitness.witnesses = [ArrivalWitness(side: .a, written: at(5000), instant: at(5000).timeIntervalSince1970)]
        expect(onlyWitness.isAhead(of: at(4980)) && !onlyWitness.isAhead(of: at(5000)), "a witness from the future alone")
        state.unconfirmedWrites = [UnconfirmedWrite(side: .a, time: at(5000), action: "a change")]
        expect(state.forgetTimesAfterClockChange(now: at(4980.5)))
        expectEqual(state.witnesses, [])
        expectEqual(state.ownProofOnly, ["b:o1"])
        expectEqual(state.unconfirmedCopies["b:o1"], at(4980), "now, to the second")
        expectEqual(state.writeInstants["b:o1"], at(4980.5).timeIntervalSince1970)
        expectEqual(state.unconfirmedWrites.map(\.time), [at(4980)])
        expect(!state.isAhead(of: at(4980.5)), "done once")
        expect(!state.forgetTimesAfterClockChange(now: at(4981)), "nothing left to do")

        // A sync after the clock was set back by an hour.
        let s = await batchOfThree()
        let c = s.coordinator
        expect(!s.familyState.witnesses.isEmpty, "witnesses of the first sync")
        s.exchange.advance(-3600)
        s.family.add(SyncEvent(title: "E4", time: s.time(day: 6, hour: 16)))
        s.exchange.stick(titled: ["E4"])
        await c.syncNow(automatic: true)
        expect(c.logger.entries.contains { $0.message == SyncCoordinator.clockMessage }, "the log says so")
        expectEqual(s.familyState.ownProofOnly.count, 1, "the copy that waited before")
        expect(s.familyState.witnesses.allSatisfy { $0.written > s.exchange.now.addingTimeInterval(-60) }, "no witness from before the change")
        s.exchange.advance(700)
        await c.syncNow(automatic: true)
        s.exchange.advance(700)
        await c.syncNow(automatic: true)
        expectEqual(c.copyChecks.map(\.title).sorted(), ["E1", "E4"])
        expect(!spared(c))
    }

    @MainActor
    private static func neighbourLinesAtWarning() async throws {
        let s = Setup()
        s.coordinator.updateConfig { $0.logLevel = .warning }
        for (index, title) in ["E1", "E2", "E3"].enumerated() {
            s.family.add(SyncEvent(title: title, time: s.time(day: 2 + index, hour: 16)))
        }
        s.exchange.stick(["a-1"])
        await s.coordinator.syncNow()
        s.exchange.advance(700)
        await s.coordinator.syncNow(automatic: true)
        expectEqual(s.coordinator.copyChecks.count, 0)
        let said = s.coordinator.logger.entries.filter { $0.message == SyncCoordinator.neighbourMessage(1) || $0.message.hasPrefix(SyncCoordinator.neighbourNote) }
        expectEqual(said.count, 2, "the message and the line that names the copy")
    }

    @MainActor
    private static func gateOpenedThenOutage() async throws {
        let s = Setup()
        let c = s.coordinator
        for index in 0..<6 { s.family.add(SyncEvent(title: "E\(index + 1)", time: s.time(day: 2 + index, hour: 16))) }
        // The look before the sync and the wait for the first copy find the account at work. Then it fails.
        s.exchange.be(.failing(7), afterRounds: 2)
        let first = await c.syncNow()
        expectEqual(first?.created, 6)
        expectEqual(c.unconfirmedCopies, 5, "the gate holds back only while no copy has arrived")
        s.exchange.be(.working)
        s.exchange.stick(titled: ["E2", "E3", "E4", "E5", "E6"])
        s.exchange.advance(700)
        await c.syncNow(automatic: true)
        s.exchange.advance(700)
        await c.syncNow(automatic: true)
        expectEqual(c.copyChecks.count, 5, "each is asked about")
        expect(!spared(c, 1) && !spared(c, 5))
    }

    @MainActor
    private static func threeOfABatch() async throws {
        // As on 1 December 2026: one copy first, the others in one second, three of them without the id.
        let s = Setup()
        let c = s.coordinator
        for index in 0..<6 { s.family.add(SyncEvent(title: "E\(index + 1)", time: s.time(day: 2 + index, hour: 16))) }
        s.exchange.stick(["a-3", "a-4", "a-5"])
        await c.syncNow()
        expectEqual(c.unconfirmedCopies, 3)
        s.exchange.advance(700)
        s.work.calls = []
        let due = await c.syncNow(automatic: true)
        let named = c.logger.entries.filter { $0.message.hasPrefix(SyncCoordinator.neighbourNote) }.count
        expect(c.copyChecks.isEmpty && spared(c, 3) && named == 3 && s.workWrites.isEmpty && due?.remade == 0,
               "questions=\(c.copyChecks.count) named=\(named) writes=\(s.workWrites.count)")
    }

    private static func originNewIdWhileWaiting() async throws {
        let h = Harness()
        h.watched = [.a]
        let origin = h.b.add(SyncEvent(title: "E1", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        expectEqual(h.state.ownProofOnly, [])
        h.b.rename(origin.id!, to: "b-new-id")
        await h.run()
        expectEqual(h.state.ownProofOnly, [Mapping.key(.b, "b-new-id")], "the app wrote the copy while it waited, so it is marked")
    }

    @MainActor
    private static func otherLooksNoteOutage() async throws {
        let r = await batchOfThree()
        r.exchange.be(.failing(7))
        r.work.calls = []
        let held = await r.coordinator.removeAllCopies()
        expect(held?.held == true && r.workWrites.isEmpty)
        expectEqual(r.familyState.ownProofOnly.count, 1)
        let d = await batchOfThree()
        guard let gone = d.family.origins.first(where: { $0.title == "E3" })?.id else { return expect(false, "no original") }
        d.family.remove(gone)
        d.exchange.advance(120)
        await d.coordinator.syncNow(automatic: true)
        guard let check = d.coordinator.deletionChecks.first else { return expect(false, "no question about the deletion") }
        expectEqual(d.familyState.ownProofOnly.count, 0)
        d.exchange.be(.failing(7))
        d.work.calls = []
        let hold = await d.coordinator.decide(check, .delete)
        expect(hold != nil && d.workWrites.isEmpty)
        expectEqual(d.familyState.ownProofOnly.count, 1)
    }

    @MainActor
    private static func restartBetweenLooks() async throws {
        let s = await batchOfThree()
        expectEqual(s.coordinator.unconfirmedCopies, 1)
        // Quit and started again: a new coordinator over the same folder and the same calendars.
        let again = SyncCoordinator(paths: AppPaths(supportDirectory: s.folder), tokenStorage: InMemoryTokenStorage())
        again.logger.printToStderr = false
        again.logger.fileURL = nil
        again.enterDemoMode(calendars: [
            CalendarInfo(id: "work", name: "Calendar", isPrimary: false, canWrite: true, accountName: "Exchange"),
            CalendarInfo(id: "base", name: "Base", isPrimary: true, canWrite: true, accountName: "Google"),
            CalendarInfo(id: "family", name: "Family", isPrimary: false, canWrite: true, accountName: "Google"),
        ], counts: [:], report: nil)
        let providers = ["work": s.work, "base": s.base, "family": s.family]
        again.appleProviderFactory = { id, _, _ in providers[id]! }
        again.exchangeCalendarLookup = { ["work"] }
        again.exchangeWatch = s.exchange.watch
        again.followUpDelays = []
        s.exchange.advance(700)
        s.work.calls = []
        await again.syncNow(automatic: true)
        expect(again.copyChecks.isEmpty && spared(again) && s.workWrites.isEmpty, "the rule's records are all in the files")
    }

    @MainActor
    private static func reportOnlySync() async throws {
        let s = Setup()
        let c = s.coordinator
        s.family.add(SyncEvent(title: "E1", time: s.time(day: 2, hour: 16)))
        c.observesOnly = true
        let report = await c.syncNow()
        expectEqual(report?.dryRun, true, "a preview")
        expectEqual(s.workWrites, [])
        expect(!FileManager.default.fileExists(atPath: c.stateStore(forLinked: "family").url.path), "no records written")
        // Nor does a look that would settle what waits.
        let w = await batchOfThree()
        let file = w.coordinator.stateStore(forLinked: "family").url
        let before = try Data(contentsOf: file)
        w.coordinator.observesOnly = true
        w.exchange.advance(700)
        await w.coordinator.lookAtWaitingWrites()
        expectEqual(try Data(contentsOf: file), before, "the records stay as they were")
        expectEqual(w.coordinator.copyChecks.count, 0)
    }

    private static func engineNotesGateOutage() async throws {
        let h = Harness()
        h.watched = [.a]
        h.b.add(SyncEvent(title: "E1", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let first = Mapping.key(.b, h.b.origins[0].id!)
        expectEqual(h.state.unconfirmedCreates, [first])
        // The next run's gate waits for that copy and sees the account fail meanwhile.
        let outage = OutageFlag()
        let waiting = h.state.waitingNewCopyIds(on: .a)
        h.gates = [.a: CreateGate(waiting: waiting, outage: outage, confirm: { _ in outage.raise(); return true })]
        h.b.add(SyncEvent(title: "E2", time: h.timed(dayOffset: 3, hour: 15)))
        let report = await h.run()
        expectEqual(report.created, 1)
        expectEqual(h.state.ownProofOnly, [first], "the copy written before, not the one written after")
    }

    @MainActor
    private static func outageMarksEarlierPairs() async throws {
        let s = Setup()
        let c = s.coordinator
        // The main pair writes one copy, which never arrives. Then the linked calendar's copies wait
        // for it, and the account fails during that wait and works again before the next look.
        s.base.add(SyncEvent(title: "M1", time: s.time(day: 2, hour: 9)))
        s.family.add(SyncEvent(title: "F1", time: s.time(day: 3, hour: 16)))
        s.family.add(SyncEvent(title: "F2", time: s.time(day: 4, hour: 16)))
        s.exchange.stick(titled: ["M1"])
        let exchange = s.exchange
        let askings = Askings()
        c.exchangeWatch = ExchangeWatch(refresh: {
            let n = askings.next()
            if n == 2 { exchange.be(.failing(7)) }
            if n == 6 { exchange.be(.working) }
            exchange.refresh()
            if exchange.standing.error != 0 { askings.noteError() }
        }, accounts: { _ in exchange.accounts() }, copies: { exchange.copies($0) }, sleep: { exchange.advance($0) }, now: { exchange.now })
        await c.syncNow()
        expect(askings.failed > 0, "the account failed during the wait")
        expectEqual(s.workCopyTitles, ["F1", "F2", "M1"])
        expectEqual(s.mainState.ownProofOnly.count, 1, "the main pair's copy, written before the failure")
        s.exchange.advance(700)
        await c.syncNow(automatic: true)
        expectEqual(c.copyChecks.map(\.title), ["M1"], "asked about, though the linked calendar's copies arrived soon after it")
        expect(!spared(c))
    }

    private static func noticeIds() async throws {
        let notes = [NoticeId.failurePrefix, NoticeId.doubtfulPrefix, NoticeId.copyPrefix, NoticeId.testPrefix]
        for name in ["Test", "TEST", "Test 1", "Failed", "Doubtful", "Copy check", "Copycheck", "Exchange", "Family", ""] {
            let id = LinkedCalendar.makeId(for: name, taken: ["main"])
            let entry = PendingDeletion(kind: .originalGone, originSide: .b, originId: "o1", copyId: "c1", title: "x",
                                        time: .timed(start: at(0), end: at(3600), timeZone: "UTC"), detectedAt: at(0))
            let notice = DeletionNotice(DeletionCheck(pairId: id, entry: entry, remainingCalendar: "the work calendar", deletedCalendar: name))
            expect(!notes.contains { notice.id.hasPrefix($0) }, "\(name): \(notice.id)")
            expect(notice.id != NoticeId.exchange)
        }
        expectEqual(LinkedCalendar.makeId(for: "Failed", taken: []), "failedx")
        expectEqual(LinkedCalendar.makeId(for: "Family", taken: ["main"]), "family", "other names as before")
        // The main pair's id, the one the app gives the main Google calendar.
        expect(!notes.contains { (SyncCoordinator.mainPairId + "/").hasPrefix($0) })
    }
}

extension ExchangeWatchTests {
    /// The main pair writes the first copy as the sign-in drops; the account fails during the linked
    /// calendar's wait and works again within it. The app is quit while that calendar's copies are
    /// still being written: the files are as they were saved at that moment.
    @MainActor
    fileprivate static func outageMarksOnFileAtOnce() async throws {
        let s = Setup()
        let c = s.coordinator
        s.base.add(SyncEvent(title: "B1", time: s.time(day: 2, hour: 15)))
        for index in 0..<3 { s.family.add(SyncEvent(title: "F\(index + 1)", time: s.time(day: 3 + index, hour: 16))) }
        s.exchange.stick(titled: ["B1"])
        let exchange = s.exchange
        let askings = Askings()
        c.exchangeWatch = ExchangeWatch(refresh: {
            let n = askings.next()
            if n == 2 { exchange.be(.failing(7)) }
            if n == 4 { exchange.be(.working) }
            exchange.refresh()
            if exchange.standing.error != 0 { askings.noteError() }
        }, accounts: { _ in exchange.accounts() }, copies: { exchange.copies($0) }, sleep: { exchange.advance($0) }, now: { exchange.now })
        let mainURL = c.stateStore.url
        let familyURL = c.stateStore(forLinked: "family").url
        let backup = s.folder.appendingPathComponent("at-quit", isDirectory: true)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        // The moment F2 is written: the files as a quit right then would leave them.
        s.work.mutateOnStore = { event in
            if event.title == "F2" {
                try? FileManager.default.copyItem(at: mainURL, to: backup.appendingPathComponent("main.json"))
                try? FileManager.default.copyItem(at: familyURL, to: backup.appendingPathComponent("family.json"))
            }
            return event
        }
        let first = await c.syncNow()
        expectEqual(first?.created, 4)
        expect(askings.failed > 0, "the account failed during the wait")
        let atQuit = try JSONDecoder.sync.decode(SyncState.self, from: Data(contentsOf: backup.appendingPathComponent("main.json")))
        expectEqual(atQuit.ownProofOnly.count, 1, "the main pair's copy is marked on file before the next copy is written")
        // Quit right then: the files as they were.
        try FileManager.default.removeItem(at: mainURL)
        try FileManager.default.removeItem(at: familyURL)
        try FileManager.default.copyItem(at: backup.appendingPathComponent("main.json"), to: mainURL)
        try FileManager.default.copyItem(at: backup.appendingPathComponent("family.json"), to: familyURL)
        s.work.mutateOnStore = nil
        // Started again a moment later.
        let again = SyncCoordinator(paths: AppPaths(supportDirectory: s.folder), tokenStorage: InMemoryTokenStorage())
        again.logger.printToStderr = false
        again.logger.fileURL = nil
        again.enterDemoMode(calendars: [
            CalendarInfo(id: "work", name: "Calendar", isPrimary: false, canWrite: true, accountName: "Exchange"),
            CalendarInfo(id: "base", name: "Base", isPrimary: true, canWrite: true, accountName: "Google"),
            CalendarInfo(id: "family", name: "Family", isPrimary: false, canWrite: true, accountName: "Google"),
        ], counts: [:], report: nil)
        let providers = ["work": s.work, "base": s.base, "family": s.family]
        again.appleProviderFactory = { id, _, _ in providers[id]! }
        again.exchangeCalendarLookup = { ["work"] }
        again.exchangeWatch = s.exchange.watch
        again.followUpDelays = []
        s.exchange.advance(30)
        await again.syncNow()
        s.exchange.advance(700)
        await again.syncNow(automatic: true)
        expect(again.copyChecks.map(\.title).contains("B1"), "asked about; questions=\(again.copyChecks.map(\.title))")
        expect(!again.logger.entries.contains { $0.message.hasPrefix(SyncCoordinator.neighbourNote) && $0.message.contains("B1") }, "not counted as arrived")
    }

    /// The account's rounds set out and do not come back while the gate waits, then it works again.
    @MainActor
    fileprivate static func silentWhileGateWaits() async throws {
        let s = Setup()
        let c = s.coordinator
        for index in 0..<3 { s.family.add(SyncEvent(title: "E\(index + 1)", time: s.time(day: 2 + index, hour: 16))) }
        s.exchange.stick(titled: ["E1"])
        let exchange = s.exchange
        let askings = Askings()
        c.exchangeWatch = ExchangeWatch(refresh: {
            let n = askings.next()
            if n == 2 { exchange.be(.silent) }
            if n == 6 { exchange.be(.working) }
            exchange.refresh()
        }, accounts: { _ in exchange.accounts() }, copies: { exchange.copies($0) }, sleep: { exchange.advance($0) }, now: { exchange.now })
        await c.syncNow()
        expect(c.logger.entries.contains { $0.message == SyncCoordinator.outageInWaitMessage }, "seen")
        expectEqual(s.familyState.ownProofOnly.count, 1, "the copy written before is marked")
        s.exchange.advance(700)
        await c.syncNow(automatic: true)
        expectEqual(c.copyChecks.map(\.title), ["E1"])
    }
}
