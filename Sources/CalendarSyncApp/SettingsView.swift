import SwiftUI
import ServiceManagement
import CalendarSyncCore

/// The tabs of the Settings window. The one shown last is remembered, and the menu can ask for one.
enum SettingsTab: String {
    case accounts, calendars, sync, privacy, log, advanced

    static let storageKey = "settingsTab"

    /// Makes the Settings window open on this tab.
    func select() { UserDefaults.standard.set(rawValue, forKey: Self.storageKey) }
}

struct SettingsView: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @AppStorage(SettingsTab.storageKey) private var tab = SettingsTab.accounts.rawValue

    var body: some View {
        TabView(selection: $tab) {
            AccountsTab().tabItem { Label("Accounts", systemImage: "person.crop.circle") }.tag(SettingsTab.accounts.rawValue)
            CalendarsTab().tabItem { Label("Calendars", systemImage: "calendar") }.tag(SettingsTab.calendars.rawValue)
            SyncTab().tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }.tag(SettingsTab.sync.rawValue)
            PrivacyTab().tabItem { Label("Content & Privacy", systemImage: "eye.slash") }.tag(SettingsTab.privacy.rawValue)
            LogTab().tabItem { Label("Log", systemImage: "doc.text.magnifyingglass") }.tag(SettingsTab.log.rawValue)
            AdvancedTab().tabItem { Label("Advanced", systemImage: "gearshape.2") }.tag(SettingsTab.advanced.rawValue)
        }
        .frame(width: 660, height: 560)
    }
}

// MARK: - Accounts

