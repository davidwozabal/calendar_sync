import Foundation
import CryptoKit

/// A record of every sync, kept to be studied later. One JSON object per line goes into
/// `sync-journal.jsonl` next to the log. Unlike the log it holds no event titles, notes, places,
/// people, e-mail addresses or calendar names, so the file can be handed on as it is. An event goes
/// by its times and a short code, a calendar by its place in the pair, `work` or `other`, and a pair
/// by a code. Every other value is a number, a time, a yes or no, or a word of the app's own: the
/// entries below take nothing else.
///
/// A code is made with a secret that stays on this Mac, in `journal-key` next to the journal and
/// never in it. So the same event has the same code in every line, and nobody who has the journal
/// alone can find out which event or calendar a code stands for, not even by trying names.
///
/// Each line has `t`, the time in UTC to the millisecond, `s`, a code for the start of the app that
/// wrote it, and `type`:
/// - `start`: the app started, with its version and settings. `settings`: the settings changed.
///   `app`: the app quit, the Mac went to sleep or woke, or the app was opened again.
/// - `sync`: a sync, a preview or the removal of copies, with what it counted. `pair`: the same for
///   one pair of calendars in it.
/// - `skip`: a sync was asked for and did not run, and why.
/// - `action`: what a sync did to one event, or what a preview would do. It is written before the
///   calendar is written to; a `problem` line with the same event and `step` says that it failed.
/// - `look`: a look at whether macOS reaches Exchange, with what Apple Calendar notes about the
///   account, and what came of the writes that waited for the server.
/// - `copy`: a copy in an Exchange calendar stopped waiting for the server, or a question about it
///   ended, and how. These follow the `look` line of the look that settled them.
/// - `wait`: the create gate waited for a new copy to reach the server.
/// - `answer`: the user answered a question about a deletion or a copy, in the window or in a
///   notification, and what came of it.
/// - `notice`: what macOS allows for notifications, and what came of them.
/// - `problem`: something failed or a safety stop held something back, with where, and the system's
///   code for the error.
///
/// A quiet automatic sync takes about 1.5 KB, which at every ten minutes comes to about 220 KB a day:
/// the file reaches `maxBytes` in a little over a year. Then it is renamed to
/// `sync-journal-old.jsonl`, in place of an older one, and a new file starts. Writing never holds up
/// or fails a sync: a line that cannot be written is lost.
public final class SyncJournal: @unchecked Sendable {
    public static let fileName = "sync-journal.jsonl"
    public static let oldFileName = "sync-journal-old.jsonl"
    /// Where the secret for the codes is kept. It must never be handed on with the journal.
    public static let keyFileName = "journal-key"

    public let url: URL
    public var oldURL: URL { url.deletingLastPathComponent().appendingPathComponent(Self.oldFileName) }
    public let maxBytes: Int
    /// Tells the lines of one start of the app from those of another.
    public let session: String
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let key: JournalKey
    /// Whether the file has been checked for a last line without its end, as a crash may leave.
    private var endChecked = false
    /// The file may end in the middle of a line, so the next line has to start on a new one.
    private var brokenLine = false
    /// What has been noted once in this start of the app; see `firstTime`.
    private var noted = Set<String>()

