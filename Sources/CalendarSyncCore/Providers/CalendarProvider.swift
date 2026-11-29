import Foundation

/// Errors shared by all providers.
public enum ProviderError: Error, LocalizedError {
    case notAuthenticated(String)
    case http(status: Int, message: String)
    case rateLimited(retryAfter: TimeInterval?)
    case notFound
    case invalidResponse(String)
    case network(Error)

    public var errorDescription: String? {
        switch self {
        case .notAuthenticated(let s): return "Not signed in: \(s)"
        case .http(let status, let message): return "HTTP \(status): \(message)"
        case .rateLimited(let retry): return "Rate limited" + (retry.map { " (retry after \(Int($0))s)" } ?? "")
        case .notFound: return "Not found"
        case .invalidResponse(let s): return "Invalid response: \(s)"
        case .network(let e): return "Network error: \(e.localizedDescription)"
        }
    }
}

/// A calendar as listed by an account (for the calendar picker).
public struct CalendarInfo: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var isPrimary: Bool
    public var canWrite: Bool
    public var colorHex: String?
    /// The account the calendar belongs to, when one provider serves several accounts.
    public var accountName: String?

    public init(id: String, name: String, isPrimary: Bool, canWrite: Bool, colorHex: String? = nil, accountName: String? = nil) {
        self.id = id
        self.name = name
        self.isPrimary = isPrimary
        self.canWrite = canWrite
        self.colorHex = colorHex
        self.accountName = accountName
    }

    /// Text for pickers, e.g. "name@example.org – Calendar (read only)".
    public var pickerLabel: String {
        (accountName.map { $0 + " – " } ?? "") + name + (canWrite ? "" : " (read only)")
    }
}

/// Minimal information about the signed-in user.
public struct AccountInfo: Hashable, Codable, Sendable {
    public var displayName: String
    public var email: String

    public init(displayName: String, email: String) {
        self.displayName = displayName
        self.email = email
    }
}

/// A calendar that the engine can read and write. Implementations expand recurring
/// series into instances, convert HTML to text, and translate `SyncTag` to/from the
/// provider's extended-property mechanism.
public protocol CalendarProvider: AnyObject, Sendable {
    var side: Side { get }
    var displayName: String { get }

    /// All non-cancelled instances overlapping `window`.
    func listEvents(in window: DateInterval) async throws -> [SyncEvent]
    /// nil when the event does not exist (deleted/cancelled).
    func getEvent(id: String) async throws -> SyncEvent?
    /// Creates the event and returns it as stored by the server (with id).
    func createEvent(_ event: SyncEvent) async throws -> SyncEvent
    /// Writes the given fields of `event` onto the existing event and returns the stored
    /// version. Only the listed fields may be touched: when an edit flows back to an
    /// origin, its other properties (formatted body, attendees, …) must survive.
    func updateEvent(id: String, with event: SyncEvent, fields: Set<CopyField>) async throws -> SyncEvent
    /// Deleting an already-deleted event must not throw.
    func deleteEvent(id: String) async throws
    /// Events in the account's other calendars. An event the user already has in one of those
    /// counts as already there, even though it is not in the calendar being synced.
    func relatedEvents(in window: DateInterval) async throws -> [SyncEvent]
    /// `event` as this calendar will really store it. A value the calendar cannot represent
    /// must not count as a difference, or the engine would rewrite that copy on every run.
    func storedForm(of event: SyncEvent) -> SyncEvent
}

public extension CalendarProvider {
    func relatedEvents(in window: DateInterval) async throws -> [SyncEvent] { [] }
    func storedForm(of event: SyncEvent) -> SyncEvent { event }
}
