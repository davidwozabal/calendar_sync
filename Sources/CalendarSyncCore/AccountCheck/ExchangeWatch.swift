import Foundation

/// What Apple Calendar itself notes about an account's rounds with its server. Any app with access
/// to the calendars can read this, so it takes no administrator, unlike the system log.
public struct AccountStanding: Equatable, Sendable {
    /// False where this version of macOS does not show these notes.
    public var offered: Bool
    /// When the account last set out for its server, and when it last came back from it.
    public var lastStart: Date?
    public var lastEnd: Date?
    /// The error of the last round, as macOS numbers it. 0 for none.
    public var error: Int
    /// A round is under way, as macOS says itself.
    public var isSyncing: Bool

    public init(offered: Bool = true, lastStart: Date? = nil, lastEnd: Date? = nil, error: Int = 0, isSyncing: Bool = false) {
        self.offered = offered
        self.lastStart = lastStart
        self.lastEnd = lastEnd
        self.error = error
        self.isSyncing = isSyncing
    }

    /// A round has started and has not come back yet.
    public var isUnderWay: Bool {
        if isSyncing { return true }
        guard let lastStart else { return false }
        return lastEnd.map { lastStart > $0 } ?? true
    }
}

/// How one event stands with the server of its calendar.
public enum CopyStanding: String, Equatable, Sendable {
    /// It carries the server's own id. Only an event the server has taken can have one.
    case onServer
    /// It is in the calendar on this Mac and shows no id from the server. That does not say it is
    /// missing there: Apple Calendar notes the id some time after the server took the event, and
    /// for some events it was not noted hours later.
    case notYet
    /// No event goes by that id.
    case missing
    /// This version of macOS does not show the server's id.
    case unknown
}

/// Looks whether macOS reaches Exchange, and whether what the app wrote has arrived there, by what
/// Apple Calendar notes about its accounts and events.
///
/// Why the app needs to know: it writes its copies into Apple Calendar, and macOS sends them on.
/// While macOS has lost the sign-in of an Exchange account, a copy written there stays on this Mac,
/// and macOS does not send it after the sign-in is back. The public interface of Apple Calendar
/// shows no sign of that. Its own notes do: an account records when it last came back from its
/// server and with what error, and an event can carry the server's id.
///
/// What the id proves, as seen on 30 November 2026 with sixteen copies written in one second while
/// the account worked: another Mac received all sixteen from the server within twenty seconds.
/// On the Mac that wrote them five showed the id after fifteen seconds, ten more only when macOS
/// was next asked to go to its server, and one not after four hours. So an id proves that the
/// server has the event, and a missing id proves nothing. The app therefore never makes a copy
/// again on its own finding. It asks the user; see `SyncState.copiesInDoubt`.
///
/// On 1 December 2026 twenty-five copies were written, one first and the others four seconds
/// later. The other Mac received all of them within a minute, and three never showed the id. With
/// the one of 30 November that is four of forty-one, each of which would have been a question about
/// a copy that was there. So a copy without the id is not asked about when a copy written after it,
/// within a minute, was seen with the id soon after; see `NeighbourRule`.
///
/// The names of those notes are Apple's and can change with a macOS update. They were read on
/// macOS 26.7 and 27.0. Where they are missing the app says so and does not guess.
public struct ExchangeWatch: Sendable {
    public struct Look: Sendable {
        public var reach: ExchangeReach
        /// The accounts as they stood at the end of the look, one entry for each.
        public var accounts: [AccountStanding]
        /// When macOS was asked.
        public var asked: Date

        public init(reach: ExchangeReach, accounts: [AccountStanding], asked: Date) {
            self.reach = reach
            self.accounts = accounts
            self.asked = asked
        }
    }

    /// What was written, for judging whether it has arrived.
    public enum Kind: Sendable {
        /// A copy the app created. It has arrived for sure when it carries the server's id.
        case newCopy
        /// A copy the app changed. It carried the server's id before, so only the account's rounds
        /// can speak for the change.
        case changedCopy
        /// A change to one of the user's own events, or a deletion.
        case other
    }

