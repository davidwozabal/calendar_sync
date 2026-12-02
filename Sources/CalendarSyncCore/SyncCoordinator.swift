import Foundation
import Combine
import AppKit

/// One deletion that waits for the user's decision, with the calendars it concerns.
public struct DeletionCheck: Identifiable, Hashable, Sendable {
    /// The pair it belongs to: `SyncCoordinator.mainPairId` or the id of a linked calendar.
    public var pairId: String
    public var entry: PendingDeletion
    /// The calendar that still holds its event, and the calendar the other event was deleted from,
    /// each as it reads in the middle of a sentence.
    public var remainingCalendar: String
    public var deletedCalendar: String

    public var id: String { "\(pairId)/\(entry.id)" }

    public init(pairId: String, entry: PendingDeletion, remainingCalendar: String, deletedCalendar: String) {
        self.pairId = pairId
        self.entry = entry
        self.remainingCalendar = remainingCalendar
        self.deletedCalendar = deletedCalendar
    }
}

/// Glue between configuration, accounts, the engine and a periodic scheduler.
/// Used by both the menu bar app and the CLI.
@MainActor
public final class SyncCoordinator: ObservableObject {
    public static let keychainService = "com.davidwozabal.CalendarSync"
    /// See `SyncOptions.createLimit`.
    public static let automaticCreateLimit = 30
    /// See `SyncOptions.writeBackLimit`.
    public static let automaticWriteBackLimit = 10
    /// Names the pair of the work calendar and the main Google calendar where pairs are listed by id.
    /// Every other pair goes by the id of its linked calendar.
    public nonisolated static let mainPairId = "main"
    /// What a decision or a removal answers while a sync is running.
    public nonisolated static let busyMessage = "A sync is running. Try again in a moment."

    @Published public private(set) var config: AppConfig
    @Published public private(set) var isSyncing = false
    @Published public private(set) var lastReport: SyncReport?
    @Published public private(set) var lastError: String?
    @Published public private(set) var nextRunAt: Date?
    @Published public private(set) var microsoftSignedIn = false
    @Published public private(set) var googleSignedIn = false
    @Published public private(set) var appleCalendarAccess: AppleCalendarAccess = EventKitStore.access
    @Published public private(set) var stateSummary: (pairs: Int, lastSuccess: Date?) = (0, nil)
    /// How many copies each pair holds, by pair id. A pair is listed while it has synced. Its
    /// calendars must then stay as they are until its copies have been removed.
    @Published public private(set) var pairsInUse: [String: Int] = [:]
    /// Deletions that wait for the user's decision, over all pairs, earliest event first.
    @Published public private(set) var deletionChecks: [DeletionCheck] = []
    /// The calendars Apple Calendar shows, and how many events each holds in the sync window.
    @Published public private(set) var appleCalendars: [CalendarInfo] = []
    @Published public private(set) var appleEventCounts: [String: Int] = [:]
    /// Incremented for every log entry so views can refresh.
    @Published public private(set) var logTick: Int = 0
    /// Whether macOS reaches Exchange, for the calendars of the sync that belong to an Exchange
    /// account. The app writes into those only while it does; see `ExchangeWatch`.
    @Published public private(set) var exchangeStatus: ExchangeStatus = .notWatched
    /// Copies in such a calendar that are not known to have reached the server yet, over all pairs.
    @Published public private(set) var unconfirmedCopies = 0
    /// Copies that still show no sign of the server after their time to arrive. The app cannot
    /// tell whether they are there, so it asks the user and does nothing meanwhile; see
    /// `SyncState.copiesInDoubt`. Earliest event first.
    @Published public private(set) var copyChecks: [CopyCheck] = []
    /// Copies the user did not find in Outlook and told the app to make again, over all pairs,
    /// until a sync has done so. The answer can be taken back meanwhile; see `withdraw`.
    @Published public private(set) var copyRemakes: [CopyCheck] = []
    public var copiesToRemake: Int { copyRemakes.count }
    /// Changes to the user's own events, and deletions, that may not have left this Mac because
    /// macOS lost its line to Exchange at that moment. They cannot be made again, so each one is
    /// named, as the log words it. Collected while the app runs.
    @Published public private(set) var doubtfulWrites: [String] = []
    /// Other writes into such a calendar that wait for their confirmation, over all pairs.
    public private(set) var unconfirmedWrites = 0

    public let paths: AppPaths
    public let logger: MemoryLogger
    public let configStore: ConfigStore
    public let stateStore: SyncStateStore
    /// The connection to Apple Calendar, shared by every calendar reached that way.
    public let eventStore = EventKitStore()
    public var openURL: @Sendable (URL) -> Void = { url in
        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
    }
    /// How the app looks at the Exchange accounts and at what it wrote into their calendars. Set in
    /// `init`; a test puts its own in.
    public var exchangeWatch: ExchangeWatch
    /// The calendars that belong to an Exchange account, in place of asking Apple Calendar. For tests.
    public var exchangeCalendarLookup: (@Sendable () async -> Set<String>)?
    /// Makes a calendar reached through Apple Calendar. A test puts simulated calendars in.
    public var appleProviderFactory: ((_ calendarId: String, _ side: Side, _ displayName: String) -> CalendarProvider)?
    /// After a sync that wrote into an Exchange calendar, the app waits this long before it looks
    /// whether the writes have arrived. macOS sends a new event within seconds, and notes the
    /// server's id on it when it next goes to its server.
    public var confirmationDelay: TimeInterval = 6
    /// While something still waits for its confirmation after that, the app looks again after each
    /// of these times. Every look asks macOS to go to its server, which is also when it notes the
    /// server's id on a copy that has arrived. Empty for no further looks.
    public var followUpDelays: [TimeInterval] = [20, 60, 180]
    /// True where the app was started only to report, as for a preview file. The app proper may
    /// be running beside it, and two processes must not write the same records. So such a start
    /// reads them and never writes them: its syncs are previews, and its looks settle nothing and
    /// note nothing; see `noteOutOfReach`. What it sees of the account is not kept either, so only
    /// the looks of the app proper count for `SyncState.ownProofOnly`.
    public var observesOnly = false
    /// The record of every sync for later study; see `SyncJournal`. The app sets it; nil keeps none.
    /// A start that only reports keeps none either; see `observesOnly`.
    public var journal: SyncJournal?
    /// The syncs of this start of the app, counted for the journal.
    private var journalRuns = 0
    /// The sync under way, for the journal's lines that belong to it.
    private var currentRun: Int?
    /// The settings as the journal last noted them.
    private var journalSettings: JournalSettings?

    private let tokenStorage: TokenStorage
    private var microsoftSession: OAuthSession?
    private var googleSession: OAuthSession?
    private var schedulerTask: Task<Void, Never>?
    private var followUpTask: Task<Void, Never>?
    /// Set while a sync asked for during a run is waiting; false if any such request was manual.
    private var queuedRunIsAutomatic: Bool?
    /// See `enterDemoMode`.
    private var isDemo = false
    /// The question for calendar access while it is on the screen; see `askForCalendarAccessIfNeeded`.
    private var accessQuestion: Task<Bool, Never>?

    public init(paths: AppPaths = .default, tokenStorage: TokenStorage? = nil) {
        self.paths = paths
        self.configStore = ConfigStore(url: paths.configURL)
        self.stateStore = SyncStateStore(url: paths.stateURL)
        let cfg = configStore.load()
        self.config = cfg
        self.logger = MemoryLogger(capacity: 3000, minimumLevel: cfg.logLevel, printToStderr: true, fileURL: paths.logURL)
        self.tokenStorage = tokenStorage ?? KeychainTokenStorage(service: Self.keychainService)
        let events = eventStore
        self.exchangeWatch = .live(store: events)
        rebuildSessions()
        logger.onEntry = { [weak self] _ in
            DispatchQueue.main.async { self?.logTick &+= 1 }
        }
        Task { await refreshSignInStatus() }
        refreshStateSummary()
    }

    // MARK: - Journal

    /// The journal, where one is kept now.
    private var activeJournal: SyncJournal? { observesOnly ? nil : journal }

    /// Notes the start of the app in the journal, with its version and settings.
    public func journalStart(version: String, build: String, commit: String?) {
        guard let journal = activeJournal else { return }
        let settings = JournalSettings(config, mainPairId: Self.mainPairId)
        journalSettings = settings
        journal.write(JournalStart(version: version, build: build, commit: commit,
                                   macOS: ProcessInfo.processInfo.operatingSystemVersionString, settings: settings))
    }

    /// Notes in the journal what macOS allows for notifications, or what came of them.
    public func journalNotice(_ notice: JournalNotice) {
        activeJournal?.write(notice)
    }

    /// Notes in the journal what happened to the app: it quit, the Mac slept or woke, or the app
    /// was opened again.
    public func journalApp(_ what: JournalApp.What) {
        activeJournal?.write(JournalApp(what))
    }

    /// Notes an answer given in a notification that was not carried out, because its question was
    /// no longer open or had changed since the notification was shown. The others are noted where
    /// they are carried out. Without `check`, the question is gone and so is what it was about.
    public func journalNotificationAnswer(_ check: DeletionCheck?, _ decision: DeletionDecision, result: JournalAnswer.Result) {
        guard let journal = activeJournal else { return }
        guard let check else {
            journal.write(JournalAnswer(question: .deletion, answer: decision.rawValue, from: .notification, result: result))
            return
        }
        journalAnswer(check, decision, from: .notification, result: result)
    }

