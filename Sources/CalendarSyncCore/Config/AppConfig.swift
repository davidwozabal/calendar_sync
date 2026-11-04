import Foundation

/// Where the app keeps its files.
public struct AppPaths: Sendable {
    public var supportDirectory: URL

    public init(supportDirectory: URL) {
        self.supportDirectory = supportDirectory
    }

    public static let `default` = AppPaths(
        supportDirectory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CalendarSync", isDirectory: true)
    )

    public var configURL: URL { supportDirectory.appendingPathComponent("config.json") }
    public var stateURL: URL { supportDirectory.appendingPathComponent("state.json") }
    public var logURL: URL { supportDirectory.appendingPathComponent("calendarsync.log") }
}

public struct MicrosoftConfig: Codable, Equatable, Sendable {
    /// Application (client) ID of the user's Entra app registration.
    public var clientId: String = ""
    /// "common", "organizations", "consumers" or a tenant id / domain.
    public var tenant: String = "common"
    /// nil = the mailbox's default calendar.
    public var calendarId: String? = nil
    public var calendarName: String? = nil
    public var accountEmail: String? = nil

    public init() {}
}

public struct GoogleConfig: Codable, Equatable, Sendable {
    public var clientId: String = ""
    public var clientSecret: String = ""
    public var calendarId: String = "primary"
    public var calendarName: String? = nil
    public var accountEmail: String? = nil

    public init() {}
}

/// Everything the user configures. Stored as JSON next to the sync state.
public struct AppConfig: Codable, Equatable, Sendable {
    public var microsoft = MicrosoftConfig()
    public var google = GoogleConfig()
    public var sync = SyncOptions()
    public var intervalMinutes: Int = 10
    /// Periodic syncing on/off (the menu bar "Pause" switch).
    public var autoSync: Bool = true
    public var logLevel: LogLevel = .info

    public init() {}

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