    public init(directory: URL, maxBytes: Int = 100_000_000, session: String? = nil, clock: @escaping @Sendable () -> Date = { Date() }) {
        url = directory.appendingPathComponent(Self.fileName)
        self.maxBytes = maxBytes
        self.session = session ?? String(UUID().uuidString.lowercased().prefix(6))
        self.clock = clock
        key = JournalKey(Self.secret(in: directory))
        encoder = JSONEncoder()
        // The same order of keys in every line, so that lines can be compared by eye.
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(JournalTime.string(date))
        }
        encoder.userInfo[JournalKey.userInfoKey] = key
    }

    public func write<E: JournalEntry>(_ entry: E) {
        lock.lock()
        defer { lock.unlock() }
        guard var data = try? encoder.encode(JournalLine(time: clock(), session: session, entry: entry)) else { return }
        data.append(0x0A)
        let files = FileManager.default
        var size = ((try? files.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        if size > 0, size + data.count > maxBytes {
            // Takes the place of an older one in one step.
            if rename(url.path, oldURL.path) == 0 {
                size = 0
            } else if size > 2 * maxBytes {
                // It cannot be renamed, and it is not left to fill the disk.
                try? files.removeItem(at: url)
                size = 0
            }
        }
        if size == 0 {
            brokenLine = false
            endChecked = true
        } else if !endChecked {
            endChecked = true
            brokenLine = lastByte() != 0x0A
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            if brokenLine { data.insert(0x0A, at: 0) }
            do {
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: data)
                brokenLine = false
            } catch {
                // Part of the line may be in the file.
                brokenLine = true
            }
        } else {
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
            brokenLine = false
        }
    }

    /// The lines of the current file, oldest first.
    public func lines() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    /// The code this journal writes for an identifier; see `JournalCode`.
    public func code(_ identifier: String) -> String {
        key.code(identifier)
    }

    /// True the first time `mark` is given in this start of the app: for what is worth one line
    /// only, however often a sync finds it again.
    public func firstTime(_ mark: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if noted.count > 20_000 { noted.removeAll() }
        return noted.insert(mark).inserted
    }

    private func lastByte() -> UInt8? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > 0 else { return nil }
        try? handle.seek(toOffset: end - 1)
        return (try? handle.read(upToCount: 1))?.first
    }

    /// The secret on record in `directory`, or a new one, which is put on record. One that cannot
    /// be read or kept serves this start of the app only.
    private static func secret(in directory: URL) -> SymmetricKey {
        let file = directory.appendingPathComponent(keyFileName)
        let files = FileManager.default
        if files.fileExists(atPath: file.path) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return SymmetricKey(size: .bits256) }
            if let bytes = bytes(fromHex: text.trimmingCharacters(in: .whitespacesAndNewlines)), bytes.count == 32 {
                return SymmetricKey(data: bytes)
            }
        }
        let key = SymmetricKey(size: .bits256)
        let hex = key.withUnsafeBytes { Data($0) }.map { String(format: "%02x", $0) }.joined()
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        if (try? Data((hex + "\n").utf8).write(to: file, options: .atomic)) != nil {
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        return key
    }

    private static func bytes(fromHex hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}

/// What one line of the journal says. Its stored values must be numbers, times, yes or no, codes,
/// or words of the app's own, as enums or from a fixed list, never text of the user's.
public protocol JournalEntry: Encodable, Sendable {
    /// The line's `type`.
    static var type: String { get }
}

private struct JournalLine<E: JournalEntry>: Encodable {
    let time: Date
    let session: String
    let entry: E

    enum Keys: String, CodingKey { case t, s, type }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(time, forKey: .t)
        try c.encode(session, forKey: .s)
        try c.encode(E.type, forKey: .type)
        try entry.encode(to: encoder)
    }
}

public enum JournalTime {
    nonisolated(unsafe) private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()
    private static let lock = NSLock()

    public static func string(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return formatter.string(from: date)
    }
}

/// The secret of one journal, which turns identifiers into codes.
struct JournalKey: Sendable {
    static let userInfoKey = CodingUserInfoKey(rawValue: "calendarsync.journal.key")!
    let key: SymmetricKey

    init(_ key: SymmetricKey) { self.key = key }

    func code(_ identifier: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(identifier.utf8), using: key)
        return Data(mac).prefix(5).map { String(format: "%02x", $0) }.joined()
    }
}

/// A short code in place of an identifier. The journal makes it with its secret, so the same
/// identifier always gives the same code there, and the lines about one event or pair can be told
/// apart from the others without saying what it is. The identifier itself is never written.
public struct JournalCode: Encodable, Hashable, Sendable {
    let identifier: String

