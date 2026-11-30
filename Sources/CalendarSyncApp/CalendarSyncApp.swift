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
                         hasChecks: !coordinator.deletionChecks.isEmpty)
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
    /// Deleted events wait for the user's decision.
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
            if !coordinator.isReadyToSync {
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
        DeletionNotifier.shared.start(coordinator: coordinator)
        coordinator.startScheduler()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The app was opened while it is running, from Finder, Spotlight or with `open`. Its only way
    /// in is the menu bar icon, and macOS leaves that out without a word when the bar is full, as
    /// on a Mac with a camera housing in the screen. So opening the app again shows its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Diagnostics.isRequested else { return false }
        AppDelegate.sharedCoordinator.logger.info("Opened again: showing the Settings window")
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

