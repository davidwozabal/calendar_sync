import Foundation
import EventKit

/// A value Apple Calendar keeps under a name that is not part of EventKit's public interface. It is
/// read by that name, and only where this version of macOS offers it as a plain value, so that a
/// name Apple drops or changes reads as "not offered" and nothing more. Reading changes nothing.
public enum NamedValue: Equatable, Sendable {
    /// This version of macOS has no such name.
    case notOffered
    /// The name exists and holds nothing.
    case empty
    case text(String)
    case number(Int)
    case date(Date)
    case error(domain: String, code: Int)
    /// A list of named values, by its names only.
    case keys([String])
    /// Raw bytes, by their count only.
    case bytes(Int)
    /// Something else, by the name of its kind.
    case other(String)

    /// What a name gives that exists but is not a plain value. It is not called.
    public static let notPlain = NamedValue.other("not a plain value")

    /// The kinds of answer that count as a number, in the notation of the Objective-C runtime.
    private static let numberKinds: Set<Character> = ["c", "C", "s", "S", "i", "I", "l", "L", "q", "Q", "f", "d", "B"]

    /// Whether `name` is a plain getter on `object`: it takes nothing and answers with an object or
    /// a number. Anything else, such as a method that does something and answers nothing, must
    /// never be called for a look.
    private static func isPlainGetter(_ name: String, on object: NSObject) -> Bool? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector), let method = class_getInstanceMethod(object_getClass(object), selector) else { return nil }
        guard method_getNumberOfArguments(method) == 2 else { return false }
        let encoding = method_copyReturnType(method)
        defer { free(encoding) }
        // Leading letters such as "r" for const say how the value is passed, not what it is.
        guard let kind = String(cString: encoding).drop(while: { "rnNoORV".contains($0) }).first else { return false }
        guard kind == "@" || numberKinds.contains(kind) else { return false }
        // Reading by name prefers a method called "get" plus the name, which would be another one.
        let other = "get" + name.prefix(1).uppercased() + name.dropFirst()
        return !object.responds(to: NSSelectorFromString(other))
    }

    public static func read(_ name: String, from object: NSObject) -> NamedValue {
        guard let plain = isPlainGetter(name, on: object) else { return .notOffered }
        guard plain else { return notPlain }
        guard let raw = object.value(forKey: name), !(raw is NSNull) else { return .empty }
        if let text = raw as? String { return text.isEmpty ? .empty : .text(text) }
        if let number = raw as? NSNumber { return .number(number.intValue) }
        if let date = raw as? Date { return .date(date) }
        if let error = raw as? NSError { return .error(domain: error.domain, code: error.code) }
        if let list = raw as? [AnyHashable: Any] { return .keys(list.keys.map { "\($0)" }.sorted()) }
        if let data = raw as? Data { return data.isEmpty ? .empty : .bytes(data.count) }
        return .other(String(describing: type(of: raw)))
    }

    /// Whether something is there, or nil if the name is not offered.
    public var isPresent: Bool? {
        switch self {
        case .notOffered: return nil
        case .empty: return false
        default: return true
        }
    }

    public var numberValue: Int? {
        if case .number(let n) = self { return n }
        return nil
    }

    /// For a report that may be shown to others: what kind of value it is and how long, never the
    /// value itself where that could be private.
    public var summary: String {
        switch self {
        case .notOffered: return "not offered"
        case .empty: return "none"
        case .text(let text): return "text of \(text.count)"
        case .number(let n): return "\(n)"
        case .date(let date): return ISO8601.string(date)
        case .error(let domain, let code): return "error \(domain) \(code)"
        case .keys(let names): return "keys " + names.joined(separator: "+")
        case .bytes(let count): return "\(count) bytes"
        case .other(let kind): return "a \(kind)"
        }
    }
}

/// What Apple Calendar notes about an event's standing with its server. Meant for finding out
/// whether an event has reached its server; see `EventKitDiagnostics.marks`.
public struct ServerMarks: Equatable, Sendable {
    /// The server's own id for the event. An event that never reached its server should have none.
    public var serverId: NamedValue
    /// The server's stamp for the version of the event it holds.
    public var changeTag: NamedValue
    public var syncError: NamedValue
    /// "A new item that failed to be put", in Apple's words.
    public var failedToPut: NamedValue
    /// Which fields were changed on this Mac, as a number.
    public var modifiedProperties: NamedValue

