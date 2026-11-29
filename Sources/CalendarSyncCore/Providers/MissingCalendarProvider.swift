import Foundation

/// Stands in for a calendar that no longer exists, so that the copies on the other side of its pair
/// can still be removed. It holds no events, and whatever was in the calendar went with it.
public final class MissingCalendarProvider: CalendarProvider, @unchecked Sendable {
    public let side: Side
    public let displayName: String

    public init(side: Side, displayName: String) {
        self.side = side
        self.displayName = displayName
    }

    public func listEvents(in window: DateInterval) async throws -> [SyncEvent] { [] }
    public func getEvent(id: String) async throws -> SyncEvent? { nil }
    public func createEvent(_ event: SyncEvent) async throws -> SyncEvent { throw ProviderError.notFound }
    public func updateEvent(id: String, with event: SyncEvent, fields: Set<CopyField>) async throws -> SyncEvent { throw ProviderError.notFound }
    public func deleteEvent(id: String) async throws {}
}
