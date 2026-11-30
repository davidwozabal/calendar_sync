import AppKit
import Combine
import UserNotifications
import CalendarSyncCore

/// Shows every deletion that waits for a decision as a notification of its own, with the two answers
/// as its buttons, and carries out an answer given there. The questions stay at the top of the Sync
/// tab as well, so a notification that was missed or closed loses nothing.
///
/// macOS hides notifications while the screen is shared or mirrored, unless the user allows them
/// there. A window of the app's own would show event titles to an audience.
@MainActor
final class DeletionNotifier: NSObject, ObservableObject {
    static let shared = DeletionNotifier()

    /// Whether macOS lets this app show notifications.
    enum Permission: Equatable { case unknown, notAsked, allowed, denied }

    @Published private(set) var permission: Permission = .unknown
    /// Opens the Settings window. Only a view can get hold of that action, so the menu bar label
    /// hands it over.
    var openSettings: (() -> Void)?

    private var coordinator: SyncCoordinator?
    private var center: UNUserNotificationCenter?
    private var board = DeletionNoticeBoard()
    private var subscriptions = Set<AnyCancellable>()
    /// Questions whose answer is being carried out. Their notices are not shown meanwhile.
    private var answering = Set<String>()
    private var isReady = false
    private var hasAsked = false
    private var reportedPostFailure = false
    /// Which notice about the Exchange account is showing, if any; see `syncExchangeNotice`.
    private var exchangeNoticeKind: String?
    /// Since when the sync has been waiting for Exchange, as far as this object saw it.
    private var exchangeWaitingSince: Date?
    /// How many of the coordinator's doubtful writes have their notice.
    private var doubtfulWritesShown = 0
    /// The notices showing for copies Exchange has not confirmed, by notification id.
    private var copyNoticesShown = Set<String>()

    private nonisolated static let deleteAction = "delete"
    private nonisolated static let keepAction = "keep"
    private nonisolated static let stampKey = "stamp"
    private nonisolated static let failurePrefix = "failed/"
    private nonisolated static let thread = "deletions"
    private nonisolated static let exchangeNotice = "exchange"
    /// A sync that waits is only worth a notice once it has waited this long, in seconds. Right
    /// after the Mac wakes up there is often no network yet, and the next sync goes through.
    private nonisolated static let exchangePatience: TimeInterval = 300
    private nonisolated static let doubtfulPrefix = "doubtful/"
    private nonisolated static let copyPrefix = "copycheck/"
    /// How long an answer waits for a running sync, in seconds.
    private nonisolated static let patience = 180

    private nonisolated static func category(_ kind: PendingDeletion.Kind) -> String { "deletion.\(kind.rawValue)" }

    /// The two kinds of question, each with its two answers. The words are those of the Sync tab.
    private static var categories: Set<UNNotificationCategory> {
        func category(_ kind: PendingDeletion.Kind, _ what: String) -> UNNotificationCategory {
            // An answer needs the Mac unlocked, and it does not bring the app to the front.
            UNNotificationCategory(identifier: Self.category(kind), actions: [
                UNNotificationAction(identifier: deleteAction, title: "Delete the \(what)", options: [.destructive, .authenticationRequired]),
                UNNotificationAction(identifier: keepAction, title: "Keep the \(what)", options: [.authenticationRequired]),
            ], intentIdentifiers: [], options: [])
        }
        return [category(.originalGone, "Copy"), category(.copyGone, "Original")]
    }

