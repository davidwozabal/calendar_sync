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

    /// Drops mappings whose origin start lies further in the past than `before`, and with them
    /// what else is recorded about events that old.
    public mutating func prune(before: Date) {
        mappings.removeAll { $0.originStart < before }
        pendingDeletions.removeAll { $0.time.startInstant < before }
        keptCopies = keptCopies.filter { $0.value >= before }
        keptLinks = keptLinks.filter { $0.value >= before }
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
