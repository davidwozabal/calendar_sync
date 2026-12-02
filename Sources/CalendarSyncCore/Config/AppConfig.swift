import Foundation

/// Where the app keeps its files.
public struct AppPaths: Sendable {
    public var supportDirectory: URL

    public init(supportDirectory: URL) {
        self.supportDirectory = supportDirectory
    }

    /// The folder in Application Support, or the one named by CALENDARSYNC_HOME, which makes it
    /// possible to try a new version on a copy of the files.
    public static let `default`: AppPaths = {
        if let folder = ProcessInfo.processInfo.environment["CALENDARSYNC_HOME"], !folder.isEmpty {
            return AppPaths(supportDirectory: URL(fileURLWithPath: folder, isDirectory: true))
        }
        return AppPaths(supportDirectory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CalendarSync", isDirectory: true))
    }()

    public var configURL: URL { supportDirectory.appendingPathComponent("config.json") }
    public var stateURL: URL { supportDirectory.appendingPathComponent("state.json") }
    /// The state of one linked calendar's pair.
    public func stateURL(forLinked id: String) -> URL { supportDirectory.appendingPathComponent("state-\(id).json") }
    public var logURL: URL { supportDirectory.appendingPathComponent("calendarsync.log") }
}

/// How the app reaches a calendar.
public enum ConnectionKind: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Through the accounts macOS already holds. Needs no developer registration.
    case appleCalendar
    /// Directly through the vendor's API, with an OAuth client you registered yourself.
    case directAPI

    public var id: String { rawValue }
}

public struct MicrosoftConfig: Codable, Equatable, Sendable {
    public var connection: ConnectionKind = .appleCalendar
    public var appleCalendarId: String? = nil
    public var appleCalendarName: String? = nil
    /// Application (client) ID of an Entra app registration, for the direct connection.
    public var clientId: String = ""
    /// "common", "organizations", "consumers" or a tenant id / domain.
    public var tenant: String = "common"
    /// nil = the mailbox's default calendar.
    public var calendarId: String? = nil
    public var calendarName: String? = nil
    public var accountEmail: String? = nil

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connection = try c.decodeIfPresent(ConnectionKind.self, forKey: .connection) ?? connection
        appleCalendarId = try c.decodeIfPresent(String.self, forKey: .appleCalendarId)
        appleCalendarName = try c.decodeIfPresent(String.self, forKey: .appleCalendarName)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId) ?? clientId
        tenant = try c.decodeIfPresent(String.self, forKey: .tenant) ?? tenant
        calendarId = try c.decodeIfPresent(String.self, forKey: .calendarId)
        calendarName = try c.decodeIfPresent(String.self, forKey: .calendarName)
        accountEmail = try c.decodeIfPresent(String.self, forKey: .accountEmail)
    }
}

public struct GoogleConfig: Codable, Equatable, Sendable {
    public var connection: ConnectionKind = .appleCalendar
    public var appleCalendarId: String? = nil
    public var appleCalendarName: String? = nil
    public var clientId: String = ""
    public var clientSecret: String = ""
    public var calendarId: String = "primary"
    public var calendarName: String? = nil
    public var accountEmail: String? = nil

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connection = try c.decodeIfPresent(ConnectionKind.self, forKey: .connection) ?? connection
        appleCalendarId = try c.decodeIfPresent(String.self, forKey: .appleCalendarId)
        appleCalendarName = try c.decodeIfPresent(String.self, forKey: .appleCalendarName)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId) ?? clientId
        clientSecret = try c.decodeIfPresent(String.self, forKey: .clientSecret) ?? clientSecret
        calendarId = try c.decodeIfPresent(String.self, forKey: .calendarId) ?? calendarId
        calendarName = try c.decodeIfPresent(String.self, forKey: .calendarName)
        accountEmail = try c.decodeIfPresent(String.self, forKey: .accountEmail)
    }
}

/// One more calendar that syncs with the work calendar, with a direction of its own. It is reached
/// through Apple Calendar, like the work calendar it is linked to.
public struct LinkedCalendar: Codable, Equatable, Sendable, Identifiable {
    /// Lowercase letters only. It marks this calendar's copies and names its state file, so it never
    /// changes: choosing another calendar means removing this entry and adding a new one.
    public var id: String
    public var appleCalendarId: String
    public var appleCalendarName: String
    /// The calendar cannot be written to, so it can only be copied into the work calendar.
    public var readOnly: Bool = false
    /// Copies of this calendar's events in the work calendar.
    public var toWork: DirectionOptions
    /// Copies of work events in this calendar.
    public var fromWork: DirectionOptions
    /// Its first sync writes many events, so it only ever starts from an explicit "Sync Now".
    public var confirmed: Bool = false

