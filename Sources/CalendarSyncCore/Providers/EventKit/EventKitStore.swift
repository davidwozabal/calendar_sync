import Foundation
import EventKit

public enum AppleCalendarAccess: Sendable, Equatable {
    case granted, notDetermined, denied
}

/// The app's single connection to the calendars of macOS. All EventKit objects stay on one serial
/// queue; only plain values leave it.
public final class EventKitStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "calendarsync.eventkit")
    private let store = EKEventStore()

    public init() {}

    public static var access: AppleCalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    /// Shows the system prompt the first time.
    public func requestAccess() async throws -> Bool {
        let granted = try await store.requestFullAccessToEvents()
        // A store created before the permission was granted does not see any calendars yet.
        try await perform { $0.reset() }
        return granted
    }

    func perform<T: Sendable>(_ body: @escaping @Sendable (EKEventStore) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try body(self.store))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// How many events each calendar holds in `window`, by calendar id. Shown next to the calendars'
    /// names, because two calendars of one account can have nearly the same name.
    public func eventCounts(in window: DateInterval) async throws -> [String: Int] {
        try await perform { store in
            var counts: [String: Int] = [:]
            let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: nil)
            for event in store.events(matching: predicate) {
                if let id = event.calendar?.calendarIdentifier { counts[id, default: 0] += 1 }
            }
            return counts
        }
    }

    /// Asks macOS to bring its accounts up to date with their servers. It returns at once; what
    /// came of it shows in the system log a moment later, see `ExchangeReach`.
    public func refreshSources() async {
        _ = try? await perform { $0.refreshSourcesIfNecessary() }
    }

    /// The ids of the calendars that belong to an Exchange account.
    public func exchangeCalendarIds() async throws -> Set<String> {
        try await perform { store in
            Set(store.calendars(for: .event).filter { $0.source?.sourceType == .exchange }.map(\.calendarIdentifier))
        }
    }

    /// Every event calendar that Apple Calendar shows, default calendar first within its account.
    public func calendars() async throws -> [CalendarInfo] {
        try await perform { store in
            let defaultId = store.defaultCalendarForNewEvents?.calendarIdentifier
            return store.calendars(for: .event)
                .map { c in
                    CalendarInfo(id: c.calendarIdentifier, name: c.title, isPrimary: c.calendarIdentifier == defaultId,
                                 canWrite: c.allowsContentModifications, accountName: c.source?.title)
                }
                .sorted {
                    ($0.accountName ?? "", $0.isPrimary ? 0 : 1, $0.name) < ($1.accountName ?? "", $1.isPrimary ? 0 : 1, $1.name)
                }
        }
    }
}
