import SwiftUI
import AppKit
import CalendarSyncCore

@main
struct CalendarSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppDelegate.sharedCoordinator

    var body: some Scene {
        MenuBarExtra(isInserted: .constant(!Diagnostics.isRequested)) {
            MenuContent()
                .environmentObject(coordinator)
        } label: {
            MenuBarLabel(isSyncing: coordinator.isSyncing, hasError: coordinator.lastError != nil && !coordinator.isSyncing,
                         hasChecks: !coordinator.deletionChecks.isEmpty || !coordinator.copyChecks.isEmpty)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environmentObject(coordinator)
        }
    }
}

struct MenuBarLabel: View {
    let isSyncing: Bool
    let hasError: Bool
    /// Deleted events, or copies Exchange has not confirmed, wait for the user's answer.
    let hasChecks: Bool
    @Environment(\.openSettings) private var openSettings
    @MainActor private static var firstRunHandled = false

    var body: some View {
        Group {
            if isSyncing {
                Image(systemName: "arrow.triangle.2.circlepath.circle")
            } else if hasError {
                Image(systemName: "calendar.badge.exclamationmark")
            } else if hasChecks {
                Image(systemName: "calendar.badge.minus")
            } else {
                Image(systemName: "calendar.badge.clock")
            }
        }
        .task {
            // `openSettings` is the only supported way to open the Settings window, and only a view
            // can reach it. A notification needs it too.
            DeletionNotifier.shared.openSettings = { openSettings() }
            // First run: bring the user straight to the setup.
            guard !Self.firstRunHandled, !Diagnostics.isRequested else { return }
            Self.firstRunHandled = true
            let coordinator = AppDelegate.sharedCoordinator
            await coordinator.refreshSignInStatus()
            // The question of macOS comes first, so that the window opens only if something is
            // left to set up after the answer.
            await coordinator.askForCalendarAccessIfNeeded()
            if !coordinator.isReadyToSync {
                // Without access nothing else can be set up, so the window opens where that is settled.
                if coordinator.usesAppleCalendar, coordinator.appleCalendarAccess != .granted { SettingsTab.accounts.select() }
                try? await Task.sleep(nanoseconds: 600_000_000)
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let sharedCoordinator = SyncCoordinator()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = AppDelegate.sharedCoordinator
        if Diagnostics.handleLaunchArguments(coordinator: coordinator) { return }
        coordinator.logger.info("CalendarSync started (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"))")
        // The record of every sync for later study, which holds nothing that names an event.
        coordinator.journal = SyncJournal(directory: coordinator.paths.supportDirectory)
        let info = Bundle.main.infoDictionary ?? [:]
        coordinator.journalStart(version: info["CFBundleShortVersionString"] as? String ?? "dev",
                                 build: info["CFBundleVersion"] as? String ?? "dev",
                                 commit: info["CalendarSyncCommit"] as? String)
        // Gaps between syncs, and a start without a quit before it, as a crash leaves, are explained
        // by these.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppDelegate.sharedCoordinator.journalApp(.sleep) }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppDelegate.sharedCoordinator.journalApp(.wake) }
        }
        DeletionNotifier.shared.start(coordinator: coordinator)
        coordinator.startScheduler()
        // A new build has to be allowed by macOS again, and nothing syncs until it is. The app asks
        // at once and by itself. The menu bar label waits for the same question before it decides
        // whether to open the window.
        Task { @MainActor in await coordinator.askForCalendarAccessIfNeeded() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        guard !Diagnostics.isRequested else { return }
        AppDelegate.sharedCoordinator.journalApp(.quit)
    }

    /// The app was opened while it is running, from Finder, Spotlight or with `open`. Its only way
    /// in is the menu bar icon, and macOS leaves that out without a word when the bar is full, as
    /// on a Mac with a camera housing in the screen. So opening the app again shows its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Diagnostics.isRequested else { return false }
        let coordinator = AppDelegate.sharedCoordinator
        coordinator.logger.info("Opened again: showing the Settings window")
        coordinator.journalApp(.reopened)
        // Without calendar access nothing else works: macOS is asked if it has not been, and the
        // window opens on the tab where access is settled.
        if coordinator.usesAppleCalendar, EventKitStore.access != .granted {
            SettingsTab.accounts.select()
        } else if !coordinator.copyChecks.isEmpty || !coordinator.deletionChecks.isEmpty {
            // Something waits for an answer, and this may be the only way the user gets to see it.
            SettingsTab.sync.select()
        }
        Task { @MainActor in await coordinator.askForCalendarAccessIfNeeded() }
        NSApp.activate(ignoringOtherApps: true)
        DeletionNotifier.shared.openSettings?()
        // macOS may decline to bring an app without a Dock icon forward. Its window goes to the
        // front all the same, so that it does not open behind what is on the screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            for window in NSApp.windows where window.isVisible && window.styleMask.contains(.titled) { window.orderFrontRegardless() }
        }
        return false
    }
}

