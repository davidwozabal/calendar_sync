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

    public init(originSide: Side, originId: String, copyId: String, originFingerprint: String, copyFingerprint: String, originStart: Date, originTitle: String, lastSyncedAt: Date, driftWrites: Int? = nil) {
        self.originSide = originSide
        self.originId = originId
        self.copyId = copyId
        self.originFingerprint = originFingerprint
        self.copyFingerprint = copyFingerprint
        self.originStart = originStart
        self.originTitle = originTitle
        self.lastSyncedAt = lastSyncedAt
        self.driftWrites = driftWrites
    }

    public var copySide: Side { originSide.other }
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
    /// From then on the copy has a set time to arrive before it is made again. A look that finds
    /// the account out of reach clears it, so that the time starts over when the account is back.
    public var waitingSince: [String: Date] = [:]
    /// Copies to make again, by the key of their original. They did not reach the server, so they
    /// may exist on this Mac only.
    public var copiesToRemake: Set<String> = []
    /// Other writes into such a calendar that are not known to have reached the server yet.
    public var unconfirmedWrites: [UnconfirmedWrite] = []

    public init() {}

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
        copiesToRemake = try c.decodeIfPresent(Set<String>.self, forKey: .copiesToRemake) ?? copiesToRemake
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
        if copiesToRemake.remove(oldKey) != nil { copiesToRemake.insert(newKey) }
    }

    /// Drops what is recorded about copies whose pair no longer exists.
    public mutating func dropRecordsOfForgottenPairs() {
        guard !unconfirmedCopies.isEmpty || !copiesToRemake.isEmpty || !unconfirmedCreates.isEmpty || !waitingSince.isEmpty else { return }
        let keys = Set(mappings.map(\.originKey))
        unconfirmedCopies = unconfirmedCopies.filter { keys.contains($0.key) }
        copiesToRemake.formIntersection(keys)
        // The two that say more about an unconfirmed copy go with it.
        unconfirmedCreates = unconfirmedCreates.filter { unconfirmedCopies[$0] != nil }
        waitingSince = waitingSince.filter { unconfirmedCopies[$0.key] != nil }
    }

    /// Records that a copy was written into a watched calendar at `time`, by the key of its original.
    public mutating func noteUnconfirmedCopy(_ key: String, at time: Date, isNew: Bool) {
        unconfirmedCopies[key] = time
        if isNew {
            unconfirmedCreates.insert(key)
            waitingSince.removeValue(forKey: key)
        }
    }

    /// Drops the record of an unconfirmed copy: it has arrived, or it is given up.
    public mutating func forgetUnconfirmedCopy(_ key: String) {
        unconfirmedCopies.removeValue(forKey: key)
        unconfirmedCreates.remove(key)
        waitingSince.removeValue(forKey: key)
    }

    /// The copies on `side` that wait for their confirmation, by event id.
    public func unconfirmedCopyIds(on side: Side) -> [String] {
        mappings.filter { $0.copySide == side && unconfirmedCopies[$0.originKey] != nil }.map(\.copyId).sorted()
    }

    /// Of those, the ones the app created.
    public func waitingNewCopyIds(on side: Side) -> [String] {
        mappings.filter { $0.copySide == side && unconfirmedCopies[$0.originKey] != nil && unconfirmedCreates.contains($0.originKey) }.map(\.copyId).sorted()
    }

    /// What settling the unconfirmed writes came to.
    public struct Settlement: Equatable, Sendable {
        /// Writes now known to have been sent, copies and others.
        public var confirmed = 0
        /// Copies newly marked to be made again.
        public var toRemake = 0
        /// Other writes that may not have left this Mac, as the log worded them.
        public var doubtfulWrites: [String] = []
        /// Something else changed that is worth saving: the clock of a waiting copy was started or
        /// cleared, or the record of a copy that is gone was dropped.
        public var noted = false

        public init() {}

        public var changedSomething: Bool { confirmed > 0 || toRemake > 0 || !doubtfulWrites.isEmpty || noted }
    }

    /// Goes through the writes that wait for their confirmation; see `ExchangeWatch.delivery`.
    ///
    /// - Parameters:
    ///   - standing: how the copy of a pair stands with its server, or nil if that was not looked up.
    ///   - accounts: the accounts of the watched calendars, as they stand now.
    ///   - reached: whether those accounts reach their server now.
    public mutating func settleUnconfirmed(standing: (Mapping) -> CopyStanding?, accounts: [AccountStanding], reached: Bool,
                                           now: Date, doubtAfter: TimeInterval) -> Settlement {
        var result = Settlement()
        let pairs = Dictionary(mappings.map { ($0.originKey, $0) }, uniquingKeysWith: { first, _ in first })
        for (key, time) in unconfirmedCopies.sorted(by: { $0.key < $1.key }) {
            let found = pairs[key].flatMap(standing)
            let kind: ExchangeWatch.Kind = unconfirmedCreates.contains(key) ? .newCopy : .changedCopy
            // Gone from the calendar: there is nothing left to confirm. Whether the user deleted it
            // is for the next sync to deal with, which asks before it does anything. It is not
            // counted as arrived, and it is never a reason to make the copy again.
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
            switch ExchangeWatch.delivery(of: kind, written: time, standing: found, accounts: accounts, reached: reached,
                                          waitingSince: waitingSince[key], now: now, doubtAfter: doubtAfter) {
            case .sent:
                forgetUnconfirmedCopy(key)
                result.confirmed += 1
            case .doubtful:
                forgetUnconfirmedCopy(key)
                if copiesToRemake.insert(key).inserted { result.toRemake += 1 }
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