    /// Asks macOS to bring its accounts up to date with their servers.
    public var refresh: @Sendable () async -> Void
    /// The accounts the given calendars belong to, one entry for each account.
    public var accounts: @Sendable (_ calendarIds: Set<String>) async -> [AccountStanding]
    /// The standing of the events with the given ids.
    public var copies: @Sendable (_ eventIds: [String]) async -> [String: CopyStanding]
    public var sleep: @Sendable (TimeInterval) async -> Void
    public var now: @Sendable () -> Date

    /// An account that came back from its server this long ago or less counts as reaching it, also
    /// when asking brought no new round, as happens when macOS was asked only a moment ago.
    public var recent: TimeInterval = 300
    /// How long to wait for a round to start after asking. It usually starts within a second.
    public var patience: TimeInterval = 12
    /// How long to wait for a round that has started to come back.
    public var roundPatience: TimeInterval = 45
    /// The pause between two looks at the notes while waiting.
    public var step: TimeInterval = 1
    /// How long a new copy may take to reach the server before the app stops making more.
    public var copyPatience: TimeInterval = 45
    /// While the app waits for a copy, a round of the account that has been out this long counts
    /// as not coming back. Rounds come back within a second or two.
    public var waitRoundPatience: TimeInterval = 8
    /// The app asks the user about a new copy that still shows no id from the server this long
    /// after the app first saw it waiting with the account at work. A look that finds the account
    /// out of reach starts that time over; see `SyncState.waitingSince`.
    public var doubtAfter: TimeInterval = 600
    /// When a new copy without the server's id counts as arrived all the same.
    public var neighbours = NeighbourRule()

    /// A round that came back this much before the asking still counts as an answer to it. The
    /// clocks are the same, but the two times are taken a moment apart.
    static let slack: TimeInterval = 1