    private func journalContext(pairId: String) -> JournalContext? {
        activeJournal.map { JournalContext(journal: $0, run: currentRun, pairId: pairId) }
    }

    private func journalPair(_ run: Int, pairId: String, _ part: SyncReport) {
        let why: JournalSync.Why? = part.fatalError.map { $0 == Self.calendarsChangedMessage ? .calendarsChanged : .error }
        activeJournal?.write(JournalPair(run: run, pair: JournalCode(pairId), main: pairId == Self.mainPairId,
                                         failed: part.fatalError != nil, why: why,
                                         seconds: JournalSync.seconds(from: part.started, to: part.finished ?? Date()), counts: JournalCounts(part)))
    }

    private nonisolated static func journalWhy(_ reach: ExchangeReach) -> JournalSync.Why {
        if case .unknown = reach { return .exchangeUnclear }
        return .exchangeOut
    }

    /// Why a sync cannot run yet, for the journal.
    private var notReadyWhy: JournalSkip.Why {
        usesAppleCalendar && appleCalendarAccess != .granted ? .noCalendarAccess : .setupIncomplete
    }

    /// The journal's lines about the copies of one pair that stopped waiting for the server at a
    /// look, and about the questions and answers about copies that ended there. `settled` is the
    /// pair's records after the look settled them and before the questions about events that are
    /// over were dropped, which gives `after`.
    private nonisolated static func copyLines(run: Int?, pairId: String, before: SyncState, settled: SyncState, after: SyncState,
                                              spared: [String], standing: [String: CopyStanding], now: Date, reached: Bool) -> [JournalCopy] {
        let pairs = Dictionary(before.mappings.map { ($0.originKey, $0) }, uniquingKeysWith: { first, _ in first })
        let sparedKeys = Set(spared)
        var lines: [JournalCopy] = []
        func line(_ key: String, _ outcome: JournalCopy.Outcome, written: Date? = nil, newCopy: Bool? = nil, doubt: CopyDoubt? = nil,
                  remake: Bool? = nil) {
            lines.append(JournalCopy(run: run, pair: JournalCode(pairId), event: JournalCode(key), start: pairs[key]?.originStart,
                                     newCopy: newCopy, doubt: doubt, remake: remake, written: written, seen: now,
                                     seconds: written.map { JournalSync.seconds(from: $0, to: now) }, outcome: outcome,
                                     marked: before.ownProofOnly.contains(key) || settled.ownProofOnly.contains(key), reached: reached))
        }
        // The writes that stopped waiting: new copies and changes to copies.
        for key in before.unconfirmedCopies.keys.sorted() where settled.unconfirmedCopies[key] == nil {
            let second = before.unconfirmedCopies[key]!
            let found = pairs[key].flatMap { standing[$0.copyId] }
            let isNew = before.unconfirmedCreates.contains(key)
            let written = before.writtenAt(key, second: second)
            let standingDoubt = settled.copiesInDoubt[key] ?? settled.remakesApproved[key]
            if sparedKeys.contains(key) {
                line(key, .spared, written: written, newCopy: isNew)
            } else if found == .missing {
                line(key, .gone, written: written, newCopy: isNew)
            } else if let doubt = settled.copiesInDoubt[key], before.copiesInDoubt[key] == nil {
                line(key, .asked, written: written, newCopy: isNew, doubt: doubt)
            } else if let doubt = standingDoubt {
                line(key, .alreadyAsked, written: written, newCopy: isNew, doubt: doubt, remake: settled.remakesApproved[key] != nil)
            } else if isNew, found == .onServer {
                line(key, .idSeen, written: written, newCopy: true)
            } else {
                line(key, .sent, written: written, newCopy: isNew)
            }
        }
        // Questions, and answers to make a copy again, that the look ended.
        for key in Set(before.copiesInDoubt.keys).union(before.remakesApproved.keys).sorted()
        where settled.copiesInDoubt[key] == nil && settled.remakesApproved[key] == nil {
            let remake = before.remakesApproved[key] != nil
            let doubt = before.copiesInDoubt[key] ?? before.remakesApproved[key]
            switch pairs[key].flatMap({ standing[$0.copyId] }) {
            case .onServer?: line(key, remake ? .remakeEnded : .questionEnded, doubt: doubt, remake: remake)
            case .missing?: line(key, .questionGone, doubt: doubt, remake: remake)
            default: break
            }
        }
        // Those dropped because the event is over.
        for key in Set(settled.copiesInDoubt.keys).union(settled.remakesApproved.keys).sorted()
        where after.copiesInDoubt[key] == nil && after.remakesApproved[key] == nil {
            let remake = settled.remakesApproved[key] != nil
            line(key, .expired, doubt: settled.copiesInDoubt[key] ?? settled.remakesApproved[key], remake: remake)
        }
        return lines
    }

    // MARK: - Configuration

    public func updateConfig(_ change: (inout AppConfig) -> Void) {
        let old = config
        var new = config
        change(&new)
        guard new != old else { return }
        config = new
        do {
            try configStore.save(new)
        } catch {
            logger.error("Could not save configuration: \(error.localizedDescription)")
            activeJournal?.write(JournalProblem(.saveConfig, error: error))
        }
        if let journal = activeJournal, journalSettings != nil {
            let settings = JournalSettings(new, mainPairId: Self.mainPairId)
            if settings != journalSettings {
                journalSettings = settings
                journal.write(JournalSettingsChanged(settings: settings))
            }
        }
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
        if !isDemo { appleCalendarAccess = EventKitStore.access }
    }

    /// Whether the app puts the question for calendar access by itself: only while macOS has not
    /// been asked for this build. After a refusal macOS does not ask again, and the Accounts tab
    /// points to its settings instead.
    public nonisolated static func asksForCalendarAccess(usesAppleCalendar: Bool, access: AppleCalendarAccess) -> Bool {
        usesAppleCalendar && access == .notDetermined
    }

    /// Puts the question for calendar access to macOS if this build has not been asked yet, and
    /// returns whether access is granted. macOS ties its permission to the exact program, so that
    /// is the case after every update, and nothing syncs until the answer is there. The app asks
    /// at its start and when it is opened again, without waiting for a button: its window may
    /// open on another tab, and its menu bar icon may be hidden. Two callers share one question.
    @discardableResult
    public func askForCalendarAccessIfNeeded() async -> Bool {
        guard !isDemo else { return appleCalendarAccess == .granted }
        if let asking = accessQuestion { return await asking.value }
        appleCalendarAccess = EventKitStore.access
        guard Self.asksForCalendarAccess(usesAppleCalendar: usesAppleCalendar, access: appleCalendarAccess) else {
            return appleCalendarAccess == .granted
        }
        logger.info("Asking macOS for access to the calendars")
        let asking = Task { @MainActor in await self.requestAppleCalendarAccess() }
        accessQuestion = asking
        let granted = await asking.value
        accessQuestion = nil
        logger.info(granted ? "macOS allows access to the calendars" : "macOS does not allow access to the calendars")
        return granted
    }

    /// Shows the system prompt the first time. Returns whether access is granted.
    @discardableResult
    public func requestAppleCalendarAccess() async -> Bool {
        // Made-up calendars need no access, and a layout check or a test must never raise the question.
        guard !isDemo else { return appleCalendarAccess == .granted }
        var granted = false
        do {
            granted = try await eventStore.requestAccess()
        } catch {
            logger.error("Apple Calendar access failed: \(error.localizedDescription)")
        }
        appleCalendarAccess = EventKitStore.access
        return granted
    }

    public func refreshStateSummary() {
        let main = (try? stateStore.load()) ?? SyncState()
        var inUse: [String: Int] = [:]
        var pairs = main.mappings.count
        var checks: [DeletionCheck] = []
        var doubts: [CopyCheck] = []
        var remakes: [CopyCheck] = []
        var unconfirmed = 0
        var otherWrites = 0
        // A question about an event that has left the synced days is over; see `SyncState.dropCopyDoubts`.
        let past = copyDoubtCutoff
        func collect(_ state: SyncState, pairId: String, otherCalendar: String) {
            unconfirmed += state.unconfirmedCopies.count
            otherWrites += state.unconfirmedWrites.count
            let names: [Side: String] = [.a: "the work calendar", .b: otherCalendar]
            let asked = state.copiesInDoubt.isEmpty && state.remakesApproved.isEmpty ? [] : state.mappings
            for m in asked where !m.originEnded(before: past) {
                guard let doubt = state.copiesInDoubt[m.originKey] ?? state.remakesApproved[m.originKey] else { continue }
                // The copy's title follows the settings of its direction, so Outlook may show another one.
                let mode = directionOptions(pairId: pairId, intoWork: m.copySide == .a).titleMode
                let check = CopyCheck(pairId: pairId, key: m.originKey, doubt: doubt, title: m.originTitle,
                                      copyTitle: Transform.title(forOriginTitled: m.originTitle, mode: mode),
                                      start: m.originStart, time: m.originTime, copyCalendar: names[m.copySide]!)
                if state.copiesInDoubt[m.originKey] != nil { doubts.append(check) } else { remakes.append(check) }
            }
            checks += state.pendingDeletions.map {
                DeletionCheck(pairId: pairId, entry: $0, remainingCalendar: names[$0.remainingSide]!, deletedCalendar: names[$0.remainingSide.other]!)
            }
        }
        if main.isInUse { inUse[Self.mainPairId] = main.mappings.count }
        collect(main, pairId: Self.mainPairId, otherCalendar: config.google.appleCalendarName ?? config.google.calendarName ?? "the Google calendar")
        for row in config.linked {
            let state = (try? stateStore(forLinked: row.id).load()) ?? SyncState()
            pairs += state.mappings.count
            if state.isInUse { inUse[row.id] = state.mappings.count }
            collect(state, pairId: row.id, otherCalendar: row.appleCalendarName)
        }
        stateSummary = (pairs, main.lastSuccessfulSync)
        pairsInUse = inUse
        checks.sort { ($0.entry.time.startInstant, $0.id) < ($1.entry.time.startInstant, $1.id) }
        if checks != deletionChecks { deletionChecks = checks }
        doubts.sort { ($0.start, $0.id) < ($1.start, $1.id) }
        if doubts != copyChecks { copyChecks = doubts }
        remakes.sort { ($0.start, $0.id) < ($1.start, $1.id) }
        if remakes != copyRemakes { copyRemakes = remakes }
        if unconfirmed != unconfirmedCopies { unconfirmedCopies = unconfirmed }
        unconfirmedWrites = otherWrites
    }

