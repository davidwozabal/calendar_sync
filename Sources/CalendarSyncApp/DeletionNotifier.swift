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
    /// The same in full, with how macOS shows the notifications. Nil until it has been read.
    @Published private(set) var allowance: NoticeAllowance?
    /// What became of the last test notification, for the Sync tab.
    @Published private(set) var testResult: String?
    @Published private(set) var isTesting = false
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
    private nonisolated static let thread = "deletions"
    /// A sync that waits is only worth a notice once it has waited this long, in seconds. Right
    /// after the Mac wakes up there is often no network yet, and the next sync goes through.
    private nonisolated static let exchangePatience: TimeInterval = 300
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
        let read = await Self.settings(of: center).allowance
        let now: Permission
        switch read.permission {
        case .notAsked: now = .notAsked
        case .denied: now = .denied
        case .allowed: now = .allowed
        }
        // Noted at every start and whenever it changes. Without that line the log cannot tell why
        // a question was not seen.
        if read != allowance {
            coordinator.logger.info(read.logLine)
            coordinator.journalNotice(JournalNotice(.allowance, allowance: read))
            // What a test found may not hold any more.
            if allowance != nil { testResult = nil }
            allowance = read
        }
        if now != permission { permission = now }
        // A copy Exchange has not confirmed is something the user has to learn about, also with
        // the notices for deleted events switched off.
        if now == .notAsked, coordinator.config.notifyDeletions || !coordinator.copyChecks.isEmpty { askOnce() }
        sync()
        syncExchangeNotice()
        showDoubtfulWrites()
        syncCopyNotices()
    }

    /// Brings up the system's question whether this app may show notifications. The reply can come
    /// much later, or never if the question is ignored, so nothing waits for it. The app asks once
    /// by itself; `again` is for when the user asked for a notification.
    private func askOnce(again: Bool = false) {
        guard let center, again || !hasAsked else { return }
        hasAsked = true
        coordinator?.journalNotice(JournalNotice(.askedMacOS))
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] _, error in
            let refusal = error?.localizedDescription
            Task { @MainActor in
                if let refusal {
                    self?.coordinator?.journalNotice(JournalNotice(.refused, about: "permission", error: error))
                    self?.coordinator?.logger.warning(NoticeAllowance.logPrefix + "macOS did not take the request to show them: \(refusal). Deleted events still wait under Settings, Sync.")
                }
                await self?.refreshPermission()
            }
        }
    }

    /// What macOS allows this app, and the same as macOS words it.
    static func settings(of center: UNUserNotificationCenter) async -> (allowance: NoticeAllowance, raw: String) {
        await withCheckedContinuation { c in
            center.getNotificationSettings { c.resume(returning: (allowance(from: $0), rawLine(from: $0))) }
        }
    }

    nonisolated static func allowance(from settings: UNNotificationSettings) -> NoticeAllowance {
        let permission: NoticeAllowance.Permission
        switch settings.authorizationStatus {
        case .notDetermined: permission = .notAsked
        case .denied: permission = .denied
        default: permission = .allowed
        }
        let style: NoticeAllowance.Style
        if settings.alertSetting == .disabled {
            style = .none
        } else {
            switch settings.alertStyle {
            case .none: style = .none
            case .alert: style = .alert
            default: style = .banner
            }
        }
        return NoticeAllowance(permission: permission, style: style, inCenter: settings.notificationCenterSetting != .disabled,
                               sound: settings.soundSetting != .disabled)
    }

    /// The settings as macOS words them, for a report.
    nonisolated static func rawLine(from settings: UNNotificationSettings) -> String {
        func word(_ setting: UNNotificationSetting) -> String {
            switch setting {
            case .enabled: return "on"
            case .disabled: return "off"
            case .notSupported: return "not supported"
            @unknown default: return "other"
            }
        }
        let status: String
        switch settings.authorizationStatus {
        case .notDetermined: status = "not determined"
        case .denied: status = "denied"
        case .authorized: status = "authorized"
        case .provisional: status = "provisional"
        @unknown default: status = "other"
        }
        let style: String
        switch settings.alertStyle {
        case .none: style = "none"
        case .banner: style = "banner"
        case .alert: style = "alert"
        @unknown default: style = "other"
        }
        return "authorization=\(status) alerts=\(word(settings.alertSetting)) style=\(style) center=\(word(settings.notificationCenterSetting)) sound=\(word(settings.soundSetting)) lock screen=\(word(settings.lockScreenSetting)) time sensitive=\(word(settings.timeSensitiveSetting))"
    }

    /// The ids of this app's notifications that macOS lists as delivered.
    static func deliveredIds(of center: UNUserNotificationCenter) async -> [String] {
        await withCheckedContinuation { c in
            center.getDeliveredNotifications { c.resume(returning: $0.map(\.request.identifier)) }
        }
    }

    /// How many notifications of each kind there are among `ids`. Kinds only: an id can hold
    /// the id of an event.
    nonisolated static func kinds(_ ids: [String]) -> String {
        guard !ids.isEmpty else { return "none" }
        var counts: [String: Int] = [:]
        for id in ids {
            let kind = id.hasPrefix(NoticeId.testPrefix) ? "test" : id == NoticeId.exchange ? "waiting for Exchange" : id.hasPrefix(NoticeId.copyPrefix) ? "copy questions"
                : id.hasPrefix(NoticeId.doubtfulPrefix) ? "changes in doubt" : id.hasPrefix(NoticeId.failurePrefix) ? "answers not carried out" : "deleted events"
            counts[kind, default: 0] += 1
        }
        return counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
    }

    /// Notes in the log that notifications were handed to macOS. Without that line the log cannot
    /// tell a notification nobody saw from one that was never made.
    private func noteHanded(_ count: Int, _ one: String, _ many: String) {
        guard count > 0 else { return }
        coordinator?.logger.info(NoticeAllowance.logPrefix + (count == 1 ? "1 \(one)" : "\(count) \(many)") + " handed to macOS")
        coordinator?.journalNotice(JournalNotice(.handed, about: Self.about(one), count: count))
    }

    /// For a notification whose refusal changes nothing else: notes it in the log.
    private func refused(_ what: String) -> @Sendable (Error?) -> Void {
        { [weak self] error in
            guard let error else { return }
            let text = error.localizedDescription
            Task { @MainActor in
                self?.coordinator?.logger.warning(NoticeAllowance.logPrefix + "macOS did not take \(what): \(text)")
                self?.coordinator?.journalNotice(JournalNotice(.refused, about: Self.about(what), error: error))
            }
        }
    }

    private func noteWithdrawn(_ count: Int, _ what: String) {
        guard count > 0 else { return }
        coordinator?.logger.info(NoticeAllowance.logPrefix + "\(count) about \(what) taken away again")
        coordinator?.journalNotice(JournalNotice(.withdrawn, about: Self.about(what), count: count))
    }

    /// What a notification is about, by its id, in the words of the sync journal. A question about
    /// a deletion goes by the id of its question, which has no prefix of its own.
    private nonisolated static func about(ofId id: String) -> String {
        if id.hasPrefix(NoticeId.failurePrefix) { return "failure" }
        if id.hasPrefix(NoticeId.doubtfulPrefix) { return "doubtful" }
        if id.hasPrefix(NoticeId.copyPrefix) { return "copy" }
        if id.hasPrefix(NoticeId.testPrefix) { return "test" }
        if id == NoticeId.exchange { return "exchange" }
        return "deletion"
    }

    /// The button the user clicked, in the words of the sync journal.
    private nonisolated static func clickWord(_ action: String) -> String {
        switch action {
        case UNNotificationDefaultActionIdentifier: return "open"
        case UNNotificationDismissActionIdentifier: return "dismiss"
        case deleteAction: return "delete"
        case keepAction: return "keep"
        default: return "other"
        }
    }

    /// What notifications are about, in the words of the sync journal; see `JournalNotice`.
    private static func about(_ what: String) -> String {
        if what.contains("answer was not carried out") { return "failure" }
        if what.contains("deleted event") { return "deletion" }
        if what.contains("waits for Exchange") { return "exchange" }
        if what.contains("change") { return "doubtful" }
        if what.contains("cop") { return "copy" }
        return "other"
    }

    // MARK: - A test

    /// Shows one notification that asks nothing, so that the user sees whether macOS shows this
    /// app's notifications at all. The user asked for it, so macOS may put its question again
    /// where it has no answer yet.
    func showTest() async {
        guard let center, let coordinator, !isTesting else { return }
        isTesting = true
        defer { isTesting = false }
        let askedBefore = hasAsked
        await refreshPermission()
        guard let allowance else { return }
        guard allowance.permission == .allowed else {
            // Not a second time where reading the permission has put macOS's question just now.
            if allowance.permission == .notAsked, askedBefore || !hasAsked { askOnce(again: true) }
            testResult = allowance.testResult(refusal: nil, listed: false)
            coordinator.journalNotice(JournalNotice(.test, about: "test", count: 0, allowance: allowance))
            coordinator.logger.info(NoticeAllowance.logPrefix + "a test was asked for and none shown, because macOS "
                                    + (allowance.permission == .denied ? "does not allow them" : "has no answer yet to its question"))
            return
        }
        await Self.removeTests(from: center)
        let (id, refusal) = await Self.postTest(to: center)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let listed = await Self.deliveredIds(of: center).contains(id)
        testResult = allowance.testResult(refusal: refusal, listed: listed)
        var notice = JournalNotice(refusal == nil ? .test : .refused, about: "test", count: refusal == nil ? 1 : 0, allowance: allowance)
        notice.listed = refusal == nil ? listed : nil
        coordinator.journalNotice(notice)
        let line = NoticeAllowance.logPrefix + "a test was handed to macOS, "
            + (refusal.map { "which did not take it: \($0)" } ?? "and it is \(listed ? "listed" : "not listed") in Notification Center two seconds later")
        if refusal == nil { coordinator.logger.info(line) } else { coordinator.logger.warning(line) }
    }

    /// Hands a test notification to macOS. Returns its id, and what macOS said if it did not take it.
    static func postTest(to center: UNUserNotificationCenter) async -> (id: String, refusal: String?) {
        let content = UNMutableNotificationContent()
        content.title = "CalendarSync can show notifications"
        content.body = "This is the test you asked for. Questions about deleted events and about copies appear like this."
        content.sound = .default
        let id = NoticeId.testPrefix + UUID().uuidString
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        let refusal: String? = await withCheckedContinuation { c in
            center.add(request) { c.resume(returning: $0?.localizedDescription) }
        }
        return (id, refusal)
    }

    /// Takes the test notifications of earlier tries out of Notification Center.
    static func removeTests(from center: UNUserNotificationCenter) async {
        let earlier = await deliveredIds(of: center).filter { $0.hasPrefix(NoticeId.testPrefix) }
        if !earlier.isEmpty { center.removeDeliveredNotifications(withIdentifiers: earlier) }
    }

    /// For `--notify-check`: what macOS allows this app, and one test notification if it is
    /// allowed already. It never asks macOS for the permission, so it brings up no question.
    static func check(write: (String) -> Void) async {
        guard Bundle.main.bundleIdentifier != nil else {
            write("not started as an app, so there is nobody to show notifications for")
            return
        }
        let center = UNUserNotificationCenter.current()
        let (allowance, raw) = await settings(of: center)
        write(allowance.logLine)
        write("as macOS words it: \(raw)")
        write("in Notification Center from CalendarSync now: \(kinds(await deliveredIds(of: center)))")
        guard allowance.permission == .allowed else {
            write("test: none shown, because macOS does not allow it. This check never asks macOS for the permission.")
            return
        }
        // Without an answer to this macOS shows nothing on the screen for an app that is in front.
        let presenter = TestPresenter()
        center.delegate = presenter
        await removeTests(from: center)
        let (id, refusal) = await postTest(to: center)
        write("test: handed to macOS at \(ISO8601.string(Date())), \(refusal.map { "which did not take it: \($0)" } ?? "which took it")")
        guard refusal == nil else { return }
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        write("test: listed in Notification Center six seconds later: \(await deliveredIds(of: center).contains(id) ? "yes" : "no")")
        write("test: macOS asked the app how to show it, as it does for an app in front: \(presenter.wasAsked ? "yes" : "no")")
        center.removeDeliveredNotifications(withIdentifiers: [id])
        write("test: taken away again")
    }

    /// Notices of an earlier run whose questions have ended since.
    private func clearLeftovers() async {
        guard let center, let coordinator else { return }
        let delivered = await Self.deliveredIds(of: center)
        let open = coordinator.config.notifyDeletions ? Set(coordinator.deletionChecks.map(\.id)) : []
        // The notice of a copy question that is still open stays as it is, and is not shown anew.
        // Taking it away and showing it again at once could lose the new one.
        let openCopies = Set(coordinator.copyChecks.map { NoticeId.copyPrefix + $0.id })
        copyNoticesShown = Set(delivered).intersection(openCopies)
        // A note that a change may not have reached Exchange stays until the user closes it. The
        // one about waiting for Exchange is shown anew once this run has looked.
        let stale = delivered.filter { !open.contains($0) && !$0.hasPrefix(NoticeId.doubtfulPrefix) && !openCopies.contains($0) }
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
    }

    /// Shows a notice for every question that has none yet, and takes away those whose question ended.
    private func sync() {
        guard let center, let coordinator, isReady else { return }
        let showing = coordinator.config.notifyDeletions && permission == .allowed
        let checks = coordinator.deletionChecks.filter { !answering.contains($0.id) }
        let change = board.update(with: checks, showing: showing)
        if !change.withdraw.isEmpty {
            let ids = change.withdraw + change.withdraw.map { NoticeId.failurePrefix + $0 }
            center.removeDeliveredNotifications(withIdentifiers: ids)
            center.removePendingNotificationRequests(withIdentifiers: ids)
            noteWithdrawn(change.withdraw.count, "deleted events")
        }
        // The notice shown last lies on top, so the earliest event goes last. One sound for all.
        for (index, notice) in change.post.reversed().enumerated() {
            post(notice, withSound: index == change.post.count - 1)
        }
        noteHanded(change.post.count, "question about a deleted event", "questions about deleted events")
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
        // Every time: the log is where a notification nobody saw is looked for.
        coordinator?.logger.warning(NoticeAllowance.logPrefix + "macOS did not take a question about a deleted event: \(text). The question is under Settings, Sync.")
        coordinator?.journalNotice(JournalNotice(.refused, about: "deletion"))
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
                center.removeDeliveredNotifications(withIdentifiers: [NoticeId.exchange])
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
        content.threadIdentifier = NoticeId.exchange
        content.sound = .default
        center.add(UNNotificationRequest(identifier: NoticeId.exchange, content: content, trigger: nil), withCompletionHandler: refused("the note that the sync waits for Exchange"))
        noteHanded(1, "note that the sync waits for Exchange", "")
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
            content.threadIdentifier = NoticeId.exchange
            if offset == 0 { content.sound = .default }
            let id = NoticeId.doubtfulPrefix + UUID().uuidString
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil), withCompletionHandler: refused("a note about a change"))
        }
        noteHanded(all.count - doubtfulWritesShown, "note about a change that may not have reached Exchange", "notes about changes that may not have reached Exchange")
        doubtfulWritesShown = all.count
    }

    /// A copy Exchange has not confirmed gets a notice of its own, which goes when its question
    /// ends. The answer is given in the Sync tab, because it takes a look at Outlook first. Like
    /// the notice about waiting for Exchange it is shown whenever macOS allows notifications.
    private func syncCopyNotices() {
        guard let center, let coordinator, isReady else { return }
        let open = permission == .allowed ? coordinator.copyChecks : []
        let gone = copyNoticesShown.subtracting(open.map { NoticeId.copyPrefix + $0.id })
        if !gone.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: Array(gone))
            copyNoticesShown.subtract(gone)
            noteWithdrawn(gone.count, "copies Exchange had not confirmed")
        }
        let new = open.filter { !copyNoticesShown.contains(NoticeId.copyPrefix + $0.id) }
        for (offset, check) in new.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = "Exchange has not confirmed a copy"
            content.subtitle = "\(check.shownTitle), \(check.when())"
            content.body = "It may be there all the same. Look at that day in Outlook, then answer under Settings, Sync."
            content.threadIdentifier = NoticeId.exchange
            if offset == 0 { content.sound = .default }
            let id = NoticeId.copyPrefix + check.id
            copyNoticesShown.insert(id)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { [weak self] error in
                guard let text = error?.localizedDescription else { return }
                // Tried again when the questions next change. The question stands in the Sync tab meanwhile.
                Task { @MainActor in self?.copyPostFailed(id, text) }
            }
        }
        noteHanded(new.count, "question about a copy Exchange has not confirmed", "questions about copies Exchange has not confirmed")
    }

    private func copyPostFailed(_ id: String, _ text: String) {
        copyNoticesShown.remove(id)
        coordinator?.logger.warning(NoticeAllowance.logPrefix + "macOS did not take a question about a copy: \(text). The question is under Settings, Sync.")
        coordinator?.journalNotice(JournalNotice(.refused, about: "copy"))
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
                coordinator.journalNotificationAnswer(nil, decision, result: .notOpen)
                return
            }
            guard DeletionNotice.answer(stampedWith: stamp, appliesTo: check) else {
                coordinator.logger.info("\"\(check.entry.title)\" has changed since its notification was shown, so the answer given there was not carried out. The question is under Settings, Sync.")
                coordinator.journalNotificationAnswer(check, decision, result: .changed)
                await showSyncTab()
                return
            }
            if !coordinator.isSyncing {
                coordinator.logger.info("Answered in a notification: \(check.label(for: decision)) for \"\(check.entry.title)\"")
                guard let problem = await coordinator.decide(check, decision, from: .notification) else { return }
                if problem != SyncCoordinator.busyMessage {
                    report(problem, for: check)
                    return
                }
            }
            // A click on a notification can start the app, whose first sync may be running by now.
            // The answer waits for it rather than getting lost.
            waited += 1
            guard waited < Self.patience else {
                coordinator.journalNotificationAnswer(check, decision, result: .refused)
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
        center.add(UNNotificationRequest(identifier: NoticeId.failurePrefix + check.id, content: content, trigger: nil),
                   withCompletionHandler: refused("the note that an answer was not carried out"))
        noteHanded(1, "note that an answer was not carried out", "")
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
            self.coordinator?.journalNotice(JournalNotice(.clicked, about: Self.about(ofId: id), action: Self.clickWord(action)))
            // A click on the note that an answer failed opens the tab; it is not a question itself.
            // The same goes for the notes about the Exchange account.
            if id.hasPrefix(NoticeId.failurePrefix) || id == NoticeId.exchange || id.hasPrefix(NoticeId.doubtfulPrefix) || id.hasPrefix(NoticeId.copyPrefix)
                || id.hasPrefix(NoticeId.testPrefix) {
                if action == UNNotificationDefaultActionIdentifier { await self.showSyncTab() }
            } else {
                await self.received(action: action, id: id, stamp: stamp)
            }
        }
        completionHandler()
    }
}

/// Answers macOS for the check that runs outside the app's normal start; see `DeletionNotifier.check`.
private final class TestPresenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var asked = false

    var wasAsked: Bool { lock.withLock { asked } }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        lock.withLock { asked = true }
        completionHandler([.banner, .list, .sound])
    }

    /// A click on the test while the check runs. There is nothing to open here.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}
