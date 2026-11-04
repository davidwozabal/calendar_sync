import SwiftUI
import AppKit
import CalendarSyncCore

@main
struct CalendarSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppDelegate.sharedCoordinator

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(coordinator)
        } label: {
            MenuBarLabel(isSyncing: coordinator.isSyncing, hasError: coordinator.lastError != nil && !coordinator.isSyncing)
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

    var body: some View {
        if isSyncing {
            Image(systemName: "arrow.triangle.2.circlepath.circle")
        } else if hasError {
            Image(systemName: "calendar.badge.exclamationmark")
        } else {
            Image(systemName: "calendar.badge.clock")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let sharedCoordinator = SyncCoordinator()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let coordinator = AppDelegate.sharedCoordinator
        coordinator.logger.info("CalendarSync started (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"))")
        coordinator.startScheduler()
        Task { @MainActor in
            await coordinator.refreshSignInStatus()
            if !coordinator.isReadyToSync {
                // First run: bring the user straight to the setup.
                try? await Task.sleep(nanoseconds: 600_000_000)
                SettingsOpener.open()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

enum SettingsOpener {
    @MainActor static func open() {
        NSApp.activate(ignoringOtherApps: true)
        // Public API would be the `openSettings` environment action, which is only available
        // inside a view hierarchy; from AppKit the selector below is what SettingsLink uses.
        if #available(macOS 14, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            NSApp.windows.first { $0.isVisible && $0.canBecomeKey }?.makeKeyAndOrderFront(nil)
        }
    }
}
