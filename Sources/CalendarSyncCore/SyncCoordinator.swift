import Foundation
import Combine
import AppKit

/// Glue between configuration, accounts, the engine and a periodic scheduler.
/// Used by both the menu bar app and the CLI.
@MainActor
public final class SyncCoordinator: ObservableObject {
    public static let keychainService = "com.davidwozabal.CalendarSync"

    @Published public private(set) var config: AppConfig
    @Published public private(set) var isSyncing = false
    @Published public private(set) var lastReport: SyncReport?
    @Published public private(set) var lastError: String?
    @Published public private(set) var nextRunAt: Date?
    @Published public private(set) var microsoftSignedIn = false
    @Published public private(set) var googleSignedIn = false
    @Published public private(set) var stateSummary: (pairs: Int, lastSuccess: Date?) = (0, nil)
    /// Incremented for every log entry so views can refresh.
    @Published public private(set) var logTick: Int = 0

    public let paths: AppPaths
    public let logger: MemoryLogger
    public let configStore: ConfigStore
    public let stateStore: SyncStateStore
    public var openURL: @Sendable (URL) -> Void = { url in
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
    }

    private let tokenStorage: TokenStorage
    private var microsoftSession: OAuthSession?
    private var googleSession: OAuthSession?
    private var schedulerTask: Task<Void, Never>?
    private var runQueued = false

    public init(paths: AppPaths = .default, tokenStorage: TokenStorage? = nil) {
        self.paths = paths
        self.configStore = ConfigStore(url: paths.configURL)
        self.stateStore = SyncStateStore(url: paths.stateURL)
        let cfg = configStore.load()
        self.config = cfg
        self.logger = MemoryLogger(capacity: 3000, minimumLevel: cfg.logLevel, printToStderr: true, fileURL: paths.logURL)
        self.tokenStorage = tokenStorage ?? KeychainTokenStorage(service: Self.keychainService)
        rebuildSessions()
        logger.onEntry = { [weak self] _ in
            DispatchQueue.main.async { self?.logTick &+= 1 }
        }
        Task { await refreshSignInStatus() }
        refreshStateSummary()
    }

    // MARK: - Configuration

    public func updateConfig(_ change: (inout AppConfig) -> Void) {
        let old = config
        var new = config
        change(&new)
        guard new != old else { return }
        config = new
        do { try configStore.save(new) } catch { logger.error("Could not save configuration: \(error.localizedDescription)") }
        logger.minimumLevel = new.logLevel
        if new.microsoft.clientId != old.microsoft.clientId || new.microsoft.tenant != old.microsoft.tenant ||
            new.google.clientId != old.google.clientId || new.google.clientSecret != old.google.clientSecret {
            rebuildSessions()
            Task { await refreshSignInStatus() }
        }
        if new.intervalMinutes != old.intervalMinutes || new.autoSync != old.autoSync {
            restartSchedulerIfRunning()
        }
    }

    private func rebuildSessions() {
        if !config.microsoft.clientId.isEmpty {
            let cfg = OAuthEndpoints.microsoft(clientId: config.microsoft.clientId, tenant: config.microsoft.tenant.isEmpty ? "common" : config.microsoft.tenant)
            microsoftSession = OAuthSession(name: "microsoft", client: OAuthClient(config: cfg, http: HTTPClient(logger: logger)), storage: tokenStorage, logger: logger)
        } else {
            microsoftSession = nil
        }
        if !config.google.clientId.isEmpty {
            let cfg = OAuthEndpoints.google(clientId: config.google.clientId, clientSecret: config.google.clientSecret.isEmpty ? nil : config.google.clientSecret)
            googleSession = OAuthSession(name: "google", client: OAuthClient(config: cfg, http: HTTPClient(logger: logger)), storage: tokenStorage, logger: logger)
        } else {
            googleSession = nil
        }
    }

    public func refreshSignInStatus() async {
        microsoftSignedIn = await microsoftSession?.isSignedIn ?? false
        googleSignedIn = await googleSession?.isSignedIn ?? false
    }

    public func refreshStateSummary() {
        let s = (try? stateStore.load()) ?? SyncState()
        stateSummary = (s.mappings.count, s.lastSuccessfulSync)
    }

    public var isReadyToSync: Bool {
        microsoftSignedIn && googleSignedIn && !config.google.calendarId.isEmpty
    }

    public var setupProblems: [String] {
        var p: [String] = []
        if config.microsoft.clientId.isEmpty { p.append("Enter the Microsoft application (client) ID.") }
        else if !microsoftSignedIn { p.append("Sign in to Microsoft 365.") }
        if config.google.clientId.isEmpty { p.append("Enter the Google OAuth client ID.") }
        else if !googleSignedIn { p.append("Sign in to Google.") }
        if !config.sync.aToB.enabled && !config.sync.bToA.enabled { p.append("Enable at least one sync direction.") }
        return p
    }