struct AccountsTab: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @State private var busy: Side?
    @State private var error: String?

    private let internetAccounts = URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension")!
    private let calendarPrivacy = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!

    var body: some View {
        Form {
            Section {
                Picker("Connect through", selection: coordinator.binding(\.microsoft.connection)) {
                    Text("Apple Calendar (recommended)").tag(ConnectionKind.appleCalendar)
                    Text("Microsoft Graph, with my own app registration").tag(ConnectionKind.directAPI)
                }
                if coordinator.config.microsoft.connection == .directAPI {
                    TextField("Application (client) ID", text: coordinator.binding(\.microsoft.clientId))
                        .textFieldStyle(.roundedBorder)
                    TextField("Tenant (common, organizations, or your tenant ID)", text: coordinator.binding(\.microsoft.tenant))
                        .textFieldStyle(.roundedBorder)
                    accountRow(side: .a, signedIn: coordinator.microsoftSignedIn, email: coordinator.config.microsoft.accountEmail,
                               disabled: coordinator.config.microsoft.clientId.trimmingCharacters(in: .whitespaces).isEmpty)
                    Text("Needs a free app registration in Microsoft Entra, which your organisation may not allow. See docs/SETUP-microsoft.md.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Label("Work calendar (Microsoft 365 / Exchange)", systemImage: "building.2")
            }

            Section {
                Picker("Connect through", selection: coordinator.binding(\.google.connection)) {
                    Text("Apple Calendar (recommended)").tag(ConnectionKind.appleCalendar)
                    Text("Google Calendar API, with my own OAuth client").tag(ConnectionKind.directAPI)
                }
                if coordinator.config.google.connection == .directAPI {
                    TextField("OAuth client ID", text: coordinator.binding(\.google.clientId))
                        .textFieldStyle(.roundedBorder)
                    SecureField("OAuth client secret", text: coordinator.binding(\.google.clientSecret))
                        .textFieldStyle(.roundedBorder)
                    accountRow(side: .b, signedIn: coordinator.googleSignedIn, email: coordinator.config.google.accountEmail,
                               disabled: coordinator.config.google.clientId.trimmingCharacters(in: .whitespaces).isEmpty)
                    Text("Needs a free OAuth client in Google Cloud Console. See docs/SETUP-google.md.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Label("Google calendar", systemImage: "globe")
            }

            if coordinator.usesAppleCalendar {
                Section {
                    HStack {
                        switch coordinator.appleCalendarAccess {
                        case .granted:
                            Label("CalendarSync may use your calendars", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Spacer()
                        case .notDetermined:
                            Label("Access not granted yet", systemImage: "xmark.circle").foregroundStyle(.secondary)
                            Spacer()
                            Button("Allow Access…") { Task { await coordinator.requestAppleCalendarAccess() } }
                        case .denied:
                            Label("Access was refused", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            Spacer()
                            Button("Open Privacy Settings") { NSWorkspace.shared.open(calendarPrivacy) }
                        }
                    }
                    HStack {
                        Text("Add your work and Google accounts under Internet Accounts, with Calendars switched on. CalendarSync then works with the calendars Apple Calendar shows, and needs no registration of its own. If new events stop arriving, check Apple Calendar for an account error: CalendarSync only sees what it has stored.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Internet Accounts") { NSWorkspace.shared.open(internetAccounts) }
                    }
                } header: {
                    Label("Apple Calendar", systemImage: "calendar")
                }
            }

            if let error {
                Section {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .task { await coordinator.refreshSignInStatus() }
    }

    @ViewBuilder
    private func accountRow(side: Side, signedIn: Bool, email: String?, disabled: Bool) -> some View {
        HStack {
            if signedIn {
                Label(email ?? "Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label("Not signed in", systemImage: "xmark.circle").foregroundStyle(.secondary)
            }
            Spacer()
            if busy == side {
                ProgressView().controlSize(.small)
                Button("Cancel") { Task { await coordinator.cancelSignIn(); busy = nil } }
            } else if signedIn {
                Button("Sign Out") { Task { await coordinator.signOut(side) } }
            } else {
                Button("Sign In…") { signIn(side) }.disabled(disabled || busy != nil)
            }
        }
    }

    private func signIn(_ side: Side) {
        busy = side
        error = nil
        Task {
            do {
                _ = side == .a ? try await coordinator.signInMicrosoft() : try await coordinator.signInGoogle()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            busy = nil
        }
    }
}

// MARK: - Calendars

struct CalendarsTab: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @State private var microsoftCalendars: [CalendarInfo] = []
    @State private var googleCalendars: [CalendarInfo] = []
    @State private var loading = false
    @State private var error: String?
    @State private var removing: LinkedCalendar?
    @State private var busyRow: String?

    private var config: AppConfig { coordinator.config }
    private var mainInUse: Bool { coordinator.pairsInUse[SyncCoordinator.mainPairId] != nil }
    private var calendarsLoaded: Bool { !coordinator.appleCalendars.isEmpty }

    var body: some View {
        Form {
            Section {
                microsoftPicker
                if config.microsoft.connection == .appleCalendar {
                    selectionNote(config.microsoft.appleCalendarId, locked: !coordinator.pairsInUse.isEmpty)
                }
            } header: {
                Text("Work calendar")
            } footer: {
                Text("Every calendar below syncs with this one. The event counts are for the days set on the Sync tab.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                googlePicker
                if config.google.connection == .appleCalendar {
                    selectionNote(config.google.appleCalendarId, locked: mainInUse)
                }
                Picker("Direction", selection: mainDirection) {
                    ForEach(LinkDirection.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Main Google calendar")
            }

            if coordinator.supportsLinkedCalendars {
                ForEach(config.linked) { row in linkedSection(row) }
            }

            Section {
                HStack {
                    if coordinator.supportsLinkedCalendars {
                        Menu("Add Calendar") {
                            ForEach(addableCalendars) { cal in
                                Button(label(cal)) { coordinator.addLinkedCalendar(cal) }
                            }
                        }
                        .fixedSize()
                        .disabled(addableCalendars.isEmpty)
                    }
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                    Button("Reload Calendars") { Task { await load() } }.disabled(loading)
                }
            } header: {
                if coordinator.supportsLinkedCalendars { Text("More calendars") }
            } footer: {
                if coordinator.supportsLinkedCalendars {
                    Text("Each calendar has its own direction. What its copies show, and whether an edit on a copy goes back to the original, is set per calendar under Content & Privacy. A copy never travels on: events from one of these calendars reach the work calendar and stop there. A calendar you add, or whose direction you change, starts with your next Sync Now.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if coordinator.usesAppleCalendar, coordinator.appleCalendarAccess != .granted {
                Section { Text("Allow access to Apple Calendar on the Accounts tab first.").foregroundStyle(.orange) }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
        .formStyle(.grouped)
        .task { await load() }
        .confirmationDialog(removing.map { "Remove \($0.appleCalendarName) from the sync?" } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { row in
            Button("Remove", role: .destructive) {
                busyRow = row.id
                Task {
                    error = await coordinator.removeLinkedCalendar(row.id)
                    busyRow = nil
                }
            }
        } message: { row in
            Text("The copies made for \(row.appleCalendarName) are deleted. Your own events stay, in the work calendar and in \(row.appleCalendarName).")
        }
    }

    // MARK: Main pair

    @ViewBuilder private var microsoftPicker: some View {
        if config.microsoft.connection == .appleCalendar {
            applePicker(title: "Calendar", selection: config.microsoft.appleCalendarId, locked: !coordinator.pairsInUse.isEmpty) { cal in
                coordinator.updateConfig { $0.microsoft.appleCalendarId = cal?.id; $0.microsoft.appleCalendarName = cal?.name }
            }
        } else {
            calendarPicker(title: "Microsoft 365 calendar", calendars: microsoftCalendars,
                           selection: config.microsoft.calendarId ?? "",
                           fallbackName: config.microsoft.calendarName ?? "Default calendar") { cal in
                coordinator.updateConfig { $0.microsoft.calendarId = cal.isPrimary ? nil : cal.id; $0.microsoft.calendarName = cal.name }
            }
        }
    }

    @ViewBuilder private var googlePicker: some View {
        if config.google.connection == .appleCalendar {
            applePicker(title: "Calendar", selection: config.google.appleCalendarId, locked: mainInUse) { cal in
                coordinator.updateConfig { $0.google.appleCalendarId = cal?.id; $0.google.appleCalendarName = cal?.name }
            }
        } else {
            calendarPicker(title: "Google calendar", calendars: googleCalendars,
                           selection: config.google.calendarId,
                           fallbackName: config.google.calendarName ?? "primary") { cal in
                coordinator.updateConfig { $0.google.calendarId = cal.id; $0.google.calendarName = cal.name }
            }
        }
    }

    /// A change of direction waits for a manual Sync Now, like a first sync: it can mean many new copies.
    private var mainDirection: Binding<LinkDirection> {
        Binding(
            get: { LinkDirection(intoWork: config.sync.bToA.enabled, outOfWork: config.sync.aToB.enabled) },
            set: { direction in
                coordinator.updateConfig {
                    $0.sync.bToA.enabled = direction.intoWork
                    $0.sync.aToB.enabled = direction.outOfWork
                    $0.setupConfirmed = false
                }
            })
    }

    private func exists(_ id: String?) -> Bool {
        coordinator.appleCalendars.contains { $0.id == id }
    }

    /// The name with the number of events, which tells apart calendars with nearly the same name.
    private func label(_ cal: CalendarInfo) -> String {
        let count = coordinator.appleEventCounts[cal.id] ?? 0
        return cal.pickerLabel + (count == 0 ? ", no events" : count == 1 ? ", 1 event" : ", \(count) events")
    }

    /// There is deliberately no preselection: the wrong calendar would receive a lot of copies. Once
    /// copies exist the choice is locked, because they would be left behind in the old calendar.
    private func applePicker(title: String, selection: String?, locked: Bool, onSelect: @escaping (CalendarInfo?) -> Void) -> some View {
        Picker(title, selection: Binding(
            get: { exists(selection) ? selection ?? "" : "" },
            set: { id in onSelect(coordinator.appleCalendars.first { $0.id == id }) }
        )) {
            Text("Choose a calendar…").tag("")
            ForEach(coordinator.appleCalendars.filter(\.canWrite)) { cal in
                Text(label(cal)).tag(cal.id)
            }
        }
        .disabled(locked && exists(selection))
    }

    @ViewBuilder
    private func selectionNote(_ id: String?, locked: Bool) -> some View {
        if calendarsLoaded, let id, !id.isEmpty, !exists(id) {
            Label(locked
                  ? "The calendar chosen before no longer exists in Apple Calendar. Press Remove All Copies… under Advanced, then choose another."
                  : "The calendar chosen before no longer exists in Apple Calendar. Choose another.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        } else if locked {
            Text("Copies have been made for this calendar. To choose another, press Remove All Copies… under Advanced first.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func calendarPicker(title: String, calendars: [CalendarInfo], selection: String, fallbackName: String, onSelect: @escaping (CalendarInfo) -> Void) -> some View {
        if calendars.isEmpty {
            LabeledContent(title) { Text(fallbackName).foregroundStyle(.secondary) }
        } else {
            Picker(title, selection: Binding(
                get: { calendars.first { $0.id == selection || ($0.isPrimary && selection.isEmpty) }?.id ?? calendars.first?.id ?? "" },
                set: { id in if let cal = calendars.first(where: { $0.id == id }) { onSelect(cal) } }
            )) {
                ForEach(calendars) { cal in
                    Text(cal.name + (cal.isPrimary ? " (default)" : "") + (cal.canWrite ? "" : " – read only")).tag(cal.id)
                }
            }
        }
    }

    // MARK: Linked calendars

    private var addableCalendars: [CalendarInfo] {
        coordinator.appleCalendars.filter { cal in
            cal.id != config.microsoft.appleCalendarId && cal.id != config.google.appleCalendarId
                && !config.linked.contains { $0.appleCalendarId == cal.id }
        }
    }

    @ViewBuilder
    private func linkedSection(_ row: LinkedCalendar) -> some View {
        let info = coordinator.appleCalendars.first { $0.id == row.appleCalendarId }
        Section {
            LabeledContent("Calendar") { Text(info.map(label) ?? row.appleCalendarName) }
            if calendarsLoaded, info == nil {
                Label("This calendar no longer exists in Apple Calendar. Remove it here.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Picker("Direction", selection: direction(of: row)) {
                ForEach(row.readOnly ? [LinkDirection.intoWork] : LinkDirection.allCases) { Text($0.label).tag($0) }
            }
            HStack {
                Text(status(of: row)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if busyRow == row.id { ProgressView().controlSize(.small) }
                Button("Remove…", role: .destructive) { removing = row }
                    .disabled(coordinator.isSyncing)
            }
        } header: {
            Text(row.appleCalendarName)
        }
    }

    private func direction(of row: LinkedCalendar) -> Binding<LinkDirection> {
        Binding(
            get: { LinkDirection(intoWork: row.toWork.enabled, outOfWork: row.effectiveFromWork.enabled) },
            set: { direction in
                coordinator.updateConfig { cfg in
                    guard let i = cfg.linked.firstIndex(where: { $0.id == row.id }) else { return }
                    cfg.linked[i].toWork.enabled = direction.intoWork
                    cfg.linked[i].fromWork.enabled = direction.outOfWork
                    cfg.linked[i].confirmed = false
                }
            })
    }

    private func status(of row: LinkedCalendar) -> String {
        var parts: [String] = []
        if row.readOnly { parts.append("Read-only calendar.") }
        if !row.confirmed {
            parts.append("Starts with your next Sync Now.")
        } else if let copies = coordinator.pairsInUse[row.id] {
            parts.append(copies == 1 ? "1 copy so far." : "\(copies) copies so far.")
        }
        return parts.joined(separator: " ")
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        await coordinator.refreshSignInStatus()
        coordinator.refreshStateSummary()
        var problems: [String] = []
        if coordinator.usesAppleCalendar, let problem = await coordinator.refreshAppleCalendars() {
            problems.append("Apple Calendar: \(problem)")
        }
        if config.microsoft.connection == .directAPI, coordinator.microsoftSignedIn {
            do { microsoftCalendars = try await coordinator.microsoftAccount().listCalendars() }
            catch { problems.append("Microsoft: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)") }
        }
        if config.google.connection == .directAPI, coordinator.googleSignedIn {
            do { googleCalendars = try await coordinator.googleAccount().listCalendars() }
            catch { problems.append("Google: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)") }
        }
        if !problems.isEmpty { self.error = problems.joined(separator: "\n") }
    }
}

// MARK: - Sync

/// One deletion that waits for the user: what is left, what happened, and the two choices.
struct DeletionCheckRow: View {
    let check: DeletionCheck
    let disabled: Bool
    let decide: (DeletionDecision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(check.shownTitle).fontWeight(.semibold).lineLimit(2)
                Spacer()
                Text(DeletionCheck.when(check.entry.time)).foregroundStyle(.secondary)
            }
            Text(check.explanation).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(check.label(for: .delete), role: .destructive) { decide(.delete) }
                Button(check.label(for: .keep)) { decide(.keep) }
                Spacer()
            }
            .disabled(disabled)
        }
        .padding(.vertical, 3)
    }
}

/// One copy Exchange has not confirmed: which event, what the app knows, and the two answers.
struct CopyCheckRow: View {
    let check: CopyCheck
    let disabled: Bool
    let answer: (CopyAnswer) -> Void
    @State private var confirmingRemake = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(check.shownTitle).fontWeight(.semibold).lineLimit(2)
                Spacer()
                Text(check.when()).foregroundStyle(.secondary)
            }
            Text(check.explanation).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(CopyCheck.label(for: .isThere)) { answer(.isThere) }
                // Making a copy again that is there after all can leave two, so this one asks back.
                Button(CopyCheck.label(for: .makeAgain)) { confirmingRemake = true }
                    .confirmationDialog("Make the copy of \"\(check.shownTitle)\" again?", isPresented: $confirmingRemake) {
                        Button("Make It Again") { answer(.makeAgain) }
                    } message: {
                        Text("Only if Outlook does not show it on that day. If it is there after all, Outlook may show it twice afterwards.")
                    }
                Spacer()
            }
            .disabled(disabled)
        }
        .padding(.vertical, 3)
    }
}

/// A copy the user told the app to make again, until a sync has done so. The answer can be taken back.
struct CopyRemakeRow: View {
    let remake: CopyCheck
    let disabled: Bool
    let withdraw: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(remake.shownTitle).fontWeight(.semibold).lineLimit(2)
                Spacer()
                Text(remake.when()).foregroundStyle(.secondary)
            }
            Text("You did not find this copy in Outlook. The next sync deletes it on this Mac and writes it again in \(remake.copyCalendar).")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Don't Make It Again") { withdraw() }
                Spacer()
            }
            .disabled(disabled)
        }
        .padding(.vertical, 3)
    }
}

struct SyncTab: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @State private var previewReport: SyncReport?
    @State private var previewing = false
    @State private var checkError: String?
    @State private var copyCheckError: String?
    @State private var confirmingAllCopies = false
    @ObservedObject private var notifier = DeletionNotifier.shared

    private let intervals = [1, 2, 5, 10, 15, 30, 60]

    /// The newer of the last preview and the last real run, so that a sync, manual or automatic, is
    /// never hidden behind an older preview.
    private var shownReport: SyncReport? {
        guard let preview = previewReport else { return coordinator.lastReport }
        guard let last = coordinator.lastReport else { return preview }
        return last.started > preview.started ? last : preview
    }

    /// Linked calendars that only start with a manual sync.
    private var waitingCalendars: [String] {
        coordinator.activeLinkedCalendars.filter { !$0.confirmed }.map(\.appleCalendarName)
    }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        Form {
            if !coordinator.deletionChecks.isEmpty {
                Section {
                    ForEach(coordinator.deletionChecks) { check in
                        DeletionCheckRow(check: check, disabled: coordinator.isSyncing) { decision in
                            Task { checkError = await coordinator.decide(check, decision) }
                        }
                    }
                    // A deleted series leaves one line per date. Copies can go in one step, originals never.
                    let copies = coordinator.deletionChecks.filter { $0.entry.kind == .originalGone }
                    if copies.count > 1 {
                        Button("Delete All \(copies.count) Copies…") { confirmingAllCopies = true }
                            .disabled(coordinator.isSyncing)
                            .confirmationDialog("Delete the \(copies.count) copies whose originals are gone?", isPresented: $confirmingAllCopies) {
                                Button("Delete \(copies.count) Copies", role: .destructive) {
                                    Task { checkError = await coordinator.decide(copies, .delete) }
                                }
                            } message: {
                                Text("No original is deleted by this.")
                            }
                    }
                    if let checkError {
                        Text(checkError).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                } header: {
                    Text("Deleted events waiting for your check")
                } footer: {
                    Text("One event of a pair was deleted. The other one stays exactly as it is until you choose. A kept event stays in its calendar and is no longer synced. Everything else keeps syncing meanwhile.")
                }
            }
            if !coordinator.copyChecks.isEmpty || !coordinator.copyRemakes.isEmpty {
                Section {
                    ForEach(coordinator.copyChecks) { check in
                        CopyCheckRow(check: check, disabled: coordinator.isSyncing) { answer in
                            copyCheckError = coordinator.answer(check, answer)
                        }
                    }
                    ForEach(coordinator.copyRemakes) { remake in
                        CopyRemakeRow(remake: remake, disabled: coordinator.isSyncing) {
                            copyCheckError = coordinator.withdraw(remake)
                        }
                    }
                    if let copyCheckError {
                        Text(copyCheckError).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                } header: {
                    Text("Copies Exchange has not confirmed")
                } footer: {
                    Text("The app cannot tell whether such a copy has arrived, so it leaves it alone until you answer. It never makes a copy again by itself: if the first one is there after all, there would be two. While two of these questions are open, no new copies go into that calendar.")
                }
            }
            Section("Schedule") {
                Picker("Sync every", selection: coordinator.binding(\.intervalMinutes)) {
                    ForEach(intervals, id: \.self) { m in Text(m == 1 ? "minute" : "\(m) minutes").tag(m) }
                }
                Toggle("Automatic sync enabled", isOn: Binding(
                    get: { coordinator.config.autoSync },
                    set: { on in
                        coordinator.updateConfig { $0.autoSync = on }
                        if on { coordinator.startScheduler(initialDelay: 2) } else { coordinator.stopScheduler() }
                    }))
                Stepper("Days into the past: \(coordinator.config.sync.window.pastDays)", value: coordinator.binding(\.sync.window.pastDays), in: 0...60)
                Stepper("Days into the future: \(coordinator.config.sync.window.futureDays)", value: coordinator.binding(\.sync.window.futureDays), in: 1...365, step: 5)
            }
            Section("Conflicts and deletions") {
                Picker("When both sides were edited", selection: coordinator.binding(\.sync.conflictPolicy)) {
                    ForEach(ConflictPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("When an original is deleted", selection: coordinator.binding(\.sync.originDeletionPolicy)) {
                    ForEach(OriginDeletionPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Picker("When a synced copy is deleted", selection: coordinator.binding(\.sync.copyDeletionPolicy)) {
                    ForEach(CopyDeletionPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Text("With Ask me, the other event stays where it is, and the question appears at the top of this tab. A meeting with other people is never deleted.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Show a notification for every deleted event", isOn: coordinator.binding(\.notifyDeletions))
                // What macOS makes of the app's notifications, as its own settings say. The app
                // cannot see the screen, so this and the test below are how the user finds out.
                // The warning also with the switch off: a question about a copy, and the note that
                // the sync waits for Exchange, are notifications too.
                if let advice = notifier.allowance?.advice, advice.isWarning {
                    Text(advice.text).font(.caption).foregroundStyle(.orange)
                } else {
                    Text(notifier.allowance?.advice.text
                         ?? "Each deleted event gets a notification of its own with the same two answers. Its question stays at the top of this tab until it is answered.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Show a Test Notification") { Task { await notifier.showTest() } }
                    .disabled(notifier.isTesting)
                if let result = notifier.testResult {
                    Text(result).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Toggle("Double-check before deleting a copy (recommended)", isOn: coordinator.binding(\.sync.verifyDeletions))
                Toggle("Remove stray copies whose original no longer exists", isOn: coordinator.binding(\.sync.cleanUpOrphans))
                Toggle("Allow mass deletion (disables the safety stop)", isOn: coordinator.binding(\.sync.allowMassDeletion))
            }
            Section("Run") {
                HStack {
                    Button("Sync Now") {
                        // The result shown below must be this run's, not an earlier preview's.
                        previewReport = nil
                        Task { await coordinator.syncNow() }
                    }
                    .disabled(coordinator.isSyncing || !coordinator.isReadyToSync)
                    Button("Preview (dry run)") {
                        previewing = true
                        Task { previewReport = await coordinator.syncNow(dryRun: true); previewing = false }
                    }
                    .disabled(coordinator.isSyncing || !coordinator.isReadyToSync)
                    if coordinator.isSyncing || previewing { ProgressView().controlSize(.small) }
                    Spacer()
                }
                exchangeLines
                if !coordinator.isReadyToSync {
                    ForEach(coordinator.setupProblems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                } else if !coordinator.config.setupConfirmed {
                    Text("Nothing is written until you press Sync Now. After that, syncing runs automatically. Check Preview and the Content & Privacy tab first. Events that are already on the other calendar are left alone.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if !waitingCalendars.isEmpty {
                    Text("Waiting for your next Sync Now: \(waitingCalendars.joined(separator: ", ")). Automatic sync leaves a calendar out until then, so check Preview first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let r = shownReport {
                    Text(r.dryRun ? "Preview from \(Self.time(r.started)). Nothing was changed."
                         : r.held ? "Waited at \(Self.time(r.started)). Nothing was read or changed."
                         : "Synced at \(Self.time(r.started)).")
                        .font(.caption).foregroundStyle(.secondary)
                    // Why a sync waited stands above already.
                    if !r.held || !coordinator.exchangeStatus.holdsWrites { Text(r.summaryLine).font(.callout) }
                    if r.parts.count > 1 {
                        ForEach(r.parts, id: \.self) { Text($0).font(.caption) }
                    }
                    if !r.actions.isEmpty {
                        // What gets written comes first, what is left alone after it.
                        let ordered = r.actions.filter { !$0.hasPrefix("Leave alone") } + r.actions.filter { $0.hasPrefix("Leave alone") }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(ordered.prefix(500).enumerated()), id: \.offset) { _, a in
                                    Text(a).font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 240)
                    }
                    ForEach(Array(r.issues.prefix(10).enumerated()), id: \.offset) { _, i in
                        Text("\(i.subject): \(i.message)").font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
        // The permission may have been changed in System Settings since the tab was last shown.
        .task { await notifier.refreshPermission() }
    }

    /// What the app knows about reaching Exchange, and what waits because of it. Nothing is shown
    /// when no calendar of the sync belongs to an Exchange account.
    @ViewBuilder
    private var exchangeLines: some View {
        switch coordinator.exchangeStatus {
        case .notWatched:
            EmptyView()
        case .reached(let checkedAt):
            Text("macOS reached Exchange at \(Self.time(checkedAt)). The app looks before every sync and writes only then.")
                .font(.caption).foregroundStyle(.secondary)
        case .unreachable(_, let checkedAt):
            Label("macOS could not reach Exchange at \(Self.time(checkedAt)), so nothing is synced. If the Exchange account asks for its password, sign in under System Settings, Internet Accounts. The next sync looks again.",
                  systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .unknown(let reason, let checkedAt):
            Label("At \(Self.time(checkedAt)) the app could not tell whether macOS reaches Exchange, so nothing is synced: \(reason). The check can be switched off under Advanced.",
                  systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
        }
        if coordinator.unconfirmedCopies > 0 {
            let count = coordinator.unconfirmedCopies
            Text(count == 1 ? "1 copy is not confirmed as arrived at Exchange yet. The app looks again shortly."
                 : "\(count) copies are not confirmed as arrived at Exchange yet. The app looks again shortly.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let report = coordinator.lastReport, !report.dryRun, report.deferred > 0 {
            let count = report.deferred
            if coordinator.copyChecks.isEmpty {
                Text(count == 1 ? "1 new copy waits until Exchange has taken the first ones. The next sync goes on with it."
                     : "\(count) new copies wait until Exchange has taken the first ones. The next sync goes on with them.")
                    .font(.caption).foregroundStyle(.orange)
            } else {
                Text(count == 1 ? "1 new copy waits, because Exchange has not confirmed earlier ones. Answer the questions at the top of this tab."
                     : "\(count) new copies wait, because Exchange has not confirmed earlier ones. Answer the questions at the top of this tab.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        ForEach(Array(coordinator.doubtfulWrites.suffix(5).enumerated()), id: \.offset) { _, action in
            Text("May not have reached Exchange: \(action). Compare this event with Outlook.")
                .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
        }
    }
}

// MARK: - Content & Privacy

struct PrivacyTab: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @State private var pairId: String
    @State private var intoWork: Bool

    init(pairId: String = SyncCoordinator.mainPairId, intoWork: Bool = false) {
        _pairId = State(initialValue: pairId)
        _intoWork = State(initialValue: intoWork)
    }

    var body: some View {
        let config = coordinator.config
        let linked = coordinator.supportsLinkedCalendars ? config.linked : []
        let row = linked.first { $0.id == pairId }
        let pair = row?.id ?? SyncCoordinator.mainPairId
        let name = row?.appleCalendarName ?? "Google"
        VStack(spacing: 0) {
            if !linked.isEmpty {
                Picker("Calendar", selection: $pairId) {
                    Text(config.google.appleCalendarName ?? config.google.calendarName ?? "Google calendar").tag(SyncCoordinator.mainPairId)
                    ForEach(linked) { Text($0.appleCalendarName).tag($0.id) }
                }
                .padding([.horizontal, .top])
            }
            Picker("", selection: $intoWork) {
                Text("Work → \(name)").tag(false)
                Text("\(name) → Work").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding([.horizontal, .top])
            DirectionForm(pairId: pair, intoWork: intoWork,
                          originUsesAppleCalendar: row != nil || (intoWork ? config.google.connection : config.microsoft.connection) == .appleCalendar,
                          copyUsesAppleCalendar: row != nil || (intoWork ? config.microsoft.connection : config.google.connection) == .appleCalendar,
                          originReadOnly: intoWork && row?.readOnly == true)
                .id("\(pair)-\(intoWork)")
        }
        .onChange(of: pairId) { _, selected in
            // Open on the direction that is in use for that calendar.
            let into = coordinator.directionOptions(pairId: selected, intoWork: true).enabled
            let out = coordinator.directionOptions(pairId: selected, intoWork: false).enabled
            if into != out { intoWork = into }
        }
    }
}

/// The settings of one direction of one calendar pair.
struct DirectionForm: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    let pairId: String
    let intoWork: Bool
    let originUsesAppleCalendar: Bool
    let copyUsesAppleCalendar: Bool
    /// The originals are in a calendar that cannot be written to.
    let originReadOnly: Bool

    private var options: DirectionOptions { coordinator.directionOptions(pairId: pairId, intoWork: intoWork) }

    private func update(_ change: (inout DirectionOptions) -> Void) {
        coordinator.updateDirectionOptions(pairId: pairId, intoWork: intoWork, change)
    }

    private func bind<T: Equatable>(_ kp: WritableKeyPath<DirectionOptions, T>) -> Binding<T> {
        Binding(get: { options[keyPath: kp] }, set: { value in update { $0[keyPath: kp] = value } })
    }

    var body: some View {
        Form {
            if !options.enabled {
                Section {
                    Label("Nothing is copied in this direction. It is switched off for this calendar on the Calendars tab.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
            Section("What the copy shows") {
                Picker("Title", selection: Binding(
                    get: { options.titleMode.kind },
                    set: { kind in update { $0.titleMode = TitleMode.make(kind: kind, text: options.titleMode.text) } })) {
                    ForEach(TitleModeKind.allCases) { Text($0.label).tag($0) }
                }
                if options.titleMode.kind != .verbatim {
                    TextField(options.titleMode.kind == .fixed ? "Text shown instead of the title" : "Prefix", text: Binding(
                        get: { options.titleMode.text },
                        set: { text in update { $0.titleMode = TitleMode.make(kind: options.titleMode.kind, text: text) } }))
                        .textFieldStyle(.roundedBorder)
                }
                Toggle("Copy description / notes", isOn: bind(\.copyDescription))
                Toggle("Copy location", isOn: bind(\.copyLocation))
                Toggle("List organizer and attendees in the description", isOn: bind(\.appendAttendees))
                Toggle("Add a link to the original event", isOn: bind(\.appendOriginLink))
                    .disabled(originUsesAppleCalendar)
                Toggle("Copy free/busy status (otherwise always busy)", isOn: bind(\.copyAvailability))
                Toggle("Mark copies as private", isOn: bind(\.markPrivate))
                    .disabled(copyUsesAppleCalendar)
                if copyUsesAppleCalendar {
                    Text("Apple Calendar cannot mark events as private. Anyone who can read this calendar can read what the copy shows, so use a fixed title if that matters.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Reminders", selection: Binding(
                    get: { options.reminders.kind },
                    set: { kind in update { $0.reminders = ReminderMode.make(kind: kind, minutes: options.reminders.minutes) } })) {
                    ForEach(ReminderKind.allCases) { Text($0.label).tag($0) }
                }
                if options.reminders.kind == .fixed {
                    Stepper("\(options.reminders.minutes) minutes before", value: Binding(
                        get: { options.reminders.minutes },
                        set: { minutes in update { $0.reminders = .fixed(minutes: minutes) } }), in: 0...1440, step: 5)
                }
            }
            Section("Which events are copied") {
                Toggle("Skip events marked private / confidential", isOn: bind(\.skipPrivate))
                    .disabled(originUsesAppleCalendar)
                if originUsesAppleCalendar {
                    Text("Apple Calendar does not report which events are private, so they are copied like any other event. Use a fixed title, or skip them by title below.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Skip events that show as free", isOn: bind(\.skipFree))
                Toggle("Skip all-day events", isOn: bind(\.skipAllDay))
                Toggle("Skip meetings I declined", isOn: bind(\.skipDeclined))
                Toggle("Skip meetings I have not accepted yet", isOn: bind(\.skipTentative))
                TextField("Skip titles matching this regular expression", text: Binding(
                    get: { options.ignoreTitlePattern ?? "" },
                    set: { text in update { $0.ignoreTitlePattern = text.isEmpty ? nil : text } }))
                    .textFieldStyle(.roundedBorder)
            }
            Section("Editing copies") {
                Toggle("Edits made on the copy are written back to the original", isOn: bind(\.allowEditsOnCopy))
                    .disabled(originReadOnly)
                Text(originReadOnly
                     ? "The originals are in a read-only calendar, so an edit on a copy is undone on the next sync."
                     : options.allowEditsOnCopy
                     ? "The time flows back, as do the title and location when the copy shows them unchanged. A meeting with other people is never changed, so nobody gets an email: its copy is put back instead. Changes to a copy's notes are ignored."
                     : "Off: CalendarSync never changes the originals. If you edit a copy, the edit is undone on the next sync, so make changes in the original.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Log

struct LogTab: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @State private var minimum: LogLevel = .info

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("Show", selection: $minimum) {
                    ForEach([LogLevel.debug, .info, .warning, .error], id: \.self) { Text($0.label2).tag($0) }
                }
                .frame(width: 180)
                Spacer()
                Button("Copy") {
                    let text = entries.map { "\(ISO8601.string($0.time)) \($0.level.label) \($0.message)" }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Reveal File") { NSWorkspace.shared.activateFileViewerSelecting([coordinator.paths.logURL]) }
                Button("Clear") { coordinator.logger.clear() }
            }
            .padding([.horizontal, .top])
            List(entries.reversed()) { e in
                HStack(alignment: .top, spacing: 8) {
                    Text(Self.time.string(from: e.time)).foregroundStyle(.secondary)
                    Text(e.level.label).foregroundStyle(color(e.level)).frame(width: 46, alignment: .leading)
                    Text(e.message).textSelection(.enabled)
                }
                .font(.caption.monospaced())
            }
        }
        .id(coordinator.logTick / 1) // refresh with new entries
    }

    private var entries: [LogEntry] { coordinator.logger.entries.filter { $0.level >= minimum } }

    private func color(_ l: LogLevel) -> Color {
        switch l {
        case .debug: return .secondary
        case .info: return .primary
        case .warning: return .orange
        case .error: return .red
        }
    }
}

// MARK: - Advanced

struct AdvancedTab: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?
    @State private var confirmReset = false
    @State private var confirmRemove = false
    @State private var removeResult: String?

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Launch CalendarSync at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                            launchError = nil
                        } catch {
                            launchError = error.localizedDescription
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }))
                if let launchError {
                    Text(launchError).font(.caption).foregroundStyle(.red)
                    Text("Login items only work when the app runs from a stable location such as /Applications.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Look whether macOS reaches Exchange before every sync (recommended)", isOn: coordinator.binding(\.checkExchange))
            } header: {
                Text("Exchange account")
            } footer: {
                Text("A copy written while macOS has lost the sign-in of an Exchange account stays on this Mac and is not sent later. So the app syncs only after macOS has come back from Exchange without an error. It lets new copies in a few at a time until one carries the server's id, and asks you about a copy that Exchange does not confirm. It reads all this from Apple Calendar's own notes, whose names are Apple's. Switch this off only if the check itself stops working, for example after a macOS update.")
            }
            Section("Diagnostics") {
                Picker("Log level", selection: coordinator.binding(\.logLevel)) {
                    ForEach([LogLevel.debug, .info, .warning, .error], id: \.self) { Text($0.label2).tag($0) }
                }
                LabeledContent("Synced pairs", value: "\(coordinator.stateSummary.pairs)")
                LabeledContent("Data folder") {
                    Button(coordinator.paths.supportDirectory.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([coordinator.paths.supportDirectory])
                    }
                    .buttonStyle(.link)
                }
            }
            Section("Maintenance") {
                Button("Remove All Copies…", role: .destructive) { confirmRemove = true }
                    .disabled(coordinator.isSyncing)
                    .confirmationDialog("Delete every copy CalendarSync made?", isPresented: $confirmRemove) {
                        Button("Remove All Copies", role: .destructive) {
                            Task {
                                let r = await coordinator.removeAllCopies()
                                removeResult = r.map { $0.fatalError ?? $0.issues.first?.message ?? "\($0.deleted) copies removed. Automatic sync is waiting for your next Sync Now." }
                            }
                        }
                    } message: {
                        Text("Copies are deleted from every calendar that takes part in the sync. Your own events are not touched. Automatic sync then waits until you press Sync Now again, and you can choose other calendars.")
                    }
                if let removeResult {
                    Text(removeResult).font(.caption).foregroundStyle(.secondary)
                }
                Button("Reset Sync State…", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Forget all pairings between events?", isPresented: $confirmReset) {
                        Button("Reset", role: .destructive) { try? coordinator.resetState() }
                    } message: {
                        Text("Existing copies stay in the calendars and are re-linked on the next sync using the markers stored on them. Nothing is deleted. To switch to other calendars, use Remove All Copies instead.")
                    }
            }
        }
        .formStyle(.grouped)
    }
}