    /// Events that were over before this have left the synced days. Taken by the clock the engine
    /// uses for its window.
    private var copyDoubtCutoff: Date {
        config.sync.window.interval(now: Date(), timeZone: .current).start
    }

    public func stateStore(forLinked id: String) -> SyncStateStore {
        SyncStateStore(url: paths.stateURL(forLinked: id))
    }

    /// Loads the calendars Apple Calendar shows and their event counts, for the Calendars tab.
    /// Returns an error text if that failed.
    @discardableResult
    public func refreshAppleCalendars() async -> String? {
        guard !isDemo else { return nil }
        appleCalendarAccess = EventKitStore.access
        guard appleCalendarAccess == .granted else { return nil }
        do {
            let list = try await eventStore.calendars()
            let counts = try await eventStore.eventCounts(in: config.sync.window.interval(now: Date(), timeZone: .current))
            if list != appleCalendars { appleCalendars = list }
            if counts != appleEventCounts { appleEventCounts = counts }
            return nil
        } catch {
            return describe(error)
        }
    }

    /// Fills in made-up calendars and a made-up result, for drawing the Settings tabs in a layout
    /// check. The calendar list and the access status then stay as given here.
    public func enterDemoMode(calendars: [CalendarInfo], counts: [String: Int], report: SyncReport?, exchange: ExchangeStatus = .notWatched) {
        isDemo = true
        appleCalendars = calendars
        appleEventCounts = counts
        appleCalendarAccess = .granted
        lastReport = report
        exchangeStatus = exchange
        if report?.held == true { lastError = report?.fatalError }
    }

    public var isReadyToSync: Bool { setupProblems.isEmpty }

    public var usesAppleCalendar: Bool {
        config.microsoft.connection == .appleCalendar || config.google.connection == .appleCalendar
    }

    /// Linked calendars need the work calendar to come through Apple Calendar as well, because the
    /// markers that tell their copies apart are stored there.
    public var supportsLinkedCalendars: Bool { config.microsoft.connection == .appleCalendar }

    /// The linked calendars that take part in a sync.
    public var activeLinkedCalendars: [LinkedCalendar] {
        supportsLinkedCalendars ? config.linked.filter(\.isActive) : []
    }

    public var setupProblems: [String] {
        var p: [String] = []
        if usesAppleCalendar, appleCalendarAccess != .granted {
            p.append(appleCalendarAccess == .denied
                ? "Allow CalendarSync under System Settings, Privacy & Security, Calendars."
                : "Allow CalendarSync to access Apple Calendar.")
        }
        switch config.microsoft.connection {
        case .appleCalendar:
            if config.microsoft.appleCalendarId?.isEmpty != false { p.append("Choose the work calendar.") }
        case .directAPI:
            if config.microsoft.clientId.isEmpty { p.append("Enter the Microsoft application (client) ID.") }
            else if !microsoftSignedIn { p.append("Sign in to Microsoft 365.") }
        }
        switch config.google.connection {
        case .appleCalendar:
            if config.google.appleCalendarId?.isEmpty != false { p.append("Choose the Google calendar.") }
        case .directAPI:
            if config.google.clientId.isEmpty { p.append("Enter the Google OAuth client ID.") }
            else if !googleSignedIn { p.append("Sign in to Google.") }
        }
        if config.microsoft.connection == .appleCalendar, config.google.connection == .appleCalendar,
           let a = config.microsoft.appleCalendarId, a == config.google.appleCalendarId {
            p.append("Choose two different calendars.")
        }
        if !config.sync.aToB.enabled && !config.sync.bToA.enabled { p.append("Enable at least one sync direction.") }
        var used = Set<String>()
        if config.microsoft.connection == .appleCalendar, let id = config.microsoft.appleCalendarId { used.insert(id) }
        if config.google.connection == .appleCalendar, let id = config.google.appleCalendarId { used.insert(id) }
        for row in activeLinkedCalendars where !used.insert(row.appleCalendarId).inserted {
            p.append("\(row.appleCalendarName) is used twice on the Calendars tab.")
        }
        return p
    }

    private var workDisplayName: String {
        "Work calendar" + (config.microsoft.appleCalendarName.map { " (\($0))" } ?? "")
    }

    private func appleProvider(_ calendarId: String, side: Side, displayName: String) -> CalendarProvider {
        appleProviderFactory?(calendarId, side, displayName)
            ?? EventKitCalendarProvider(store: eventStore, calendarId: calendarId, side: side, displayName: displayName, logger: logger)
    }

    private func makeProviders() throws -> (a: CalendarProvider, b: CalendarProvider) {
        let a: CalendarProvider
        switch config.microsoft.connection {
        case .appleCalendar:
            a = appleProvider(config.microsoft.appleCalendarId ?? "", side: .a, displayName: workDisplayName)
        case .directAPI:
            a = try microsoftAccount().provider(calendarId: config.microsoft.calendarId, side: .a, displayName: "Microsoft 365" + (config.microsoft.calendarName.map { " (\($0))" } ?? ""))
        }
        let b: CalendarProvider
        switch config.google.connection {
        case .appleCalendar:
            b = appleProvider(config.google.appleCalendarId ?? "", side: .b,
                              displayName: "Google" + (config.google.appleCalendarName.map { " (\($0))" } ?? ""))
        case .directAPI:
            b = try googleAccount().provider(calendarId: config.google.calendarId, side: .b, displayName: "Google" + (config.google.calendarName.map { " (\($0))" } ?? ""))
        }
        return (a, b)
    }

    // MARK: - Calendar pairs

    // What a pair's state is tied to; see `SyncState.calendars`.
    private var workKey: String {
        config.microsoft.connection == .appleCalendar
            ? "apple:\(config.microsoft.appleCalendarId ?? "")"
            : "graph:\(config.microsoft.calendarId ?? "default")"
    }

    private var googleKey: String {
        config.google.connection == .appleCalendar
            ? "apple:\(config.google.appleCalendarId ?? "")"
            : "google:\(config.google.calendarId)"
    }

    private func calendarKeys(forPair id: String) -> [String]? {
        if id == Self.mainPairId { return [workKey, googleKey] }
        guard let row = config.linked.first(where: { $0.id == id }) else { return nil }
        return [workKey, "apple:\(row.appleCalendarId)"]
    }

    private func loadState(_ store: SyncStateStore) -> SyncState {
        do {
            return try store.load()
        } catch {
            logger.error(error.localizedDescription)
            return SyncState()
        }
    }

    /// Copies in the work calendar that belong to other pairs, going by their pair tables. A copy
    /// that lost its marker is still known this way, so no other pair takes it for one of the
    /// user's own events and copies it on.
    private func workCopies(ofPairsOtherThan pairId: String) -> Set<String> {
        var stores: [SyncStateStore] = pairId == Self.mainPairId ? [] : [stateStore]
        stores += config.linked.filter { $0.id != pairId }.map { stateStore(forLinked: $0.id) }
        var ids = Set<String>()
        for store in stores {
            let state = (try? store.load()) ?? SyncState()
            ids.formUnion(state.copyIds(on: .a))
        }
        return ids
    }

    /// The pair of the work calendar (side a) and one linked calendar (side b). It has its own state
    /// and its own marker, so that the pairs cannot mistake each other's copies.
    private func linkedEngine(_ row: LinkedCalendar, options: SyncOptions, state: SyncState, planned: [SyncEvent], watched: Set<String>,
                              gates: [String: CreateGate] = [:]) -> SyncEngine {
        let work = appleProvider(config.microsoft.appleCalendarId ?? "", side: .a, displayName: workDisplayName)
        let other = appleProvider(row.appleCalendarId, side: .b, displayName: row.appleCalendarName)
        let store = stateStore(forLinked: row.id)
        return SyncEngine(providerA: work, providerB: other,
                          options: options.forLinkedCalendar(toWork: row.effectiveToWork, fromWork: row.effectiveFromWork),
                          state: state, persist: { try store.save($0) }, logger: logger, namespace: row.id,
                          foreignIds: [.a: workCopies(ofPairsOtherThan: row.id)], extraForeign: [.a: planned],
                          watchedSides: watchedSides(other: row.appleCalendarId, in: watched),
                          createGates: sideGates(other: row.appleCalendarId, from: gates), clock: exchangeWatch.now)
    }

