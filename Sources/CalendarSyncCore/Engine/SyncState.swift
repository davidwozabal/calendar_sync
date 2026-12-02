import Foundation

/// One origin event and its copy on the other side.
public struct Mapping: Codable, Hashable, Sendable {
    public var originSide: Side
    public var originId: String
    public var copyId: String
    /// Fingerprint of the origin's content when the copy was last written.
    public var originFingerprint: String
    /// Fingerprint of the copy's content as returned by the server after our last write.
    public var copyFingerprint: String
    /// Start of the origin when last seen (used to decide whether a missing origin is
    /// inside the sync window and therefore really deleted).
    public var originStart: Date
    public var originTitle: String
    public var lastSyncedAt: Date
    /// How many times the copy was put back without its origin changing. See `SyncEngine.maxDriftWrites`.
    public var driftWrites: Int?
    /// When the origin takes place, as last seen: all day or with its two times. For showing the
    /// event to the user; a pair recorded by an earlier build has none.
    public var originTime: EventTime?

    public init(originSide: Side, originId: String, copyId: String, originFingerprint: String, copyFingerprint: String, originStart: Date, originTitle: String, lastSyncedAt: Date, driftWrites: Int? = nil, originTime: EventTime? = nil) {
        self.originSide = originSide
        self.originId = originId
        self.copyId = copyId
        self.originFingerprint = originFingerprint
        self.copyFingerprint = copyFingerprint
        self.originStart = originStart
        self.originTitle = originTitle
        self.lastSyncedAt = lastSyncedAt
        self.driftWrites = driftWrites
        self.originTime = originTime
    }

    public var copySide: Side { originSide.other }

    /// Whether the origin, as last seen, was over before `cutoff`. A pair recorded by an earlier
    /// build knows the start only and goes by that.
    public func originEnded(before cutoff: Date) -> Bool {
        (originTime?.endInstant ?? originStart) < cutoff
    }
    public var originKey: String { Mapping.key(originSide, originId) }
    public var copyKey: String { Mapping.key(copySide, copyId) }

    public static func key(_ side: Side, _ id: String) -> String { "\(side.rawValue):\(id)" }
}

/// One event of a pair was deleted while the other is still there, and the user has not said yet
/// what should happen to the other one. Until they do, the app leaves it exactly as it is.
public struct PendingDeletion: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// The original is gone. The question is whether its copy should go as well.
        case originalGone
        /// The copy is gone. The question is whether the original should go as well.
        case copyGone
    }

    public var kind: Kind
    public var originSide: Side
    /// The original's id. For a copy that no pair knows, the link key from its marker.
    public var originId: String
    public var copyId: String
    /// False for a copy that no pair knows, so that only its marker says it is a copy.
    public var paired: Bool
    /// Title and time of the event that is still there, as its calendar shows them.
    public var title: String
    public var time: EventTime
    /// The event that is still there is one date of a repeating event. Deleting it removes that
    /// date only, never the series.
    public var repeats: Bool
    public var detectedAt: Date

    public init(kind: Kind, originSide: Side, originId: String, copyId: String, paired: Bool = true, title: String, time: EventTime, repeats: Bool = false, detectedAt: Date) {
        self.kind = kind
        self.originSide = originSide
        self.originId = originId
        self.copyId = copyId
        self.paired = paired
        self.title = title
        self.time = time
        self.repeats = repeats
        self.detectedAt = detectedAt
    }

    /// An entry saved by an earlier version may lack the newer keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        originSide = try c.decode(Side.self, forKey: .originSide)
        originId = try c.decode(String.self, forKey: .originId)
        copyId = try c.decode(String.self, forKey: .copyId)
        paired = try c.decodeIfPresent(Bool.self, forKey: .paired) ?? true
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        time = try c.decode(EventTime.self, forKey: .time)
        repeats = try c.decodeIfPresent(Bool.self, forKey: .repeats) ?? false
        detectedAt = try c.decodeIfPresent(Date.self, forKey: .detectedAt) ?? Date(timeIntervalSince1970: 0)
    }

    /// Stable while the question stands, also when Apple Calendar gives the copy a new id.
    public var id: String {
        paired ? Self.pairedId(kind, originSide: originSide, originId: originId) : "stray:\(Mapping.key(originSide.other, copyId))"
    }

    public static func pairedId(_ kind: Kind, originSide: Side, originId: String) -> String {
        "\(kind.rawValue):\(Mapping.key(originSide, originId))"
    }

    /// The calendar side that still holds its event, and that event's id.
    public var remainingSide: Side { kind == .originalGone ? originSide.other : originSide }
    public var remainingId: String { kind == .originalGone ? copyId : originId }
}

/// The user's answer to a `PendingDeletion`.
public enum DeletionDecision: String, Codable, Sendable {
    /// Delete the event that is still there as well.
    case delete
    /// Leave it where it is. It is no longer synced.
    case keep
}