    public init(_ identifier: String) {
        self.identifier = identifier
    }

    public func encode(to encoder: Encoder) throws {
        // Without the secret there is no code, and the line is left out rather than written with less.
        guard let key = encoder.userInfo[JournalKey.userInfoKey] as? JournalKey else {
            throw EncodingError.invalidValue(self, EncodingError.Context(codingPath: encoder.codingPath, debugDescription: "no journal key"))
        }
        var c = encoder.singleValueContainer()
        try c.encode(key.code(identifier))
    }
}

/// A calendar by its place in the pair. The work calendar is side a of every pair.
public enum JournalSide: String, Encodable, Sendable {
    case work
    /// The main Google calendar, or a linked calendar.
    case other

    public init(_ side: Side) { self = side == .a ? .work : .other }
}

/// The error codes of a failure. Its message is left out: it may name an event. For the app's own
/// errors the domain names the case, and `code` is the HTTP status where there is one. Where an
/// error wraps another, the codes of that one are kept as well.
public struct JournalError: Encodable, Sendable, Equatable {
    public var domain: String
    public var code: Int
    public var underDomain: String?
    public var underCode: Int?

    public init(_ error: Error) {
        if let p = error as? ProviderError {
            code = 0
            switch p {
            case .notAuthenticated: domain = "ProviderError.notAuthenticated"
            case .http(let status, _):
                domain = "ProviderError.http"
                code = status
            case .rateLimited: domain = "ProviderError.rateLimited"
            case .notFound: domain = "ProviderError.notFound"
            case .invalidResponse: domain = "ProviderError.invalidResponse"
            case .network(let inner):
                domain = "ProviderError.network"
                let e = inner as NSError
                underDomain = e.domain
                underCode = e.code
            }
            return
        }
        let e = error as NSError
        domain = e.domain
        code = e.code
        if let inner = e.userInfo[NSUnderlyingErrorKey] as? NSError {
            underDomain = inner.domain
            underCode = inner.code
        }
    }
}

// MARK: - Settings and the app

public struct JournalSettings: Encodable, Sendable, Equatable {
    public struct Direction: Encodable, Sendable, Equatable {
        public var enabled: Bool
        /// `same`, `fixed` or `prefix`, without the text that goes with the last two.
        public var title: String
        public var notes: Bool
        public var location: Bool
        public var attendeesInNotes: Bool
        public var originLink: Bool
        public var markPrivate: Bool
        public var availability: Bool
        /// `none`, `asOrigin` or `fixed`.
        public var reminders: String
        public var skipPrivate: Bool
        public var skipFree: Bool
        public var skipAllDay: Bool
        public var skipDeclined: Bool
        public var skipTentative: Bool
        /// Whether a pattern leaves out events by their title. The pattern itself is not kept.
        public var ignoresTitles: Bool
        public var editsOnCopy: Bool

        public init(_ d: DirectionOptions) {
            enabled = d.enabled
            switch d.titleMode {
            case .verbatim: title = "same"
            case .fixed: title = "fixed"
            case .prefix: title = "prefix"
            }
            notes = d.copyDescription
            location = d.copyLocation
            attendeesInNotes = d.appendAttendees
            originLink = d.appendOriginLink
            markPrivate = d.markPrivate
            availability = d.copyAvailability
            switch d.reminders {
            case .none: reminders = "none"
            case .asOrigin: reminders = "asOrigin"
            case .fixed: reminders = "fixed"
            }
            skipPrivate = d.skipPrivate
            skipFree = d.skipFree
            skipAllDay = d.skipAllDay
            skipDeclined = d.skipDeclined
            skipTentative = d.skipTentative
            ignoresTitles = !(d.ignoreTitlePattern ?? "").isEmpty
            editsOnCopy = d.allowEditsOnCopy
        }
    }