    public init(refresh: @escaping @Sendable () async -> Void,
                accounts: @escaping @Sendable (_ calendarIds: Set<String>) async -> [AccountStanding],
                copies: @escaping @Sendable (_ eventIds: [String]) async -> [String: CopyStanding],
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { await ExchangeWatch.pause($0) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.refresh = refresh
        self.accounts = accounts
        self.copies = copies
        self.sleep = sleep
        self.now = now
    }

    /// Waits for `seconds`, also inside a task that has been cancelled. A sync can run in the
    /// scheduler's task, which is cancelled when the user pauses or changes the interval, and a
    /// sleep that ended at once then would turn every wait below into reading without a pause.
    public static func pause(_ seconds: TimeInterval) async {
        let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
        await Task.detached { try? await Task.sleep(nanoseconds: nanoseconds) }.value
    }

    // MARK: - Reaching the server

    /// Asks macOS to go to its servers and waits for the accounts of `calendars` to come back.
    public func look(calendars: Set<String>) async -> Look {
        let asked = now()
        await refresh()
        var standing: [AccountStanding] = []
        var deadline = asked.addingTimeInterval(patience)
        var extended = false
        while true {
            await sleep(step)
            standing = await accounts(calendars)
            // Nothing to wait for where the notes are missing.
            guard !standing.isEmpty, standing.allSatisfy(\.offered) else { break }
            let since = asked.addingTimeInterval(-Self.slack)
            if standing.allSatisfy({ ($0.lastEnd ?? .distantPast) >= since }) { break }
            // A round that has set out gets the time to come back.
            if !extended, standing.contains(where: { $0.isSyncing || ($0.isUnderWay && ($0.lastStart ?? .distantPast) >= since) }) {
                extended = true
                deadline = max(deadline, now().addingTimeInterval(roundPatience))
            }
            if now() >= deadline { break }
        }
        return Look(reach: Self.reach(standing, asked: asked, now: now(), recent: recent), accounts: standing, asked: asked)
    }

    /// What the accounts' notes say about reaching the server. With several accounts the worst one
    /// decides.
    public static func reach(_ accounts: [AccountStanding], asked: Date, now: Date, recent: TimeInterval) -> ExchangeReach {
        guard !accounts.isEmpty else { return .unknown("Apple Calendar names no account for the Exchange calendar") }
        guard accounts.allSatisfy(\.offered) else { return .unknown("this version of macOS does not show when an account last reached its server") }
        // The last round of an account ended in an error: signed out, or no line to the server.
        let failures = accounts.filter { $0.error != 0 }.map { $0.lastEnd ?? $0.lastStart ?? asked }
        if let failure = failures.max() { return .failed(failure) }
        // An account set out when asked and is not back by the end of the look. An earlier round
        // does not make up for that.
        let since = asked.addingTimeInterval(-slack)
        let hanging = accounts.filter { $0.isUnderWay && ($0.lastEnd ?? .distantPast) < since && ($0.isSyncing || ($0.lastStart ?? .distantPast) >= since) }
        if !hanging.isEmpty { return .failed(hanging.compactMap(\.lastStart).max() ?? asked) }
        // Every account has to have come back from its server lately.
        let oldest = accounts.map { $0.lastEnd ?? .distantPast }.min()!
        if oldest >= now.addingTimeInterval(-recent) { return .reached(oldest) }
        return .failed(oldest == .distantPast ? asked : oldest)
    }

    // MARK: - What became of a write

    /// Whether something written at `written` has arrived at the server.
    ///
    /// - Parameters:
    ///   - standing: how the event stands, for a copy; nil if that was not looked up.
    ///   - reached: whether the accounts reach their server now.
    ///   - waitingSince: when the app first saw the copy without the server's id while the account
    ///     was at work. Nil if it has not yet.
    public static func delivery(of kind: Kind, written: Date, standing: CopyStanding?, accounts: [AccountStanding], reached: Bool,
                                waitingSince: Date?, now: Date, doubtAfter: TimeInterval) -> ExchangeDelivery {
        let sound = !accounts.isEmpty && accounts.allSatisfy { $0.offered && $0.error == 0 }
        // Every account set out for its server after the write and came back. The write is taken to
        // the second, so a round counts from the next second on.
        let roundSince = sound && accounts.allSatisfy { account in
            guard let start = account.lastStart, let end = account.lastEnd else { return false }
            return start >= written.addingTimeInterval(1) && end >= start
        }
        let failing = accounts.contains { $0.offered && $0.error != 0 }
        /// For what carries no sign of its own: sent with a round after it, in doubt if the account
        /// failed before one came.
        func byRounds() -> ExchangeDelivery { roundSince ? .sent : failing ? .doubtful : .open }
        /// For a copy without the server's id. While the account does not work, nothing can be
        /// told. Once it works, the copy gets `doubtAfter` to show the id. After that the app
        /// cannot tell, and the user is asked.
        func waiting() -> ExchangeDelivery {
            guard reached, let waitingSince else { return .open }
            return now.timeIntervalSince(waitingSince) >= doubtAfter ? .doubtful : .open
        }
        // Gone from the calendar since. There is nothing left to confirm, and the next sync deals
        // with a copy that is gone. `SyncState.settleUnconfirmed` drops such a record before it
        // gets here, without counting it as arrived.
        if kind != .other, standing == .missing { return .sent }
        switch kind {
        case .other:
            return byRounds()
        case .changedCopy:
            return standing == .notYet ? waiting() : byRounds()
        case .newCopy:
            switch standing {
            case .onServer?: return .sent
            case .notYet?: return waiting()
            default: return byRounds()
            }
        }
    }

    /// Waits until one of the events carries the server's id, asking macOS to go to its servers
    /// meanwhile. False if none does within `copyPatience`.
    ///
    /// Where `calendars` are given, it also reads what their accounts note after every asking, and
    /// raises `outage` when they show the account failing. No look sees an account that fails
    /// during this wait and works again by the next look, and a copy written just before may then
    /// be one that never leaves this Mac.
    public func waitForAny(of eventIds: [String], calendars: Set<String> = [], outage: OutageFlag? = nil) async -> Bool {
        guard !eventIds.isEmpty else { return false }
        let start = now()
        var asked: Date?
        while true {
            if asked.map({ now().timeIntervalSince($0) >= 10 }) ?? true {
                await refresh()
                asked = now()
            }
            await sleep(2)
            if let outage, let asked, !calendars.isEmpty, Self.failing(await accounts(calendars), asked: asked, now: now(), patience: waitRoundPatience) {
                outage.raise()
            }
            if await copies(eventIds).values.contains(.onServer) { return true }
            if now().timeIntervalSince(start) >= copyPatience { return false }
        }
    }

    /// Whether the accounts' notes show the account failing since macOS was last asked at `asked`:
    /// a round ended in an error, or no round has come back since the asking and one has been out
    /// longer than `patience`, as `reach` counts a round that does not come back. A false alarm
    /// writes nothing; the copies of that sync are then asked about if they show no id.
    public static func failing(_ accounts: [AccountStanding], asked: Date, now: Date, patience: TimeInterval) -> Bool {
        let since = asked.addingTimeInterval(-slack)
        return accounts.contains { account in
            guard account.offered else { return false }
            if account.error != 0 { return true }
            // A round that came back since the asking settles it, whatever the flag says.
            guard account.isUnderWay, (account.lastEnd ?? .distantPast) < since else { return false }
            if let start = account.lastStart, start > (account.lastEnd ?? .distantPast) {
                return now.timeIntervalSince(start) > patience
            }
            // Only the flag says that a round is out: for as long as since the asking at most.
            return account.isSyncing && now.timeIntervalSince(asked) > patience
        }
    }
}

/// When a new copy that shows no id from the server counts as arrived all the same.
///
/// macOS notes the id on most copies it has sent and leaves it off about one in ten. A copy written
/// while the account was signed out never gets one either. So one copy alone cannot be told apart.
/// A batch can: the app remembers when it wrote a copy that it then saw with the id, soon after and
/// with the account in reach. That copy is a witness: the account was sending around then. A copy
/// written before a witness, by up to `span`, was waiting to be sent when the witness went out,
/// and went with it. When its time to show the id is up, it is not asked about.
///
/// The limits, each of which only ever leads to a question more:
/// - Only a later witness counts, also within one second: the times are kept to a fraction of a
///   second for this. A copy written after the last witness may be the first one written as the
///   account dropped out. Two copies written at the very same instant count as written one after
///   the other either way; on a real clock that does not happen.
/// - The witness's id has to be seen within `seenWithin` of its writing. An id that turns up
///   hours later says that the copy got there, not when.
/// - A copy that waited while the app saw the account out of reach, that the app changed while it
///   waited, that the app made again on the user's answer, or that waited while the clock was set
///   back, is no witness and has none; see `SyncState.ownProofOnly`.
/// - The rule is applied once, when a copy's time is up. A question that is open is answered by
///   the copy's own id or by the user, never by a neighbour.
///
/// What it cannot rule out: an account that stops in the middle of sending one batch and does not
/// send the rest later, unless the app sees it fail, and a server that refuses one event while it
/// takes the others. In both cases a copy is missing at work and the app does not know. The rule
/// never leads to anything being written, changed or deleted. A copy it counts as arrived is off
/// the record, though, and so no longer holds new copies back; see `CreateGate`.
public struct NeighbourRule: Equatable, Sendable {
    /// How long after a copy its witness may have been written. It is longer than
    /// `ExchangeWatch.copyPatience`, so that the second copy of a sync, which goes ahead when the
    /// first has shown no id in that time, can still be the witness of the first.
    public var span: TimeInterval
    /// How soon after its writing a copy has to be seen with the server's id to be a witness.
    public var seenWithin: TimeInterval
    /// How long a witness is kept. A copy that waits longer than this is asked about.
    public var keep: TimeInterval