/// Why the app asks the user about a copy; see `SyncState.copiesInDoubt`.
public enum CopyDoubt: String, Codable, Sendable {
    /// A copy the app created shows no id from the server after its time to arrive. It may be
    /// there all the same. If the id shows up later, the question is over.
    case noId
    /// The app could not confirm that the server has the copy as it stands here: the app changed
    /// it and the change is not confirmed, because the account failed just then or because the
    /// copy shows no id, or an earlier build marked it. An id says that the server has the copy,
    /// not that it has the change, so only the user's answer ends this question.
    case change
}

/// The user's answer about a copy that Exchange has not confirmed; see `SyncState.copiesInDoubt`.
public enum CopyAnswer: String, Codable, Sendable {
    /// The user sees it in Outlook, so it has arrived. Nothing is done.
    case isThere
    /// The user does not see it in Outlook. The next sync makes the copy again.
    case makeAgain
}

/// A new copy the app wrote and then saw with the server's id, soon after and with the account in
/// reach: a sign that the account was sending around that time; see `NeighbourRule`. Nothing of the
/// event is kept, only the side it went into and when it was written.
public struct ArrivalWitness: Codable, Hashable, Sendable {
    /// The side whose calendar the copy went into.
    public var side: Side
    /// When the app wrote it, to the second.
    public var written: Date
    /// The same to a fraction of a second, which tells it apart from the copies written in the same
    /// second. Nil only where it was not known.
    public var instant: Double?

    public init(side: Side, written: Date, instant: Double? = nil) {
        self.side = side
        self.written = written
        self.instant = instant
    }

    /// When it was written, as precisely as is known.
    public var writtenAt: Date { instant.map(Date.init(timeIntervalSince1970:)) ?? written }
}

/// A change to one of the user's own events, or a deletion, in a calendar whose account the app
/// watches; see `ExchangeWatch`. Unlike a copy it cannot be made again. If it turns out that it
/// may not have left this Mac, all the app can do is say so.
public struct UnconfirmedWrite: Codable, Hashable, Sendable {
    public var side: Side
    public var time: Date
    /// What was done, as the log words it.
    public var action: String

    public init(side: Side, time: Date, action: String) {
        self.side = side
        self.time = time
        self.action = action
    }
}

/// Everything the engine remembers between runs. Persisted as JSON.
public struct SyncState: Codable, Sendable {
    public var version: Int = 1
    public var mappings: [Mapping] = []
    /// Origins the user chose not to sync (e.g. after deleting their copy with the
    /// `ignoreOrigin` policy). Keys are "side:id".
    public var ignoredOrigins: Set<String> = []
    public var contentOptionsHash: String? = nil
    public var lastSuccessfulSync: Date? = nil
    public var lastRunStarted: Date? = nil
    /// The two calendars these pairs were made for, side a first. With other calendars the engine
    /// would read every copy as deleted, so a state is never used for calendars it was not made for.
    public var calendars: [String]? = nil
    /// Deletions that wait for the user's decision.
    public var pendingDeletions: [PendingDeletion] = []
    /// Copies the user chose to keep after their original was deleted, as "side:id" with the event's
    /// start. Such an event stays where it is for good: it is not cleaned up, not copied on, and it
    /// counts as already there if the same event is entered again.
    public var keptCopies: [String: Date] = [:]
    /// The same copies by the link key of their marker, as "side:key". Apple Calendar can give an
    /// event a new id, and the marker then still says which event was kept.
    public var keptLinks: [String: Date] = [:]
    /// Copies written into a calendar whose account the app watches, by the key of their original,
    /// with the time of the write. They are not known to have reached the server yet.
    public var unconfirmedCopies: [String: Date] = [:]
    /// Those of them that the app created, as opposed to changed. A new copy has arrived when it
    /// carries the server's id, which a changed one carried before.
    public var unconfirmedCreates: Set<String> = []
    /// When the app first saw such a copy without the server's id while its account was at work.
    /// From then on the copy has a set time to show the id before the app asks the user about it.
    /// A look that finds the account out of reach clears it, so that the time starts over when the
    /// account is back.
    public var waitingSince: [String: Date] = [:]
    /// Copies the app asks the user about, by the key of their original, with the reason. Mostly
    /// these still show no id from the server after that time. Whether such a copy is on the
    /// server cannot be told on this Mac: one written on 30 November 2026 reached the server within
    /// seconds and showed no id hours later. Making it again could leave two at work. So the app
    /// does nothing with it and asks the user, who can look at Outlook; see `CopyAnswer`.
    public var copiesInDoubt: [String: CopyDoubt] = [:]
    /// Copies the user did not find in Outlook and told the app to make again, by the key of their
    /// original, with the reason the question had. Only the user's answer puts a copy here.
    public var remakesApproved: [String: CopyDoubt] = [:]
    /// New copies that wait and that no neighbouring copy can settle, by the key of their
    /// original. Such a copy has no witness and is none; see `NeighbourRule`. It is settled like
    /// any copy before this rule: by its own id from the server, by the user's answer, or by
    /// leaving the calendar or the records. One of these holds for it: the account was seen out of
    /// reach while it waited, by a look or while a sync waited for a copy to arrive, so it may be a
    /// copy written just as the account dropped out. Or the app changed it while it waited, so the
    /// time on record is no longer the time it was made. Or the app made it again because the user
    /// did not find the earlier one in Outlook. Or the clock was set back while it waited. Or an
    /// earlier build of the app wrote it, which did not record what the looks found. The mark goes
    /// when the copy stops waiting: it shows the id, or it becomes a question.
    public var ownProofOnly: Set<String> = []
    /// The new copies of this pair that were seen with the server's id soon after they were
    /// written; see `ArrivalWitness`. Pairs that write into the same calendar read each other's.
    public var witnesses: [ArrivalWitness] = []
    /// When each new copy that waits was written, to a fraction of a second, by the key of its
    /// original. `unconfirmedCopies` has the second only, and which of two copies written in the
    /// same second came first is what `NeighbourRule` goes by.
    public var writeInstants: [String: Double] = [:]
    /// Originals whose copy the user told the app to make again, and whose new copy has not been
    /// written yet, with the original's start. The old copy is gone by then, and the pair with it,
    /// so nothing else on record says that the next copy of this original is one the user once did
    /// not find. Whichever run writes it, it is settled by its own id or the user only; see
    /// `ownProofOnly`. Kept under every id the original went by when the old copy was deleted, and
    /// dropped with the pairs of its days by `prune`. Should the original get yet another id
    /// before its copy is written, the note does not reach that copy.
    public var remakesUnwritten: [String: Date] = [:]
    /// Other writes into such a calendar that are not known to have reached the server yet.
    public var unconfirmedWrites: [UnconfirmedWrite] = []