    public struct Pair: Encodable, Sendable, Equatable {
        public var pair: JournalCode
        public var main: Bool
        public var readOnly: Bool
        /// Whether a sync has run for it, so that automatic syncs take it along.
        public var confirmed: Bool
        public var toWork: Direction
        public var fromWork: Direction
    }

    public var autoSync: Bool
    public var intervalMinutes: Int
    public var pastDays: Int
    public var futureDays: Int
    public var conflicts: ConflictPolicy
    public var originalDeleted: OriginDeletionPolicy
    public var copyDeleted: CopyDeletionPolicy
    public var verifyDeletions: Bool
    public var removeStrays: Bool
    public var massDeletion: Bool
    public var notifyDeletions: Bool
    public var checkExchange: Bool
    public var previewOnly: Bool
    public var logLevel: String
    public var pairs: [Pair]

    public init(_ c: AppConfig, mainPairId: String) {
        autoSync = c.autoSync
        intervalMinutes = c.intervalMinutes
        pastDays = c.sync.window.pastDays
        futureDays = c.sync.window.futureDays
        conflicts = c.sync.conflictPolicy
        originalDeleted = c.sync.originDeletionPolicy
        copyDeleted = c.sync.copyDeletionPolicy
        verifyDeletions = c.sync.verifyDeletions
        removeStrays = c.sync.cleanUpOrphans
        massDeletion = c.sync.allowMassDeletion
        notifyDeletions = c.notifyDeletions
        checkExchange = c.checkExchange
        previewOnly = c.sync.dryRun
        logLevel = c.logLevel.label
        pairs = [Pair(pair: JournalCode(mainPairId), main: true, readOnly: false, confirmed: c.setupConfirmed,
                      toWork: Direction(c.sync.bToA), fromWork: Direction(c.sync.aToB))]
            + c.linked.map { row in
                Pair(pair: JournalCode(row.id), main: false, readOnly: row.readOnly, confirmed: row.confirmed,
                     toWork: Direction(row.effectiveToWork), fromWork: Direction(row.effectiveFromWork))
            }
    }
}

public struct JournalStart: JournalEntry {
    public static let type = "start"
    public var version: String
    public var build: String
    public var commit: String?
    public var macOS: String
    public var settings: JournalSettings

    public init(version: String, build: String, commit: String?, macOS: String, settings: JournalSettings) {
        self.version = version
        self.build = build
        self.commit = commit
        self.macOS = macOS
        self.settings = settings
    }
}

public struct JournalSettingsChanged: JournalEntry {
    public static let type = "settings"
    public var settings: JournalSettings
}

/// What happened to the app itself. Gaps between syncs, and a start without a `quit` before it,
/// which is what a crash leaves, can be told apart by these.
public struct JournalApp: JournalEntry {
    public static let type = "app"
    public enum What: String, Encodable, Sendable {
        case quit, sleep, wake
        /// Opened again while it runs, which shows its window.
        case reopened
    }
    public var what: What

    public init(_ what: What) { self.what = what }
}

// MARK: - Syncs

public struct JournalCounts: Encodable, Sendable, Equatable {
    public var listedWork: Int
    public var listedOther: Int
    public var created: Int
    public var madeAgain: Int
    public var updated: Int
    public var writtenBack: Int
    public var deleted: Int
    public var conflicts: Int
    public var skipped: Int
    public var alreadyThere: Int
    public var unchanged: Int
    public var relinked: Int
    public var straysDeleted: Int
    public var heldBack: Int
    public var waitingForCheck: Int
    public var newChecks: Int
    public var issues: Int

