import Foundation

/// How a copy's title is derived from its origin.
public enum TitleMode: Hashable, Codable, Sendable {
    /// Same title as the origin.
    case verbatim
    /// A constant title such as "Busy" (hides the real subject).
    case fixed(String)
    /// Origin title with a prefix, e.g. "[Work] ".
    case prefix(String)
}

public enum ReminderMode: Hashable, Codable, Sendable {
    case none
    case asOrigin
    case fixed(minutes: Int)
}

/// What to do when an original is deleted and its copy is still there.
public enum OriginDeletionPolicy: String, Codable, Sendable, CaseIterable {
    /// Leave the copy where it is and put the decision to the user; see `PendingDeletion`.
    case ask
    /// Delete the copy.
    case deleteCopy
}

/// What to do when the user deletes a copy that this app created.
public enum CopyDeletionPolicy: String, Codable, Sendable, CaseIterable {
    /// Leave the original where it is and put the decision to the user; see `PendingDeletion`.
    /// A meeting with other people is never deleted, so for one there is nothing to ask: it stays
    /// and is no longer synced.
    case ask
    /// Treat the copy as a mirror and create it again (safe default).
    case recreateCopy
    /// Propagate the deletion to the origin calendar.
    case deleteOrigin
    /// Forget the pair; the origin is left alone and no longer synced.
    case ignoreOrigin
}

/// What to do when both the origin and its copy were edited since the last sync.
public enum ConflictPolicy: String, Codable, Sendable, CaseIterable {
    case latestWins
    case originWins
    case copyWins
}

/// Settings for one direction of the sync (origin calendar -> copy calendar).
public struct DirectionOptions: Hashable, Codable, Sendable {
    public var enabled: Bool = true
    public var titleMode: TitleMode = .verbatim
    public var copyDescription: Bool = true
    public var copyLocation: Bool = true
    /// Append "Organizer: … / Attendees: …" to the copy's description.
    public var appendAttendees: Bool = false
    /// Append a link to the origin event to the copy's description.
    public var appendOriginLink: Bool = false
    /// Mark every copy as private on the destination calendar.
    public var markPrivate: Bool = false
    /// Copy the free/busy status; when false copies are always "busy".
    public var copyAvailability: Bool = true
    public var reminders: ReminderMode = .none
    /// Skip origin events marked private or confidential.
    public var skipPrivate: Bool = false
    /// Skip origin events that show as free.
    public var skipFree: Bool = false
    public var skipAllDay: Bool = false
    /// Skip meetings the user has declined.
    public var skipDeclined: Bool = true
    /// Skip meetings the user has not accepted yet (tentative / no response).
    public var skipTentative: Bool = false
    /// Regular expression; origin events whose title matches are not synced.
    public var ignoreTitlePattern: String? = nil
    /// Allow edits made on the copy to flow back to the origin (two-way).
    public var allowEditsOnCopy: Bool = true

    public init() {}

    /// The settings in one line, for a report. A fixed or prefixed title is named by its kind only,
    /// because the text itself is the user's.
    public var settingsLine: String {
        guard enabled else { return "off" }
        let title: String
        switch titleMode {
        case .verbatim: title = "same as original"
        case .fixed: title = "fixed text"
        case .prefix: title = "original with prefix"
        }
        func on(_ flag: Bool) -> String { flag ? "on" : "off" }
        var skips: [String] = []
        if skipPrivate { skips.append("private") }
        if skipFree { skips.append("free") }
        if skipAllDay { skips.append("all-day") }
        if skipDeclined { skips.append("declined") }
        if skipTentative { skips.append("tentative") }
        return "title \(title), description \(on(copyDescription)), location \(on(copyLocation)), edits back \(on(allowEditsOnCopy)), "
            + "skips \(skips.isEmpty ? "nothing" : skips.joined(separator: " + "))" + (ignoreTitlePattern == nil ? "" : ", title filter set")
    }
}

public struct SyncWindow: Hashable, Codable, Sendable {
    public var pastDays: Int = 7
    public var futureDays: Int = 60

    public init(pastDays: Int = 7, futureDays: Int = 60) {
        self.pastDays = pastDays
        self.futureDays = futureDays
    }

    /// Whole-day aligned interval around `now` in the given time zone.
    public func interval(now: Date, timeZone: TimeZone) -> DateInterval {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let startOfToday = cal.startOfDay(for: now)
        let start = cal.date(byAdding: .day, value: -pastDays, to: startOfToday)!
        let end = cal.date(byAdding: .day, value: futureDays + 1, to: startOfToday)!
        return DateInterval(start: start, end: end)
    }
}