    public init() {}

    /// Keys that only earlier builds wrote.
    private enum EarlierKeys: String, CodingKey {
        case copiesToRemake
    }

    /// A state saved by an earlier version lacks the newer keys. A missing key takes its default;
    /// failing instead would set the file aside as unreadable and lose every pair.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? version
        mappings = try c.decodeIfPresent([Mapping].self, forKey: .mappings) ?? mappings
        ignoredOrigins = try c.decodeIfPresent(Set<String>.self, forKey: .ignoredOrigins) ?? ignoredOrigins
        contentOptionsHash = try c.decodeIfPresent(String.self, forKey: .contentOptionsHash)
        lastSuccessfulSync = try c.decodeIfPresent(Date.self, forKey: .lastSuccessfulSync)
        lastRunStarted = try c.decodeIfPresent(Date.self, forKey: .lastRunStarted)
        calendars = try c.decodeIfPresent([String].self, forKey: .calendars)
        pendingDeletions = try c.decodeIfPresent([PendingDeletion].self, forKey: .pendingDeletions) ?? pendingDeletions
        keptCopies = try c.decodeIfPresent([String: Date].self, forKey: .keptCopies) ?? keptCopies
        keptLinks = try c.decodeIfPresent([String: Date].self, forKey: .keptLinks) ?? keptLinks
        unconfirmedCopies = try c.decodeIfPresent([String: Date].self, forKey: .unconfirmedCopies) ?? unconfirmedCopies
        unconfirmedCreates = try c.decodeIfPresent(Set<String>.self, forKey: .unconfirmedCreates) ?? unconfirmedCreates
        waitingSince = try c.decodeIfPresent([String: Date].self, forKey: .waitingSince) ?? waitingSince
        copiesInDoubt = try c.decodeIfPresent([String: CopyDoubt].self, forKey: .copiesInDoubt) ?? copiesInDoubt
        remakesApproved = try c.decodeIfPresent([String: CopyDoubt].self, forKey: .remakesApproved) ?? remakesApproved
        ownProofOnly = try c.decodeIfPresent(Set<String>.self, forKey: .ownProofOnly) ?? ownProofOnly
        witnesses = try c.decodeIfPresent([ArrivalWitness].self, forKey: .witnesses) ?? witnesses
        writeInstants = try c.decodeIfPresent([String: Double].self, forKey: .writeInstants) ?? writeInstants
        // A test build kept these as a plain list. Read so, they are kept until used up.
        if let dated = try? c.decodeIfPresent([String: Date].self, forKey: .remakesUnwritten) {
            remakesUnwritten = dated
        } else if let keys = try? c.decodeIfPresent([String].self, forKey: .remakesUnwritten) {
            remakesUnwritten = Dictionary(keys.map { ($0, Date.distantFuture) }, uniquingKeysWith: { first, _ in first })
        }
        // A file from a build that kept no witnesses. That build did not record either what its
        // looks found while a copy waited, so none of the copies that wait in it can have a
        // witness. The user is asked about them as before.
        if !c.contains(.witnesses) {
            ownProofOnly.formUnion(unconfirmedCreates.filter { unconfirmedCopies[$0] != nil })
        }
        // Earlier builds marked a copy to be made again by themselves: one without the server's id,
        // or one whose change was written as the account failed. That is the user's decision now,
        // so what such a build marked becomes a question. Which of the two it was is not recorded,
        // so the question is of the kind that only an answer ends.
        let earlier = try decoder.container(keyedBy: EarlierKeys.self)
        for key in try earlier.decodeIfPresent(Set<String>.self, forKey: .copiesToRemake) ?? [] where copiesInDoubt[key] == nil && remakesApproved[key] == nil {
            copiesInDoubt[key] = .change
        }
        unconfirmedWrites = try c.decodeIfPresent([UnconfirmedWrite].self, forKey: .unconfirmedWrites) ?? unconfirmedWrites
    }

    /// True while the state describes copies or events to leave alone, so that its calendars matter.
    /// Kept copies do not count: they are events of their own, and the pair is free without them.
    public var isInUse: Bool { !mappings.isEmpty || !ignoredOrigins.isEmpty || !pendingDeletions.isEmpty }

    /// Ties the state to the calendars `keys`. Returns false, and changes nothing, if the state is
    /// in use for other calendars. A state from before calendars were recorded is taken as matching.
    public mutating func bind(to keys: [String]) -> Bool {
        if let calendars, calendars != keys {
            if isInUse { return false }
            // What was kept belongs to the calendars from before.
            keptCopies = [:]
            keptLinks = [:]
        }
        calendars = keys
        return true
    }

    /// What is left after all copies were removed or all pairs forgotten: the events the user
    /// chose to keep. Without that record the next sync would take them for stray copies.
    public func afterReset() -> SyncState {
        var fresh = SyncState()
        if !keptCopies.isEmpty || !keptLinks.isEmpty {
            fresh.keptCopies = keptCopies
            fresh.keptLinks = keptLinks
            fresh.calendars = calendars
        }
        return fresh
    }

    /// Records that the copy `id` on `side` stays for good; `link` is the link key of its marker.
    public mutating func keep(copyId id: String, link: String, on side: Side, start: Date) {
        keptCopies[Mapping.key(side, id)] = start
        keptLinks[Mapping.key(side, link)] = start
    }

    /// Whether `event` on `side` is a copy the user chose to keep. `namespace` is this pair's.
    public func isKept(_ event: SyncEvent, on side: Side, namespace: String?) -> Bool {
        if let id = event.id, keptCopies[Mapping.key(side, id)] != nil { return true }
        guard let tag = event.syncTag, tag.originSide != side, tag.namespace == namespace else { return false }
        return keptLinks[Mapping.key(side, tag.linkKey)] != nil
    }

    /// How other pairs know this pair's kept copies on `side`: by id, and by marker.
    public func keptMarks(on side: Side, namespace: String?) -> Set<String> {
        let prefix = Mapping.key(side, "")
        let links = keptLinks.keys.filter { $0.hasPrefix(prefix) }.map { Self.keptMark(link: String($0.dropFirst(prefix.count)), namespace: namespace) }
        return keptIds(on: side).union(links)
    }

    public static func keptMark(link: String, namespace: String?) -> String { "link:\(namespace ?? "")/\(link)" }

    /// The ids of this pair's copies on `side`, kept ones included. Other pairs sharing that
    /// calendar must not take them for events of the user's, marker or no marker.
    public func copyIds(on side: Side) -> Set<String> {
        Set(mappings.filter { $0.copySide == side }.map(\.copyId)).union(keptIds(on: side))
    }

    /// The ids of the copies on `side` that the user chose to keep.
    public func keptIds(on side: Side) -> Set<String> {
        let prefix = Mapping.key(side, "")
        return Set(keptCopies.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
    }

    public func mapping(originSide: Side, originId: String) -> Mapping? {
        mappings.first { $0.originSide == originSide && $0.originId == originId }
    }

    public mutating func upsert(_ m: Mapping) {
        if let i = mappings.firstIndex(where: { $0.originSide == m.originSide && $0.originId == m.originId }) {
            mappings[i] = m
        } else {
            mappings.append(m)
        }
    }

    public mutating func remove(originSide: Side, originId: String) {
        mappings.removeAll { $0.originSide == originSide && $0.originId == originId }
    }

    /// An original got a new id: what is recorded about its copy goes with it.
    public mutating func moveRecords(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        if let time = unconfirmedCopies.removeValue(forKey: oldKey) { unconfirmedCopies[newKey] = time }
        if unconfirmedCreates.remove(oldKey) != nil { unconfirmedCreates.insert(newKey) }
        if let time = waitingSince.removeValue(forKey: oldKey) { waitingSince[newKey] = time }
        if let doubt = copiesInDoubt.removeValue(forKey: oldKey) { copiesInDoubt[newKey] = doubt }
        if let doubt = remakesApproved.removeValue(forKey: oldKey) { remakesApproved[newKey] = doubt }
        if ownProofOnly.remove(oldKey) != nil { ownProofOnly.insert(newKey) }
        if let instant = writeInstants.removeValue(forKey: oldKey) { writeInstants[newKey] = instant }
    }

    /// Drops what is recorded about copies whose pair no longer exists.
    public mutating func dropRecordsOfForgottenPairs() {
        guard !unconfirmedCopies.isEmpty || !copiesInDoubt.isEmpty || !remakesApproved.isEmpty || !unconfirmedCreates.isEmpty || !waitingSince.isEmpty
            || !ownProofOnly.isEmpty else { return }
        let keys = Set(mappings.map(\.originKey))
        unconfirmedCopies = unconfirmedCopies.filter { keys.contains($0.key) }
        copiesInDoubt = copiesInDoubt.filter { keys.contains($0.key) }
        remakesApproved = remakesApproved.filter { keys.contains($0.key) }
        // The two that say more about an unconfirmed copy go with it.
        unconfirmedCreates = unconfirmedCreates.filter { unconfirmedCopies[$0] != nil }
        waitingSince = waitingSince.filter { unconfirmedCopies[$0.key] != nil }
        writeInstants = writeInstants.filter { unconfirmedCopies[$0.key] != nil }
        // `remakesUnwritten` stays: its pair is gone by design, until the new copy is written.
        dropSettledProofMarks()
    }

    /// A copy leaves `ownProofOnly` once it no longer waits. Returns whether any did.
    @discardableResult
    private mutating func dropSettledProofMarks() -> Bool {
        guard !ownProofOnly.isEmpty else { return false }
        let before = ownProofOnly.count
        ownProofOnly = ownProofOnly.filter { unconfirmedCopies[$0] != nil && unconfirmedCreates.contains($0) }
        return ownProofOnly.count != before
    }

    /// Records that a copy was written into a watched calendar at `time`, by the key of its original.
    /// `instant` is the same time to a fraction of a second, for a new copy; see `writeInstants`.
    public mutating func noteUnconfirmedCopy(_ key: String, at time: Date, isNew: Bool, instant: Date? = nil) {
        // A new copy that still waits and is changed now: the time on record becomes that of the
        // change, and macOS may send the copy only because of it. It is no witness from here on
        // and has none.
        let changedWhileWaiting = !isNew && unconfirmedCopies[key] != nil && unconfirmedCreates.contains(key)
        unconfirmedCopies[key] = time
        if isNew {
            unconfirmedCreates.insert(key)
            waitingSince.removeValue(forKey: key)
            writeInstants[key] = (instant ?? time).timeIntervalSince1970
            // A new event, which has waited through nothing yet.
            ownProofOnly.remove(key)
        } else if changedWhileWaiting {
            ownProofOnly.insert(key)
        }
    }

    /// The new copy of the original `key`, if it waits, is settled by its own id or the user only.
    /// For a copy the app made again because the user did not find the earlier one in Outlook.
    public mutating func settleByOwnProofOnly(_ key: String) {
        if unconfirmedCopies[key] != nil, unconfirmedCreates.contains(key) { ownProofOnly.insert(key) }
    }

    /// A look found the account out of reach. Every new copy that waits may be one written just as
    /// the account dropped out, so from here on only its own id or the user settles it, and the
    /// time a copy has to show the id starts over when the account is back. This is what
    /// `settleUnconfirmed` does on such a look, for a look that settles nothing. Returns whether
    /// anything changed.
    @discardableResult
    public mutating func noteOutOfReach() -> Bool {
        let before = ownProofOnly.count
        ownProofOnly.formUnion(unconfirmedCreates.filter { unconfirmedCopies[$0] != nil })
        let ran = !waitingSince.isEmpty
        waitingSince = [:]
        return ran || ownProofOnly.count != before
    }

    /// Drops the record of an unconfirmed copy: it has arrived, or it is given up.
    public mutating func forgetUnconfirmedCopy(_ key: String) {
        unconfirmedCopies.removeValue(forKey: key)
        unconfirmedCreates.remove(key)
        waitingSince.removeValue(forKey: key)
        writeInstants.removeValue(forKey: key)
    }

    /// When the new copy of `key` that waits was written, as precisely as is on record.
    func writtenAt(_ key: String, second: Date) -> Date {
        writeInstants[key].map(Date.init(timeIntervalSince1970:)) ?? second
    }

    /// Whether a time on record lies after `now`: the clock has been set back since it was taken.
    public func isAhead(of now: Date) -> Bool {
        let limit = now.addingTimeInterval(1)
        return witnesses.contains { $0.writtenAt > limit } || unconfirmedCopies.values.contains { $0 > limit }
            || writeInstants.values.contains { $0 > limit.timeIntervalSince1970 } || waitingSince.values.contains { $0 > limit }
            || unconfirmedWrites.contains { $0.time > limit }
    }

    /// The clock has been set back, so the times on record no longer say what came first. Every
    /// witness goes, and every new copy that waits is settled by its own id or the user only, with
    /// its time to show the id started over. A time of a write that lies after `now` becomes
    /// `now`: the write was made before now, whatever the clock said then, so a round of the
    /// account from here on still comes after it. Then nothing lies ahead any more, and this is
    /// done once. Returns whether anything changed.
    @discardableResult
    public mutating func forgetTimesAfterClockChange(now: Date) -> Bool {
        let had = !witnesses.isEmpty
        witnesses = []
        let second = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        var moved = false
        for (key, time) in unconfirmedCopies where time > second {
            unconfirmedCopies[key] = second
            moved = true
        }
        for (key, instant) in writeInstants where instant > now.timeIntervalSince1970 {
            writeInstants[key] = now.timeIntervalSince1970
            moved = true
        }
        for index in unconfirmedWrites.indices where unconfirmedWrites[index].time > second {
            unconfirmedWrites[index].time = second
            moved = true
        }
        let marked = noteOutOfReach()
        return had || moved || marked
    }

    /// The copies on `side` that wait for their confirmation, by event id.
    public func unconfirmedCopyIds(on side: Side) -> [String] {
        mappings.filter { $0.copySide == side && unconfirmedCopies[$0.originKey] != nil }.map(\.copyId).sorted()
    }

    /// Of those, the ones the app created.
    public func waitingNewCopyIds(on side: Side) -> [String] {
        mappings.filter { $0.copySide == side && unconfirmedCopies[$0.originKey] != nil && unconfirmedCreates.contains($0.originKey) }.map(\.copyId).sorted()
    }

    /// The copies on `side` that the user is asked about, by event id.
    public func copyIdsInDoubt(on side: Side) -> [String] {
        mappings.filter { $0.copySide == side && copiesInDoubt[$0.originKey] != nil }.map(\.copyId).sorted()
    }

    /// The copies on `side` that the user told the app to make again, by event id.
    public func copyIdsToRemake(on side: Side) -> [String] {
        mappings.filter { $0.copySide == side && remakesApproved[$0.originKey] != nil }.map(\.copyId).sorted()
    }

    /// True while a look at the account has something of this pair to settle.
    public var hasWritesToSettle: Bool {
        earliestUnconfirmedWrite != nil || !copiesInDoubt.isEmpty || !remakesApproved.isEmpty
    }

    /// Takes the user's answer about the copy of the original `key`. False, and nothing changes, if
    /// that copy is not in doubt any more.
    @discardableResult
    public mutating func answerCopyInDoubt(_ key: String, _ answer: CopyAnswer) -> Bool {
        guard let doubt = copiesInDoubt.removeValue(forKey: key) else { return false }
        forgetUnconfirmedCopy(key)
        if answer == .makeAgain { remakesApproved[key] = doubt }
        dropSettledProofMarks()
        return true
    }

    /// Takes back the answer to make the copy of the original `key` again, as long as no sync has
    /// done it. The question is open again. False if there is no such answer.
    @discardableResult
    public mutating func withdrawRemake(_ key: String) -> Bool {
        guard let doubt = remakesApproved.removeValue(forKey: key) else { return false }
        copiesInDoubt[key] = doubt
        return true
    }

    /// Ends the questions about copies of events that were over before `cutoff`, and the answers
    /// to make such copies again. A sync no longer goes near those pairs, time that has passed
    /// needs no block at work, and a question nobody can settle would hold new copies back for
    /// good. An event that began before `cutoff` and still runs is still synced, so what is asked
    /// or answered about it stays. Returns whether anything was dropped.
    @discardableResult
    public mutating func dropCopyDoubts(before cutoff: Date) -> Bool {
        guard !copiesInDoubt.isEmpty || !remakesApproved.isEmpty else { return false }
        let past = Set(mappings.filter { $0.originEnded(before: cutoff) }.map(\.originKey))
        let before = copiesInDoubt.count + remakesApproved.count
        copiesInDoubt = copiesInDoubt.filter { !past.contains($0.key) }
        remakesApproved = remakesApproved.filter { !past.contains($0.key) }
        return copiesInDoubt.count + remakesApproved.count != before
    }

    /// What settling the unconfirmed writes came to.
    public struct Settlement: Equatable, Sendable {
        /// Writes now known to have been sent, copies and others.
        public var confirmed = 0
        /// Copies newly put to the user: they show no id from the server, or a change to them is
        /// not confirmed.
        public var inDoubt = 0
        /// The originals of the copies that show no id from the server and are not asked about,
        /// because a copy written after them, within a minute, was seen with the id; see `NeighbourRule`.
        public var spokenForKeys: [String] = []
        public var spokenFor: Int { spokenForKeys.count }
        /// Other writes that may not have left this Mac, as the log worded them.
        public var doubtfulWrites: [String] = []
        /// Something else changed that is worth saving: the clock of a waiting copy was started or
        /// cleared, or the record of a copy that is gone was dropped.
        public var noted = false

        public init() {}

        public var changedSomething: Bool { confirmed > 0 || inDoubt > 0 || spokenFor > 0 || !doubtfulWrites.isEmpty || noted }
    }

    /// Goes through the writes that wait for their confirmation; see `ExchangeWatch.delivery`.
    ///
    /// - Parameters:
    ///   - standing: how the copy of a pair stands with its server, or nil if that was not looked up.
    ///   - accounts: the accounts of the watched calendars, as they stand now.
    ///   - reached: whether those accounts reach their server now.
    ///   - rule: when a new copy without the server's id counts as arrived all the same.
    ///   - otherWitnesses: for each side, when other pairs wrote the witnesses they keep for the
    ///     calendar of that side. This pair's own are read from `witnesses`.
    public mutating func settleUnconfirmed(standing: (Mapping) -> CopyStanding?, accounts: [AccountStanding], reached: Bool,
                                           now: Date, doubtAfter: TimeInterval, rule: NeighbourRule = NeighbourRule(),
                                           otherWitnesses: [Side: [Date]] = [:]) -> Settlement {
        var result = Settlement()
        let pairs = Dictionary(mappings.map { ($0.originKey, $0) }, uniquingKeysWith: { first, _ in first })
        // The witnesses as earlier looks left them. One found by this look speaks from the next
        // look on, so that the outcome does not hang on the order the copies are gone through.
        let witnessesBefore = witnessTimes(at: now, rule: rule).merging(otherWitnesses) { $0 + $1 }
        // A copy the user is asked about, or told the app to make again, because it showed no id
        // may show the id after all. Then it has arrived: the question is over, and nothing is
        // made again. That holds for this kind of doubt only. Where a change to the copy is in
        // doubt, an id says that the server has the copy, not that it has the change, so only the
        // user's answer ends that question. A copy in doubt that is gone from the calendar leaves
        // nothing to ask about. One that is to be made again and is gone is still made again, by
        // the next sync. A question that is open never ends on the word of a neighbouring copy.
        for key in Set(copiesInDoubt.keys).union(remakesApproved.keys).sorted() {
            switch pairs[key].flatMap(standing) {
            case .onServer?:
                guard (copiesInDoubt[key] ?? remakesApproved[key]) == .noId else { break }
                copiesInDoubt.removeValue(forKey: key)
                remakesApproved.removeValue(forKey: key)
                // One that still waits for a round is counted when that is settled below.
                if unconfirmedCopies[key] == nil { result.confirmed += 1 } else { result.noted = true }
            case .missing?:
                if copiesInDoubt.removeValue(forKey: key) != nil { result.noted = true }
            default:
                break
            }
        }
        for (key, time) in unconfirmedCopies.sorted(by: { $0.key < $1.key }) {
            let pair = pairs[key]
            let found = pair.flatMap(standing)
            let isNew = unconfirmedCreates.contains(key)
            let kind: ExchangeWatch.Kind = isNew ? .newCopy : .changedCopy
            // Gone from the calendar: there is nothing left to confirm. Whether the user deleted it
            // is for the next sync to deal with, which asks before it does anything. It is not
            // counted as arrived, and it is no reason to ask whether it arrived.
            if found == .missing {
                forgetUnconfirmedCopy(key)
                result.noted = true
                continue
            }
            // The clock of a copy without the server's id runs while the account is seen at work,
            // and starts over after a look that found the account out of reach.
            if found == .notYet {
                if reached, waitingSince[key] == nil {
                    waitingSince[key] = now
                    result.noted = true
                } else if !reached, waitingSince[key] != nil {
                    waitingSince[key] = nil
                    result.noted = true
                }
            }
            // A new copy that waits while the account is out of reach may be one written just as
            // it dropped out. From here on only its own id or the user can settle it, and it is
            // no witness for others; see `ownProofOnly`.
            if !reached, isNew, found != .onServer, ownProofOnly.insert(key).inserted { result.noted = true }
            switch ExchangeWatch.delivery(of: kind, written: time, standing: found, accounts: accounts, reached: reached,
                                          waitingSince: waitingSince[key], now: now, doubtAfter: doubtAfter) {
            case .sent:
                // Seen with its own id, soon after it was written and with the account in reach:
                // the account was sending at that time, which may spare the question about a copy
                // written just before; see `NeighbourRule`.
                if isNew, found == .onServer, reached, !ownProofOnly.contains(key), let side = pair?.copySide,
                   rule.isWitness(written: time, seenAt: now) {
                    let witness = ArrivalWitness(side: side, written: time, instant: writtenAt(key, second: time).timeIntervalSince1970)
                    if !witnesses.contains(witness) { witnesses.append(witness) }
                }
                forgetUnconfirmedCopy(key)
                result.confirmed += 1
            case .doubtful:
                // Either a copy the app created shows no id from the server after all that time,
                // which does not say the copy is missing there. Or the app changed the copy and
                // the change is not confirmed: the account failed just then, or the copy shows no
                // id, and an id that shows up later would not speak for the change. In both cases
                // the app does not make the copy again by itself: the user is asked. One the user
                // has answered already is not asked about a second time.
                let doubt: CopyDoubt = kind == .newCopy && found == .notYet ? .noId : .change
                let spared = doubt == .noId && !ownProofOnly.contains(key)
                    && (pair?.copySide).map { rule.speaks(for: writtenAt(key, second: time), witnesses: witnessesBefore[$0] ?? []) } ?? false
                forgetUnconfirmedCopy(key)
                // The record is gone from here on, whatever follows, and that has to be saved.
                result.noted = true
                if let approved = remakesApproved[key] {
                    // The user's word stands. Like a question, it must not be called off by the id
                    // once a change is in doubt too.
                    if approved == .noId, doubt == .change { remakesApproved[key] = .change }
                } else if let asked = copiesInDoubt[key] {
                    // A question that would end by itself must not, once a change is in doubt too.
                    if asked == .noId, doubt == .change { copiesInDoubt[key] = .change }
                } else if spared {
                    // A copy written after it, within a minute, was seen with the server's id, so the
                    // account was sending when this one waited to be sent. It is not asked about.
                    result.spokenForKeys.append(key)
                } else {
                    copiesInDoubt[key] = doubt
                    result.inDoubt += 1
                }
            case .open:
                break
            }
        }
        var open: [UnconfirmedWrite] = []
        for write in unconfirmedWrites {
            switch ExchangeWatch.delivery(of: .other, written: write.time, standing: nil, accounts: accounts, reached: reached,
                                          waitingSince: nil, now: now, doubtAfter: doubtAfter) {
            case .sent: result.confirmed += 1
            case .doubtful: result.doubtfulWrites.append(write.action)
            case .open: open.append(write)
            }
        }
        unconfirmedWrites = open
        if dropSettledProofMarks() { result.noted = true }
        if dropOldWitnesses(at: now, rule: rule) { result.noted = true }
        return result
    }

    /// When this pair's witnesses were written, by side, those still of use at `now`.
    public func witnessTimes(at now: Date, rule: NeighbourRule) -> [Side: [Date]] {
        var result: [Side: [Date]] = [:]
        for witness in witnesses where rule.keeps(witness.written, at: now) { result[witness.side, default: []].append(witness.writtenAt) }
        return result
    }

    /// Drops the witnesses that are of no use any more. Returns whether any went.
    @discardableResult
    public mutating func dropOldWitnesses(at now: Date, rule: NeighbourRule) -> Bool {
        guard !witnesses.isEmpty else { return false }
        let before = witnesses.count
        witnesses = witnesses.filter { rule.keeps($0.written, at: now) }
        return witnesses.count != before
    }

    /// How the new copies that wait without the server's id stand, for a report.
    public struct WaitingWithoutId: Equatable, Sendable {
        /// New copies that wait and show no id from the server.
        public var waiting = 0
        /// Of them, those with a witness: a copy written after them, within a minute, that was seen
        /// with the id. They are not asked about when their time is up with the account in reach.
        public var withWitness = 0
        /// Of them, those that only their own id or the user's answer settles; see `ownProofOnly`.
        public var ownProofOnly = 0
        /// New copies the user is asked about because they show no id.
        public var asked = 0

        public init(waiting: Int = 0, withWitness: Int = 0, ownProofOnly: Int = 0, asked: Int = 0) {
            self.waiting = waiting
            self.withWitness = withWitness
            self.ownProofOnly = ownProofOnly
            self.asked = asked
        }
    }

    /// Counts the new copies on `sides` that show no id from the server. Reads only, and decides
    /// nothing: `settleUnconfirmed` does that, by the same conditions.
    public func waitingWithoutId(standing: (Mapping) -> CopyStanding?, on sides: Set<Side>, now: Date, rule: NeighbourRule,
                                 otherWitnesses: [Side: [Date]] = [:]) -> WaitingWithoutId {
        var result = WaitingWithoutId()
        let known = witnessTimes(at: now, rule: rule).merging(otherWitnesses) { $0 + $1 }
        for pair in mappings where sides.contains(pair.copySide) && standing(pair) == .notYet {
            let key = pair.originKey
            if let written = unconfirmedCopies[key], unconfirmedCreates.contains(key) {
                result.waiting += 1
                if ownProofOnly.contains(key) {
                    result.ownProofOnly += 1
                } else if rule.speaks(for: writtenAt(key, second: written), witnesses: known[pair.copySide] ?? []) {
                    result.withWitness += 1
                }
            } else if copiesInDoubt[key] == .noId {
                result.asked += 1
            }
        }
        return result
    }

    /// The earliest write that still waits for its confirmation.
    public var earliestUnconfirmedWrite: Date? {
        (Array(unconfirmedCopies.values) + unconfirmedWrites.map(\.time)).min()
    }

    /// Drops mappings whose origin start lies further in the past than `before`, and with them
    /// what else is recorded about events that old.
    public mutating func prune(before: Date) {
        mappings.removeAll { $0.originStart < before }
        pendingDeletions.removeAll { $0.time.startInstant < before }
        keptCopies = keptCopies.filter { $0.value >= before }
        keptLinks = keptLinks.filter { $0.value >= before }
        remakesUnwritten = remakesUnwritten.filter { $0.value >= before }
        dropRecordsOfForgottenPairs()
    }
}

public enum SyncStateStoreError: Error, LocalizedError {
    case corrupt(URL, Error)

    public var errorDescription: String? {
        switch self {
        case .corrupt(let url, let err): return "State file \(url.path) is unreadable: \(err.localizedDescription)"
        }
    }
}

/// Loads and atomically saves `SyncState`.
public final class SyncStateStore: @unchecked Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() throws -> SyncState {
        guard FileManager.default.fileExists(atPath: url.path) else { return SyncState() }
        let data = try Data(contentsOf: url)
        do {
            return try JSONDecoder.sync.decode(SyncState.self, from: data)
        } catch {
            // Keep the broken file for inspection and start fresh rather than crashing forever.
            let backup = url.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: url, to: backup)
            throw SyncStateStoreError.corrupt(backup, error)
        }
    }

    public func save(_ state: SyncState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder.sync.encode(state)
        try data.write(to: url, options: [.atomic])
    }
}

public extension JSONEncoder {
    static var sync: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

public extension JSONDecoder {
    static var sync: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
