import Foundation
import CalendarSyncCore

/// Command-line companion to the menu bar app. Shares configuration, state and keychain
/// tokens with the app, so you can sign in once and use either.
@main
struct CalSyncCLI {
    static let usage = """
    calsync – two-way Microsoft 365 ↔ Google Calendar sync

    Usage:
      calsync status                         Show configuration and sign-in state
      calsync set microsoft-client <id> [--tenant <tenant>]
      calsync set google-client <id> <secret>
      calsync set interval <minutes>
      calsync set window <pastDays> <futureDays>
      calsync login microsoft|google         Sign in through the browser
      calsync logout microsoft|google
      calsync calendars microsoft|google     List calendars
      calsync use microsoft|google <calendarId>
      calsync sync [--dry-run]               Run one sync
      calsync run                            Keep syncing on the configured interval
      calsync log [lines]                    Show the end of the log file
      calsync exchange                       What the system log says about reaching Exchange (needs an administrator)
      calsync exchange --write <time>        The same for something written at that time (ISO 8601)
      calsync reset-state                    Forget event pairings (copies are re-linked next sync)
      calsync config-path                    Print where files live
    """

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else { print(usage); exit(2) }
        let coordinator = await MainActor.run { SyncCoordinator() }
        await MainActor.run {
            coordinator.logger.printToStderr = true
            coordinator.openURL = { url in
                print("Open this URL in your browser if it did not open automatically:\n\(url.absoluteString)\n")
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                p.arguments = [url.absoluteString]
                try? p.run()
            }
        }
        await coordinator.refreshSignInStatus()