    public static func read(from item: NSObject) -> ServerMarks {
        ServerMarks(serverId: .read("externalID", from: item), changeTag: .read("externalModificationTag", from: item),
                    syncError: .read("syncError", from: item), failedToPut: .read("isNewItemThatFailedToPut", from: item),
                    modifiedProperties: .read("modifiedProperties", from: item))
    }

    /// One line without anything private.
    public var summary: String {
        "server id \(serverId.summary), change tag \(changeTag.summary), sync error \(syncError.summary), failed to put \(failedToPut.summary), changed fields \(modifiedProperties.summary)"
    }

    /// One line for an event: the marks, and before them the two ids EventKit offers in public, by
    /// their length and a short print. An id that changes shows the moment the event got another
    /// one. The line holds no title.
    public static func line(for event: EKEvent) -> String {
        func id(_ text: String?) -> String { text.map { "\($0.count) #\(Fingerprint.sha256($0).prefix(6))" } ?? "none" }
        return "public id \(id(event.calendarItemExternalIdentifier)), event id \(id(event.eventIdentifier)), \(read(from: event).summary)"
    }
}

/// A second connection to the calendars of macOS that only reads. It is kept apart from the one the
/// sync works with, so that it can be emptied before every look and shows what macOS holds now.
final class EventKitObserver: @unchecked Sendable {
    static let shared = EventKitObserver()

    private let queue = DispatchQueue(label: "calendarsync.eventkit.observer")
    private var store: EKEventStore?

    func look<T: Sendable>(_ body: @escaping @Sendable (EKEventStore) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                let store = self.store ?? EKEventStore()
                self.store = store
                store.reset()
                continuation.resume(returning: body(store))
            }
        }
    }
}

extension EventKitObserver {
    /// An account's notes about its rounds with its server, as the check reads them.
    static func standing(ofAccount account: NSObject) -> AccountStanding {
        let start = NamedValue.read("lastSyncStartDate", from: account)
        let end = NamedValue.read("lastSyncEndDate", from: account)
        let error = NamedValue.read("lastSyncError", from: account)
        // The check goes by all three. Where one is missing there is nothing to tell.
        for value in [start, end, error] where value == .notOffered || value == .notPlain { return AccountStanding(offered: false) }
        func date(_ value: NamedValue) -> Date? {
            if case .date(let date) = value { return date }
            return nil
        }
        let code: Int
        switch error {
        case .empty: code = 0
        case .number(let number): code = number
        case .error(_, let number): code = number == 0 ? -1 : number
        default: code = -1 // Something is there that is not "no error".
        }
        return AccountStanding(offered: true, lastStart: date(start), lastEnd: date(end), error: code,
                               isSyncing: NamedValue.read("isSyncing", from: account).numberValue == 1)
    }

    /// Whether an event carries the server's id. The id is a text. Nothing there means that no id
    /// is noted yet, which is not the same as the server lacking the event: the id is noted late,
    /// and for some events not for hours. Anything else is not what the app knows, so it does not
    /// guess.
    static func standing(ofEvent event: NSObject) -> CopyStanding {
        switch NamedValue.read("externalID", from: event) {
        case .text: return .onServer
        case .empty: return .notYet
        default: return .unknown
        }
    }

    /// The accounts the calendars belong to, each once, read anew.
    func accountStandings(ofCalendars ids: Set<String>) async -> [AccountStanding] {
        await look { store in
            var seen = Set<String>()
            var result: [AccountStanding] = []
            for id in ids.sorted() {
                guard let source = store.calendar(withIdentifier: id)?.source, seen.insert(source.sourceIdentifier).inserted else { continue }
                result.append(Self.standing(ofAccount: source))
            }
            return result
        }
    }

    /// How the events with these ids stand with their server, read anew. The ids are the app's own,
    /// which name one date of a repeating event by the event and the date.
    func copyStandings(ofEvents ids: [String]) async -> [String: CopyStanding] {
        guard !ids.isEmpty else { return [:] }
        return await look { store in
            var result: [String: CopyStanding] = [:]
            for id in ids {
                let identifier = EventKitMapping.parseEventId(id).identifier
                result[id] = store.event(withIdentifier: identifier).map { Self.standing(ofEvent: $0) } ?? .missing
            }
            return result
        }
    }
}