    public init(span: TimeInterval = 60, seenWithin: TimeInterval = 600, keep: TimeInterval = 7 * 86400) {
        self.span = span
        self.seenWithin = seenWithin
        self.keep = keep
    }

    /// Whether a witness speaks for a copy written at `written`: one written at the same instant or
    /// up to `span` later. Both times as precisely as they are known; see `SyncState.writeInstants`.
    public func speaks(for written: Date, witnesses: [Date]) -> Bool {
        witnesses.contains { witness in
            let later = witness.timeIntervalSince(written)
            return later >= 0 && later <= span
        }
    }

    /// Whether a copy written at `written`, and seen with the server's id at `now`, is a witness.
    public func isWitness(written: Date, seenAt now: Date) -> Bool {
        let after = now.timeIntervalSince(written)
        return after >= 0 && after <= seenWithin
    }

    /// Whether a witness is still of use at `now`. One from the future is not: the clock has been
    /// set back since, and its time says nothing about copies written by the new clock.
    public func keeps(_ witness: Date, at now: Date) -> Bool {
        let age = now.timeIntervalSince(witness)
        return age >= 0 && age <= keep
    }
}

/// Raised when the account was seen failing while a `CreateGate` waited for a copy to reach the
/// server; see `ExchangeWatch.waitForAny`. Every new copy that waits is then settled by its own id
/// or the user only; see `SyncState.noteOutOfReach`.
public final class OutageFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    public init() {}

