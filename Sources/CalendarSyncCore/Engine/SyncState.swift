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

    public init(originSide: Side, originId: String, copyId: String, originFingerprint: String, copyFingerprint: String, originStart: Date, originTitle: String, lastSyncedAt: Date) {
        self.originSide = originSide
        self.originId = originId
        self.copyId = copyId
        self.originFingerprint = originFingerprint
        self.copyFingerprint = copyFingerprint
        self.originStart = originStart
        self.originTitle = originTitle
        self.lastSyncedAt = lastSyncedAt
    }

    public var copySide: Side { originSide.other }
    public var originKey: String { Mapping.key(originSide, originId) }
    public var copyKey: String { Mapping.key(copySide, copyId) }

    public static func key(_ side: Side, _ id: String) -> String { "\(side.rawValue):\(id)" }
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

    public init() {}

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

    /// Drops mappings whose origin start lies further in the past than `before`.
    public mutating func prune(before: Date) {
        mappings.removeAll { $0.originStart < before }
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