    public init(_ r: SyncReport) {
        listedWork = r.listedA
        listedOther = r.listedB
        created = r.created
        madeAgain = r.remade
        updated = r.updated
        writtenBack = r.backPropagated
        deleted = r.deleted
        conflicts = r.conflicts
        skipped = r.skipped
        alreadyThere = r.alreadyOnBoth
        unchanged = r.unchanged
        relinked = r.orphansAdopted
        straysDeleted = r.orphansDeleted
        heldBack = r.deferred
        waitingForCheck = r.awaitingCheck
        newChecks = r.checksAdded
        issues = r.issues.count
    }
}

public struct JournalSync: JournalEntry {
    public static let type = "sync"
    public enum Trigger: String, Encodable, Sendable {
        case manual, automatic, preview
        /// Remove All Copies.
        case removal
        /// The copies of one linked calendar, removed as it is taken out of the sync.
        case unlink
    }
    public enum Outcome: String, Encodable, Sendable { case done, held, failed }
    public enum Why: String, Encodable, Sendable { case exchangeOut, exchangeUnclear, calendarsChanged, error }

    public var run: Int
    public var trigger: Trigger
    public var dryRun: Bool
    public var started: Date
    public var seconds: Double
    public var outcome: Outcome
    public var why: Why?
    public var error: JournalError?
    /// How many of the calendars it used are watched as Exchange calendars. With none, nothing
    /// waited for the server and no look was taken.
    public var watched: Int?
    public var counts: JournalCounts?

    public init(run: Int, trigger: Trigger, dryRun: Bool, started: Date, finished: Date, outcome: Outcome, why: Why? = nil,
                error: JournalError? = nil, watched: Int? = nil, counts: JournalCounts? = nil) {
        self.run = run
        self.trigger = trigger
        self.dryRun = dryRun
        self.started = started
        seconds = JournalSync.seconds(from: started, to: finished)
        self.outcome = outcome
        self.why = why
        self.error = error
        self.watched = watched
        self.counts = counts
    }

    static func seconds(from start: Date, to end: Date) -> Double {
        (end.timeIntervalSince(start) * 1000).rounded() / 1000
    }
}

public struct JournalPair: JournalEntry {
    public static let type = "pair"
    public var run: Int
    public var pair: JournalCode
    public var main: Bool
    public var failed: Bool
    public var why: JournalSync.Why?
    public var seconds: Double
    public var counts: JournalCounts
}

public struct JournalSkip: JournalEntry {
    public static let type = "skip"
    public enum Why: String, Encodable, Sendable {
        /// Another sync was running. A sync is run once it is over; a preview is dropped.
        case busy
        /// macOS does not let the app read the calendars, as after every install until it is allowed.
        case noCalendarAccess
        /// Something else of the setup is missing.
        case setupIncomplete
        /// Automatic syncs wait for the first sync to be started by hand.
        case waitingForFirstSync
    }
    public var trigger: JournalSync.Trigger
    public var why: Why

    public init(trigger: JournalSync.Trigger, why: Why) {
        self.trigger = trigger
        self.why = why
    }
}

/// What a sync did to one event, or what a preview would do.
public struct JournalAction: JournalEntry {
    public static let type = "action"
    public enum Kind: String, Encodable, Sendable {
        case create, makeAgain, update, writeBack, deleteCopy, deleteOriginal, deleteStray
        case askBeforeDeleting, stopSyncing, leaveAlone, relink
        /// The event got a new id in its calendar. For an original, `formerly` is its code before.
        case newId
        /// A copy deleted by Remove All Copies or as its linked calendar is taken out.
        case removeCopy
        /// A new copy not written yet, because earlier ones have not reached the server. Written
        /// once for each event in a start of the app; the counts of every sync say how many wait.
        case holdBack
        /// What an answer about a deletion came to.
        case deletedAsChosen, keptAsChosen, meetingStays, backAgain
    }