        do {
            switch command {
            case "status": await status(coordinator)
            case "config-path": await MainActor.run { print(coordinator.paths.supportDirectory.path) }
            case "set": try await set(coordinator, Array(args.dropFirst()))
            case "login": try await login(coordinator, args.dropFirst().first)
            case "logout":
                guard let side = side(args.dropFirst().first) else { throw CLIError.usage }
                await coordinator.signOut(side)
                print("Signed out.")
            case "calendars": try await calendars(coordinator, args.dropFirst().first)
            case "use": try await use(coordinator, Array(args.dropFirst()))
            case "sync":
                let dry = args.contains("--dry-run")
                // A dry run only reports, also beside the app.
                await MainActor.run { coordinator.observesOnly = dry }
                guard let report = await coordinator.syncNow(dryRun: dry) else {
                    let problems = await MainActor.run { coordinator.setupProblems }
                    print("Cannot sync: " + (problems.first ?? "not configured"))
                    exit(1)
                }
                print(report.summaryLine)
                for a in report.actions { print("  • \(a)") }
                for i in report.issues { print("  ✗ \(i.subject): \(i.message)") }
                exit(report.fatalError == nil ? 0 : 1)
            case "run":
                await MainActor.run { coordinator.startScheduler(initialDelay: 1) }
                print("Syncing every \(await MainActor.run { coordinator.config.intervalMinutes }) minutes. Press Ctrl-C to stop.")
                while true { try? await Task.sleep(nanoseconds: 60_000_000_000) }
            case "log":
                let n = Int(args.dropFirst().first ?? "") ?? 50
                let url = await MainActor.run { coordinator.paths.logURL }
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    print(text.split(separator: "\n").suffix(n).joined(separator: "\n"))
                } else { print("No log yet.") }
            case "exchange":
                func words(_ reach: ExchangeReach) -> String {
                    switch reach {
                    case .reached(let at): return "macOS reached Exchange, last at \(ISO8601.string(at)). A sync would go ahead."
                    case .failed(let at): return "macOS could not reach Exchange, last failure at \(ISO8601.string(at)). A sync would wait."
                    case .unknown(let why): return "Could not tell: \(why) in the 10 minutes before. A sync would wait."
                    }
                }
                if let i = args.firstIndex(of: "--write") {
                    // What the log of the last day says about a moment in the past.
                    guard args.count > i + 1, let time = ISO8601.parse(args[i + 1]) else { throw CLIError.usage }
                    let entries = try await ExchangeLogReader.entries(since: time.addingTimeInterval(-600 - ExchangeLog.spanBeforeWrite))
                    print("A look at \(ISO8601.string(time)): " + words(ExchangeLog.reach(from: entries.filter { $0.time <= time }, since: time.addingTimeInterval(-600))))
                    switch ExchangeLog.delivery(ofWriteAt: time, entries: entries) {
                    case .sent: print("Written then: sent. The account answered shortly before and again after, with no failure in between.")
                    case .doubtful: print("Written then: doubtful. The account failed around that time, so it may exist on this Mac only.")
                    case .open: print("Written then: open. The log does not show an answer of the account after it.")
                    }
                    break
                }
                // Reads only. The app looks the same way before a sync, after asking macOS to refresh.
                let entries = try await ExchangeLogReader.entries(since: Date().addingTimeInterval(-900))
                print(words(ExchangeLog.reach(from: entries, since: Date().addingTimeInterval(-600))))
                print("Notes of the Exchange service in the last 15 minutes: \(entries.count)")
                for entry in entries.suffix(12) { print("  \(ISO8601.string(entry.time)) \(entry.outcome.rawValue)") }
            case "reset-state":
                try await MainActor.run { try coordinator.resetState() }
                print("State reset.")
            case "help", "-h", "--help": print(usage)
            default:
                print("Unknown command: \(command)\n")
                print(usage)
                exit(2)
            }
        } catch CLIError.usage {
            print(usage)
            exit(2)
        } catch {
            print("Error: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            exit(1)
        }
        exit(0)
    }

    enum CLIError: Error { case usage }

    static func side(_ s: String?) -> Side? {
        switch s?.lowercased() {
        case "microsoft", "ms", "exchange", "outlook", "a": return .a
        case "google", "gcal", "b": return .b
        default: return nil
        }
    }

    static func status(_ c: SyncCoordinator) async {
        let cfg = await MainActor.run { c.config }
        let ms = await MainActor.run { c.microsoftSignedIn }
        let g = await MainActor.run { c.googleSignedIn }
        let summary = await MainActor.run { c.stateSummary }
        if cfg.microsoft.connection == .appleCalendar {
            print("Work calendar: through Apple Calendar, \(cfg.microsoft.appleCalendarName ?? "not chosen yet")")
        } else {
            print("Microsoft 365: client \(cfg.microsoft.clientId.isEmpty ? "(not set)" : cfg.microsoft.clientId), tenant \(cfg.microsoft.tenant), \(ms ? "signed in as \(cfg.microsoft.accountEmail ?? "?")" : "not signed in")")
            print("   calendar: \(cfg.microsoft.calendarName ?? "default") \(cfg.microsoft.calendarId.map { "[\($0.prefix(30))…]" } ?? "")")
        }
        if cfg.google.connection == .appleCalendar {
            print("Google:        through Apple Calendar, \(cfg.google.appleCalendarName ?? "not chosen yet")")
        } else {
            print("Google:        client \(cfg.google.clientId.isEmpty ? "(not set)" : cfg.google.clientId), \(g ? "signed in as \(cfg.google.accountEmail ?? "?")" : "not signed in")")
            print("   calendar: \(cfg.google.calendarName ?? cfg.google.calendarId) [\(cfg.google.calendarId)]")
        }
        if await MainActor.run(body: { c.usesAppleCalendar }) {
            print("Note:          macOS grants Apple Calendar access per app, so use the menu bar app for that connection.")
        }
        print("Directions:    MS→Google \(cfg.sync.aToB.enabled ? "on" : "off"), Google→MS \(cfg.sync.bToA.enabled ? "on" : "off")")
        for row in cfg.linked {
            print("Also linked:   \(row.appleCalendarName): into work \(row.effectiveToWork.enabled ? "on" : "off"), out of work \(row.effectiveFromWork.enabled ? "on" : "off"), edits on copies \(row.effectiveToWork.allowEditsOnCopy ? "go back" : "are undone")\(row.confirmed ? "" : ", waiting for a manual sync")")
        }
        print("Schedule:      every \(cfg.intervalMinutes) min (\(cfg.autoSync ? "enabled" : "paused")), window -\(cfg.sync.window.pastDays)/+\(cfg.sync.window.futureDays) days")
        print("Deletions:     original deleted: \(cfg.sync.originDeletionPolicy == .ask ? "ask" : "remove its copy"); copy deleted: \(cfg.sync.copyDeletionPolicy == .ask ? "ask" : cfg.sync.copyDeletionPolicy.rawValue)")
        print("State:         \(summary.pairs) synced pairs, last success \(summary.lastSuccess.map(ISO8601.string) ?? "never")")
        let waiting = await MainActor.run { c.deletionChecks.count }
        if waiting > 0 { print("Waiting:       \(waiting) deleted event\(waiting == 1 ? "" : "s") wait\(waiting == 1 ? "s" : "") for your check in the app") }
        let problems = await MainActor.run { c.setupProblems }
        if !problems.isEmpty { print("To do:         " + problems.joined(separator: " ")) }
    }

    static func set(_ c: SyncCoordinator, _ args: [String]) async throws {
        guard let what = args.first else { throw CLIError.usage }
        switch what {
        case "microsoft-client":
            guard args.count >= 2 else { throw CLIError.usage }
            let tenant = args.firstIndex(of: "--tenant").flatMap { i in args.count > i + 1 ? args[i + 1] : nil }
            await MainActor.run { c.updateConfig { $0.microsoft.clientId = args[1]; if let t = tenant { $0.microsoft.tenant = t } } }
        case "google-client":
            guard args.count >= 3 else { throw CLIError.usage }
            await MainActor.run { c.updateConfig { $0.google.clientId = args[1]; $0.google.clientSecret = args[2] } }
        case "interval":
            guard args.count >= 2, let m = Int(args[1]), m >= 1 else { throw CLIError.usage }
            await MainActor.run { c.updateConfig { $0.intervalMinutes = m } }
        case "window":
            guard args.count >= 3, let p = Int(args[1]), let f = Int(args[2]) else { throw CLIError.usage }
            await MainActor.run { c.updateConfig { $0.sync.window = SyncWindow(pastDays: p, futureDays: f) } }
        default: throw CLIError.usage
        }
        print("Saved.")
    }

    static func login(_ c: SyncCoordinator, _ which: String?) async throws {
        guard let side = side(which) else { throw CLIError.usage }
        let info = side == .a ? try await c.signInMicrosoft() : try await c.signInGoogle()
        print("Signed in as \(info.displayName) <\(info.email)>")
    }

    static func calendars(_ c: SyncCoordinator, _ which: String?) async throws {
        guard let side = side(which) else { throw CLIError.usage }
        let list = side == .a ? try await MainActor.run { try c.microsoftAccount() }.listCalendars() : try await MainActor.run { try c.googleAccount() }.listCalendars()
        for cal in list {
            print("\(cal.isPrimary ? "*" : " ") \(cal.name)\(cal.canWrite ? "" : " (read-only)")\n    id: \(cal.id)")
        }
    }

    static func use(_ c: SyncCoordinator, _ args: [String]) async throws {
        guard args.count >= 2, let side = side(args[0]) else { throw CLIError.usage }
        let id = args[1]
        let list = side == .a ? try await MainActor.run { try c.microsoftAccount() }.listCalendars() : try await MainActor.run { try c.googleAccount() }.listCalendars()
        guard let cal = list.first(where: { $0.id == id || $0.name.caseInsensitiveCompare(id) == .orderedSame }) else {
            print("No calendar with id or name '\(id)'. Run `calsync calendars \(args[0])`."); exit(1)
        }
        await MainActor.run {
            c.updateConfig {
                if side == .a { $0.microsoft.calendarId = cal.isPrimary ? nil : cal.id; $0.microsoft.calendarName = cal.name }
                else { $0.google.calendarId = cal.id; $0.google.calendarName = cal.name }
            }
        }
        print("Using \(cal.name).")
    }
}
