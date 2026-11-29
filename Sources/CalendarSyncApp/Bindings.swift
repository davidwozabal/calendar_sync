import SwiftUI
import CalendarSyncCore

extension SyncCoordinator {
    /// Two-way binding into the persisted configuration.
    func binding<T: Equatable>(_ keyPath: WritableKeyPath<AppConfig, T>) -> Binding<T> {
        Binding(
            get: { self.config[keyPath: keyPath] },
            set: { value in self.updateConfig { $0[keyPath: keyPath] = value } }
        )
    }
}

/// Which way events are copied between the work calendar and another calendar.
enum LinkDirection: String, CaseIterable, Identifiable {
    case both, intoWork, outOfWork

    var id: String { rawValue }

    var label: String {
        switch self {
        case .both: return "Both ways"
        case .intoWork: return "Into the work calendar only"
        case .outOfWork: return "Out of the work calendar only"
        }
    }

    init(intoWork: Bool, outOfWork: Bool) {
        self = outOfWork ? (intoWork ? .both : .outOfWork) : .intoWork
    }

    var intoWork: Bool { self != .outOfWork }
    var outOfWork: Bool { self != .intoWork }
}

enum TitleModeKind: String, CaseIterable, Identifiable {
    case verbatim, fixed, prefix
    var id: String { rawValue }
    var label: String {
        switch self {
        case .verbatim: return "Same as original"
        case .fixed: return "Fixed text (hide subject)"
        case .prefix: return "Original with prefix"
        }
    }
}

extension TitleMode {
    var kind: TitleModeKind {
        switch self {
        case .verbatim: return .verbatim
        case .fixed: return .fixed
        case .prefix: return .prefix
        }
    }
    var text: String {
        switch self {
        case .verbatim: return ""
        case .fixed(let t), .prefix(let t): return t
        }
    }
    static func make(kind: TitleModeKind, text: String) -> TitleMode {
        switch kind {
        case .verbatim: return .verbatim
        case .fixed: return .fixed(text.isEmpty ? "Busy" : text)
        case .prefix: return .prefix(text)
        }
    }
}

enum ReminderKind: String, CaseIterable, Identifiable {
    case none, asOrigin, fixed
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "No reminder"
        case .asOrigin: return "Same as original"
        case .fixed: return "Fixed minutes before"
        }
    }
}

extension ReminderMode {
    var kind: ReminderKind {
        switch self {
        case .none: return .none
        case .asOrigin: return .asOrigin
        case .fixed: return .fixed
        }
    }
    var minutes: Int {
        if case .fixed(let m) = self { return m }
        return 15
    }
    static func make(kind: ReminderKind, minutes: Int) -> ReminderMode {
        switch kind {
        case .none: return .none
        case .asOrigin: return .asOrigin
        case .fixed: return .fixed(minutes: max(0, minutes))
        }
    }
}

extension ConflictPolicy {
    var label: String {
        switch self {
        case .latestWins: return "Most recent edit wins"
        case .originWins: return "Original event wins"
        case .copyWins: return "Edited copy wins"
        }
    }
}

extension OriginDeletionPolicy {
    var label: String {
        switch self {
        case .ask: return "Ask me"
        case .deleteCopy: return "Remove its copy"
        }
    }
}

extension CopyDeletionPolicy {
    var label: String {
        switch self {
        case .ask: return "Ask me"
        case .recreateCopy: return "Re-create the copy"
        case .deleteOrigin: return "Delete the original too"
        case .ignoreOrigin: return "Stop syncing that event"
        }
    }
}

extension LogLevel {
    var label2: String {
        switch self {
        case .debug: return "Debug"
        case .info: return "Info"
        case .warning: return "Warnings"
        case .error: return "Errors"
        }
    }
}