    public var run: Int?
    public var pair: JournalCode?
    public var kind: Kind
    /// The calendar written into, or the one the question is about.
    public var calendar: JournalSide
    /// The original's key in the pair, as a code.
    public var event: JournalCode?
    /// The code the event went by before, for `newId`.
    public var formerly: JournalCode?
    public var start: Date?
    public var end: Date?
    public var allDay: Bool?
    public var repeats: Bool?
    public var meeting: Bool?
    /// The fields written, by the names the app gives them. For `update`, those that differed.
    public var fields: [String]?
    /// Why, in the app's own words from `words`. Anything else is written as `other`.
    public var why: String?
    public var dryRun: Bool

    public init(_ kind: Kind, on side: Side, key: String?, time: EventTime?, repeats: Bool? = nil, meeting: Bool? = nil,
                fields: [String]? = nil, why: String? = nil, dryRun: Bool) {
        self.kind = kind
        calendar = JournalSide(side)
        event = key.map(JournalCode.init)
        start = time?.startInstant
        end = time?.endInstant
        allDay = time?.isAllDay
        self.repeats = repeats
        self.meeting = meeting
        self.fields = fields.map { $0.filter { CopyField(rawValue: $0) != nil }.sorted() }
        self.why = Self.word(why)
        self.dryRun = dryRun
    }

    /// The reasons as the engine words them, none of which names anything of the user's.
    public static let words: Set<String> = {
        let skips = ["cancelled", "declined", "not accepted", "private", "shows as free", "all-day", "title matches ignore pattern"]
        let alike = ["same time and title", "same time, similar title", "same start, similar title"]
        return Set(skips + skips.map { "origin now " + $0 } + alike + alike.map { $0 + ", in another calendar of that account" } + [
            "its copy would look the same as an event there", "looks like a copy of an event there",
            "new", "re-created", "re-created, original is a meeting", "origin changed", "conflict, origin wins",
            "conflict, copy wins", "re-linked and refreshed", "edited on copy", "reverting edit on copy",
            "reverting edit on copy, the original is a meeting",
            "origin deleted", "origin moved out of the sync window", "duplicate copy",
            "orphaned copy (origin no longer exists)", "its original was deleted", "its copy was deleted",
            "same as one of the copies", "you did not find the earlier one in Outlook",
        ])
    }()

    static func word(_ reason: String?) -> String? {
        guard let reason else { return nil }
        if words.contains(reason) { return reason }
        // These two go on with the name of a calendar or of fields.
        if reason.hasPrefix("edited on ") { return "edited on copy" }
        if reason.hasPrefix("reverting edit on copy") { return "reverting edit on copy" }
        return "other"
    }
}

extension PendingDeletion {
    /// The key the journal knows the event by: the original's in the pair, and for a copy that no
    /// pair knows, the copy's own.
    var journalKey: String { paired ? Mapping.key(originSide, originId) : Mapping.key(originSide.other, copyId) }
}

/// Where the lines of one engine go, and the run and pair they belong to.
public struct JournalContext: Sendable {
    public let journal: SyncJournal
    public let run: Int?
    public let pair: JournalCode
    let pairId: String

    public init(journal: SyncJournal, run: Int?, pairId: String) {
        self.journal = journal
        self.run = run
        self.pairId = pairId
        pair = JournalCode(pairId)
    }

    public func write(_ action: JournalAction) {
        var line = action
        line.run = run
        line.pair = pair
        journal.write(line)
    }

    public func write(_ problem: JournalProblem) {
        var line = problem
        line.run = run
        line.pair = pair
        journal.write(line)
    }

    /// See `SyncJournal.firstTime`; by pair.
    public func firstTime(_ mark: String) -> Bool {
        journal.firstTime(pairId + " " + mark)
    }
}

// MARK: - Exchange

public struct JournalLook: JournalEntry {
    public static let type = "look"
    public enum Purpose: String, Encodable, Sendable { case beforeSync, beforePreview, afterSync, followUp, beforeRemoval, beforeAnswer }
    public enum Reach: String, Encodable, Sendable { case reached, failed, unclear }

