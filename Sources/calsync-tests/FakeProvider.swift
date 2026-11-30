import Foundation
import CalendarSyncCore

/// In-memory calendar used by the engine tests.
class FakeProvider: CalendarProvider, @unchecked Sendable {
    let side: Side
    let displayName: String
    private let lock = NSLock()
    private var storage: [String: SyncEvent] = [:]
    private var counter = 0
    var calls: [String] = []
    /// If set, applied to events on store (simulates server-side normalisation).
    var mutateOnStore: ((SyncEvent) -> SyncEvent)?
    var failNextCall: Error?
    /// Armed after the next list call, so that the failure hits a write.
    var failAfterListing: Error?
    /// Hits the next create only.
    var failNextCreate: Error?
    var clock: Date = Date(timeIntervalSince1970: 1_800_000_000)

    init(side: Side, name: String) {
        self.side = side
        self.displayName = name
    }

    private func sync<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    // Test helpers -------------------------------------------------------

    @discardableResult
    func add(_ event: SyncEvent) -> SyncEvent {
        try! sync {
            var e = event
            if e.id == nil { counter += 1; e.id = "\(side.rawValue)-\(counter)" }
            if e.lastModified == nil { e.lastModified = clock }
            storage[e.id!] = e
            return e
        }
    }

    func remove(_ id: String) {
        try! sync { storage.removeValue(forKey: id) }
    }

    /// Simulates a server or Apple Calendar assigning a new id to an existing event.
    func rename(_ id: String, to newId: String) {
        try! sync {
            guard var e = storage.removeValue(forKey: id) else { return }
            e.id = newId
            storage[newId] = e
        }
    }

    /// Events in other calendars of the same account.
    var related: [SyncEvent] = []
    func relatedEvents(in window: DateInterval) async throws -> [SyncEvent] { related }

    /// What this fake calendar claims it can store; see `CalendarProvider.storedForm(of:)`.
    var storedFormHook: ((SyncEvent) -> SyncEvent)?
    func storedForm(of event: SyncEvent) -> SyncEvent { storedFormHook?(event) ?? event }

    func event(_ id: String) -> SyncEvent? {
        try! sync { storage[id] }
    }

    var all: [SyncEvent] {
        try! sync { storage.values.sorted { ($0.id ?? "") < ($1.id ?? "") } }
    }

    var copies: [SyncEvent] { all.filter { $0.syncTag != nil } }
    var origins: [SyncEvent] { all.filter { $0.syncTag == nil } }

    /// Simulates a user edit: bumps lastModified.
    func edit(_ id: String, _ change: (inout SyncEvent) -> Void) {
        try! sync {
            guard var e = storage[id] else { return }
            change(&e)
            clock = clock.addingTimeInterval(60)
            e.lastModified = clock
            storage[id] = e
        }
    }

    private func checkFailure() throws {
        if let f = failNextCall { failNextCall = nil; throw f }
    }

    // CalendarProvider ---------------------------------------------------

    func listEvents(in window: DateInterval) async throws -> [SyncEvent] {
        try sync {
            calls.append("list")
            try checkFailure()
            if let f = failAfterListing { failNextCall = f; failAfterListing = nil }
            return storage.values.filter { e in
                !e.isCancelled && DateInterval(start: e.time.startInstant, end: max(e.time.endInstant, e.time.startInstant)).intersects(window)
            }
        }
    }

    func getEvent(id: String) async throws -> SyncEvent? {
        try sync {
            calls.append("get:\(id)")
            try checkFailure()
            return storage[id]
        }
    }

    func createEvent(_ event: SyncEvent) async throws -> SyncEvent {
        try sync {
            calls.append("create:\(event.title)")
            try checkFailure()
            if let f = failNextCreate { failNextCreate = nil; throw f }
            var e = mutateOnStore?(event) ?? event
            counter += 1
            e.id = "\(side.rawValue)-\(counter)"
            clock = clock.addingTimeInterval(1)
            e.lastModified = clock
            storage[e.id!] = e
            return e
        }
    }

    var lastUpdateFields: Set<CopyField> = []
    /// Simulates a write that gives an event a new id, as moving an occurrence of a series may do.
    var newIdOnUpdate: [String: String] = [:]