public extension ExchangeWatch {
    /// The watch over the calendars of macOS. `store` is the connection the sync uses, which is
    /// asked to refresh. The reading goes through a connection of its own.
    static func live(store: EventKitStore) -> ExchangeWatch {
        ExchangeWatch(refresh: { await store.refreshSources() },
                      accounts: { await EventKitObserver.shared.accountStandings(ofCalendars: $0) },
                      copies: { await EventKitObserver.shared.copyStandings(ofEvents: $0) })
    }

    /// The same reading for a test or a report, from objects given by hand.
    static func standing(ofAccount account: NSObject) -> AccountStanding { EventKitObserver.standing(ofAccount: account) }
    static func standing(ofEvent event: NSObject) -> CopyStanding { EventKitObserver.standing(ofEvent: event) }
}

public extension EventKitDiagnostics {
    /// The names read from an account and from a calendar.
    static let sourceNames = ["syncs", "isSyncing", "lastSyncStartDate", "lastSyncEndDate", "lastSyncError", "lastSyncErrorUserInfo", "syncError", "sourceError", "sourceOrEventError"]
    static let calendarNames = ["isSyncing", "lastSyncStartDate", "lastSyncEndDate", "lastSyncError", "lastSyncErrorUserInfo", "syncError", "calendarError", "syncToken", "externalID", "externalModificationTag"]
    /// More names of an event, which the report counts next to those of `ServerMarks`.
    static let moreEventNames = ["externalData", "externalScheduleID", "externalTrackingStatus", "externalURI", "externalURL"]

    /// The names an object offers that sound like its standing with a server. Names only: nothing
    /// is called. This shows where to look on a version of macOS that lacks the usual names.
    static func offeredNames(of object: NSObject) -> [String] {
        let words = ["extern", "sync", "server", "dirty", "pending", "put", "push", "upload", "etag", "changekey"]
        var names: Set<String> = []
        var current: AnyClass? = object_getClass(object)
        while let cls = current, cls != NSObject.self {
            var count: UInt32 = 0
            if let list = class_copyMethodList(cls, &count) {
                for i in 0..<Int(count) {
                    let name = NSStringFromSelector(method_getName(list[i]))
                    let lower = name.lowercased()
                    if !name.contains(":"), !name.hasPrefix("_"), !name.hasPrefix("."), words.contains(where: { lower.contains($0) }) { names.insert(name) }
                }
                free(list)
            }
            current = class_getSuperclass(cls)
        }
        return names.sorted()
    }

    private static func standing(of object: NSObject?, names: [String]) -> String {
        guard let object else { return "none" }
        return names.map { "\($0)=\(NamedValue.read($0, from: object).summary)" }.joined(separator: ", ")
    }