    /// What Apple Calendar notes about an account of the watched calendars.
    public struct Account: Encodable, Sendable, Equatable {
        public var offered: Bool
        public var error: Int
        public var lastStart: Date?
        public var lastEnd: Date?
        public var syncing: Bool

        public init(_ a: AccountStanding) {
            offered = a.offered
            error = a.error
            lastStart = a.lastStart
            lastEnd = a.lastEnd
            syncing = a.isSyncing
        }
    }

    public var run: Int?
    public var purpose: Purpose
    public var asked: Date
    public var seconds: Double
    public var reach: Reach
    public var calendars: Int
    public var accounts: [Account]
    /// Whether the look went through the writes that waited.
    public var settled: Bool
    /// Earlier writes now confirmed: new copies seen with the server's id, other writes by a round.
    public var confirmed: Int?
    /// New copies without the id that are not asked about, because a copy written after them was
    /// seen with it; see `NeighbourRule`.
    public var spared: Int?
    public var newQuestions: Int?
    public var doubtfulWrites: Int?
    /// New copies that still wait for the server after the look.
    public var stillWaiting: Int?
}

/// A copy in an Exchange calendar stopped waiting for the server, or a question about it ended.
public struct JournalCopy: JournalEntry {
    public static let type = "copy"
    public enum Outcome: String, Encodable, Sendable {
        /// A new copy showed the server's id.
        case idSeen
        /// A round of the account after the write came back fine. That is how a change to a copy is
        /// confirmed, and a new copy whose id was not looked up.
        case sent
        /// A new copy showed no id in its time, and a copy written after it, within a minute, did.
        case spared
        /// It showed no sign of the server in its time, and the user is asked about it.
        case asked
        /// The same, while a question or an answer about it stood already, which stays.
        case alreadyAsked
        /// It is no longer in the calendar.
        case gone
        /// A question about a copy without the id ended, because it showed the id after all.
        case questionEnded
        /// The user had said to make it again, and it showed the id before a sync did so. Nothing
        /// is made again.
        case remakeEnded
        /// The copy asked about is no longer in the calendar, so its question ended.
        case questionGone
        /// The event is over and has left the synced days: the question, or the answer to make the
        /// copy again, was dropped.
        case expired
    }

    public var run: Int?
    public var pair: JournalCode
    public var event: JournalCode
    public var start: Date?
    /// For a write: whether it made a new copy, rather than changing one.
    public var newCopy: Bool?
    /// What is or was in doubt, for a question: `noId` or `change`.
    public var doubt: CopyDoubt?
    /// For the end of a question: whether the user had said to make the copy again.
    public var remake: Bool?
    /// When the copy was written, to a fraction of a second where the records have it.
    public var written: Date?
    public var seen: Date
    public var seconds: Double?
    public var outcome: Outcome
    /// Whether it may only be settled by its own id or the user; see `SyncState.ownProofOnly`.
    public var marked: Bool
    public var reached: Bool
}

/// The create gate waited for one of the new copies so far to reach the server.
public struct JournalWait: JournalEntry {
    public static let type = "wait"
    public var run: Int?
    public var calendar: JournalCode
    public var copies: Int
    public var started: Date
    public var seconds: Double
    public var arrived: Bool
    /// Whether the account was seen failing meanwhile.
    public var outage: Bool
}

// MARK: - The user

public struct JournalAnswer: JournalEntry {
    public static let type = "answer"
    public enum Question: String, Encodable, Sendable { case deletion, copy }
    public enum Source: String, Encodable, Sendable { case window, notification }
    public enum Result: String, Encodable, Sendable {
        /// Carried out, or for a copy, noted for the next sync.
        case taken
        /// Not carried out, and the question stays: a sync was running, Exchange was out of reach,
        /// or the calendar or the records could not be written.
        case refused
        /// The question was not open any more.
        case notOpen
        /// The event changed after the notification was shown, so the answer given there was not
        /// carried out, and the window was opened instead.
        case changed
    }