    public func raise() { lock.withLock { raised = true } }
    public var isRaised: Bool { lock.withLock { raised } }
}

/// Lets new copies into a calendar a few at a time until one of them is seen to have reached the
/// server, and only then lets the rest follow.
///
/// The look at the account before a sync can be wrong: its notes are Apple's, and an account can
/// drop out a second later. An event's own id from the server cannot be wrong. So the first new copy
/// of a sync goes ahead, and the next one waits until that first one, or any copy still waiting from
/// before, carries the server's id. If none does, one more may go, and then no more: however the
/// account fails, at most `limit` copies are left on this Mac only. Copies the user is asked about
/// count as well, so with `limit` questions open no new copy is made until one is answered. They
/// never open the gate, whatever they show. A copy that counts as arrived by `NeighbourRule` is off
/// the record and counts no longer. Should that rule be wrong about it, it is one more copy on
/// this Mac only, beyond the limit.
public final class CreateGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [String]
    private let asked: [String]
    private var isOpen = false
    private var isShut = false
    private let limit: Int
    private let confirm: @Sendable ([String]) async -> Bool
    /// Raised by `confirm` when it saw the account failing while it waited.
    public let outage: OutageFlag

    /// - Parameters:
    ///   - waiting: new copies from earlier syncs that are not known to have reached the server.
    ///   - asked: copies the user is asked about. They count towards the limit, and that is all.
    ///     The gate does not wait for them, and the server's id on one of them does not open it:
    ///     a copy whose change is in doubt carried the id all along, so its id says nothing about
    ///     whether the account sends now.
    ///   - limit: how many copies may be without the server's confirmation at once.
    ///   - confirm: waits a while for one of the given events to reach the server, and says whether one did.
    ///   - outage: what `confirm` raises when it sees the account failing.
    public init(waiting: [String] = [], asked: [String] = [], limit: Int = 2, outage: OutageFlag = OutageFlag(),
                confirm: @escaping @Sendable ([String]) async -> Bool) {
        self.waiting = waiting
        self.asked = asked.filter { !waiting.contains($0) }
        self.limit = limit
        self.outage = outage
        self.confirm = confirm
    }

    /// Whether one more copy may be created now. Waits if an earlier one has to arrive first.
    public func mayCreate() async -> Bool {
        let (decided, ids): (Bool?, [String]) = lock.withLock {
            if isOpen { return (true, []) }
            if isShut { return (false, []) }
            if waiting.isEmpty {
                // Nothing recent to wait for. Open questions alone decide, at once.
                if asked.count >= limit { isShut = true }
                return (!isShut, [])
            }
            // Only what was written lately is waited for. See `asked` above for why the others
            // are not: an id that was there before this sync would open the gate for nothing.
            return (nil, waiting)
        }
        if let decided { return decided }
        let arrived = await confirm(ids)
        return lock.withLock {
            if arrived {
                isOpen = true
                return true
            }
            if waiting.count + asked.count < limit { return true }
            isShut = true
            return false
        }
    }

    /// A copy was created and waits for its confirmation.
    public func created(_ eventId: String) {
        lock.withLock { if !isOpen { waiting.append(eventId) } }
    }

    /// One of the copies was seen on the server in this run, so the rest could follow.
    public var opened: Bool { lock.withLock { isOpen } }
}
