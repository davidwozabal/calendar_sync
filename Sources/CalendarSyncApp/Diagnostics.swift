import AppKit
import SwiftUI
import CalendarSyncCore

/// Command-line checks. macOS grants calendar access per app, so these run inside the app itself:
///
///     open -n CalendarSync.app --args --survey <report>
///     open -n CalendarSync.app --args --overlap <report>
///     open -n CalendarSync.app --args --compare <calendarIdA> <calendarIdB> <report>
///     open -n CalendarSync.app --args --live-test <calendarId> <report>
///     open -n CalendarSync.app --args --mirror-test <calendarId> <minutes> <report>
///     open -n CalendarSync.app --args --dry-run <report>
///     open -n CalendarSync.app --args --snapshot <tab> <png> <report>
///     open -n CalendarSync.app --args --snapshot-demo <tab> <png> <report>
///
/// The report ends with the line "DONE". It holds no event titles or notes. `--dry-run` previews the
/// saved setup like the Preview button does. `--snapshot` draws one Settings tab (calendars, privacy,
/// privacy-linked, sync or advanced) or the menu into a picture, which checks the layout on a Mac
/// where the screen cannot be captured. `--snapshot-demo` does so with made-up calendars and settings
/// in a temporary folder, and needs no access to the real ones; add `--no-checks` before the tab to
/// leave out the made-up deletions that wait for a decision.
@MainActor
enum Diagnostics {
    private final class QuietLogger: SyncLogger, @unchecked Sendable {
        func log(_ level: LogLevel, _ message: String) {}
    }

    private static let modes = ["--survey", "--overlap", "--compare", "--live-test", "--mirror-test", "--dry-run", "--snapshot", "--snapshot-demo"]

    /// A coordinator over made-up calendars, with settings and state in a temporary folder.
    private static func demoCoordinator() -> SyncCoordinator {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("calendarsync-demo-\(UUID().uuidString)", isDirectory: true)
        let demo = SyncCoordinator(paths: AppPaths(supportDirectory: folder))
        demo.logger.fileURL = nil
        demo.logger.printToStderr = false
        let calendars = [
            CalendarInfo(id: "work", name: "Calendar", isPrimary: false, canWrite: true, accountName: "Exchange"),
            CalendarInfo(id: "birthdays", name: "Birthdays", isPrimary: false, canWrite: true, accountName: "Exchange"),
            CalendarInfo(id: "base", name: "name@example.org", isPrimary: true, canWrite: true, accountName: "Google"),
            CalendarInfo(id: "family", name: "Family", isPrimary: false, canWrite: true, accountName: "Google"),
            CalendarInfo(id: "holidays", name: "Holidays in Austria", isPrimary: false, canWrite: false, accountName: "Google"),
            CalendarInfo(id: "club", name: "Sports club", isPrimary: false, canWrite: true, accountName: "Google"),
        ]
        var report = SyncReport(started: Date())
        report.listedA = 93
        report.listedB = 87
        report.created = 12
        report.alreadyOnBoth = 28
        report.skipped = 3
        report.parts = ["Google (name@example.org): 5 created, 28 already on both calendars, 3 skipped", "Family: 7 created"]
        report.actions = [
            "Create copy of \"Team meeting\" @ 2026-11-12T09:00:00Z [0A1B2C3D-4E5F-6071-8293-…] on Google (name@example.org) (from Work calendar (Calendar))",
            "Create copy of \"Piano lesson\" @ 2026-11-12T16:30:00Z [1B2C3D4E-5F60-7182-93A4-…] on Work calendar (Calendar) (from Family)",
            "Leave alone \"Lecture\" @ 2026-11-13T10:00:00Z [2C3D4E5F-6071-8293-A4B5-…] on Work calendar (Calendar): same time and title",
        ]
        demo.enterDemoMode(calendars: calendars, counts: ["work": 93, "base": 42, "family": 45, "holidays": 8, "club": 1], report: report)
        demo.logger.info("Sync started: Work calendar (Calendar) and Google (name@example.org)")
        demo.logger.info("Listed 93 events on Work calendar (Calendar), 42 on Google (name@example.org)")
        demo.logger.warning("An example of a warning")
        demo.logger.info("Sync finished: 12 created, 28 already on both calendars")
        demo.updateConfig {
            $0.microsoft.appleCalendarId = "work"
            $0.microsoft.appleCalendarName = "Calendar"
            $0.google.appleCalendarId = "base"
            $0.google.appleCalendarName = "name@example.org"
            $0.setupConfirmed = true
        }
        demo.addLinkedCalendar(calendars[3])
        demo.addLinkedCalendar(calendars[4])
        demo.updateConfig { $0.linked[0].confirmed = true }
        // The main pair and the first linked calendar have synced, the second waits for its first sync.
        var state = SyncState()
        state.mappings = (0..<7).map { Mapping(originSide: .b, originId: "o\($0)", copyId: "c\($0)", originFingerprint: "", copyFingerprint: "", originStart: Date(), originTitle: "", lastSyncedAt: Date()) }
        // Deletions that wait for a decision, one of each kind, unless the plain look is asked for.
        var main = state
        var family = state
        if !CommandLine.arguments.contains("--no-checks") {
            let day = Calendar.current.startOfDay(for: Date()).addingTimeInterval(2 * 86400)
            func time(_ hour: Double, _ length: Double) -> EventTime {
                .timed(start: day.addingTimeInterval(hour * 3600), end: day.addingTimeInterval((hour + length) * 3600), timeZone: TimeZone.current.identifier)
            }
            main.pendingDeletions = [
                PendingDeletion(kind: .originalGone, originSide: .a, originId: "o1", copyId: "c1", title: "Department meeting on the new curriculum and the teaching plan for the summer term",
                                time: time(9, 1.5), detectedAt: Date()),
            ]
            family.pendingDeletions = [
                PendingDeletion(kind: .copyGone, originSide: .b, originId: "o2", copyId: "c2", title: "Piano lesson", time: time(16.5, 0.75), repeats: true, detectedAt: Date()),
                PendingDeletion(kind: .originalGone, originSide: .b, originId: "o3", copyId: "c3", title: "Swimming", time: time(40, 1), detectedAt: Date()),
                PendingDeletion(kind: .originalGone, originSide: .b, originId: "key:0123456789abcdef", copyId: "c4", paired: false, title: "School trip",
                                time: .allDay(start: CalendarDay(date: day.addingTimeInterval(5 * 86400), in: .current), endExclusive: CalendarDay(date: day.addingTimeInterval(6 * 86400), in: .current)), detectedAt: Date()),
            ]
            report.awaitingCheck = 4
            report.parts = ["Google (name@example.org): 5 created, 28 already on both calendars, 3 skipped, 1 waiting for your check", "Family: 7 created, 3 waiting for your check"]
        }
        try? demo.stateStore.save(main)
        try? demo.stateStore(forLinked: demo.config.linked[0].id).save(family)
        demo.enterDemoMode(calendars: calendars, counts: ["work": 93, "base": 42, "family": 45, "holidays": 8, "club": 1], report: report)
        demo.refreshStateSummary()
        return demo
    }