    func updateEvent(id: String, with event: SyncEvent, fields: Set<CopyField>) async throws -> SyncEvent {
        try sync {
            calls.append("update:\(id)")
            try checkFailure()
            lastUpdateFields = fields
            guard var existing = storage[id] else { throw ProviderError.notFound }
            let incoming = mutateOnStore?(event) ?? event
            if fields.contains(.title) { existing.title = incoming.title }
            if fields.contains(.description) { existing.description = incoming.description }
            if fields.contains(.location) { existing.location = incoming.location }
            if fields.contains(.time) { existing.time = incoming.time }
            if fields.contains(.availability) { existing.availability = incoming.availability }
            if fields.contains(.sensitivity) { existing.sensitivity = incoming.sensitivity }
            if fields.contains(.reminders) { existing.reminderMinutes = incoming.reminderMinutes }
            if incoming.syncTag != nil { existing.syncTag = incoming.syncTag }
            clock = clock.addingTimeInterval(1)
            existing.lastModified = clock
            if let newId = newIdOnUpdate.removeValue(forKey: id) {
                storage.removeValue(forKey: id)
                existing.id = newId
                storage[newId] = existing
            } else {
                storage[id] = existing
            }
            return existing
        }
    }

    func deleteEvent(id: String) async throws {
        try sync {
            calls.append("delete:\(id)")
            try checkFailure()
            storage.removeValue(forKey: id)
        }
    }
}

final class NullLogger: SyncLogger, @unchecked Sendable {
    var lines: [String] = []
    func log(_ level: LogLevel, _ message: String) { lines.append("\(level.label) \(message)") }
}

/// Convenience fixture: two fake calendars, state kept in memory.
final class Harness {
    let a = FakeProvider(side: .a, name: "Exchange")
    let b = FakeProvider(side: .b, name: "Google")
    /// One more calendar linked to `a`, as a pair of its own with its own state and marker.
    let family = FakeProvider(side: .b, name: "Family")
    static let familyNamespace = "family"
    var state = SyncState()
    var familyState = SyncState()
    /// What copies of `family` events show in `a`. This default hides everything and undoes edits.
    var familyToWork: DirectionOptions = {
        var d = DirectionOptions()
        d.titleMode = .fixed("Busy")
        d.copyDescription = false
        d.copyLocation = false
        d.allowEditsOnCopy = false
        return d
    }()
    /// Copies of `a` events in `family`. Off by default: the calendar is only copied into `a`.
    var familyFromWork: DirectionOptions = {
        var d = DirectionOptions()
        d.enabled = false
        return d
    }()
    /// Copies the main pair's last dry run would have put into `a`; see `SyncEngine.plannedCopies`.
    var planned: [SyncEvent] = []
    /// Sides whose calendar belongs to an account the app watches; see `ExchangeWatch`.
    var watched: Set<Side> = []
    /// What lets new copies into such a calendar; see `CreateGate`.
    var gates: [Side: CreateGate] = [:]
    var options = SyncOptions()
    let logger = NullLogger()
    var now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15T08:00:00Z
    let tz = TimeZone(identifier: "Europe/Vienna")!
    var persistCount = 0

    func timed(dayOffset: Int, hour: Int, duration: TimeInterval = 3600) -> EventTime {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let day = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: now))!
        let start = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        return .timed(start: start, end: start.addingTimeInterval(duration), timeZone: tz.identifier)
    }

    private func workCopies(_ state: SyncState) -> Set<String> {
        state.copyIds(on: .a)
    }

    private func mainEngine() -> SyncEngine {
        SyncEngine(providerA: a, providerB: b, options: options, state: state,
                   persist: { [unowned self] s in self.persistCount += 1; self.state = s },
                   logger: logger, now: now, timeZone: tz,
                   foreignIds: [.a: workCopies(familyState)], watchedSides: watched, createGates: gates)
    }

    private func familyEngine() -> SyncEngine {
        SyncEngine(providerA: a, providerB: family,
                   options: options.forLinkedCalendar(toWork: familyToWork, fromWork: familyFromWork), state: familyState,
                   persist: { [unowned self] s in self.familyState = s },
                   logger: logger, now: now, timeZone: tz, namespace: Harness.familyNamespace,
                   foreignIds: [.a: workCopies(state)], extraForeign: [.a: planned], watchedSides: watched, createGates: gates)
    }

    /// Carries out the user's decisions on waiting deletions of the main pair.
    @discardableResult
    func resolve(_ decisions: [String: DeletionDecision]) async -> SyncReport {
        let engine = mainEngine()
        let report = await engine.resolve(decisions)
        state = engine.state
        return report
    }

    @discardableResult
    func resolveFamily(_ decisions: [String: DeletionDecision]) async -> SyncReport {
        let engine = familyEngine()
        let report = await engine.resolve(decisions)
        familyState = engine.state
        return report
    }

    @discardableResult
    func run() async -> SyncReport {
        let engine = mainEngine()
        let report = await engine.run()
        state = engine.state
        planned = engine.plannedCopies[.a] ?? []
        return report
    }

    /// Runs the pair of `a` and `family`, the way the app does after the main pair.
    @discardableResult
    func runFamily() async -> SyncReport {
        let engine = familyEngine()
        let report = await engine.run()
        familyState = engine.state
        return report
    }
}
