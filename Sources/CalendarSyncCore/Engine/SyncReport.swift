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
    /// Events left out because the other calendar already holds an identical one.
    public var alreadyOnBoth: Int = 0
    public var alreadyThereReasons: [String: Int] = [:]
    public var unchanged: Int = 0
    public var orphansAdopted: Int = 0
    public var orphansDeleted: Int = 0
    /// Deletions that wait for the user's decision after this run, and how many of them are new.
    public var awaitingCheck: Int = 0
    public var checksAdded: Int = 0
    public var issues: [SyncIssue] = []
    public var fatalError: String? = nil
    /// Human-readable list of the actions taken (or, in dry runs, that would be taken).
    public var actions: [String] = []
    /// One line per calendar when a sync covers several, for example "Family: 3 created".
    public var parts: [String] = []

    public init(started: Date) {
        self.started = started
    }

    /// Adds the outcome of another pair that ran in the same sync. The pairs share side a, so only
    /// the other pair's side b counts as more events scanned.
    public mutating func merge(_ other: SyncReport, label: String) {
        finished = other.finished ?? finished
        listedB += other.listedB
        created += other.created
        updated += other.updated
        deleted += other.deleted
        backPropagated += other.backPropagated
        conflicts += other.conflicts
        skipped += other.skipped
        alreadyOnBoth += other.alreadyOnBoth
        alreadyThereReasons.merge(other.alreadyThereReasons, uniquingKeysWith: +)
        unchanged += other.unchanged
        orphansAdopted += other.orphansAdopted
        orphansDeleted += other.orphansDeleted
        awaitingCheck += other.awaitingCheck
        checksAdded += other.checksAdded
        issues += other.issues
        fatalError = fatalError ?? other.fatalError
        actions += other.actions
        parts.append("\(label): \(other.changeSummary)")
    }

    public var succeeded: Bool { fatalError == nil && issues.isEmpty }
    public var changes: Int { created + updated + deleted + backPropagated + orphansDeleted }

    /// What happened, without the totals: "3 created, 1 updated", or "no changes".
    public var changeSummary: String {
        var items: [String] = []
        if created > 0 { items.append("\(created) created") }
        if updated > 0 { items.append("\(updated) updated") }
        if backPropagated > 0 { items.append("\(backPropagated) edits written back") }
        if deleted > 0 { items.append("\(deleted) deleted") }
        if orphansAdopted > 0 { items.append("\(orphansAdopted) re-linked") }
        if orphansDeleted > 0 { items.append("\(orphansDeleted) orphans removed") }
        if conflicts > 0 { items.append("\(conflicts) conflicts") }
        if alreadyOnBoth > 0 { items.append("\(alreadyOnBoth) already on both calendars") }
        if skipped > 0 { items.append("\(skipped) skipped") }
        if awaitingCheck > 0 { items.append("\(awaitingCheck) waiting for your check") }
        if !issues.isEmpty { items.append("\(issues.count) errors") }
        return items.isEmpty ? "no changes" : items.joined(separator: ", ")
    }

    public var summaryLine: String {
        if let f = fatalError { return "Failed: \(f)" }
        return (dryRun ? "Dry run: " : "") + changeSummary + " (\(listedA) + \(listedB) events scanned)"
    }
}