public struct SyncOptions: Hashable, Codable, Sendable {
    public var window = SyncWindow()
    /// Settings for copies of A-events created on B.
    public var aToB = DirectionOptions()
    /// Settings for copies of B-events created on A.
    public var bToA = DirectionOptions()
    public var conflictPolicy: ConflictPolicy = .latestWins
    public var originDeletionPolicy: OriginDeletionPolicy = .deleteCopy
    public var copyDeletionPolicy: CopyDeletionPolicy = .recreateCopy
    /// Before deleting a copy because its origin vanished from the listing, fetch the
    /// origin by id to make sure it is really gone (and not just outside the window).
    public var verifyDeletions: Bool = true
    /// Delete copies that carry this app's tag but are unknown to the state database
    /// and whose origin no longer exists.
    public var cleanUpOrphans: Bool = true
    /// Log what would happen without touching either calendar.
    public var dryRun: Bool = false
    /// Safety valve: when at least `massDeletionMinimumCount` origins vanish in one run and
    /// they make up at least `massDeletionFraction` of the synced events, deletions are
    /// suspended until the user confirms by enabling `allowMassDeletion`.
    public var allowMassDeletion: Bool = false
    public var massDeletionMinimumCount: Int = 5
    public var massDeletionFraction: Double = 0.5
    /// Set for automatic runs: more new copies than this in one direction stops that direction until
    /// the user has looked. Normally only a few events appear between two runs, so a sudden wave
    /// points to a problem, such as another tool feeding events in. A manual sync has no limit.
    public var createLimit: Int? = nil
    /// Set for automatic runs: more edited copies than this in one direction stops writing them back
    /// until the user has looked. A person edits a few events at a time, so a wave of them points to a
    /// server or a time zone change rewriting the copies, which must not reach the originals.
    public var writeBackLimit: Int? = nil

    public init() {}

    /// Settings saved by an earlier version lack the newer keys. A missing key takes its default;
    /// failing instead would make the app fall back to an empty configuration.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        window = try c.decodeIfPresent(SyncWindow.self, forKey: .window) ?? window
        aToB = try c.decodeIfPresent(DirectionOptions.self, forKey: .aToB) ?? aToB
        bToA = try c.decodeIfPresent(DirectionOptions.self, forKey: .bToA) ?? bToA
        conflictPolicy = try c.decodeIfPresent(ConflictPolicy.self, forKey: .conflictPolicy) ?? conflictPolicy
        originDeletionPolicy = try c.decodeIfPresent(OriginDeletionPolicy.self, forKey: .originDeletionPolicy) ?? originDeletionPolicy
        copyDeletionPolicy = try c.decodeIfPresent(CopyDeletionPolicy.self, forKey: .copyDeletionPolicy) ?? copyDeletionPolicy
        verifyDeletions = try c.decodeIfPresent(Bool.self, forKey: .verifyDeletions) ?? verifyDeletions
        cleanUpOrphans = try c.decodeIfPresent(Bool.self, forKey: .cleanUpOrphans) ?? cleanUpOrphans
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? dryRun
        allowMassDeletion = try c.decodeIfPresent(Bool.self, forKey: .allowMassDeletion) ?? allowMassDeletion
        massDeletionMinimumCount = try c.decodeIfPresent(Int.self, forKey: .massDeletionMinimumCount) ?? massDeletionMinimumCount
        massDeletionFraction = try c.decodeIfPresent(Double.self, forKey: .massDeletionFraction) ?? massDeletionFraction
        createLimit = try c.decodeIfPresent(Int.self, forKey: .createLimit)
        writeBackLimit = try c.decodeIfPresent(Int.self, forKey: .writeBackLimit)
    }

    /// Defaults for a new installation: a real two-way sync. An edit on a copy goes back to the original,
    /// except that a meeting with other people is never changed, so nobody gets an email. Nothing is
    /// deleted without the user's say: when one event of a pair is deleted, the other one stays until
    /// they have decided. Work details are visible in the private calendar,
    /// while private events only block time in the work calendar, where colleagues may read. Such a
    /// copy shows nothing but its time, so its time is also all that can flow back from it.
    public static var recommended: SyncOptions {
        var o = SyncOptions()
        o.window = SyncWindow(pastDays: 1, futureDays: 60)
        o.originDeletionPolicy = .ask
        o.copyDeletionPolicy = .ask
        o.bToA.titleMode = .fixed("Busy")
        o.bToA.copyDescription = false
        o.bToA.copyLocation = false
        // An event that shows as free blocks no time, so a "Busy" block for it would only be clutter.
        o.bToA.skipFree = true
        return o
    }

    /// The options for a linked calendar's pair, in which the work calendar is side a and the linked
    /// calendar side b. Window, policies and safety settings are shared with the main pair.
    public func forLinkedCalendar(toWork: DirectionOptions, fromWork: DirectionOptions) -> SyncOptions {
        var o = self
        o.aToB = fromWork
        o.bToA = toWork
        return o
    }

    public func direction(originSide: Side) -> DirectionOptions {
        originSide == .a ? aToB : bToA
    }

    /// Hash of every option that influences copy contents. When it changes, all copies are refreshed.
    public var contentOptionsHash: String {
        var parts: [String] = []
        for d in [aToB, bToA] {
            parts.append("\(d.titleMode)|\(d.copyDescription)|\(d.copyLocation)|\(d.appendAttendees)|\(d.appendOriginLink)|\(d.markPrivate)|\(d.copyAvailability)|\(d.reminders)")
        }
        return Fingerprint.sha256(parts.joined(separator: "||"))
    }
}