    /// What Apple Calendar notes about the standing of accounts, calendars and events with their
    /// servers, for the calendars given by role. It asks macOS to refresh in between, so that the
    /// report shows which of the notes move. Nothing is written, and the report holds no titles.
    static func marks(store: EventKitStore, calendars: [(role: String, id: String)], window: DateInterval, wait: TimeInterval = 10) async throws -> [String] {
        /// `anew` empties what the connection remembers first, so that the notes are read from macOS again.
        func accounts(_ label: String, anew: Bool = false) async throws -> [String] {
            try await store.perform { s in
                if anew { s.reset() }
                var lines: [String] = []
                for entry in calendars {
                    guard let c = s.calendar(withIdentifier: entry.id) else { lines.append("\(entry.role): calendar not found"); continue }
                    lines.append("\(entry.role) \(label): account \(standing(of: c.source, names: sourceNames))")
                    lines.append("\(entry.role) \(label): calendar \(standing(of: c, names: calendarNames))")
                }
                return lines
            }
        }
        var lines = try await accounts("before asking")
        let asked = Date()
        await store.refreshSources()
        try? await Task.sleep(nanoseconds: UInt64(max(0, wait) * 1_000_000_000))
        lines.append("asked macOS to refresh at \(ISO8601.string(asked)), waited \(Int(wait)) s")
        lines += try await accounts("after asking, as remembered")
        lines += try await accounts("after asking, read anew", anew: true)

        lines += try await store.perform { s in
            s.reset()
            var lines: [String] = []
            var namesListed = false
            for entry in calendars {
                guard let c = s.calendar(withIdentifier: entry.id) else { continue }
                let type = c.source.map { sourceType($0.sourceType) } ?? "?"
                let events = s.events(matching: s.predicateForEvents(withStart: window.start, end: window.end, calendars: [c]))
                let marked = events.map { (event: $0, marks: ServerMarks.read(from: $0), copy: EventKitMapping.parseNotes($0.notes).tag != nil) }
                /// How many events share each value, the most common first, and no more than eight of them.
                func tally(_ value: ((event: EKEvent, marks: ServerMarks, copy: Bool)) -> String) -> String {
                    let counts = Dictionary(grouping: marked, by: value).mapValues(\.count).sorted { ($1.value, $0.key) < ($0.value, $1.key) }
                    let shown = counts.prefix(8).map { "\($0.key): \($0.value)" }
                    let rest = counts.dropFirst(8).reduce(0) { $0 + $1.value }
                    return (shown + (rest > 0 ? ["other values: \(rest)"] : [])).joined(separator: "; ")
                }
                /// The kind of a value without its size, so that a count by kind stays short.
                func kind(_ value: NamedValue) -> String {
                    switch value {
                    case .text: return "text"
                    case .bytes: return "bytes"
                    default: return value.summary
                    }
                }
                func presence(_ value: NamedValue) -> String { value.isPresent.map { $0 ? "yes" : "no" } ?? "not offered" }
                lines.append("")
                lines.append("\(entry.role): type=\(type) events in window=\(events.count) copies among them=\(marked.filter(\.copy).count)")
                // Once: the names an account, a calendar and an event offer, in case the usual ones are missing here.
                if !namesListed, let source = c.source, let event = events.first {
                    namesListed = true
                    lines.append("  names of an account: \(offeredNames(of: source).joined(separator: " "))")
                    lines.append("  names of a calendar: \(offeredNames(of: c).joined(separator: " "))")
                    lines.append("  names of an event: \(offeredNames(of: event).joined(separator: " "))")
                }
                lines.append("  server id: \(tally { presence($0.marks.serverId) })")
                let lengths = marked.compactMap { m -> Int? in if case .text(let text) = m.marks.serverId { return text.count } else { return nil } }
                if let shortest = lengths.min(), let longest = lengths.max() { lines.append("  server id, length: \(shortest) to \(longest)") }
                lines.append("  change tag: \(tally { presence($0.marks.changeTag) })")
                lines.append("  sync error: \(tally { $0.marks.syncError.summary })")
                lines.append("  failed to put: \(tally { $0.marks.failedToPut.summary })")
                lines.append("  changed fields: \(tally { $0.marks.modifiedProperties.summary })")
                for name in moreEventNames { lines.append("  \(name): \(tally { kind(NamedValue.read(name, from: $0.event)) })") }
                lines.append("  public id, by length: \(tally { ($0.event.calendarItemExternalIdentifier as String?).map { "\($0.count)" } ?? "none" })")
                lines.append("  copies, server id: \(tally { $0.copy ? presence($0.marks.serverId) : "not a copy" })")
                func line(_ m: (event: EKEvent, marks: ServerMarks, copy: Bool)) -> String {
                    "start=\(m.event.startDate.map(ISO8601.string) ?? "?") created=\(m.event.creationDate.map(ISO8601.string) ?? "none") modified=\(m.event.lastModifiedDate.map(ISO8601.string) ?? "none") copy=\(m.copy ? "yes" : "no") \(ServerMarks.line(for: m.event))"
                }
                // Every event that lacks the server's id. An unsent one looks like that, and so
                // can one that the server has.
                let without = marked.filter { $0.marks.serverId.isPresent == false }
                for m in without.prefix(40) { lines.append("  without server id: \(line(m))") }
                if without.count > 40 { lines.append("  without server id: and \(without.count - 40) more") }
                // The events this Mac got last, which after a sync are the copies it just wrote.
                let newest = marked.filter { $0.event.creationDate != nil }.sorted { $0.event.creationDate! > $1.event.creationDate! }
                for m in newest.prefix(type == "exchange" ? 20 : 5) { lines.append("  newest: \(line(m))") }
            }
            return lines
        }
        return lines
    }
}
