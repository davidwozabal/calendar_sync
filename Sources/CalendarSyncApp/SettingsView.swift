import SwiftUI
import ServiceManagement
import CalendarSyncCore

struct SettingsView: View {
    @EnvironmentObject private var coordinator: SyncCoordinator

    var body: some View {
        TabView {
            AccountsTab().tabItem { Label("Accounts", systemImage: "person.crop.circle") }
            CalendarsTab().tabItem { Label("Calendars", systemImage: "calendar") }
            SyncTab().tabItem { Label("Sync", systemImage: "arrow.triangle.2.circlepath") }
            PrivacyTab().tabItem { Label("Content & Privacy", systemImage: "eye.slash") }
            LogTab().tabItem { Label("Log", systemImage: "doc.text.magnifyingglass") }
            AdvancedTab().tabItem { Label("Advanced", systemImage: "gearshape.2") }
        }
        .frame(width: 660, height: 560)
    }
}

// MARK: - Accounts

struct AccountsTab: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @State private var busy: Side?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("Application (client) ID", text: coordinator.binding(\.microsoft.clientId))
                    .textFieldStyle(.roundedBorder)
                TextField("Tenant (common, organizations, or your tenant ID)", text: coordinator.binding(\.microsoft.tenant))
                    .textFieldStyle(.roundedBorder)
                accountRow(side: .a, signedIn: coordinator.microsoftSignedIn, email: coordinator.config.microsoft.accountEmail,
                           disabled: coordinator.config.microsoft.clientId.trimmingCharacters(in: .whitespaces).isEmpty)
                Text("Register a free app in the Microsoft Entra admin center (Mobile and desktop application, redirect URI http://localhost/callback, delegated permission Calendars.ReadWrite). See docs/SETUP-microsoft.md.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label("Microsoft 365 / Exchange Online", systemImage: "building.2")
            }

            Section {
                TextField("OAuth client ID", text: coordinator.binding(\.google.clientId))
                    .textFieldStyle(.roundedBorder)
                SecureField("OAuth client secret", text: coordinator.binding(\.google.clientSecret))
                    .textFieldStyle(.roundedBorder)
                accountRow(side: .b, signedIn: coordinator.googleSignedIn, email: coordinator.config.google.accountEmail,
                           disabled: coordinator.config.google.clientId.trimmingCharacters(in: .whitespaces).isEmpty)
                Text("Create a free OAuth client of type “Desktop app” in Google Cloud Console, enable the Google Calendar API and publish the consent screen (otherwise sign-in expires after 7 days). See docs/SETUP-google.md.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Label("Google Calendar", systemImage: "globe")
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

    var body: some View {
        Form {
            Section {
                calendarPicker(title: "Microsoft 365 calendar", calendars: microsoftCalendars,
                               selection: coordinator.config.microsoft.calendarId ?? "",
                               fallbackName: coordinator.config.microsoft.calendarName ?? "Default calendar") { cal in
                    coordinator.updateConfig { $0.microsoft.calendarId = cal.isPrimary ? nil : cal.id; $0.microsoft.calendarName = cal.name }
                }
                calendarPicker(title: "Google calendar", calendars: googleCalendars,
                               selection: coordinator.config.google.calendarId,
                               fallbackName: coordinator.config.google.calendarName ?? "primary") { cal in
                    coordinator.updateConfig { $0.google.calendarId = cal.id; $0.google.calendarName = cal.name }
                }
                HStack {
                    Button("Reload Calendars") { Task { await load() } }
                        .disabled(loading || !(coordinator.microsoftSignedIn || coordinator.googleSignedIn))
                    if loading { ProgressView().controlSize(.small) }
                    Spacer()
                }
            } header: {
                Text("Which calendars to keep in sync")
            } footer: {
                Text("Events from the Microsoft calendar are copied into the Google calendar and vice versa, according to the Sync and Content & Privacy settings. Using your main calendars is fine: copies are tagged so the app never mistakes them for your own events.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error {
                Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
        .formStyle(.grouped)
        .task { await load() }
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

    private func load() async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        var problems: [String] = []
        if coordinator.microsoftSignedIn {
            do { microsoftCalendars = try await coordinator.microsoftAccount().listCalendars() }
            catch { problems.append("Microsoft: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)") }
        }
        if coordinator.googleSignedIn {
            do { googleCalendars = try await coordinator.googleAccount().listCalendars() }
            catch { problems.append("Google: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)") }
        }
        if !problems.isEmpty { self.error = problems.joined(separator: "\n") }
    }
}

// MARK: - Sync

struct SyncTab: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @State private var previewReport: SyncReport?
    @State private var previewing = false

    private let intervals = [1, 2, 5, 10, 15, 30, 60]

    var body: some View {
        Form {
            Section("Directions") {
                Toggle("Copy Microsoft 365 events into Google", isOn: coordinator.binding(\.sync.aToB.enabled))
                Toggle("Copy Google events into Microsoft 365", isOn: coordinator.binding(\.sync.bToA.enabled))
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
                Picker("When a synced copy is deleted", selection: coordinator.binding(\.sync.copyDeletionPolicy)) {
                    ForEach(CopyDeletionPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Double-check before deleting a copy (recommended)", isOn: coordinator.binding(\.sync.verifyDeletions))
                Toggle("Remove stray copies whose original no longer exists", isOn: coordinator.binding(\.sync.cleanUpOrphans))
                Toggle("Allow mass deletion (disables the safety stop)", isOn: coordinator.binding(\.sync.allowMassDeletion))
            }
            Section("Run") {
                HStack {
                    Button("Sync Now") { Task { await coordinator.syncNow() } }
                        .disabled(coordinator.isSyncing || !coordinator.isReadyToSync)
                    Button("Preview (dry run)") {
                        previewing = true
                        Task { previewReport = await coordinator.syncNow(dryRun: true); previewing = false }
                    }
                    .disabled(coordinator.isSyncing || !coordinator.isReadyToSync)
                    if coordinator.isSyncing || previewing { ProgressView().controlSize(.small) }
                    Spacer()
                }
                if !coordinator.isReadyToSync {
                    ForEach(coordinator.setupProblems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                if let r = previewReport ?? coordinator.lastReport {
                    Text(r.summaryLine).font(.callout)
                    if !r.actions.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(r.actions.prefix(200).enumerated()), id: \.offset) { _, a in
                                    Text(a).font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 120)
                    }
                    ForEach(Array(r.issues.prefix(10).enumerated()), id: \.offset) { _, i in
                        Text("\(i.subject): \(i.message)").font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Content & Privacy

struct PrivacyTab: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    @State private var side: Side = .a

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $side) {
                Text("Microsoft 365 → Google").tag(Side.a)
                Text("Google → Microsoft 365").tag(Side.b)
            }
            .pickerStyle(.segmented)
            .padding([.horizontal, .top])
            DirectionForm(keyPath: coordinator.directionKeyPath(side))
                .id(side)
        }
    }
}

struct DirectionForm: View {
    @EnvironmentObject private var coordinator: SyncCoordinator
    let keyPath: WritableKeyPath<AppConfig, DirectionOptions>

    private var options: DirectionOptions { coordinator.config[keyPath: keyPath] }

    private func bind<T: Equatable>(_ kp: WritableKeyPath<DirectionOptions, T>) -> Binding<T> {
        coordinator.binding(keyPath.appending(path: kp))
    }

    var body: some View {
        Form {
            Section("What the copy shows") {
                Picker("Title", selection: Binding(
                    get: { options.titleMode.kind },
                    set: { kind in coordinator.updateConfig { $0[keyPath: keyPath].titleMode = TitleMode.make(kind: kind, text: options.titleMode.text) } })) {
                    ForEach(TitleModeKind.allCases) { Text($0.label).tag($0) }
                }
                if options.titleMode.kind != .verbatim {
                    TextField(options.titleMode.kind == .fixed ? "Text shown instead of the title" : "Prefix", text: Binding(
                        get: { options.titleMode.text },
                        set: { t in coordinator.updateConfig { $0[keyPath: keyPath].titleMode = TitleMode.make(kind: options.titleMode.kind, text: t) } }))
                        .textFieldStyle(.roundedBorder)
                }
                Toggle("Copy description / notes", isOn: bind(\.copyDescription))
                Toggle("Copy location", isOn: bind(\.copyLocation))
                Toggle("List organizer and attendees in the description", isOn: bind(\.appendAttendees))
                Toggle("Add a link to the original event", isOn: bind(\.appendOriginLink))
                Toggle("Copy free/busy status (otherwise always busy)", isOn: bind(\.copyAvailability))
                Toggle("Mark copies as private", isOn: bind(\.markPrivate))
                Picker("Reminders", selection: Binding(
                    get: { options.reminders.kind },
                    set: { kind in coordinator.updateConfig { $0[keyPath: keyPath].reminders = ReminderMode.make(kind: kind, minutes: options.reminders.minutes) } })) {
                    ForEach(ReminderKind.allCases) { Text($0.label).tag($0) }
                }
                if options.reminders.kind == .fixed {
                    Stepper("\(options.reminders.minutes) minutes before", value: Binding(
                        get: { options.reminders.minutes },
                        set: { m in coordinator.updateConfig { $0[keyPath: keyPath].reminders = .fixed(minutes: m) } }), in: 0...1440, step: 5)
                }
            }
            Section("Which events are copied") {
                Toggle("Skip events marked private / confidential", isOn: bind(\.skipPrivate))
                Toggle("Skip events that show as free", isOn: bind(\.skipFree))
                Toggle("Skip all-day events", isOn: bind(\.skipAllDay))
                Toggle("Skip meetings I declined", isOn: bind(\.skipDeclined))
                Toggle("Skip meetings I have not accepted yet", isOn: bind(\.skipTentative))
                TextField("Skip titles matching this regular expression", text: Binding(
                    get: { options.ignoreTitlePattern ?? "" },
                    set: { t in coordinator.updateConfig { $0[keyPath: keyPath].ignoreTitlePattern = t.isEmpty ? nil : t } }))
                    .textFieldStyle(.roundedBorder)
            }
            Section("Editing copies") {
                Toggle("Edits made on the copy are written back to the original", isOn: bind(\.allowEditsOnCopy))
                Text("Only fields that are mirrored verbatim can flow back (time always; title, location, description and free/busy when they are copied unchanged). Other edits on a copy are reverted.")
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
                Button("Reset Sync State…", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Forget all pairings between events?", isPresented: $confirmReset) {
                        Button("Reset", role: .destructive) { try? coordinator.resetState() }
                    } message: {
                        Text("Existing copies stay in both calendars and are re-linked on the next sync using the tags stored on them. Nothing is deleted.")
                    }
            }
        }
        .formStyle(.grouped)
    }
}