    /// Draws one Settings tab into a PNG file, without showing a window.
    private static func snapshot(tab name: String, coordinator: SyncCoordinator, to path: String, write: (String) -> Void) async {
        let tab: AnyView
        switch name {
        case "calendars": tab = AnyView(CalendarsTab())
        case "privacy": tab = AnyView(PrivacyTab())
        case "privacy-linked": tab = AnyView(PrivacyTab(pairId: coordinator.config.linked.first?.id ?? SyncCoordinator.mainPairId, intoWork: true))
        case "privacy-linked-out": tab = AnyView(PrivacyTab(pairId: coordinator.config.linked.first?.id ?? SyncCoordinator.mainPairId, intoWork: false))
        case "sync": tab = AnyView(SyncTab())
        case "menu": tab = AnyView(VStack(alignment: .leading, spacing: 6) { MenuContent() }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        case "log": tab = AnyView(LogTab())
        case "advanced": tab = AnyView(AdvancedTab())
        default: write("unknown tab \(name)"); return
        }
        // Taller than the Settings window, so that a scrolling tab shows all of its content.
        let size = NSSize(width: 660, height: 1700)
        let host = NSHostingView(rootView: tab.environmentObject(coordinator).frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        // The tab loads its calendars when it appears.
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { write("could not create the picture"); return }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { write("could not encode the picture"); return }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            write("snapshot of \(name): \(bitmap.pixelsWide)x\(bitmap.pixelsHigh)")
        } catch {
            write("could not write the picture: \(error.localizedDescription)")
        }
        window.orderOut(nil)
    }

    /// True when the app was started for one of these checks rather than for normal use.
    static var isRequested: Bool { CommandLine.arguments.contains { modes.contains($0) } }

    static func handleLaunchArguments(coordinator: SyncCoordinator) -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(where: { modes.contains($0) }) else { return false }
        let mode = args[i]
        let rest = Array(args[(i + 1)...]).filter { $0 != "--no-checks" }
        guard let path = rest.last else { NSApp.terminate(nil); return true }
        let url = URL(fileURLWithPath: path)
        var lines: [String] = []
        func write(_ line: String) {
            lines.append(line)
            try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }

        Task { @MainActor in
            defer { write("DONE"); NSApp.terminate(nil) }
            write("mode \(mode), macOS \(ProcessInfo.processInfo.operatingSystemVersionString), access before request: \(EventKitStore.access)")
            // A snapshot draws whatever the tab shows, and must not bring up the access prompt.
            if mode == "--snapshot" || mode == "--snapshot-demo" {
                guard rest.count >= 3 else { write("usage: \(mode) <calendars|privacy|privacy-linked|sync|advanced> <png> <report>"); return }
                await snapshot(tab: rest[0], coordinator: mode == "--snapshot" ? coordinator : demoCoordinator(), to: rest[1], write: write)
                return
            }
            let granted = EventKitStore.access == .granted ? true : await coordinator.requestAppleCalendarAccess()
            write("access granted: \(granted)")
            guard granted else { return }

            switch mode {
            case "--survey":
                let window = SyncWindow().interval(now: Date(), timeZone: .current)
                do {
                    for line in try await EventKitDiagnostics.survey(store: coordinator.eventStore, window: window) { write(line) }
                } catch {
                    write("survey failed: \(error.localizedDescription)")
                }
            case "--overlap":
                let window = SyncWindow().interval(now: Date(), timeZone: .current)
                do {
                    for line in try await EventKitDiagnostics.overlap(store: coordinator.eventStore, window: window) { write(line) }
                } catch {
                    write("overlap failed: \(error.localizedDescription)")
                }
            case "--compare":
                guard rest.count >= 3 else { write("usage: --compare <calendarIdA> <calendarIdB> <report>"); return }
                let window = SyncWindow().interval(now: Date(), timeZone: .current)
                do {
                    for line in try await EventKitDiagnostics.compare(store: coordinator.eventStore, a: rest[0], b: rest[1], window: window) { write(line) }
                } catch {
                    write("compare failed: \(error.localizedDescription)")
                }
            case "--live-test":
                guard rest.count >= 2 else { write("usage: --live-test <calendarId> <report>"); return }
                await EventKitDiagnostics.liveTest(store: coordinator.eventStore, calendarId: rest[0]) { write($0) }
            case "--mirror-test":
                guard rest.count >= 3, let minutes = Int(rest[1]) else { write("usage: --mirror-test <calendarId> <minutes> <report>"); return }
                await EventKitDiagnostics.mirrorTest(store: coordinator.eventStore, calendarId: rest[0], minutes: minutes) { write($0) }
            case "--dry-run":
                // Titles would end up in the log otherwise.
                coordinator.logger.fileURL = nil
                coordinator.logger.printToStderr = false
                await coordinator.refreshSignInStatus()
                let config = coordinator.config
                // The main calendar goes by its role: its name is often an e-mail address.
                let mainName = config.google.appleCalendarName ?? ""
                func clean(_ line: String) -> String { mainName.isEmpty ? line : line.replacingOccurrences(of: mainName, with: "main") }
                write("setup: work=\(config.microsoft.appleCalendarName ?? "?") main=\(mainName.isEmpty ? "?" : "chosen") linked=\(config.linked.map { "\($0.appleCalendarName)[into work \($0.effectiveToWork.enabled ? "on" : "off"), out of work \($0.effectiveFromWork.enabled ? "on" : "off"), edits back \($0.effectiveToWork.allowEditsOnCopy ? "on" : "off")]" }.joined(separator: ", "))")
                write("window: -\(config.sync.window.pastDays)/+\(config.sync.window.futureDays) days, first sync done: \(config.setupConfirmed)")
                // What the copies show, per direction, so that two Macs can be compared line by line.
                write("content: work to main: \(config.sync.aToB.settingsLine)")
                write("content: main to work: \(config.sync.bToA.settingsLine)")
                for row in config.linked {
                    write("content: \(row.id) to work: \(row.effectiveToWork.settingsLine)")
                    write("content: work to \(row.id): \(row.effectiveFromWork.settingsLine)")
                }
                guard let r = await coordinator.syncNow(dryRun: true) else {
                    write("could not run: \(coordinator.lastError ?? "unknown")")
                    return
                }
                write("listed: work=\(r.listedA) others=\(r.listedB)")
                write("would create=\(r.created) update=\(r.updated) writeBack=\(r.backPropagated) delete=\(r.deleted) relink=\(r.orphansAdopted) removeOrphans=\(r.orphansDeleted) conflicts=\(r.conflicts) alreadyOnBoth=\(r.alreadyOnBoth) skipped=\(r.skipped) unchanged=\(r.unchanged) waitingForCheck=\(r.awaitingCheck) newlyAsked=\(r.checksAdded)")
                write("deletions: original deleted=\(config.sync.originDeletionPolicy.rawValue) copy deleted=\(config.sync.copyDeletionPolicy.rawValue)")
                for part in r.parts { write("  part: \(clean(part))") }
                // Where each copy would go and where it comes from, read off the end of the action lines.
                var routes: [String: Int] = [:]
                for action in r.actions where action.hasPrefix("Create copy") {
                    if let marker = action.range(of: "…] on ", options: .backwards) { routes[String(action[marker.upperBound...]), default: 0] += 1 }
                }
                for (route, count) in routes.sorted(by: { $0.key < $1.key }) { write("  copies: \(count) on \(clean(route))") }
                write("already there: \(r.alreadyThereReasons.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "))")
                write("actions by kind: \(Dictionary(grouping: r.actions) { $0.split(separator: " ").prefix(2).joined(separator: " ") }.mapValues(\.count).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "))")
                write("fatal: \(r.fatalError ?? "none")")
                for issue in r.issues { write("issue: \(clean(issue.message))") }
                // Each change with a code in place of its title.
                let changes = r.actions.filter { !$0.hasPrefix("Leave alone") }
                for action in changes.prefix(400) { write("  change: \(clean(SyncReport.withoutTitle(action)))") }
                if changes.count > 400 { write("  change: and \(changes.count - 400) more") }
            default:
                break
            }
        }
        return true
    }
}
