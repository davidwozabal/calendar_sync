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

/// What to do when the user deletes a copy that this app created.
public enum CopyDeletionPolicy: String, Codable, Sendable, CaseIterable {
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

    public init() {}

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