    // MARK: - Exchange accounts

    /// The calendars the sync uses that belong to an Exchange account. Empty while the check is
    /// switched off, and for calendars the app reaches directly instead of through Apple Calendar.
    public func watchedCalendarIds() async -> Set<String> {
        guard config.checkExchange else { return [] }
        let exchange: Set<String>
        if let exchangeCalendarLookup {
            exchange = await exchangeCalendarLookup()
        } else {
            guard !isDemo, EventKitStore.access == .granted, let found = try? await eventStore.exchangeCalendarIds() else { return [] }
            exchange = found
        }
        var used = Set(config.linked.map(\.appleCalendarId))
        if config.microsoft.connection == .appleCalendar, let id = config.microsoft.appleCalendarId { used.insert(id) }
        if config.google.connection == .appleCalendar, let id = config.google.appleCalendarId { used.insert(id) }
        return used.intersection(exchange)
    }

    /// The sides of a pair whose calendar is watched: the work calendar is side a, `other` side b.
    private func watchedSides(other: String?, in watched: Set<String>) -> Set<Side> {
        var sides = Set<Side>()
        if config.microsoft.connection == .appleCalendar, let id = config.microsoft.appleCalendarId, watched.contains(id) { sides.insert(.a) }
        if let other, watched.contains(other) { sides.insert(.b) }
        return sides
    }

    private var mainWatchedOther: String? {
        config.google.connection == .appleCalendar ? config.google.appleCalendarId : nil
    }

    /// The calendar of each side of a pair, for the sides that come through Apple Calendar: the work
    /// calendar is side a, `other` side b.
    private func calendarIds(other: String?) -> [Side: String] {
        var ids: [Side: String] = [:]
        if config.microsoft.connection == .appleCalendar, let id = config.microsoft.appleCalendarId { ids[.a] = id }
        if let other { ids[.b] = other }
        return ids
    }

    /// Every pair's saved state with the calendars of its two sides.
    private var pairStores: [(id: String, store: SyncStateStore, calendars: [Side: String])] {
        [(Self.mainPairId, stateStore, calendarIds(other: mainWatchedOther))]
            + config.linked.map { ($0.id, stateStore(forLinked: $0.id), calendarIds(other: $0.appleCalendarId)) }
    }

    /// The gates of a pair's sides, out of those made for the watched calendars.
    private func sideGates(other: String?, from gates: [String: CreateGate]) -> [Side: CreateGate] {
        var result: [Side: CreateGate] = [:]
        for (side, id) in calendarIds(other: other) { if let gate = gates[id] { result[side] = gate } }
        return result
    }

    /// One gate for each watched calendar; see `CreateGate`. It starts out knowing the new copies
    /// of earlier syncs that still wait for their confirmation, whichever pair made them, and the
    /// copies the user is asked about. So while two questions are open no new copy goes into that
    /// calendar: if the account does not send at all, no more than those two are left on this Mac.
    private func createGates(for watched: Set<String>) -> [String: CreateGate] {
        guard !watched.isEmpty else { return [:] }
        var waiting: [String: [String]] = [:]
        var asked: [String: [String]] = [:]
        for pair in pairStores where FileManager.default.fileExists(atPath: pair.store.url.path) {
            guard let state = try? pair.store.load(), !state.unconfirmedCreates.isEmpty || !state.copiesInDoubt.isEmpty else { continue }
            for (side, id) in pair.calendars where watched.contains(id) {
                waiting[id, default: []] += state.waitingNewCopyIds(on: side)
                asked[id, default: []] += state.copyIdsInDoubt(on: side)
            }
        }
        let watch = exchangeWatch
        let journal = activeJournal
        let run = currentRun
        var gates: [String: CreateGate] = [:]
        for id in watched {
            // The wait also watches the account; see `ExchangeWatch.waitForAny`.
            let outage = OutageFlag()
            gates[id] = CreateGate(waiting: waiting[id] ?? [], asked: asked[id] ?? [], outage: outage, confirm: { [weak self] ids in
                let started = watch.now()
                let arrived = await watch.waitForAny(of: ids, calendars: [id], outage: outage)
                journal?.write(JournalWait(run: run, calendar: JournalCode(id), copies: ids.count, started: started,
                                           seconds: JournalSync.seconds(from: started, to: watch.now()), arrived: arrived, outage: outage.isRaised))
                if outage.isRaised { await self?.noteOutageInWait() }
                return arrived
            })
        }
        return gates
    }

    /// What one look at the Exchange accounts came to.
    private struct ExchangeLook {
        /// The watched calendars. Empty if none is watched, and then nothing has to wait.
        var watched: Set<String> = []
        var reach: ExchangeReach = .reached(Date())
        /// Writes of earlier runs that may not have left this Mac and cannot be made again.
        var doubtfulWrites: [String] = []
        /// Copies newly put to the user, because they show no sign of the server.
        var inDoubt = 0
        /// Earlier writes now known to have arrived.
        var confirmed = 0
        /// Copies without the server's id that are not asked about, because a copy written after
        /// them, within a minute, was seen with it, as the log names them.
        var spokenFor: [String] = []
        /// New copies that still wait for the server after the look, over the pairs it settled.
        var stillWaiting = 0
        /// The journal's lines about the copies and questions it settled, to follow its own line.
        var copyLines: [JournalCopy] = []

        func hold(_ purpose: ExchangeGate.Purpose) -> String? {
            watched.isEmpty ? nil : ExchangeGate.holdMessage(for: reach, purpose: purpose)
        }
    }

    /// Looks whether macOS reaches Exchange, before anything is written into a calendar of an
    /// Exchange account. With `settling`, also brings the record of earlier writes up to date:
    /// those that have arrived are confirmed, and copies that show no sign of the server after
    /// their time are put to the user. Call only while `isSyncing` is set, so that no engine is
    /// writing the same records.
    private func lookAtExchange(settling: Bool, purpose: JournalLook.Purpose) async -> ExchangeLook {
        var result = ExchangeLook()
        result.watched = await watchedCalendarIds()
        guard !result.watched.isEmpty else {
            if exchangeStatus != .notWatched { exchangeStatus = .notWatched }
            return result
        }
        let started = exchangeWatch.now()
        let look = await exchangeWatch.look(calendars: result.watched)
        let lookSeconds = JournalSync.seconds(from: started, to: exchangeWatch.now())
        result.reach = look.reach
        let status = ExchangeStatus(look.reach, checkedAt: look.asked)
        if !status.isSameKind(as: exchangeStatus) {
            switch status {
            case .reached:
                if exchangeStatus.holdsWrites { logger.info("macOS reaches Exchange again") }
            case .unreachable:
                logger.warning("macOS cannot reach Exchange: the account is signed out, or there is no line to the server. Nothing is synced until it can.")
            case .unknown(let reason, _):
                logger.warning("Could not tell whether macOS reaches Exchange: \(reason). Nothing is synced until that is clear.")
            case .notWatched:
                break
            }
        }
        exchangeStatus = status
        if settling {
            await settle(with: look, into: &result)
        } else if !look.reach.isReached {
            noteOutOfReach()
        }
        if let journal = activeJournal {
            let reach: JournalLook.Reach
            switch look.reach {
            case .reached: reach = .reached
            case .failed: reach = .failed
            case .unknown: reach = .unclear
            }
            let settled = settling && !observesOnly
            journal.write(JournalLook(run: currentRun, purpose: purpose, asked: look.asked, seconds: lookSeconds, reach: reach,
                                      calendars: result.watched.count, accounts: look.accounts.map(JournalLook.Account.init),
                                      settled: settled, confirmed: settled ? result.confirmed : nil,
                                      spared: settled ? result.spokenFor.count : nil, newQuestions: settled ? result.inDoubt : nil,
                                      doubtfulWrites: settled ? result.doubtfulWrites.count : nil,
                                      stillWaiting: settled ? result.stillWaiting : nil))
            for line in result.copyLines { journal.write(line) }
        }
        return result
    }

    /// Whether this sync has noted that the account failed while it waited for a copy.
    private var outageInWaitNoted = false

    /// The account failed while the sync waited for a copy to arrive; see `ExchangeWatch.waitForAny`.
    /// Called when that wait is over, before another copy is written. Every pair's records are
    /// marked then, so that it holds should the app quit before the sync is over: those of the
    /// pairs that ran before, those of the pair that runs now, and those of the pairs still to
    /// come, which read their records when they start. The pair that runs now marks its own
    /// records in memory as well, so the file it saves next says the same. Marked again at every
    /// such wait, for the copies written since; the log says it once.
    private func noteOutageInWait() {
        if !outageInWaitNoted {
            outageInWaitNoted = true
            logger.warning(Self.outageInWaitMessage)
        }
        noteOutOfReach()
    }

    /// A look that settles nothing found the account out of reach. The copies that wait are marked
    /// all the same, as a settling look would mark them; see `SyncState.noteOutOfReach`. Not where
    /// the app was started only to report: the app proper may be running beside it, and two
    /// processes must not write the same records.
    private func noteOutOfReach() {
        guard !observesOnly else { return }
        for pair in pairStores where FileManager.default.fileExists(atPath: pair.store.url.path) {
            guard var state = try? pair.store.load(), state.noteOutOfReach() else { continue }
            do {
                try pair.store.save(state)
            } catch {
                logger.error("Could not save state: \(error.localizedDescription)")
                activeJournal?.write(JournalProblem(.saveState, error: error))
            }
        }
    }

