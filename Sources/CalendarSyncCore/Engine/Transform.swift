import Foundation

/// The fields of a copy that this app manages.
public enum CopyField: String, CaseIterable, Hashable, Sendable {
    case title, description, location, time, availability, sensitivity, reminders
}

/// Builds copies from origins and maps edits on copies back to origins.
public enum Transform {
    public static let descriptionSeparator = "\n\n— — —\n"
    /// Google cuts descriptions at about 8 KB. Staying below that keeps copies comparable.
    public static let maxDescriptionLength = 7000
    /// Differences that can only come from someone editing the copy. Servers rewrite the other
    /// fields on their own (body formatting, default reminders), so those never count as edits.
    public static let hardFields: Set<CopyField> = [.title, .time, .location]

    /// The fields this app maintains on a copy under `options`.
    public static func managedFields(options: DirectionOptions) -> Set<CopyField> {
        var fields = Set(CopyField.allCases)
        // "No reminder" means leaving reminders alone: calendars may add their own default ones.
        if case .none = options.reminders { fields.remove(.reminders) }
        return fields
    }

    /// True when two titles probably name the same event: all words of the shorter one appear in the
    /// longer one ("Canceled: Team meeting"), or most words are shared.
    public static func similarTitles(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
        }
        let x = words(a), y = words(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x.isSubset(of: y) || y.isSubset(of: x) { return true }
        return Double(x.intersection(y).count) / Double(x.union(y).count) >= 0.6
    }

    /// The day an event starts on. All-day events have no time zone of their own.
    public static func startDay(of e: SyncEvent, in timeZone: TimeZone) -> CalendarDay {
        switch e.time {
        case .allDay(let start, _): return start
        case .timed(let start, _, _): return CalendarDay(date: start, in: timeZone)
        }
    }

    /// Why `other`, an event the user or another tool put on the destination, counts as the same
    /// event as `origin`; nil if it does not. The two must start together: a lecture at 10:00 and a
    /// lecture at 14:00 on one day are two events, however alike their titles are.
    public static func alreadyThereReason(origin: SyncEvent, other: SyncEvent, timeZone: TimeZone) -> String? {
        guard origin.time.isAllDay == other.time.isAllDay, startDay(of: origin, in: timeZone) == startDay(of: other, in: timeZone) else { return nil }
        if origin.time.canonical == other.time.canonical {
            let sameTitle = Fingerprint.normalizeText(origin.title).lowercased() == Fingerprint.normalizeText(other.title).lowercased()
            if sameTitle { return "same time and title" }
            return similarTitles(origin.title, other.title) ? "same time, similar title" : nil
        }
        let sameStart = origin.time.isAllDay || origin.time.startInstant == other.time.startInstant
        return sameStart && similarTitles(origin.title, other.title) ? "same start, similar title" : nil
    }

    /// True when `event` looks like a copy of `origin` under `options`, whatever the copy's title is
    /// made from. Catches a copy that lost its tag and its pair, which must never be copied back.
    public static func looksLikeCopy(_ event: SyncEvent, of origin: SyncEvent, options: DirectionOptions) -> Bool {
        event.time.canonical == origin.time.canonical
            && Fingerprint.normalizeText(event.title).lowercased() == Fingerprint.normalizeText(title(for: origin, options: options)).lowercased()
    }

    /// True when two events look the same to a person: same time, same title.
    public static func sameSignature(_ a: SyncEvent, _ b: SyncEvent) -> Bool {
        a.time.canonical == b.time.canonical
            && Fingerprint.normalizeText(a.title).lowercased() == Fingerprint.normalizeText(b.title).lowercased()
    }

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
        title(forOriginTitled: origin.title, mode: options.titleMode)
    }

    /// The title of a copy whose original is titled `title`.
    static func title(forOriginTitled title: String, mode: TitleMode) -> String {
        let base = title.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .verbatim: return base.isEmpty ? "(No title)" : base
        case .fixed(let t): return t
        case .prefix(let p): return p + (base.isEmpty ? "(No title)" : base)
        }
    }

    static func description(for origin: SyncEvent, options: DirectionOptions) -> String? {
        var parts: [String] = []
        if options.copyDescription, let d = nonEmpty(origin.description) {
            parts.append(d.count > maxDescriptionLength ? String(d.prefix(maxDescriptionLength)) + "…" : d)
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

    /// Fields whose edits on the copy can be written back to the origin verbatim. Descriptions
    /// never flow back: a copy holds plain text, so writing it back would flatten a formatted body.
    public static func backPropagatableFields(options: DirectionOptions) -> Set<CopyField> {
        guard options.allowEditsOnCopy else { return [] }
        var fields: Set<CopyField> = [.time]
        if options.titleMode == .verbatim { fields.insert(.title) }
        if options.copyLocation { fields.insert(.location) }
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
