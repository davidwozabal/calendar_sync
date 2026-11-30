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
    /// Copies made again because the earlier ones did not reach their server.
    public var remade: Int = 0
    /// New copies not made yet, because the first ones of this sync have not reached their server.
    public var deferred: Int = 0
    /// True if the sync was not started at all, for the reason in `fatalError`. Nothing was read
    /// or written, and nothing failed.
    public var held: Bool = false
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
        remade += other.remade
        deferred += other.deferred
        awaitingCheck += other.awaitingCheck
        checksAdded += other.checksAdded
        issues += other.issues
        fatalError = fatalError ?? other.fatalError
        actions += other.actions
        parts.append("\(label): \(other.changeSummary)")
    }

    public var succeeded: Bool { fatalError == nil && issues.isEmpty }
    public var changes: Int { created + updated + deleted + backPropagated + orphansDeleted + remade }

    /// What happened, without the totals: "3 created, 1 updated", or "no changes".
    public var changeSummary: String {
        var items: [String] = []
        if created > 0 { items.append("\(created) created") }
        if remade > 0 { items.append("\(remade) made again") }
        if updated > 0 { items.append("\(updated) updated") }
        if backPropagated > 0 { items.append("\(backPropagated) edits written back") }
        if deleted > 0 { items.append("\(deleted) deleted") }
        if orphansAdopted > 0 { items.append("\(orphansAdopted) re-linked") }
        if orphansDeleted > 0 { items.append("\(orphansDeleted) orphans removed") }
        if conflicts > 0 { items.append("\(conflicts) conflicts") }
        if alreadyOnBoth > 0 { items.append("\(alreadyOnBoth) already on both calendars") }
        if skipped > 0 { items.append("\(skipped) skipped") }
        if deferred > 0 { items.append("\(deferred) waiting for Exchange") }
        if awaitingCheck > 0 { items.append("\(awaitingCheck) waiting for your check") }
        if !issues.isEmpty { items.append("\(issues.count) errors") }
        return items.isEmpty ? "no changes" : items.joined(separator: ", ")
    }

    public var summaryLine: String {
        if let f = fatalError { return held ? f : "Failed: \(f)" }
        return (dryRun ? "Dry run: " : "") + changeSummary + " (\(listedA) + \(listedB) events scanned)"
    }

    /// An action line with its event title replaced by a short code, for a report that may be shown
    /// to others. The same title always gives the same code, so two lines about one event can be
    /// told from lines about another without showing what the event is.
    public static func withoutTitle(_ action: String) -> String {
        // Every line names one event, in quotes. A title may hold quotes itself, so everything
        // from the first quote to the last one goes.
        guard let first = action.firstIndex(of: "\""), let last = action.lastIndex(of: "\""), first < last else { return action }
        let title = String(action[action.index(after: first)..<last])
        return action[..<first] + "#" + Fingerprint.sha256(title).prefix(6) + action[action.index(after: last)...]
    }
}