    // MARK: - Accounts

    public func microsoftAccount() throws -> GraphAccount {
        guard let s = microsoftSession else { throw ProviderError.notAuthenticated("Microsoft client ID missing") }
        return GraphAccount(session: s, logger: logger)
    }

    public func googleAccount() throws -> GoogleAccount {
        guard let s = googleSession else { throw ProviderError.notAuthenticated("Google client ID missing") }
        return GoogleAccount(session: s, logger: logger)
    }

    public func signInMicrosoft() async throws -> AccountInfo {
        guard let s = microsoftSession else { throw ProviderError.notAuthenticated("Microsoft client ID missing") }
        try await s.signIn(openURL: openURL)
        microsoftSignedIn = true
        let info = try await GraphAccount(session: s, logger: logger).me()
        updateConfig { $0.microsoft.accountEmail = info.email }
        return info
    }

    public func signInGoogle() async throws -> AccountInfo {
        guard let s = googleSession else { throw ProviderError.notAuthenticated("Google client ID missing") }
        try await s.signIn(openURL: openURL)
        googleSignedIn = true
        let info = try await GoogleAccount(session: s, logger: logger).me()
        updateConfig { $0.google.accountEmail = info.email }
        return info
    }

    public func cancelSignIn() async {
        await microsoftSession?.cancelSignIn()
        await googleSession?.cancelSignIn()
    }

    public func signOut(_ side: Side) async {
        switch side {
        case .a:
            await microsoftSession?.signOut()
            microsoftSignedIn = false
            updateConfig { $0.microsoft.accountEmail = nil }
        case .b:
            await googleSession?.signOut()
            googleSignedIn = false
            updateConfig { $0.google.accountEmail = nil }
        }
    }

    // MARK: - Sync

    /// Runs one sync. Concurrent requests are coalesced: a request made while a sync is
    /// running triggers exactly one more run afterwards.
    @discardableResult
    public func syncNow(dryRun: Bool = false) async -> SyncReport? {
        if isSyncing {
            runQueued = true
            logger.debug("Sync requested while another run is active; queued")
            return nil
        }
        guard isReadyToSync else {
            lastError = setupProblems.first ?? "Not configured"
            return nil
        }
        isSyncing = true
        defer {
            isSyncing = false
            if runQueued {
                runQueued = false
                Task { await self.syncNow(dryRun: dryRun) }
            }
        }
        do {
            let providerA = try microsoftAccount().provider(calendarId: config.microsoft.calendarId, side: .a, displayName: "Microsoft 365" + (config.microsoft.calendarName.map { " (\($0))" } ?? ""))
            let providerB = try googleAccount().provider(calendarId: config.google.calendarId, side: .b, displayName: "Google" + (config.google.calendarName.map { " (\($0))" } ?? ""))
            let state: SyncState
            do {
                state = try stateStore.load()
            } catch {
                logger.error(error.localizedDescription)
                state = SyncState()
            }
            var options = config.sync
            options.dryRun = dryRun || config.sync.dryRun
            let store = stateStore
            let engine = SyncEngine(providerA: providerA, providerB: providerB, options: options, state: state,
                                    persist: { try store.save($0) }, logger: logger)
            let report = await engine.run()
            lastReport = report
            lastError = report.fatalError ?? report.issues.first.map { "\($0.subject): \($0.message)" }
            refreshStateSummary()
            return report
        } catch {
            let msg = (error as? ProviderError)?.errorDescription ?? error.localizedDescription
            logger.error("Sync could not start: \(msg)")
            lastError = msg
            return nil
        }
    }

    // MARK: - Scheduler

    public var schedulerRunning: Bool { schedulerTask != nil }

    public func startScheduler(initialDelay: TimeInterval = 5) {
        stopScheduler()
        guard config.autoSync else { return }
        let interval = config.interval
        logger.info("Scheduler started: every \(config.intervalMinutes) min")
        schedulerTask = Task { [weak self] in
            var delay = initialDelay
            while !Task.isCancelled {
                await MainActor.run { self?.nextRunAt = Date().addingTimeInterval(delay) }
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if Task.isCancelled { break }
                guard let self else { break }
                if self.isReadyToSync {
                    await self.syncNow()
                } else {
                    self.logger.debug("Scheduler: not configured yet; skipping")
                }
                delay = interval
            }
        }
    }

    public func stopScheduler() {
        schedulerTask?.cancel()
        schedulerTask = nil
        nextRunAt = nil
    }

    private func restartSchedulerIfRunning() {
        if schedulerTask != nil { startScheduler(initialDelay: config.interval) }
    }

    /// Forgets all pairings (copies stay where they are and will be re-linked by their tags).
    public func resetState() throws {
        if FileManager.default.fileExists(atPath: paths.stateURL.path) {
            try FileManager.default.removeItem(at: paths.stateURL)
        }
        refreshStateSummary()
        logger.info("Sync state reset")
    }
}
