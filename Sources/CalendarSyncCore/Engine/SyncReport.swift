import Foundation

public struct SyncIssue: Sendable, Hashable, Codable {
    public var side: Side?
    public var subject: String
    public var message: String

    public init(side: Side?, subject: String, message: String) {
        self.side = side
        self.subject = subject
        self.message = message
    }
}

/// Outcome of one engine run.
public struct SyncReport: Sendable, Codable {
    public var started: Date
    public var finished: Date?
    public var dryRun: Bool = false
    public var listedA: Int = 0
    public var listedB: Int = 0
    public var created: Int = 0
    public var updated: Int = 0
    public var deleted: Int = 0
    public var backPropagated: Int = 0
    public var conflicts: Int = 0
    public var skipped: Int = 0
    public var unchanged: Int = 0
    public var orphansAdopted: Int = 0
    public var orphansDeleted: Int = 0
    public var issues: [SyncIssue] = []
    public var fatalError: String? = nil
    /// Human-readable list of the actions taken (or, in dry runs, that would be taken).
    public var actions: [String] = []

    public init(started: Date) {
        self.started = started
    }

    public var succeeded: Bool { fatalError == nil && issues.isEmpty }
    public var changes: Int { created + updated + deleted + backPropagated + orphansDeleted }

    public var summaryLine: String {
        if let f = fatalError { return "Failed: \(f)" }
        var parts: [String] = []
        if created > 0 { parts.append("\(created) created") }
        if updated > 0 { parts.append("\(updated) updated") }
        if backPropagated > 0 { parts.append("\(backPropagated) edits written back") }
        if deleted > 0 { parts.append("\(deleted) deleted") }
        if orphansAdopted > 0 { parts.append("\(orphansAdopted) re-linked") }
        if orphansDeleted > 0 { parts.append("\(orphansDeleted) orphans removed") }
        if conflicts > 0 { parts.append("\(conflicts) conflicts") }
        if !issues.isEmpty { parts.append("\(issues.count) errors") }
        let body = parts.isEmpty ? "no changes" : parts.joined(separator: ", ")
        return (dryRun ? "Dry run: " : "") + body + " (\(listedA) + \(listedB) events scanned)"
    }
}