    private func settle(with look: ExchangeWatch.Look, into result: inout ExchangeLook) async {
        // Only the app proper keeps the records; see `observesOnly`.
        guard !observesOnly else { return }
        forgetTimesIfClockWentBack(exchangeWatch.now())
        var open: [(id: String, store: SyncStateStore, calendars: [Side: String], state: SyncState)] = []
        var ids: [String] = []
        for pair in pairStores where FileManager.default.fileExists(atPath: pair.store.url.path) {
            guard let state = try? pair.store.load(), state.hasWritesToSettle else { continue }
            open.append((pair.id, pair.store, pair.calendars, state))
            // Also the copies the user is asked about or told the app to make again: one that
            // shows the server's id after all has arrived, and the matter is closed.
            for (side, id) in pair.calendars where result.watched.contains(id) {
                ids += state.unconfirmedCopyIds(on: side) + state.copyIdsInDoubt(on: side) + state.copyIdsToRemake(on: side)
            }
        }
        guard !open.isEmpty else { return }
        // How each waiting copy stands with the server, asked in one go.
        let standing = ids.isEmpty ? [:] : await exchangeWatch.copies(ids)
        let now = exchangeWatch.now()
        let past = copyDoubtCutoff
        let rule = exchangeWatch.neighbours
        // What earlier looks left as proof that the account was sending; see `NeighbourRule`.
        let seen = witnesses(at: now)
        for (pairId, store, calendars, loaded) in open {
            var state = loaded
            let askedBefore = Set(state.copiesInDoubt.keys)
            let outcome = state.settleUnconfirmed(standing: { standing[$0.copyId] }, accounts: look.accounts, reached: look.reach.isReached,
                                                  now: now, doubtAfter: exchangeWatch.doubtAfter, rule: rule,
                                                  otherWitnesses: Self.witnesses(seen, for: calendars, of: store, watched: result.watched))
            // After the settling, so that a question raised just now about an event that has left
            // the synced days does not stand for one sync, counted and never shown.
            let settled = state
            let dropped = state.dropCopyDoubts(before: past)
            result.stillWaiting += state.unconfirmedCreates.filter { state.unconfirmedCopies[$0] != nil }.count
            guard outcome.changedSomething || dropped else { continue }
            do {
                try store.save(state)
            } catch {
                logger.error("Could not save state: \(error.localizedDescription)")
                activeJournal?.write(JournalProblem(.saveState, error: error))
                continue
            }
            if activeJournal != nil {
                result.copyLines += Self.copyLines(run: currentRun, pairId: pairId, before: loaded, settled: settled, after: state,
                                                   spared: outcome.spokenForKeys, standing: standing, now: now, reached: look.reach.isReached)
            }
            result.confirmed += outcome.confirmed
            // Named one by one, so that the log can answer later for what was taken as arrived.
            for key in outcome.spokenForKeys {
                guard let pair = state.mappings.first(where: { $0.originKey == key }) else { continue }
                result.spokenFor.append("\"\(pair.originTitle)\", which starts \(ISO8601.string(pair.originStart))")
            }
            // Only the questions that stand after this look are spoken of.
            result.inDoubt += Set(state.copiesInDoubt.keys).subtracting(askedBefore).count
            result.doubtfulWrites += outcome.doubtfulWrites
        }
        if !result.doubtfulWrites.isEmpty { doubtfulWrites += result.doubtfulWrites }
        if result.confirmed > 0 { logger.info("\(result.confirmed) earlier writes into an Exchange calendar have reached the server") }
        if !result.spokenFor.isEmpty {
            // A warning, so that it stays in the log at every level but Error: it is the only
            // trace of a copy that was taken as arrived without its own proof.
            logger.warning(Self.neighbourMessage(result.spokenFor.count))
            for copy in result.spokenFor { logger.warning("\(Self.neighbourNote) \(copy)") }
        }
        if result.inDoubt > 0 {
            logger.warning(Self.doubtMessage(result.inDoubt))
        }
        for action in result.doubtfulWrites {
            logger.warning("May not have reached Exchange, because macOS lost its line to the server right after: \(action). Compare this event with Outlook.")
        }
    }

    /// The same findings as lines for a sync's report.
    private func issues(from look: ExchangeLook) -> [SyncIssue] {
        var issues = look.doubtfulWrites.map {
            SyncIssue(side: nil, subject: "Exchange", message: "may not have reached Exchange, because macOS lost its line to the server right after: \($0). Compare this event with Outlook.")
        }
        if look.inDoubt > 0 {
            issues.append(SyncIssue(side: nil, subject: "Exchange", message: Self.doubtMessage(look.inDoubt)))
        }
        return issues
    }

    /// A time on record lies after `now`: the clock has been set back. Then no time on record says
    /// what came first, in any pair, so every pair forgets its witnesses, and its new copies that
    /// wait are settled by their own id or the user only; see `SyncState.forgetTimesAfterClockChange`.
    private func forgetTimesIfClockWentBack(_ now: Date) {
        var states: [(store: SyncStateStore, state: SyncState)] = []
        for pair in pairStores where FileManager.default.fileExists(atPath: pair.store.url.path) {
            if let state = try? pair.store.load() { states.append((pair.store, state)) }
        }
        guard states.contains(where: { $0.state.isAhead(of: now) }) else { return }
        logger.warning(Self.clockMessage)
        for (store, loaded) in states {
            var state = loaded
            guard state.forgetTimesAfterClockChange(now: now) else { continue }
            do {
                try store.save(state)
            } catch {
                logger.error("Could not save state: \(error.localizedDescription)")
                activeJournal?.write(JournalProblem(.saveState, error: error))
            }
        }
    }

    /// What the log says when the clock was set back.
    public nonisolated static let clockMessage = "The clock is behind times the app has on record. A new copy that shows no id from Exchange is asked about after its time, whatever other copies show."

    /// What the log says when the account failed while a sync waited for a copy to arrive.
    public nonisolated static let outageInWaitMessage = "The Exchange account failed while the sync waited for a new copy to reach the server. A new copy that shows no id from Exchange is asked about after its time, whatever other copies show."

    /// The witnesses every pair keeps, by the calendar they were written into and the file of the
    /// pair that keeps them; see `NeighbourRule`. Read from the records as they are saved.
    private func witnesses(at now: Date) -> [String: [URL: [Date]]] {
        var result: [String: [URL: [Date]]] = [:]
        for pair in pairStores where FileManager.default.fileExists(atPath: pair.store.url.path) {
            guard let state = try? pair.store.load(), !state.witnesses.isEmpty else { continue }
            let times = state.witnessTimes(at: now, rule: exchangeWatch.neighbours)
            for (side, id) in pair.calendars { if let written = times[side] { result[id, default: [:]][pair.store.url] = written } }
        }
        return result
    }

    /// Out of those, the witnesses that other pairs keep for the watched calendars of this pair's
    /// sides. Whichever pair made a copy: the pairs write into the same work calendar through the
    /// same account. A copy in another calendar says nothing, and neither does one in a calendar
    /// that is not watched.
    private nonisolated static func witnesses(_ seen: [String: [URL: [Date]]], for calendars: [Side: String], of store: SyncStateStore,
                                              watched: Set<String>) -> [Side: [Date]] {
        var result: [Side: [Date]] = [:]
        for (side, id) in calendars where watched.contains(id) {
            let others = (seen[id] ?? [:]).filter { $0.key != store.url }.values.flatMap { $0 }
            if !others.isEmpty { result[side] = others }
        }
        return result
    }

    /// How the new copies without the server's id stand. Reads the records and the calendar and
    /// changes nothing. Nil if no calendar of the sync is watched.
    public func neighbourReport() async -> SyncState.WaitingWithoutId? {
        let watched = await watchedCalendarIds()
        guard !watched.isEmpty else { return nil }
        var open: [(store: SyncStateStore, calendars: [Side: String], state: SyncState)] = []
        var ids: [String] = []
        for pair in pairStores where FileManager.default.fileExists(atPath: pair.store.url.path) {
            guard let state = try? pair.store.load(), state.hasWritesToSettle else { continue }
            open.append((pair.store, pair.calendars, state))
            for (side, id) in pair.calendars where watched.contains(id) {
                ids += state.unconfirmedCopyIds(on: side) + state.copyIdsInDoubt(on: side)
            }
        }
        var result = SyncState.WaitingWithoutId()
        guard !ids.isEmpty else { return result }
        let standing = await exchangeWatch.copies(ids)
        let now = exchangeWatch.now()
        let seen = witnesses(at: now)
        for pair in open {
            let sides = Set(pair.calendars.filter { watched.contains($0.value) }.keys)
            let found = pair.state.waitingWithoutId(standing: { standing[$0.copyId] }, on: sides, now: now, rule: exchangeWatch.neighbours,
                                                    otherWitnesses: Self.witnesses(seen, for: pair.calendars, of: pair.store, watched: watched))
            result.waiting += found.waiting
            result.withWitness += found.withWitness
            result.ownProofOnly += found.ownProofOnly
            result.asked += found.asked
        }
        return result
    }