    public var question: Question
    /// The answer as the app names it, or `takenBack`.
    public var answer: String
    public var from: Source
    public var result: Result
    /// The kind of question: which event was deleted, or what is in doubt about the copy.
    public var kind: String?
    public var pair: JournalCode?
    public var event: JournalCode?
    public var start: Date?
    public var repeats: Bool?
    /// When the deletion was found. A question about a copy is raised in a `copy` line.
    public var asked: Date?
    public var seconds: Double?

    public init(question: Question, answer: String, from: Source, result: Result) {
        self.question = question
        self.answer = answer
        self.from = from
        self.result = result
    }
}

public struct JournalNotice: JournalEntry {
    public static let type = "notice"
    public enum What: String, Encodable, Sendable {
        case allowance, handed, refused, withdrawn, test, askedMacOS
        /// The user clicked a notification or one of its buttons.
        case clicked
    }

    public var what: What
    /// What the notifications were about: `deletion`, `copy`, `exchange`, `failure`, `doubtful`,
    /// `test`, or `permission` for the app's request to show them at all.
    public var about: String?
    /// For a click: `open`, `delete`, `keep` or `dismiss`.
    public var action: String?
    public var count: Int?
    public var permission: String?
    public var style: String?
    public var inCenter: Bool?
    public var sound: Bool?
    /// For a test: whether it was in Notification Center two seconds after it was handed to macOS.
    public var listed: Bool?
    public var error: JournalError?

    public init(_ what: What, about: String? = nil, action: String? = nil, count: Int? = nil, allowance: NoticeAllowance? = nil,
                error: Error? = nil) {
        self.what = what
        let words: Set<String> = ["deletion", "copy", "exchange", "failure", "doubtful", "test", "permission"]
        self.about = about.map { words.contains($0) ? $0 : "other" }
        let actions: Set<String> = ["open", "delete", "keep", "dismiss"]
        self.action = action.map { actions.contains($0) ? $0 : "other" }
        self.count = count
        permission = allowance?.permission.rawValue
        style = allowance?.style.rawValue
        inCenter = allowance?.inCenter
        sound = allowance?.sound
        self.error = error.map(JournalError.init)
    }
}

public struct JournalProblem: JournalEntry {
    public static let type = "problem"
    public enum Place: String, Encodable, Sendable {
        /// Reading or writing an event, or listing a calendar; `step` says which.
        case calendar
        case saveState, saveConfig
        /// Safety stops: something was left alone because it was unusually much at once. `count`
        /// says how much, and `of` out of how many, or the limit. Stray copies and deleted originals
        /// are held back unless `SyncOptions.allowMassDeletion` is on, new copies and write-backs on
        /// automatic syncs only.
        case strayCopiesStop, deletedOriginalsStop, createLimit, writeBackLimit
        /// An answer was not carried out, because nothing is written while preview only is on.
        case previewOnly
    }
    public enum Step: String, Encodable, Sendable {
        case list, lookUp, create, makeAgain, update, writeBack, deleteCopy, deleteOriginal, deleteStray, removeCopy
        /// The marker of a copy was brought up to date, as its original got a new id.
        case newTag
        /// Carrying out the user's answer about a deletion.
        case answer
    }

    public var run: Int?
    public var pair: JournalCode?
    public var place: Place
    public var step: Step?
    public var calendar: JournalSide?
    public var event: JournalCode?
    public var start: Date?
    public var count: Int?
    public var of: Int?
    public var error: JournalError?

    public init(_ place: Place, side: Side? = nil, error: Error?, step: Step? = nil, key: String? = nil, start: Date? = nil,
                count: Int? = nil, of total: Int? = nil) {
        self.place = place
        self.step = step
        calendar = side.map(JournalSide.init)
        event = key.map(JournalCode.init)
        self.start = start
        self.count = count
        of = total
        self.error = error.map(JournalError.init)
    }
}
