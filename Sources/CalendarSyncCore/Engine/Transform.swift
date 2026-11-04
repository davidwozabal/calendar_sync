import Foundation

/// The fields of a copy that this app manages.
public enum CopyField: String, CaseIterable, Hashable, Sendable {
    case title, description, location, time, availability, sensitivity, reminders
}

/// Builds copies from origins and maps edits on copies back to origins.
public enum Transform {
    public static let descriptionSeparator = "\n\n— — —\n"

    /// Returns nil when the origin should not be synced at all under `options`.
    public static func filterReason(for origin: SyncEvent, options: DirectionOptions) -> String? {
        if origin.isCancelled { return "cancelled" }
        if options.skipDeclined, origin.myResponse == .declined { return "declined" }
        if options.skipTentative, let r = origin.myResponse, r == .tentative || r == .notResponded { return "not accepted" }
        if options.skipPrivate, origin.sensitivity.isPrivate { return "private" }
        if options.skipFree, origin.availability == .free { return "shows as free" }
        if options.skipAllDay, origin.time.isAllDay { return "all-day" }
        if let pattern = options.ignoreTitlePattern, !pattern.isEmpty,
           let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(origin.title.startIndex..., in: origin.title)
            if re.firstMatch(in: origin.title, options: [], range: range) != nil { return "title matches ignore pattern" }
        }
        return nil
    }

    /// The copy that `origin` should have on the other side.
    public static func makeCopy(of origin: SyncEvent, options: DirectionOptions, tag: SyncTag) -> SyncEvent {
        var copy = SyncEvent(title: title(for: origin, options: options), time: origin.time)
        copy.description = description(for: origin, options: options)
        copy.location = options.copyLocation ? nonEmpty(origin.location) : nil
        copy.availability = options.copyAvailability ? origin.availability : .busy
        copy.sensitivity = options.markPrivate ? .private : .normal
        switch options.reminders {
        case .none: copy.reminderMinutes = []
        case .asOrigin: copy.reminderMinutes = origin.reminderMinutes
        case .fixed(let m): copy.reminderMinutes = [m]
        }
        copy.isOrganizer = true
        copy.syncTag = tag
        return copy
    }

    static func title(for origin: SyncEvent, options: DirectionOptions) -> String {
        let base = origin.title.trimmingCharacters(in: .whitespacesAndNewlines)
        switch options.titleMode {
        case .verbatim: return base.isEmpty ? "(No title)" : base
        case .fixed(let t): return t
        case .prefix(let p): return p + (base.isEmpty ? "(No title)" : base)
        }
    }

    static func description(for origin: SyncEvent, options: DirectionOptions) -> String? {
        var parts: [String] = []
        if options.copyDescription, let d = nonEmpty(origin.description) {
            parts.append(d)
        }
        var extras: [String] = []
        if options.appendAttendees {
            if let org = origin.organizer { extras.append("Organizer: " + org.displayText) }
            if !origin.attendees.isEmpty {
                extras.append("Attendees: " + origin.attendees.map(\.displayText).joined(separator: ", "))
            }
        }
        if options.appendOriginLink, let link = origin.webLink, !link.isEmpty {
            extras.append("Original event: " + link)
        }
        if !extras.isEmpty {
            parts.append(extras.joined(separator: "\n"))
        }
        if parts.isEmpty { return nil }
        return parts.joined(separator: descriptionSeparator)
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    /// Which managed fields differ between the copy as it exists and the copy as it should be.
    public static func differingFields(actual: SyncEvent, expected: SyncEvent) -> Set<CopyField> {
        var diff = Set<CopyField>()
        if Fingerprint.normalizeText(actual.title) != Fingerprint.normalizeText(expected.title) { diff.insert(.title) }
        if Fingerprint.normalizeText(actual.description) != Fingerprint.normalizeText(expected.description) { diff.insert(.description) }
        if Fingerprint.normalizeText(actual.location) != Fingerprint.normalizeText(expected.location) { diff.insert(.location) }
        if actual.time.canonical != expected.time.canonical { diff.insert(.time) }
        if actual.availability != expected.availability { diff.insert(.availability) }
        if actual.sensitivity != expected.sensitivity { diff.insert(.sensitivity) }
        if actual.reminderMinutes.sorted() != expected.reminderMinutes.sorted() { diff.insert(.reminders) }
        return diff
    }

    /// Fields whose edits on the copy can be written back to the origin verbatim.
    public static func backPropagatableFields(options: DirectionOptions) -> Set<CopyField> {
        guard options.allowEditsOnCopy else { return [] }
        var fields: Set<CopyField> = [.time]
        if options.titleMode == .verbatim { fields.insert(.title) }
        if options.copyLocation { fields.insert(.location) }
        if options.copyDescription && !options.appendAttendees && !options.appendOriginLink { fields.insert(.description) }
        if options.copyAvailability { fields.insert(.availability) }
        return fields
    }

    /// Applies the given fields of `copy` onto `origin`, returning the updated origin.
    public static func applyBack(fields: Set<CopyField>, from copy: SyncEvent, to origin: SyncEvent) -> SyncEvent {
        var o = origin
        for f in fields {
            switch f {
            case .title: o.title = copy.title
            case .description: o.description = copy.description
            case .location: o.location = copy.location
            case .time: o.time = copy.time
            case .availability: o.availability = copy.availability
            case .sensitivity: break // never propagate privacy marking back
            case .reminders: break
            }
        }
        return o
    }
}