    /// What the log says when copies without the server's id are taken as arrived.
    public nonisolated static func neighbourMessage(_ count: Int) -> String {
        (count == 1 ? "1 new copy shows no id from Exchange. A copy written after it, within a minute, did arrive there, so it counts as arrived too."
                    : "\(count) new copies show no id from Exchange. For each, a copy written after it, within a minute, did arrive there, so they count as arrived too.")
            + " Nothing was written."
    }

    /// How the log begins the line that names one such copy.
    public nonisolated static let neighbourNote = "Counted as arrived without Exchange's id: the copy of"

    /// What the app says when copies show no sign of the server after their time.
    nonisolated static func doubtMessage(_ count: Int) -> String {
        (count == 1 ? "Exchange has not confirmed 1 copy. It may be there all the same, so nothing is done with it."
                    : "Exchange has not confirmed \(count) copies. They may be there all the same, so nothing is done with them.")
            + " Look at Outlook and answer under Settings, Sync."
    }

    /// Looks once more at what still waits for its confirmation, outside a sync. Asking macOS to go
    /// to its server is also when it notes the server's id on a copy that has arrived. Nothing
    /// else is read or written: copies
    /// that a sync held back are made by the next sync, which runs under the usual conditions.
    /// Returns whether anything still waits.
    @discardableResult
    public func lookAtWaitingWrites() async -> Bool {
        guard !isSyncing else { return true }
        guard unconfirmedCopies > 0 || unconfirmedWrites > 0 else { return false }
        isSyncing = true
        defer { finishRun() }
        _ = await lookAtExchange(settling: true, purpose: .followUp)
        refreshStateSummary()
        return unconfirmedCopies > 0 || unconfirmedWrites > 0
    }

    /// Starts the further looks after a sync that left something waiting.
    private func scheduleFollowUps() {
        followUpTask?.cancel()
        followUpTask = nil
        let delays = followUpDelays
        guard !delays.isEmpty, unconfirmedCopies > 0 || unconfirmedWrites > 0 else { return }
        followUpTask = Task { [weak self] in
            for delay in delays {
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                if await !self.lookAtWaitingWrites() { return }
            }
        }
    }

    private func existingAppleCalendarIds() async -> Set<String>? {
        guard EventKitStore.access == .granted, let list = try? await eventStore.calendars() else { return nil }
        if list != appleCalendars { appleCalendars = list }
        return Set(list.map(\.id))
    }

    /// An engine over the calendars a pair's state was made for, used to remove its copies. A
    /// calendar that no longer exists counts as empty, because its copies went with it.
    private func removalEngine(pairId: String, existing: Set<String>?) throws -> SyncEngine {
        guard let configured = calendarKeys(forPair: pairId) else { throw ProviderError.notFound }
        let store = pairId == Self.mainPairId ? stateStore : stateStore(forLinked: pairId)
        let state = (try? store.load()) ?? SyncState()
        let keys = state.calendars?.count == 2 ? state.calendars! : configured
        var providers: [CalendarProvider] = []
        for (index, side) in [Side.a, .b].enumerated() {
            let key = keys[index]
            if key.hasPrefix("apple:") {
                guard let existing else {
                    throw ProviderError.notAuthenticated("CalendarSync may not access Apple Calendar. Allow it under System Settings, Privacy & Security, Calendars.")
                }
                let id = String(key.dropFirst("apple:".count))
                let name = appleCalendars.first { $0.id == id }?.name ?? "a calendar that no longer exists"
                providers.append(existing.contains(id)
                    ? appleProvider(id, side: side, displayName: name)
                    : MissingCalendarProvider(side: side, displayName: name))
            } else if key == configured[index] {
                let direct = try makeProviders()
                providers.append(side == .a ? direct.a : direct.b)
            } else {
                providers.append(MissingCalendarProvider(side: side, displayName: "a calendar that is no longer set up"))
            }
        }
        let engine = SyncEngine(providerA: providers[0], providerB: providers[1], options: config.sync, state: state,
                                persist: { try store.save($0) }, logger: logger, namespace: pairId == Self.mainPairId ? nil : pairId)
        engine.journal = journalContext(pairId: pairId)
        return engine
    }

    /// Adds a calendar to sync with the work calendar. It starts out the careful way: its events are
    /// copied into the work calendar and nothing goes the other way. What its copies show starts out
    /// the same as for the main Google calendar.
    public func addLinkedCalendar(_ calendar: CalendarInfo) {
        guard !config.linked.contains(where: { $0.appleCalendarId == calendar.id }) else { return }
        var taken = Set(config.linked.map(\.id)).union([Self.mainPairId])
        var id = LinkedCalendar.makeId(for: calendar.name, taken: taken)
        // A state file left over from an earlier calendar must not be picked up by a new one.
        while FileManager.default.fileExists(atPath: paths.stateURL(forLinked: id).path) {
            taken.insert(id)
            id = LinkedCalendar.makeId(for: calendar.name, taken: taken)
        }
        var row = LinkedCalendar(id: id, appleCalendarId: calendar.id, appleCalendarName: calendar.name, readOnly: !calendar.canWrite,
                                 toWork: config.sync.bToA, fromWork: config.sync.aToB)
        row.toWork.enabled = true
        row.fromWork.enabled = false
        updateConfig { $0.linked.append(row) }
        refreshStateSummary()
    }

    /// Takes a linked calendar out of the sync. Its copies are deleted first: in the work calendar,
    /// and in the calendar itself if it also received work events. Returns an error text if that
    /// failed, in which case the calendar stays linked.
    public func removeLinkedCalendar(_ id: String) async -> String? {
        guard let row = config.linked.first(where: { $0.id == id }) else { return nil }
        guard !isSyncing else { return Self.busyMessage }
        isSyncing = true
        defer { isSyncing = false }
        let state = (try? stateStore(forLinked: id).load()) ?? SyncState()
        if state.isInUse {
            journalRuns += 1
            let run = journalRuns
            currentRun = run
            defer { currentRun = nil }
            let started = Date()
            func note(_ outcome: JournalSync.Outcome, why: JournalSync.Why? = nil, error: Error? = nil, watched: Int?, report: SyncReport? = nil) {
                activeJournal?.write(JournalSync(run: run, trigger: .unlink, dryRun: false, started: started, finished: Date(), outcome: outcome,
                                                 why: why, error: error.map(JournalError.init), watched: watched,
                                                 counts: report.map(JournalCounts.init)))
            }
            // Its copies in the work calendar are deleted, which macOS has to pass on as well.
            let exchange = await lookAtExchange(settling: false, purpose: .beforeRemoval)
            if let hold = exchange.hold(.change) {
                note(.held, why: Self.journalWhy(exchange.reach), watched: exchange.watched.count)
                return hold
            }
            do {
                let engine = try removalEngine(pairId: id, existing: await existingAppleCalendarIds())
                let window = SyncWindow(pastDays: 400, futureDays: 400).interval(now: Date(), timeZone: .current)
                let report = await engine.removeAllCopies(in: window)
                if let problem = report.fatalError ?? report.issues.first?.message {
                    note(.failed, why: .error, watched: exchange.watched.count, report: report)
                    refreshStateSummary()
                    return problem
                }
                note(.done, watched: exchange.watched.count, report: report)
                logger.info("Removed \(report.deleted) copies made for \(row.appleCalendarName)")
            } catch {
                note(.failed, why: .error, error: error, watched: exchange.watched.count)
                return describe(error)
            }
        }
        try? FileManager.default.removeItem(at: paths.stateURL(forLinked: id))
        updateConfig { $0.linked.removeAll { $0.id == id } }
        refreshStateSummary()
        return nil
    }

    /// The settings of one direction of one pair: copies going into the work calendar, or out of it.
    public func directionOptions(pairId: String, intoWork: Bool) -> DirectionOptions {
        if let row = config.linked.first(where: { $0.id == pairId }) { return intoWork ? row.toWork : row.fromWork }
        return intoWork ? config.sync.bToA : config.sync.aToB
    }

    public func updateDirectionOptions(pairId: String, intoWork: Bool, _ change: (inout DirectionOptions) -> Void) {
        updateConfig { cfg in
            if let i = cfg.linked.firstIndex(where: { $0.id == pairId }) {
                if intoWork { change(&cfg.linked[i].toWork) } else { change(&cfg.linked[i].fromWork) }
            } else if pairId == Self.mainPairId {
                if intoWork { change(&cfg.sync.bToA) } else { change(&cfg.sync.aToB) }
            }
        }
    }

    private func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: - Decisions on deletions

    /// Carries out the user's decision on one waiting deletion and nothing else: no other event is
    /// synced by this. Returns an error text if it failed, in which case the question stays.
    /// `from` says for the journal where the answer was given.
    public func decide(_ check: DeletionCheck, _ decision: DeletionDecision, from: JournalAnswer.Source = .window) async -> String? {
        await decide([check], decision, from: from)
    }