    public init(id: String, appleCalendarId: String, appleCalendarName: String, readOnly: Bool = false,
                toWork: DirectionOptions, fromWork: DirectionOptions) {
        self.id = id
        self.appleCalendarId = appleCalendarId
        self.appleCalendarName = appleCalendarName
        self.readOnly = readOnly
        self.toWork = toWork
        self.fromWork = fromWork
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        appleCalendarId = try c.decode(String.self, forKey: .appleCalendarId)
        appleCalendarName = try c.decodeIfPresent(String.self, forKey: .appleCalendarName) ?? "Calendar"
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
        toWork = try c.decodeIfPresent(DirectionOptions.self, forKey: .toWork) ?? DirectionOptions()
        var off = DirectionOptions()
        off.enabled = false
        fromWork = try c.decodeIfPresent(DirectionOptions.self, forKey: .fromWork) ?? off
        confirmed = try c.decodeIfPresent(Bool.self, forKey: .confirmed) ?? false
    }

    /// The settings that really apply: nothing can be written to a read-only calendar, neither
    /// copies of work events nor edits made on the copies of its own events.
    public var effectiveToWork: DirectionOptions {
        var d = toWork
        if readOnly { d.allowEditsOnCopy = false }
        return d
    }

    public var effectiveFromWork: DirectionOptions {
        var d = fromWork
        if readOnly { d.enabled = false }
        return d
    }

    public var isActive: Bool { effectiveToWork.enabled || effectiveFromWork.enabled }

    /// An id for a calendar called `name` that differs from all of `taken`.
    public static func makeId(for name: String, taken: Set<String>) -> String {
        var base = String(name.lowercased().unicodeScalars.filter { $0 >= "a" && $0 <= "z" }.map(Character.init).prefix(12))
        if base.isEmpty { base = "calendar" }
        var id = base
        // Not one of the words that begin the ids of the app's other notifications; see `NoticeId`.
        while taken.contains(id) || NoticeId.reservedPairIds.contains(id) { id += "x" }
        return id
    }
}

/// Everything the user configures. Stored as JSON next to the sync state.
public struct AppConfig: Codable, Equatable, Sendable {
    public static let currentSyncDefaultsVersion = 3

    public var microsoft = MicrosoftConfig()
    public var google = GoogleConfig()
    /// More calendars that sync with the work calendar, each with a direction of its own.
    public var linked: [LinkedCalendar] = []
    /// The main pair's options, and the window, policies and safety settings shared by all pairs.
    public var sync = SyncOptions.recommended
    /// Which generation of defaults `sync` was saved under; see `init(from:)`.
    public var syncDefaultsVersion: Int = AppConfig.currentSyncDefaultsVersion
    public var intervalMinutes: Int = 10
    /// Periodic syncing on/off (the menu bar "Pause" switch).
    public var autoSync: Bool = true
    public var logLevel: LogLevel = .info
    /// The first real sync writes many events, so it only ever starts from an explicit "Sync Now".
    public var setupConfirmed: Bool = false
    /// Show every deletion that waits for a decision as a notification of its own, with the two
    /// answers as its buttons. The questions stay in Settings either way.
    public var notifyDeletions: Bool = true
    /// Before writing into a calendar of an Exchange account, make sure macOS reaches Exchange; see
    /// `ExchangeReach`. The check rests on the wording of the system log, so it can be switched off
    /// should a macOS update change that wording.
    public var checkExchange: Bool = true

    public init() {}

    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        microsoft = try c.decodeIfPresent(MicrosoftConfig.self, forKey: .microsoft) ?? microsoft
        google = try c.decodeIfPresent(GoogleConfig.self, forKey: .google) ?? google
        linked = try c.decodeIfPresent([LinkedCalendar].self, forKey: .linked) ?? linked
        sync = try c.decodeIfPresent(SyncOptions.self, forKey: .sync) ?? sync
        let savedUnder = try c.decodeIfPresent(Int.self, forKey: .syncDefaultsVersion) ?? 1
        // Before version 2 an edit on a copy was undone by default. Two-way editing is the default now.
        if savedUnder < 2 {
            sync.aToB.allowEditsOnCopy = true
            sync.bToA.allowEditsOnCopy = true
        }
        // Before version 3 a deletion was carried over, or dropped, without a question. Since then
        // the user is asked first, until they choose otherwise.
        if savedUnder < 3 {
            sync.originDeletionPolicy = .ask
            sync.copyDeletionPolicy = .ask
        }
        intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? intervalMinutes
        autoSync = try c.decodeIfPresent(Bool.self, forKey: .autoSync) ?? autoSync
        logLevel = try c.decodeIfPresent(LogLevel.self, forKey: .logLevel) ?? logLevel
        setupConfirmed = try c.decodeIfPresent(Bool.self, forKey: .setupConfirmed) ?? setupConfirmed
        notifyDeletions = try c.decodeIfPresent(Bool.self, forKey: .notifyDeletions) ?? notifyDeletions
        checkExchange = try c.decodeIfPresent(Bool.self, forKey: .checkExchange) ?? checkExchange
    }

    public var interval: TimeInterval { TimeInterval(max(1, intervalMinutes) * 60) }
}

public final class ConfigStore: @unchecked Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> AppConfig {
        guard let data = try? Data(contentsOf: url) else { return AppConfig() }
        return (try? JSONDecoder.sync.decode(AppConfig.self, from: data)) ?? AppConfig()
    }

    public func save(_ config: AppConfig) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder.sync.encode(config).write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