    /// Call before the app has finished launching: a click on a notification can be what started
    /// the app, and its answer is delivered right after launch.
    func start(coordinator: SyncCoordinator) {
        // Notifications belong to an app bundle. Run as a bare program there is no one to show them for.
        guard self.coordinator == nil, Bundle.main.bundleIdentifier != nil else { return }
        self.coordinator = coordinator
        let center = UNUserNotificationCenter.current()
        self.center = center
        center.delegate = self
        center.setNotificationCategories(Self.categories)
        coordinator.$deletionChecks.map { _ in () }
            .merge(with: coordinator.$config.map(\.notifyDeletions).removeDuplicates().map { _ in () })
            // The new value is in place only after the publisher has fired.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isReady else { return }
                    Task { await self.refreshPermission() }
                }
            }
            .store(in: &subscriptions)
        coordinator.$exchangeStatus.map { _ in () }
            .merge(with: coordinator.$doubtfulWrites.map { _ in () })
            .merge(with: coordinator.$copyChecks.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.syncExchangeNotice()
                    self.showDoubtfulWrites()
                    self.syncCopyNotices()
                    // A question about a copy is worth asking macOS for the permission, once.
                    if self.isReady, self.permission != .allowed, !coordinator.copyChecks.isEmpty {
                        Task { await self.refreshPermission() }
                    }
                }
            }
            .store(in: &subscriptions)
        Task {
            // An answer that started the app comes first. Its question is then not shown once more.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await self.clearLeftovers()
            self.isReady = true
            await self.refreshPermission()
        }
    }

    /// Reads what macOS allows, asks once if it was never asked, and brings the notices in line.
    func refreshPermission() async {
        guard let center, let coordinator else { return }
        let status: UNAuthorizationStatus = await withCheckedContinuation { c in
            center.getNotificationSettings { c.resume(returning: $0.authorizationStatus) }
        }
        let now: Permission
        switch status {
        case .notDetermined: now = .notAsked
        case .denied: now = .denied
        default: now = .allowed
        }
        if now != permission {
            if permission != .unknown || now == .denied {
                coordinator.logger.info(now == .allowed ? "Notifications for deleted events are allowed"
                    : now == .denied ? "macOS does not let CalendarSync show notifications; deleted events still wait under Settings, Sync"
                    : "Notifications for deleted events have not been allowed yet")
            }
            permission = now
        }
        // A copy Exchange has not confirmed is something the user has to learn about, also with
        // the notices for deleted events switched off.
        if now == .notAsked, coordinator.config.notifyDeletions || !coordinator.copyChecks.isEmpty { askOnce() }
        sync()
        syncExchangeNotice()
        showDoubtfulWrites()
        syncCopyNotices()
    }

    /// Brings up the system's question whether this app may show notifications. The reply can come
    /// much later, or never if the question is ignored, so nothing waits for it.
    private func askOnce() {
        guard let center, !hasAsked else { return }
        hasAsked = true
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] _, error in
            let refusal = error?.localizedDescription
            Task { @MainActor in
                if let refusal {
                    self?.coordinator?.logger.warning("macOS did not take the request to show notifications: \(refusal). Deleted events still wait under Settings, Sync.")
                }
                await self?.refreshPermission()
            }
        }
    }

    /// Notices of an earlier run whose questions have ended since.
    private func clearLeftovers() async {
        guard let center, let coordinator else { return }
        let delivered: [String] = await withCheckedContinuation { c in
            center.getDeliveredNotifications { c.resume(returning: $0.map(\.request.identifier)) }
        }
        let open = coordinator.config.notifyDeletions ? Set(coordinator.deletionChecks.map(\.id)) : []
        // The notice of a copy question that is still open stays as it is, and is not shown anew.
        // Taking it away and showing it again at once could lose the new one.
        let openCopies = Set(coordinator.copyChecks.map { Self.copyPrefix + $0.id })
        copyNoticesShown = Set(delivered).intersection(openCopies)
        // A note that a change may not have reached Exchange stays until the user closes it. The
        // one about waiting for Exchange is shown anew once this run has looked.
        let stale = delivered.filter { !open.contains($0) && !$0.hasPrefix(Self.doubtfulPrefix) && !openCopies.contains($0) }
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
    }

    /// Shows a notice for every question that has none yet, and takes away those whose question ended.
    private func sync() {
        guard let center, let coordinator, isReady else { return }
        let showing = coordinator.config.notifyDeletions && permission == .allowed
        let checks = coordinator.deletionChecks.filter { !answering.contains($0.id) }
        let change = board.update(with: checks, showing: showing)
        if !change.withdraw.isEmpty {
            let ids = change.withdraw + change.withdraw.map { Self.failurePrefix + $0 }
            center.removeDeliveredNotifications(withIdentifiers: ids)
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
        // The notice shown last lies on top, so the earliest event goes last. One sound for all.
        for (index, notice) in change.post.reversed().enumerated() {
            post(notice, withSound: index == change.post.count - 1)
        }
    }

    private func post(_ notice: DeletionNotice, withSound: Bool) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.subtitle = notice.subtitle
        content.body = notice.body
        content.categoryIdentifier = Self.category(notice.kind)
        content.threadIdentifier = Self.thread
        content.userInfo = [Self.stampKey: notice.stamp]
        if withSound { content.sound = .default }
        let id = notice.id
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { [weak self] error in
            guard let text = error?.localizedDescription else { return }
            Task { @MainActor in self?.postFailed(id, text) }
        }
    }

    private func postFailed(_ id: String, _ text: String) {
        // Tried again when the questions next change.
        board.forget(id)
        guard !reportedPostFailure else { return }
        reportedPostFailure = true
        coordinator?.logger.warning("Could not show a notification for a deleted event: \(text). The question is under Settings, Sync.")
    }

    // MARK: - The Exchange account

    /// One notice while the sync waits because macOS cannot reach Exchange, taken away when it can
    /// again. It comes with the first look that finds the sync still waiting after a few minutes.
    /// The menu bar says the same, but its icon is not always in view. It is shown whenever
    /// macOS allows notifications, also with the notices for deleted events switched off: a sync
    /// that has stopped is something the user has to learn about.
    private func syncExchangeNotice() {
        guard let center, let coordinator, isReady else { return }
        let kind: String?
        switch coordinator.exchangeStatus {
        case .unreachable: kind = "unreachable"
        case .unknown: kind = "unknown"
        case .notWatched, .reached: kind = nil
        }
        guard let kind else {
            exchangeWaitingSince = nil
            if exchangeNoticeKind != nil {
                exchangeNoticeKind = nil
                center.removeDeliveredNotifications(withIdentifiers: [Self.exchangeNotice])
            }
            return
        }
        let since = exchangeWaitingSince ?? Date()
        exchangeWaitingSince = since
        // Without the permission nothing is recorded, so the next look tries again.
        guard kind != exchangeNoticeKind, Date().timeIntervalSince(since) >= Self.exchangePatience, permission == .allowed else { return }
        exchangeNoticeKind = kind
        let content = UNMutableNotificationContent()
        if kind == "unreachable" {
            content.title = "CalendarSync is waiting for Exchange"
            content.body = "macOS cannot reach Exchange, so nothing is synced. If the Exchange account asks for its password, sign in under System Settings, Internet Accounts. Syncing goes on by itself after that."
        } else {
            content.title = "CalendarSync could not check Exchange"
            content.body = "It could not tell whether macOS reaches Exchange, so nothing is synced. The reason is under Settings, Sync."
        }
        content.threadIdentifier = Self.exchangeNotice
        content.sound = .default
        center.add(UNNotificationRequest(identifier: Self.exchangeNotice, content: content, trigger: nil), withCompletionHandler: nil)
    }

    /// A change to one of the user's own events that may not have left this Mac cannot be repeated
    /// by the app. Each one gets a notice that stays until the user closes it.
    private func showDoubtfulWrites() {
        guard let center, let coordinator, isReady, permission == .allowed else { return }
        let all = coordinator.doubtfulWrites
        guard all.count > doubtfulWritesShown else { return }
        for (offset, action) in all[doubtfulWritesShown...].enumerated() {
            let content = UNMutableNotificationContent()
            content.title = "A change may not have reached Exchange"
            content.body = "macOS lost its line to Exchange right after: \(action). Compare this event with Outlook."
            content.threadIdentifier = Self.exchangeNotice
            if offset == 0 { content.sound = .default }
            let id = Self.doubtfulPrefix + UUID().uuidString
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil), withCompletionHandler: nil)
        }
        doubtfulWritesShown = all.count
    }

    /// A copy Exchange has not confirmed gets a notice of its own, which goes when its question
    /// ends. The answer is given in the Sync tab, because it takes a look at Outlook first. Like
    /// the notice about waiting for Exchange it is shown whenever macOS allows notifications.
    private func syncCopyNotices() {
        guard let center, let coordinator, isReady else { return }
        let open = permission == .allowed ? coordinator.copyChecks : []
        let gone = copyNoticesShown.subtracting(open.map { Self.copyPrefix + $0.id })
        if !gone.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: Array(gone))
            copyNoticesShown.subtract(gone)
        }
        let new = open.filter { !copyNoticesShown.contains(Self.copyPrefix + $0.id) }
        for (offset, check) in new.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = "Exchange has not confirmed a copy"
            content.subtitle = "\(check.shownTitle), \(check.when())"
            content.body = "It may be there all the same. Look at that day in Outlook, then answer under Settings, Sync."
            content.threadIdentifier = Self.exchangeNotice
            if offset == 0 { content.sound = .default }
            let id = Self.copyPrefix + check.id
            copyNoticesShown.insert(id)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { [weak self] error in
                guard error != nil else { return }
                // Tried again when the questions next change. The question stands in the Sync tab meanwhile.
                Task { @MainActor in self?.copyNoticesShown.remove(id) }
            }
        }
    }

    // MARK: - Answers

    private func received(action: String, id: String, stamp: String?) async {
        switch action {
        case Self.deleteAction: await answer(id: id, stamp: stamp, .delete)
        case Self.keepAction: await answer(id: id, stamp: stamp, .keep)
        case UNNotificationDefaultActionIdentifier: await showSyncTab()
        default: break
        }
    }

    /// Carries out an answer given on a notification, if its question still stands as it was shown.
    private func answer(id: String, stamp: String?, _ decision: DeletionDecision) async {
        guard let coordinator else { return }
        // Its notice is gone with the click. If the answer cannot be carried out, the question is
        // shown again at the end, as a new notice.
        answering.insert(id)
        sync()
        defer {
            answering.remove(id)
            sync()
        }
        var waited = 0
        while true {
            // The question as it stands now. A sync may have ended or changed it meanwhile.
            guard let check = coordinator.deletionChecks.first(where: { $0.id == id }) else {
                coordinator.logger.info("An answer came from a notification whose question is no longer open. Nothing was changed.")
                return
            }
            guard DeletionNotice.answer(stampedWith: stamp, appliesTo: check) else {
                coordinator.logger.info("\"\(check.entry.title)\" has changed since its notification was shown, so the answer given there was not carried out. The question is under Settings, Sync.")
                await showSyncTab()
                return
            }
            if !coordinator.isSyncing {
                coordinator.logger.info("Answered in a notification: \(check.label(for: decision)) for \"\(check.entry.title)\"")
                guard let problem = await coordinator.decide(check, decision) else { return }
                if problem != SyncCoordinator.busyMessage {
                    report(problem, for: check)
                    return
                }
            }
            // A click on a notification can start the app, whose first sync may be running by now.
            // The answer waits for it rather than getting lost.
            waited += 1
            guard waited < Self.patience else {
                report("A sync was still running after \(Self.patience / 60) minutes.", for: check)
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    /// Says that an answer was not carried out. Its question is shown again right after.
    private func report(_ problem: String, for check: DeletionCheck) {
        coordinator?.logger.warning("The answer from a notification for \"\(check.entry.title)\" was not carried out: \(problem)")
        guard let center, permission == .allowed else { return }
        let content = UNMutableNotificationContent()
        content.title = "Your choice was not carried out"
        content.subtitle = check.shownTitle
        content.body = problem + " The question is still open under Settings, Sync."
        content.threadIdentifier = Self.thread
        center.add(UNNotificationRequest(identifier: Self.failurePrefix + check.id, content: content, trigger: nil), withCompletionHandler: nil)
    }

    private func showSyncTab() async {
        SettingsTab.sync.select()
        // If the click started the app, the menu bar label may not have handed the action over yet.
        var waited = 0
        while openSettings == nil, waited < 30 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        NSApp.activate(ignoringOtherApps: true)
        openSettings?()
    }
}

extension DeletionNotifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Also while the Settings window is in front.
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let request = response.notification.request
        let id = request.identifier
        let action = response.actionIdentifier
        let stamp = request.content.userInfo[Self.stampKey] as? String
        Task { @MainActor in
            // A click on the note that an answer failed opens the tab; it is not a question itself.
            // The same goes for the notes about the Exchange account.
            if id.hasPrefix(Self.failurePrefix) || id == Self.exchangeNotice || id.hasPrefix(Self.doubtfulPrefix) || id.hasPrefix(Self.copyPrefix) {
                if action == UNNotificationDefaultActionIdentifier { await self.showSyncTab() }
            } else {
                await self.received(action: action, id: id, stamp: stamp)
            }
        }
        completionHandler()
    }
}