    /// The same decision for several waiting deletions.
    public func decide(_ checks: [DeletionCheck], _ decision: DeletionDecision, from: JournalAnswer.Source = .window) async -> String? {
        // A demo has no calendars behind it, unless a test put simulated ones in.
        guard !isDemo || appleProviderFactory != nil, !checks.isEmpty else { return nil }
        guard !isSyncing else {
            // A notification's answer waits for the sync and is tried again; see `DeletionNotifier`.
            if from == .window { for check in checks { journalAnswer(check, decision, from: from, result: .refused) } }
            return Self.busyMessage
        }
        isSyncing = true
        defer { finishRun() }
        // What an earlier sync left unconfirmed is settled by the next sync, whose report shows it.
        let exchange = await lookAtExchange(settling: false, purpose: .beforeAnswer)
        if let hold = exchange.hold(.change) {
            for check in checks { journalAnswer(check, decision, from: from, result: .refused) }
            return hold
        }
        var problem: String?
        // For the journal: how each answer came out, by the id of its question.
        var results: [String: JournalAnswer.Result] = [:]
        for (pairId, group) in Dictionary(grouping: checks, by: \.pairId).sorted(by: { $0.key < $1.key }) {
            do {
                let engine: SyncEngine
                if pairId == Self.mainPairId {
                    var state = loadState(stateStore)
                    guard state.bind(to: [workKey, googleKey]) else { problem = problem ?? Self.calendarsChangedMessage; continue }
                    let (providerA, providerB) = try makeProviders()
                    let store = stateStore
                    engine = SyncEngine(providerA: providerA, providerB: providerB, options: config.sync, state: state,
                                        persist: { try store.save($0) }, logger: logger,
                                        foreignIds: [.a: workCopies(ofPairsOtherThan: Self.mainPairId)],
                                        watchedSides: watchedSides(other: mainWatchedOther, in: exchange.watched), clock: exchangeWatch.now)
                } else {
                    guard let row = config.linked.first(where: { $0.id == pairId }) else { problem = problem ?? "That calendar is no longer set up."; continue }
                    var state = loadState(stateStore(forLinked: row.id))
                    guard state.bind(to: [workKey, "apple:\(row.appleCalendarId)"]) else { problem = problem ?? Self.calendarsChangedMessage; continue }
                    engine = linkedEngine(row, options: config.sync, state: state, planned: [], watched: exchange.watched)
                }
                engine.journal = journalContext(pairId: pairId)
                let waitingBefore = Set(engine.state.pendingDeletions.map(\.id))
                let report = await engine.resolve(Dictionary(uniqueKeysWithValues: group.map { ($0.entry.id, decision) }))
                problem = problem ?? report.issues.first?.message
                let waitingAfter = Set(engine.state.pendingDeletions.map(\.id))
                for check in group {
                    let id = check.entry.id
                    results[check.id] = !waitingBefore.contains(id) ? .notOpen : waitingAfter.contains(id) ? .refused : .taken
                }
            } catch {
                problem = problem ?? describe(error)
            }
        }
        refreshStateSummary()
        // A deletion in an Exchange calendar is confirmed by the account's next round. Looking soon
        // sees that round, before a later failure could cast doubt on what has long been sent.
        scheduleFollowUps()
        for check in checks { journalAnswer(check, decision, from: from, result: results[check.id] ?? .refused) }
        return problem
    }

    private func journalAnswer(_ check: DeletionCheck, _ decision: DeletionDecision, from: JournalAnswer.Source, result: JournalAnswer.Result) {
        guard let journal = activeJournal else { return }
        let entry = check.entry
        var line = JournalAnswer(question: .deletion, answer: decision.rawValue, from: from, result: result)
        line.kind = entry.kind.rawValue
        line.pair = JournalCode(check.pairId)
        line.event = JournalCode(entry.journalKey)
        line.start = entry.time.startInstant
        line.repeats = entry.repeats
        line.asked = entry.detectedAt
        line.seconds = JournalSync.seconds(from: entry.detectedAt, to: Date())
        journal.write(line)
    }

    private func journalAnswer(_ check: CopyCheck, _ answer: String, result: JournalAnswer.Result) {
        guard let journal = activeJournal else { return }
        var line = JournalAnswer(question: .copy, answer: answer, from: .window, result: result)
        line.kind = check.doubt.rawValue
        line.pair = JournalCode(check.pairId)
        line.event = JournalCode(check.key)
        line.start = check.start
        journal.write(line)
    }

    // MARK: - Answers about copies Exchange has not confirmed

    /// Takes the user's answer about one such copy. Nothing is written into a calendar by this: a
    /// copy the user did not find in Outlook is made again by the next sync that reaches Exchange.
    /// Returns an error text if the answer could not be recorded, in which case the question stays.
    public func answer(_ check: CopyCheck, _ answer: CopyAnswer) -> String? {
        // A sync works on the same records and saves them when it is done.
        guard !isSyncing else {
            journalAnswer(check, answer.rawValue, result: .refused)
            return Self.busyMessage
        }
        let store = check.pairId == Self.mainPairId ? stateStore : stateStore(forLinked: check.pairId)
        var state = loadState(store)
        defer { refreshStateSummary() }
        // No longer open: the copy showed the server's id meanwhile, or it is gone.
        guard state.answerCopyInDoubt(check.key, answer) else {
            journalAnswer(check, answer.rawValue, result: .notOpen)
            return nil
        }
        do {
            try store.save(state)
        } catch {
            journalAnswer(check, answer.rawValue, result: .refused)
            return "Could not save your answer: \(describe(error))"
        }
        journalAnswer(check, answer.rawValue, result: .taken)
        logger.info("Answer for the copy of \"\(check.title)\" in \(check.copyCalendar): \(CopyCheck.consequence(of: answer))")
        return nil
    }

    /// Takes back the answer to make a copy again, as long as no sync has done it. Its question is
    /// open again. Returns an error text if that could not be recorded.
    public func withdraw(_ remake: CopyCheck) -> String? {
        guard !isSyncing else {
            journalAnswer(remake, "takenBack", result: .refused)
            return Self.busyMessage
        }
        let store = remake.pairId == Self.mainPairId ? stateStore : stateStore(forLinked: remake.pairId)
        var state = loadState(store)
        defer { refreshStateSummary() }
        // A sync has made it again meanwhile, or the copy showed the server's id.
        guard state.withdrawRemake(remake.key) else {
            journalAnswer(remake, "takenBack", result: .notOpen)
            return nil
        }
        do {
            try store.save(state)
        } catch {
            journalAnswer(remake, "takenBack", result: .refused)
            return "Could not save your answer: \(describe(error))"
        }
        journalAnswer(remake, "takenBack", result: .taken)
        logger.info("The copy of \"\(remake.title)\" in \(remake.copyCalendar) is not made again after all; its question is open again")
        return nil
    }

