import SwiftUI
import CalendarSyncCore

struct MenuContent: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @Environment(\.openSettings) private var openSettings

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    var body: some View {
        Group {
            if coordinator.isSyncing {
                Text("Syncing…")
            } else if !coordinator.isReadyToSync {
                Text("Setup required")
            } else if let r = coordinator.lastReport, r.held {
                // Not started. The reason follows in the line with the warning sign.
                Text("Waiting for Exchange since \(Self.relative.localizedString(for: r.started, relativeTo: Date()))")
            } else if let r = coordinator.lastReport {
                Text("Last sync \(Self.relative.localizedString(for: r.started, relativeTo: Date()))")
                Text(r.summaryLine).font(.caption)
            } else if let last = coordinator.stateSummary.lastSuccess {
                Text("Last successful sync \(Self.relative.localizedString(for: last, relativeTo: Date()))")
            } else {
                Text("No sync yet")
            }
            if let err = coordinator.lastError, !coordinator.isSyncing {
                Text("⚠︎ \(err)").font(.caption).lineLimit(3)
            }
            if !coordinator.deletionChecks.isEmpty {
                let count = coordinator.deletionChecks.count
                Text(count == 1 ? "1 deleted event waits for your check" : "\(count) deleted events wait for your check")
            }
            if !coordinator.copyChecks.isEmpty {
                let count = coordinator.copyChecks.count
                Text(count == 1 ? "1 copy waits for your check" : "\(count) copies wait for your check")
            }
            if coordinator.copiesToRemake > 0 {
                let count = coordinator.copiesToRemake
                Text(count == 1 ? "1 copy will be made again" : "\(count) copies will be made again").font(.caption)
            }
            if coordinator.isReadyToSync, !coordinator.config.setupConfirmed, !coordinator.isSyncing {
                // After setup, after removing all copies, and after a change of direction.
                Text("Automatic sync starts after your next Sync Now").font(.caption)
            } else if coordinator.config.autoSync, let next = coordinator.nextRunAt, !coordinator.isSyncing {
                Text("Next sync \(Self.relative.localizedString(for: next, relativeTo: Date()))").font(.caption)
            } else if !coordinator.config.autoSync {
                Text("Automatic sync paused").font(.caption)
            }
        }

        Divider()

        if !coordinator.deletionChecks.isEmpty {
            Button("Check Deleted Events…") {
                SettingsTab.sync.select()
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
        }
        if !coordinator.copyChecks.isEmpty {
            Button("Check Unconfirmed Copies…") {
                SettingsTab.sync.select()
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
        }

        Button("Sync Now") {
            Task { await coordinator.syncNow() }
        }
        .disabled(coordinator.isSyncing || !coordinator.isReadyToSync)
        .keyboardShortcut("s")

        Button(coordinator.config.autoSync ? "Pause Automatic Sync" : "Resume Automatic Sync") {
            coordinator.updateConfig { $0.autoSync.toggle() }
            if coordinator.config.autoSync { coordinator.startScheduler(initialDelay: 2) } else { coordinator.stopScheduler() }
        }

        Divider()

        Button("Settings…") {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }
        .keyboardShortcut(",")

        Button("Show Log File") {
            NSWorkspace.shared.activateFileViewerSelecting([coordinator.paths.logURL])
        }

        Divider()

        Button("Quit CalendarSync") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