    /// Ends a sync or a decision, and starts the sync that was asked for meanwhile, if any.
    private func finishRun() {
        isSyncing = false
        if let queuedAutomatic = queuedRunIsAutomatic {
            queuedRunIsAutomatic = nil
            Task { await self.syncNow(automatic: queuedAutomatic) }
        }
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

    private static let calendarsChangedMessage = "The calendars were changed after the last sync, and copies from before are still recorded. Press Remove All Copies under Advanced, then sync again."

    /// Runs one sync over the main pair and every linked calendar. A sync asked for while one is
    /// running is run once afterwards. A preview asked for meanwhile is dropped.
    @discardableResult
    public func syncNow(dryRun: Bool = false, automatic: Bool = false) async -> SyncReport? {
        let trigger: JournalSync.Trigger = dryRun ? .preview : automatic ? .automatic : .manual
        if isSyncing {
            activeJournal?.write(JournalSkip(trigger: trigger, why: .busy))
            if !dryRun {
                // A manual request outranks an automatic one.
                queuedRunIsAutomatic = (queuedRunIsAutomatic ?? true) && automatic
                logger.debug("Sync requested while another run is active; queued")
            }
            return nil
        }
        guard isReadyToSync else {
            activeJournal?.write(JournalSkip(trigger: trigger, why: notReadyWhy))
            lastError = setupProblems.first ?? "Not configured"
            return nil
        }
        isSyncing = true
        defer { finishRun() }
        journalRuns += 1
        let run = journalRuns
        currentRun = run
        defer { currentRun = nil }
        let started = Date()
        outageInWaitNoted = false
        var watchedCount: Int?
        do {
            var options = config.sync
            // A start that only reports writes nothing, whatever it asks for; see `observesOnly`.
            options.dryRun = dryRun || config.sync.dryRun || observesOnly
            if automatic {
                options.createLimit = Self.automaticCreateLimit
                options.writeBackLimit = Self.automaticWriteBackLimit
            }
            // A copy written into an Exchange calendar while macOS cannot reach the server stays on
            // this Mac and is not sent later. So the sync waits, as a whole: what the work calendar
            // shows here is out of date then anyway. A preview writes nothing and goes ahead.
            let exchange = await lookAtExchange(settling: !options.dryRun, purpose: options.dryRun ? .beforePreview : .beforeSync)
            watchedCount = exchange.watched.count
            let hold = exchange.hold(.sync)
            if let hold, !options.dryRun {
                var report = SyncReport(started: Date())
                report.held = true
                report.fatalError = hold
                report.issues = issues(from: exchange)
                report.finished = Date()
                lastReport = report
                lastError = hold
                refreshStateSummary()
                activeJournal?.write(JournalSync(run: run, trigger: trigger, dryRun: false, started: started, finished: Date(),
                                                 outcome: .held, why: Self.journalWhy(exchange.reach), watched: watchedCount))
                return report
            }
            var watchedWrites = 0
            // New copies go into an Exchange calendar a few at a time until one is seen on the server.
            let gates = options.dryRun ? [:] : createGates(for: exchange.watched)
            let (providerA, providerB) = try makeProviders()
            // Copies that pairs earlier in a preview would put into the work calendar.
            var planned: [SyncEvent] = []
            var report: SyncReport

            var mainState = loadState(stateStore)
            if mainState.bind(to: [workKey, googleKey]) {
                let store = stateStore
                let engine = SyncEngine(providerA: providerA, providerB: providerB, options: options, state: mainState,
                                        persist: { try store.save($0) }, logger: logger,
                                        foreignIds: [.a: workCopies(ofPairsOtherThan: Self.mainPairId)],
                                        watchedSides: watchedSides(other: mainWatchedOther, in: exchange.watched),
                                        createGates: sideGates(other: mainWatchedOther, from: gates), clock: exchangeWatch.now)
                engine.journal = journalContext(pairId: Self.mainPairId)
                report = await engine.run()
                journalPair(run, pairId: Self.mainPairId, report)
                planned = engine.plannedCopies[.a] ?? []
                watchedWrites += engine.watchedWrites
            } else {
                report = SyncReport(started: Date())
                report.dryRun = options.dryRun
                report.fatalError = Self.calendarsChangedMessage
                report.finished = Date()
                logger.error(Self.calendarsChangedMessage)
                journalPair(run, pairId: Self.mainPairId, report)
            }

            // A newly added calendar waits for a manual sync, as the very first sync does.
            let rows = activeLinkedCalendars.filter { !automatic || $0.confirmed }
            if report.fatalError == nil, !rows.isEmpty {
                report.parts = ["\(providerB.displayName): \(report.changeSummary)"]
                for row in rows {
                    var part: SyncReport
                    var state = loadState(stateStore(forLinked: row.id))
                    if state.bind(to: [workKey, "apple:\(row.appleCalendarId)"]) {
                        let engine = linkedEngine(row, options: options, state: state, planned: planned, watched: exchange.watched, gates: gates)
                        engine.journal = journalContext(pairId: row.id)
                        part = await engine.run()
                        planned += engine.plannedCopies[.a] ?? []
                        watchedWrites += engine.watchedWrites
                    } else {
                        part = SyncReport(started: Date())
                        part.fatalError = Self.calendarsChangedMessage
                        logger.error("\(row.appleCalendarName): \(Self.calendarsChangedMessage)")
                    }
                    journalPair(run, pairId: row.id, part)
                    let ran = part.fatalError == nil
                    if let failure = part.fatalError {
                        // One calendar failing must not hide what happened with the others.
                        part.fatalError = nil
                        part.issues.insert(SyncIssue(side: nil, subject: row.appleCalendarName, message: failure), at: 0)
                    }
                    report.merge(part, label: row.appleCalendarName)
                    if ran, !options.dryRun, !row.confirmed {
                        updateConfig { cfg in
                            if let i = cfg.linked.firstIndex(where: { $0.id == row.id }) { cfg.linked[i].confirmed = true }
                        }
                    }
                }
            }
            if gates.values.contains(where: { $0.outage.isRaised }) {
                noteOutageInWait()
                // Once more, for the copies written since it was noted: none of this sync becomes
                // a witness.
                noteOutOfReach()
            }
            if let waiting = exchange.hold(.preview) {
                // A preview, which went ahead. It says first that a sync would wait.
                report.issues.insert(SyncIssue(side: nil, subject: "Exchange", message: waiting), at: 0)
            }
            report.issues += issues(from: exchange)
            if watchedWrites > 0, !options.dryRun {
                // Have the writes arrived? Those that have are confirmed. The others wait, and the
                // app looks again shortly.
                await exchangeWatch.sleep(confirmationDelay)
                let after = await lookAtExchange(settling: true, purpose: .afterSync)
                report.issues += issues(from: after)
                report.finished = Date()
            }
            lastReport = report
            lastError = report.fatalError ?? report.issues.first.map { "\($0.subject): \($0.message)" }
            refreshStateSummary()
            if !options.dryRun, report.deferred > 0, !copyChecks.isEmpty {
                // The engine only knows that earlier copies are not confirmed. Here is what to do about it.
                logger.warning("\(report.deferred) new copies wait, because Exchange has not confirmed earlier ones. Answer the questions under Settings, Sync, and the next sync goes on.")
            }
            if !options.dryRun { scheduleFollowUps() }
            if !options.dryRun, report.fatalError == nil, !config.setupConfirmed {
                updateConfig { $0.setupConfirmed = true }
            }
            activeJournal?.write(JournalSync(run: run, trigger: trigger, dryRun: options.dryRun, started: started, finished: Date(),
                                             outcome: report.fatalError == nil ? .done : .failed,
                                             why: report.fatalError.map { $0 == Self.calendarsChangedMessage ? .calendarsChanged : .error },
                                             watched: watchedCount, counts: JournalCounts(report)))
            return report
        } catch {
            let msg = describe(error)
            logger.error("Sync could not start: \(msg)")
            lastError = msg
            activeJournal?.write(JournalSync(run: run, trigger: trigger, dryRun: dryRun || config.sync.dryRun || observesOnly, started: started,
                                             finished: Date(), outcome: .failed, why: .error, error: JournalError(error), watched: watchedCount))
            return nil
        }
    }

    /// Deletes every copy the app made, for the main Google calendar and for every linked calendar.
    /// Automatic syncing then waits for the next "Sync Now", otherwise it would simply create all the
    /// copies again.
    @discardableResult
    public func removeAllCopies() async -> SyncReport? {
        guard !isSyncing else { return nil }
        isSyncing = true
        defer { isSyncing = false }
        journalRuns += 1
        let run = journalRuns
        currentRun = run
        defer { currentRun = nil }
        let started = Date()
        // The deletions in an Exchange calendar have to reach the server, or the copies stay there.
        let exchange = await lookAtExchange(settling: false, purpose: .beforeRemoval)
        if let hold = exchange.hold(.change) {
            var report = SyncReport(started: Date())
            report.held = true
            report.fatalError = hold
            report.finished = Date()
            lastReport = report
            lastError = hold
            activeJournal?.write(JournalSync(run: run, trigger: .removal, dryRun: false, started: started, finished: Date(),
                                             outcome: .held, why: Self.journalWhy(exchange.reach), watched: exchange.watched.count))
            return report
        }
        let window = SyncWindow(pastDays: 400, futureDays: 400).interval(now: Date(), timeZone: .current)
        let existing = await existingAppleCalendarIds()
        var report = SyncReport(started: Date())
        var thrown: Error?
        // Copies in the work calendar that the user chose to keep, whichever pair made them.
        var kept = ((try? stateStore.load()) ?? SyncState()).keptMarks(on: .a, namespace: nil)
        for row in config.linked {
            kept.formUnion(((try? stateStore(forLinked: row.id).load()) ?? SyncState()).keptMarks(on: .a, namespace: row.id))
        }
        do {
            // Linked calendars first: each pair also knows those of its copies that lost their marker.
            // The main pair then takes whatever still carries a marker, whichever pair made it.
            for row in config.linked where report.fatalError == nil {
                let engine = try removalEngine(pairId: row.id, existing: existing)
                report.merge(await engine.removeAllCopies(in: window, protecting: [.a: kept]), label: row.appleCalendarName)
            }
            if report.fatalError == nil {
                let engine = try removalEngine(pairId: Self.mainPairId, existing: existing)
                report.merge(await engine.removeAllCopies(in: window, includingOtherPairs: true, protecting: [.a: kept]), label: "Main")
            }
        } catch {
            report.fatalError = describe(error)
            logger.error("Could not remove the copies: \(report.fatalError!)")
            thrown = error
        }
        report.parts = []
        report.finished = Date()
        lastReport = report
        lastError = report.fatalError ?? report.issues.first.map { $0.message }
        if report.fatalError == nil {
            updateConfig { cfg in
                cfg.setupConfirmed = false
                for i in cfg.linked.indices { cfg.linked[i].confirmed = false }
            }
        }
        refreshStateSummary()
        activeJournal?.write(JournalSync(run: run, trigger: .removal, dryRun: false, started: started, finished: Date(),
                                         outcome: report.fatalError == nil ? .done : .failed, why: report.fatalError == nil ? nil : .error,
                                         error: thrown.map(JournalError.init), watched: exchange.watched.count, counts: JournalCounts(report)))
        return report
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
                await self.refreshSignInStatus()
                if self.isReadyToSync, self.config.setupConfirmed {
                    await self.syncNow(automatic: true)
                } else {
                    self.logger.debug("Scheduler: waiting for setup or for the first manual sync")
                    self.activeJournal?.write(JournalSkip(trigger: .automatic, why: self.isReadyToSync ? .waitingForFirstSync : self.notReadyWhy))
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
        let stores = [stateStore] + config.linked.map { stateStore(forLinked: $0.id) }
        for store in stores where FileManager.default.fileExists(atPath: store.url.path) {
            // Events the user chose to keep stay on record, or the next sync would take them for strays.
            let rest = ((try? store.load()) ?? SyncState()).afterReset()
            if rest.keptCopies.isEmpty && rest.keptLinks.isEmpty {
                try? FileManager.default.removeItem(at: store.url)
            } else {
                try store.save(rest)
            }
        }
        refreshStateSummary()
        logger.info("Sync state reset")
    }
}
