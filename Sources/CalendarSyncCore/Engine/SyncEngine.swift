import Foundation

/// Two-way reconciliation between two calendars.
///
/// Model: every user-authored event ("origin") on one side gets exactly one "copy" on the
/// other side. Copies are stamped with a `SyncTag` so they are never mistaken for origins
/// (which would otherwise cause copies of copies). The state database remembers, per pair,
/// a content fingerprint of both ends as of the last write; comparing current fingerprints
/// against them tells the engine which side changed. Edits on a copy flow back to the origin
/// for fields that are mirrored verbatim; other edits are reverted.
///
/// Ids are not trusted to be stable: Apple Calendar can assign a new one after the server
/// accepts an event. A copy is re-found through its tag and an origin through its signature
/// before anything is treated as deleted.
///
/// Deletions can be put to the user instead of being carried over: with the `ask` policies, an event
/// whose other half was deleted stays as it is, and a `PendingDeletion` waits in the state until
/// `resolve` is called with the user's decision. Creating and updating go on meanwhile.
///
/// Several engines can share a calendar, each with its own state and tag namespace. To each of them
/// the others' copies are neither origins nor copies of its own: they are never copied on and never
/// cleaned up, and they only count as events that are already there. So an event travels one step
/// only, from its own calendar to the calendars it is linked with.
public final class SyncEngine: @unchecked Sendable {
    /// After this many reverts of one copy without its origin changing, the engine assumes a
    /// server keeps rewriting that copy and leaves it alone instead of writing on every run.
    public static let maxDriftWrites = 3

    private let providers: [Side: CalendarProvider]
    private let options: SyncOptions
    private(set) public var state: SyncState
    private let persist: (SyncState) throws -> Void
    private let logger: SyncLogger
    private let now: Date
    private let timeZone: TimeZone
    private let namespace: String?
    private let foreignIds: [Side: Set<String>]
    private let extraForeign: [Side: [SyncEvent]]
    private let watched: Set<Side>
    private let gates: [Side: CreateGate]
    /// Sides for which this run has said that new copies are held back.
    private var deferralSaid = Set<Side>()
    /// The sides on which a gate saw the account failing, once noted; see `mayCreate`.
    private var outageNoted = Set<Side>()
    private let clock: @Sendable () -> Date
    /// How many writes this engine made into calendars whose account the app watches.
    public private(set) var watchedWrites = 0
    /// After a dry run: the copies it would have created, by the side they would be on. The next
    /// pair's preview takes them into account, as a real run would find them in the calendar.
    public private(set) var plannedCopies: [Side: [SyncEvent]] = [:]
    /// Where the engine notes what it does, for the sync journal; see `SyncJournal`. Nil for none.
    public var journal: JournalContext?

    /// - Parameters:
    ///   - namespace: nil for the main pair, otherwise the id of the linked calendar.
    ///   - foreignIds: events that other pairs know as their copies. Such a copy may have lost its
    ///     marker, and must still not be taken for an event of the user's.
    ///   - extraForeign: copies that pairs earlier in a dry run would have created.
    ///   - watchedSides: the sides whose calendar belongs to an account the app watches; see
    ///     `ExchangeWatch`. Every write there is recorded until it is known to have reached the
    ///     server, and a copy the user told the app to make again, `SyncState.remakesApproved`,
    ///     is made again.
    ///   - createGates: for such a side, what lets new copies in a few at a time until one of them
    ///     is seen on the server; see `CreateGate`. A preview does not ask it.
    ///   - clock: gives the time of each such write. It has to be the clock the look at the account
    ///     goes by, because the two are compared.
    public init(
        providerA: CalendarProvider,
        providerB: CalendarProvider,
        options: SyncOptions,
        state: SyncState,
        persist: @escaping (SyncState) throws -> Void,
        logger: SyncLogger,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        namespace: String? = nil,
        foreignIds: [Side: Set<String>] = [:],
        extraForeign: [Side: [SyncEvent]] = [:],
        watchedSides: Set<Side> = [],
        createGates: [Side: CreateGate] = [:],
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.providers = [.a: providerA, .b: providerB]
        self.options = options
        self.state = state
        self.persist = persist
        self.logger = logger
        self.now = now
        self.timeZone = timeZone
        self.namespace = namespace
        self.foreignIds = foreignIds
        self.extraForeign = extraForeign
        self.watched = watchedSides
        self.gates = createGates
        self.clock = clock
    }

    // MARK: - Run

    public func run() async -> SyncReport {
        var report = SyncReport(started: now)
        report.dryRun = options.dryRun
        // A dry run may reason on the state in memory, but leaves no trace of it.
        let initialState = state
        defer { if options.dryRun { state = initialState } }

        let window = options.window.interval(now: now, timeZone: timeZone)
        logger.info("Sync started: \(providers[.a]!.displayName) and \(providers[.b]!.displayName) (window \(ISO8601.string(window.start)) – \(ISO8601.string(window.end)))\(options.dryRun ? " [dry run]" : "")")
        state.lastRunStarted = now
        plannedCopies = [:]

        let eventsA: [SyncEvent]
        let eventsB: [SyncEvent]
        let relatedA: [SyncEvent]
        let relatedB: [SyncEvent]
        do {
            async let la = providers[.a]!.listEvents(in: window)
            async let lb = providers[.b]!.listEvents(in: window)
            (eventsA, eventsB) = try await (la, lb)
            // Without these the check for events that are already there would be incomplete.
            async let ra = providers[.a]!.relatedEvents(in: window)
            async let rb = providers[.b]!.relatedEvents(in: window)
            (relatedA, relatedB) = try await (ra, rb)
        } catch {
            report.fatalError = "Could not list events: \(describe(error))"
            logger.error(report.fatalError!)
            journal?.write(JournalProblem(.calendar, error: error, step: .list))
            report.finished = Date()
            return report
        }
        report.listedA = eventsA.count
        report.listedB = eventsB.count
        logger.info("Listed \(eventsA.count) events on \(providers[.a]!.displayName), \(eventsB.count) on \(providers[.b]!.displayName)")

        let forceRefresh = state.contentOptionsHash != nil && state.contentOptionsHash != options.contentOptionsHash
        if forceRefresh { logger.info("Copy options changed; refreshing all copies") }

        let partitioned: [Side: Partition] = [
            .a: Partition(eventsA, side: .a, state: state, namespace: namespace, foreignIds: foreignIds[.a] ?? [], logger: logger),
            .b: Partition(eventsB, side: .b, state: state, namespace: namespace, foreignIds: foreignIds[.b] ?? [], logger: logger),
        ]

        for originSide in Side.allCases {
            await syncDirection(
                originSide: originSide,
                origins: partitioned[originSide]!.origins,
                copies: partitioned[originSide.other]!.copies,
                otherOrigins: partitioned[originSide.other]!.origins,
                destinationForeign: partitioned[originSide.other]!.foreign + (extraForeign[originSide.other] ?? []),
                destinationRelated: originSide == .a ? relatedB : relatedA,
                window: window,
                forceRefresh: forceRefresh,
                report: &report
            )
        }

        // Also in a dry run, where the state in memory holds what a real run would leave waiting.
        report.awaitingCheck = state.pendingDeletions.count

        if !options.dryRun {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            if let pruneBefore = cal.date(byAdding: .day, value: -(options.window.pastDays + 60), to: window.start) {
                state.prune(before: pruneBefore)
            }
            state.contentOptionsHash = options.contentOptionsHash
            state.dropRecordsOfForgottenPairs()
            if report.fatalError == nil && report.issues.isEmpty { state.lastSuccessfulSync = Date() }
            save(&report)
        }
        report.finished = Date()
        logger.info("Sync finished: \(report.summaryLine)")
        return report
    }

    // MARK: - Undo

    /// Deletes every copy this pair made on both calendars and forgets its pairs. A copy is an event
    /// in the pair table or one carrying a tag, so nothing else can be touched. With
    /// `includingOtherPairs`, copies tagged by another pair on these calendars go as well. A copy
    /// the user chose to keep after its original was deleted stays: it is the only one left of its
    /// event. `protecting` names such copies of other pairs, by side.
    public func removeAllCopies(in window: DateInterval, includingOtherPairs: Bool = false, protecting kept: [Side: Set<String>] = [:]) async -> SyncReport {
        var report = SyncReport(started: now)
        var targets: [(side: Side, id: String, present: Bool)] = []
        // For the journal: by copy id, the event it goes by and when that starts. A copy goes by its
        // original's key where a pair knows it, and by its own otherwise.
        var named: [String: (key: String, time: EventTime?, start: Date?)] = [:]
        for side in Side.allCases {
            let listed: [SyncEvent]
            do {
                listed = try await providers[side]!.listEvents(in: window)
            } catch {
                // Deleting from a partial picture could leave a mess, so nothing happens at all.
                report.fatalError = "Could not list events: \(describe(error))"
                logger.error(report.fatalError!)
                journal?.write(JournalProblem(.calendar, side: side, error: error, step: .list))
                report.finished = Date()
                return report
            }
            var ids = Set(state.mappings.filter { $0.copySide == side }.map(\.copyId))
            let protected = kept[side] ?? []
            for e in listed {
                guard let id = e.id, let tag = e.syncTag, tag.originSide != side, includingOtherPairs || tag.namespace == namespace else { continue }
                if state.isKept(e, on: side, namespace: namespace) || protected.contains(SyncState.keptMark(link: tag.linkKey, namespace: tag.namespace)) { continue }
                ids.insert(id)
                named[id] = (Mapping.key(side, id), e.time, e.time.startInstant)
            }
            for m in state.mappings where m.copySide == side { named[m.copyId] = (m.originKey, m.originTime, m.originStart) }
            ids.subtract(state.keptIds(on: side))
            ids.subtract(protected)
            // A copy that is no longer listed, for example because its calendar was deleted, is not
            // counted as removed.
            let present = Set(listed.compactMap(\.id))
            targets += ids.sorted().map { (side, $0, present.contains($0)) }
        }
        for target in targets {
            let name = named[target.id]
            if let journal {
                var action = JournalAction(.removeCopy, on: target.side, key: name?.key ?? Mapping.key(target.side, target.id), time: name?.time,
                                           dryRun: false)
                if name?.time == nil { action.start = name?.start }
                journal.write(action)
            }
            do {
                try await providers[target.side]!.deleteEvent(id: target.id)
                if target.present { report.deleted += 1 }
            } catch {
                issue(&report, side: target.side, subject: "copy", "could not delete a copy: \(describe(error))", error: error,
                      step: .removeCopy, key: name?.key ?? Mapping.key(target.side, target.id), start: name?.start)
            }
        }
        if report.issues.isEmpty {
            state = state.afterReset()
            save(&report)
        }
        report.finished = Date()
        logger.info("Removed \(report.deleted) copies")
        return report
    }

    // MARK: - Decisions on deletions

    /// Carries out the user's decisions on waiting deletions, by entry id. Nothing else is synced.
    /// Each decision is checked against the calendars once more: if the event that was gone is there
    /// again, nothing is deleted and the question is dropped.
    public func resolve(_ decisions: [String: DeletionDecision]) async -> SyncReport {
        var report = SyncReport(started: now)
        guard !options.dryRun else {
            issue(&report, side: nil, subject: "dry run", "nothing is changed while dry run is switched on", place: .previewOnly)
            report.finished = Date()
            return report
        }
        for entry in state.pendingDeletions {
            guard let decision = decisions[entry.id] else { continue }
            let originProvider = providers[entry.originSide]!
            let copyProvider = providers[entry.originSide.other]!
            let mapping = entry.paired ? state.mapping(originSide: entry.originSide, originId: entry.originId) : nil
            let copyId = mapping?.copyId ?? entry.copyId
            func close(forgetPair: Bool) {
                if forgetPair, let mapping { state.remove(originSide: mapping.originSide, originId: mapping.originId) }
                state.pendingDeletions.removeAll { $0.id == entry.id }
            }
            func note(_ action: String) {
                report.actions.append(action)
                logger.info(action)
            }
            do {
                switch entry.kind {
                case .originalGone:
                    if entry.paired, let o = try await originProvider.getEvent(id: entry.originId), !o.isCancelled {
                        step(.backAgain, on: entry.originSide, entry)
                        note("\"\(entry.title)\" is on \(originProvider.displayName) again; nothing was deleted")
                        close(forgetPair: false)
                        break
                    }
                    switch decision {
                    case .delete:
                        try await copyProvider.deleteEvent(id: copyId)
                        report.deleted += 1
                        step(.deletedAsChosen, on: entry.originSide.other, entry)
                        note("Deleted \"\(entry.title)\" on \(copyProvider.displayName), as you chose (its original was deleted)")
                        noteWrite(on: entry.originSide.other, "Delete \"\(entry.title)\" on \(copyProvider.displayName)")
                    case .keep:
                        state.keep(copyId: copyId, link: entry.paired ? SyncTag.linkKey(forOriginId: entry.originId) : entry.originId,
                                   on: entry.originSide.other, start: entry.time.startInstant)
                        step(.keptAsChosen, on: entry.originSide.other, entry)
                        note("Keeping \"\(entry.title)\" on \(copyProvider.displayName), as you chose; it is no longer synced")
                    }
                    close(forgetPair: true)
                case .copyGone:
                    guard let mapping else {
                        close(forgetPair: false)
                        break
                    }
                    if try await copyExists(mapping, near: entry.time, on: copyProvider) {
                        step(.backAgain, on: entry.originSide.other, entry)
                        note("The copy of \"\(entry.title)\" is on \(copyProvider.displayName) again; nothing was deleted")
                        close(forgetPair: false)
                        break
                    }
                    guard let o = try await originProvider.getEvent(id: entry.originId), !o.isCancelled else {
                        // Both are gone by now.
                        close(forgetPair: true)
                        break
                    }
                    // Deleting a meeting would send cancellations to real people.
                    let isMeeting = !o.attendees.isEmpty || !o.isOrganizer
                    if decision == .delete, !isMeeting {
                        try await originProvider.deleteEvent(id: entry.originId)
                        report.deleted += 1
                        step(.deletedAsChosen, on: entry.originSide, entry)
                        note("Deleted \"\(entry.title)\" on \(originProvider.displayName), as you chose (its copy was deleted)")
                        noteWrite(on: entry.originSide, "Delete \"\(entry.title)\" on \(originProvider.displayName)")
                    } else {
                        state.ignoredOrigins.insert(Mapping.key(entry.originSide, entry.originId))
                        step(decision == .delete ? .meetingStays : .keptAsChosen, on: entry.originSide, entry)
                        note(decision == .delete
                            ? "\"\(entry.title)\" on \(originProvider.displayName) is a meeting with other people, so it stays; it is no longer synced"
                            : "Keeping \"\(entry.title)\" on \(originProvider.displayName), as you chose; it is no longer synced")
                    }
                    close(forgetPair: true)
                }
                save(&report)
            } catch {
                issue(&report, side: entry.remainingSide, subject: entry.title, "could not carry out your choice: \(describe(error))", error: error,
                      step: .answer, key: entry.journalKey, start: entry.time.startInstant)
            }
        }
        report.awaitingCheck = state.pendingDeletions.count
        report.finished = Date()
        return report
    }

    /// Whether a pair's copy is in its calendar: under the id on record, or under its marker if
    /// Apple Calendar gave it a new id.
    private func copyExists(_ m: Mapping, near time: EventTime, on provider: CalendarProvider) async throws -> Bool {
        if try await provider.getEvent(id: m.copyId) != nil { return true }
        let around = DateInterval(start: time.startInstant.addingTimeInterval(-2 * 86400), end: max(time.endInstant, time.startInstant).addingTimeInterval(2 * 86400))
        let key = SyncTag.linkKey(forOriginId: m.originId)
        return try await provider.listEvents(in: around).contains { e in
            guard let tag = e.syncTag else { return false }
            return tag.namespace == namespace && tag.originSide == m.originSide && tag.linkKey == key
        }
    }

    // MARK: - One direction

    private struct Partition {
        var origins: [String: SyncEvent] = [:]
        var copies: [String: SyncEvent] = [:]
        /// Copies made by another sync pair on this calendar.
        var foreign: [SyncEvent] = []

        init(_ events: [SyncEvent], side: Side, state: SyncState, namespace: String?, foreignIds: Set<String>, logger: SyncLogger) {
            // A tag stored in visible text can be deleted by accident. The pair table still knows
            // the event is a copy, and treating it as an origin would copy it back.
            var knownCopies: [String: Mapping] = [:]
            for m in state.mappings where m.copySide == side { knownCopies[m.copyId] = m }

            for var e in events {
                guard let id = e.id else { continue }
                if state.isKept(e, on: side, namespace: namespace) {
                    // A copy the user kept after its original was deleted. It stays in this calendar
                    // only: never cleaned up and never copied on, whether it lost its marker or got
                    // a new id.
                    foreign.append(e)
                    continue
                }
                if e.syncTag == nil, let m = knownCopies[id] {
                    e.syncTag = SyncTag(originSide: m.originSide, originId: m.originId, namespace: namespace)
                }
                if e.syncTag == nil, foreignIds.contains(id) {
                    // Another pair's copy without its marker. That pair's table still knows it.
                    foreign.append(e)
                    continue
                }
                if let tag = e.syncTag {
                    if tag.namespace != namespace {
                        foreign.append(e)
                        continue
                    }
                    if tag.originSide == side {
                        // An echo of our own copy, for example through a service mirroring the calendars.
                        logger.debug("Event \(e.summaryLine) on side \(side.rawValue) carries a tag from its own side; ignoring it")
                        continue
                    }
                    copies[id] = e
                } else {
                    origins[id] = e
                }
            }
        }
    }

    private func syncDirection(
        originSide: Side,
        origins originsSnapshot: [String: SyncEvent],
        copies: [String: SyncEvent],
        otherOrigins: [String: SyncEvent],
        destinationForeign: [SyncEvent],
        destinationRelated: [SyncEvent],
        window: DateInterval,
        forceRefresh: Bool,
        report: inout SyncReport
    ) async {
        let dir = options.direction(originSide: originSide)
        let originProvider = providers[originSide]!
        let copyProvider = providers[originSide.other]!
        let label = "\(originProvider.displayName) → \(copyProvider.displayName)"
        guard dir.enabled else {
            logger.debug("Direction \(label) disabled; existing copies left untouched")
            return
        }
        var origins = originsSnapshot
        logger.debug("Processing direction \(label): \(origins.count) origins, \(copies.count) copies")

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let slideOutCutoff = cal.date(byAdding: .day, value: 1, to: window.start)!
        let managed = Transform.managedFields(options: dir)

        func expectedCopy(of o: SyncEvent) -> SyncEvent {
            let tag = SyncTag(originSide: originSide, originId: o.id!, originSeriesId: o.seriesMasterId, namespace: namespace)
            return copyProvider.storedForm(of: Transform.makeCopy(of: o, options: dir, tag: tag))
        }

        // Deletions that wait for the user's decision. `open` collects the questions this run found
        // to be still standing; the others are dropped at the end.
        var open = Set<String>()
        func ask(_ entry: PendingDeletion, on calendar: String) {
            open.insert(entry.id)
            if let i = state.pendingDeletions.firstIndex(where: { $0.id == entry.id }) {
                // Known already. What it shows may have changed, when it was first seen has not.
                var refreshed = entry
                refreshed.detectedAt = state.pendingDeletions[i].detectedAt
                state.pendingDeletions[i] = refreshed
                return
            }
            state.pendingDeletions.append(entry)
            report.checksAdded += 1
            let why = entry.kind == .originalGone ? "its original was deleted" : "its copy was deleted"
            // With its day, like every other line: a title alone does not say which event of a week is meant.
            let when: String
            switch entry.time {
            case .allDay(let start, _): when = start.description
            case .timed(let start, _, _): when = ISO8601.string(start)
            }
            let action = "Ask before deleting \"\(entry.title)\" @ \(when) on \(calendar) (\(why))"
            step(.askBeforeDeleting, on: entry.remainingSide, entry, why: why)
            report.actions.append(action)
            logger.info(action)
            if !options.dryRun { save(&report) }
        }
        /// Keeps a question from an earlier run when this run could not look into it again.
        func stillOpen(_ kind: PendingDeletion.Kind, _ m: Mapping) {
            let id = PendingDeletion.pairedId(kind, originSide: m.originSide, originId: m.originId)
            if state.pendingDeletions.contains(where: { $0.id == id }) { open.insert(id) }
        }

        // Step 1: a copy may have a new id. Its tag says which pair it belongs to.
        var copiesByLink: [String: [SyncEvent]] = [:]
        for c in copies.values {
            if let key = c.syncTag?.linkKey { copiesByLink[key, default: []].append(c) }
        }
        var claimedCopyIds = Set(state.mappings.filter { $0.originSide == originSide && copies[$0.copyId] != nil }.map(\.copyId))
        for m in state.mappings where m.originSide == originSide && copies[m.copyId] == nil {
            let key = SyncTag.linkKey(forOriginId: m.originId)
            guard let c = copiesByLink[key]?.first(where: { !claimedCopyIds.contains($0.id!) }) else { continue }
            var updated = m
            updated.copyId = c.id!
            state.upsert(updated)
            claimedCopyIds.insert(c.id!)
            logger.debug("Copy of \"\(m.originTitle)\" has a new id; keeping the pair")
            // The copy goes by its original's key, which stays.
            step(.newId, on: originSide.other, key: m.originKey, event: c)
        }

        // Step 2: an origin may have a new id too. If its copy matches exactly one unpaired
        // origin, that is the same event, and deleting and re-creating it would only cause churn.
        let mappedOriginIds = Set(state.mappings.filter { $0.originSide == originSide }.map(\.originId))
        var unmappedOrigins = origins.values.filter {
            !mappedOriginIds.contains($0.id!) && Transform.filterReason(for: $0, options: dir) == nil
        }
        for m in state.mappings where m.originSide == originSide && origins[m.originId] == nil && m.originStart >= slideOutCutoff {
            guard let c = copies[m.copyId] else { continue }
            let matches = unmappedOrigins.filter { Transform.sameSignature(expectedCopy(of: $0), c) }
            guard matches.count == 1, let candidate = matches.first else { continue }
            unmappedOrigins.removeAll { $0.id == candidate.id }
            logger.info("Event \(candidate.summaryLine) has a new id on \(originProvider.displayName); keeping its copy")
            report.orphansAdopted += 1
            state.remove(originSide: originSide, originId: m.originId)
            var updated = m
            updated.originId = candidate.id!
            updated.originTitle = candidate.title
            updated.originStart = candidate.time.startInstant
            updated.originTime = candidate.time
            state.upsert(updated)
            state.moveRecords(from: m.originKey, to: updated.originKey)
            step(.newId, on: originSide, key: updated.originKey, event: candidate, formerly: m.originKey)
            guard !options.dryRun else { continue }
            do {
                // Only the tag has to change here; the comparison below handles any other change.
                let stored = try await copyProvider.updateEvent(id: c.id!, with: expectedCopy(of: candidate), fields: [])
                updated.copyId = stored.id ?? c.id!
                state.upsert(updated)
                noteCopyWritten(on: originSide.other, originKey: updated.originKey, isNew: false)
                save(&report)
            } catch {
                issue(&report, side: originSide.other, subject: candidate.title, "could not update the copy's tag: \(describe(error))", error: error,
                      step: .newTag, key: updated.originKey, start: candidate.time.startInstant)
            }
        }

        // Tagged copies that no pair claims: candidates for re-linking, or strays to clean up.
        let initiallyMapped = Set(state.mappings.filter { $0.originSide == originSide }.map(\.copyId))
        var orphansByLink: [String: [SyncEvent]] = [:]
        for (id, c) in copies where !initiallyMapped.contains(id) {
            if let key = c.syncTag?.linkKey { orphansByLink[key, default: []].append(c) }
        }

        // Mass-deletion guard: if most mapped origins vanished at once, something is wrong
        // (wrong calendar selected, listing bug, account change). Refuse to delete.
        let inWindow = state.mappings.filter { $0.originSide == originSide && $0.originStart >= slideOutCutoff }
        let missing = inWindow.filter { origins[$0.originId] == nil }
        var deletionsSuspended = false
        if !options.allowMassDeletion, missing.count >= options.massDeletionMinimumCount,
           Double(missing.count) >= options.massDeletionFraction * Double(inWindow.count) {
            deletionsSuspended = true
            issue(&report, side: originSide, subject: "safety",
                  "\(missing.count) of \(inWindow.count) synced events disappeared from \(originProvider.displayName) at once; refusing to delete their copies. If this is intended, enable 'Allow mass deletion' once and sync again.",
                  place: .deletedOriginalsStop, count: missing.count, of: inWindow.count)
        }

        // Same idea for write-backs: many copies that look edited at once are probably not the user's
        // doing, and writing them back would damage the originals. Nothing happens to them until the
        // user has looked, so a later manual sync still finds them.
        var writeBacksSuspended = false
        if let limit = options.writeBackLimit {
            let writable = Transform.backPropagatableFields(options: dir).intersection(Transform.hardFields)
            let edited = state.mappings.filter { m in
                guard m.originSide == originSide, let o = origins[m.originId], let c = copies[m.copyId],
                      Transform.filterReason(for: o, options: dir) == nil, o.attendees.isEmpty, o.isOrganizer,
                      Fingerprint.content(of: c, includeAttendees: false) != m.copyFingerprint else { return false }
                let diff = Transform.differingFields(actual: c, expected: expectedCopy(of: o)).intersection(managed)
                return !diff.intersection(writable).isEmpty
            }.count
            if edited > limit {
                writeBacksSuspended = true
                issue(&report, side: originSide, subject: "safety",
                      "\(edited) copies on \(copyProvider.displayName) look edited at once, which is unusually many, so automatic sync did not write them back to \(originProvider.displayName). If you did not make those edits, another tool or a server may be changing them. Otherwise check the preview in Settings and press Sync Now.",
                      place: .writeBackLimit, count: edited, of: limit)
            }
        }

        // Originals whose copy this run set out to make again. If that stopped halfway, the earlier
        // copy is gone from the calendar but still in this run's listing. Phase 2 must not take the
        // original for an event that is already there, which would leave it out of the sync for good.
        var remakeTried = Set<String>()

        // Phase 1: known pairs.
        for m in state.mappings where m.originSide == originSide {
            var origin = origins[m.originId]
            var copy = copies[m.copyId]

            if origin == nil {
                if m.originStart < slideOutCutoff {
                    // The origin has slid out of the past edge of the window; leave the pair alone.
                    continue
                }
                if deletionsSuspended {
                    stillOpen(.originalGone, m)
                    continue
                }
                // An original that was moved out of the window is not deleted. Its copy goes without
                // a question, because nothing is lost: it comes back when the window gets there.
                var movedOut = false
                if options.verifyDeletions || options.originDeletionPolicy == .ask {
                    do {
                        if let fetched = try await originProvider.getEvent(id: m.originId), !fetched.isCancelled {
                            if DateInterval(start: fetched.time.startInstant, end: max(fetched.time.endInstant, fetched.time.startInstant)).intersects(window) {
                                logger.debug("Origin \(fetched.summaryLine) missing from listing but still exists; using fetched version")
                                origin = fetched
                            } else {
                                movedOut = true
                            }
                        }
                    } catch {
                        issue(&report, side: originSide, subject: m.originTitle, "could not verify deletion: \(describe(error))", error: error,
                              step: .lookUp, key: m.originKey, start: m.originStart)
                        stillOpen(.originalGone, m)
                        continue
                    }
                }
                if origin == nil {
                    if movedOut || options.originDeletionPolicy == .deleteCopy {
                        await deleteCopy(copyProvider, copyId: m.copyId, title: m.originTitle,
                                         reason: movedOut ? "origin moved out of the sync window" : "origin deleted", mapping: m, report: &report)
                        continue
                    }
                    // The original was deleted and the user decides about its copy. If the copy is
                    // gone as well, nothing is left to decide.
                    var remaining = copy
                    if remaining == nil {
                        do {
                            remaining = try await copyProvider.getEvent(id: m.copyId)
                        } catch {
                            issue(&report, side: originSide.other, subject: m.originTitle, "could not look up the copy: \(describe(error))", error: error,
                                  step: .lookUp, key: m.originKey, start: m.originStart)
                            stillOpen(.originalGone, m)
                            continue
                        }
                    }
                    if let c = remaining {
                        ask(PendingDeletion(kind: .originalGone, originSide: originSide, originId: m.originId, copyId: c.id ?? m.copyId,
                                            title: c.title, time: c.time, detectedAt: now), on: copyProvider.displayName)
                    } else {
                        logger.info("\"\(m.originTitle)\" and its copy were both deleted; forgetting the pair")
                        remove(mapping: m, report: &report)
                    }
                    continue
                }
            }
            let o = origin!

            if let reason = Transform.filterReason(for: o, options: dir) {
                if copy != nil {
                    await deleteCopy(copyProvider, copyId: m.copyId, title: o.title, reason: "origin now \(reason)", mapping: m, report: &report)
                } else {
                    remove(mapping: m, report: &report)
                }
                continue
            }

            let expected = expectedCopy(of: o)

            if copy == nil {
                // Not in the listing. It may have been moved out of the window rather than deleted.
                do {
                    copy = try await copyProvider.getEvent(id: m.copyId)
                } catch {
                    issue(&report, side: originSide.other, subject: o.title, "could not look up the copy: \(describe(error))", error: error,
                          step: .lookUp, key: m.originKey, start: o.time.startInstant)
                    stillOpen(.copyGone, m)
                    continue
                }
            }

            guard let c = copy else {
                if remakeWanted(m) {
                    // The user told the app to make this copy again, so its absence is no reason
                    // to ask about a deletion.
                    remakeTried.insert(o.id!)
                    await remakeCopy(copyProvider, mapping: m, origin: o, copy: nil, expected: expected, originSide: originSide, report: &report)
                    continue
                }
                let isMeeting = !o.attendees.isEmpty || !o.isOrganizer
                func stopSyncing(_ consequence: String) {
                    logger.info("Copy of \(o.summaryLine) was deleted; \(consequence)")
                    if !options.dryRun {
                        state.ignoredOrigins.insert(Mapping.key(originSide, o.id!))
                        state.remove(originSide: originSide, originId: o.id!)
                        save(&report)
                    }
                    step(.stopSyncing, on: originSide, key: o.id.map { Mapping.key(originSide, $0) }, event: o, why: "its copy was deleted")
                    report.actions.append("Stop syncing \(o.summaryLine) (its copy was deleted)")
                }
                switch options.copyDeletionPolicy {
                case .ask where isMeeting:
                    // The app never deletes a meeting, so there is nothing to decide.
                    stopSyncing("the original is a meeting with other people, so it stays and is no longer synced")
                case .ask:
                    ask(PendingDeletion(kind: .copyGone, originSide: originSide, originId: o.id!, copyId: m.copyId,
                                        title: o.title, time: o.time, repeats: o.isRecurringInstance, detectedAt: now), on: originProvider.displayName)
                case .recreateCopy:
                    logger.info("Copy of \(o.summaryLine) was deleted on \(copyProvider.displayName); re-creating it")
                    await createCopy(copyProvider, origin: o, expected: expected, originSide: originSide, report: &report, note: "re-created")
                case .deleteOrigin where isMeeting:
                    // Deleting a meeting would send cancellations to real people.
                    logger.info("Copy of \(o.summaryLine) was deleted, but the original is a meeting; re-creating the copy instead of deleting it")
                    await createCopy(copyProvider, origin: o, expected: expected, originSide: originSide, report: &report, note: "re-created, original is a meeting")
                case .deleteOrigin:
                    await deleteOrigin(originProvider, origin: o, mapping: m, report: &report)
                    origins.removeValue(forKey: o.id!)
                case .ignoreOrigin:
                    stopSyncing("origin will no longer be synced")
                }
                continue
            }

            let originFp = Fingerprint.content(of: o, includeAttendees: true)
            let copyFp = Fingerprint.content(of: c, includeAttendees: false)
            let originChanged = forceRefresh || originFp != m.originFingerprint
            let copyChanged = copyFp != m.copyFingerprint
            let copyDiff = Transform.differingFields(actual: c, expected: expected).intersection(managed)
            let hardDiff = copyDiff.intersection(Transform.hardFields)

            // Nothing to write if the copy matches, if nothing changed since our last write (the
            // remaining difference is how the server stores it), or if the only change on the copy
            // is one a server could have made by itself.
            if copyDiff.isEmpty || (!originChanged && !copyChanged) || (!originChanged && hardDiff.isEmpty) {
                if remakeWanted(m) {
                    // Only a pair at rest. An edit that waits on either side is carried over first,
                    // by the code below in this run, and the copy is made again in the next one.
                    remakeTried.insert(o.id!)
                    await remakeCopy(copyProvider, mapping: m, origin: o, copy: c, expected: expected, originSide: originSide, report: &report)
                    continue
                }
                if originChanged || copyChanged, !options.dryRun {
                    var updated = m
                    updated.originFingerprint = originFp
                    updated.copyFingerprint = copyFp
                    updated.originStart = o.time.startInstant
                    updated.originTime = o.time
                    updated.originTitle = o.title
                    updated.copyId = c.id ?? m.copyId
                    state.upsert(updated)
                }
                report.unchanged += 1
                continue
            }

            if writeBacksSuspended, copyChanged, !hardDiff.isEmpty {
                report.unchanged += 1
                continue
            }

            if !originChanged {
                if let oldId = await writeBackOrRevert(mapping: m, origin: o, copy: c, expected: expected, dir: dir, originSide: originSide, report: &report, note: "edited on \(copyProvider.displayName)") {
                    origins.removeValue(forKey: oldId)
                }
            } else if !copyChanged || hardDiff.isEmpty {
                await updateCopy(copyProvider, copyId: c.id!, origin: o, expected: expected, originSide: originSide, fields: managed, changed: copyDiff,
                                 report: &report, note: "origin changed")
            } else {
                report.conflicts += 1
                let copyWins: Bool
                switch options.conflictPolicy {
                case .originWins: copyWins = false
                case .copyWins: copyWins = true
                case .latestWins:
                    let om = o.lastModified ?? .distantPast
                    let cm = c.lastModified ?? .distantPast
                    copyWins = cm > om
                }
                logger.info("Conflict on \(o.summaryLine): both sides changed; \(copyWins ? "copy" : "origin") wins (\(options.conflictPolicy.rawValue))")
                if copyWins {
                    if let oldId = await writeBackOrRevert(mapping: m, origin: o, copy: c, expected: expected, dir: dir, originSide: originSide, report: &report, note: "conflict, copy wins") {
                        origins.removeValue(forKey: oldId)
                    }
                } else {
                    await updateCopy(copyProvider, copyId: c.id!, origin: o, expected: expected, originSide: originSide, fields: managed, changed: copyDiff,
                                     report: &report, note: "conflict, origin wins")
                }
            }
        }

        // Phase 2: origins without a mapping.
        let originLinkKeys = Set(origins.keys.map(SyncTag.linkKey(forOriginId:)))
        // Everything on the destination that is not ours, grouped by day.
        var theirsByDay: [CalendarDay: [SyncEvent]] = [:]
        for e in Array(otherOrigins.values) + destinationForeign { theirsByDay[Transform.startDay(of: e, in: timeZone), default: []].append(e) }
        let reverseDir = options.direction(originSide: originSide.other)
        var relatedByDay: [CalendarDay: [SyncEvent]] = [:]
        // This app's own copies in those calendars do not count: they are there because another
        // calendar is linked too, and each link follows its own settings.
        for e in destinationRelated where e.syncTag == nil { relatedByDay[Transform.startDay(of: e, in: timeZone), default: []].append(e) }
        // This direction's own copies. Without them, a service that mirrors one calendar into the other
        // could echo a copy back as a new event, again and again. Only an exact match counts here,
        // because a calendar may well hold two events with the same title on one day.
        let ownCopies = Array(copies.values)
        var pendingCreates: [(origin: SyncEvent, expected: SyncEvent)] = []

        for (id, o) in origins.sorted(by: { $0.value.time.startInstant < $1.value.time.startInstant }) {
            guard state.mapping(originSide: originSide, originId: id) == nil else { continue }
            if remakeTried.contains(id) { continue }
            if state.ignoredOrigins.contains(Mapping.key(originSide, id)) { continue }
            if let series = o.seriesMasterId, state.ignoredOrigins.contains(Mapping.key(originSide, series)) { continue }
            if let reason = Transform.filterReason(for: o, options: dir) {
                logger.debug("Skipping \(o.summaryLine): \(reason)")
                report.skipped += 1
                continue
            }
            let expected = expectedCopy(of: o)
            let key = SyncTag.linkKey(forOriginId: id)

            func link(_ keep: SyncEvent, forceWrite: Bool) async {
                logger.info("Re-linking existing copy of \(o.summaryLine)")
                step(.relink, on: originSide.other, key: Mapping.key(originSide, id), event: o)
                report.orphansAdopted += 1
                if !forceWrite, Transform.differingFields(actual: keep, expected: expected).intersection(managed).isEmpty {
                    if !options.dryRun {
                        state.upsert(Mapping(originSide: originSide, originId: id, copyId: keep.id!,
                                             originFingerprint: Fingerprint.content(of: o, includeAttendees: true),
                                             copyFingerprint: Fingerprint.content(of: keep, includeAttendees: false),
                                             originStart: o.time.startInstant, originTitle: o.title, lastSyncedAt: Date(), originTime: o.time))
                        save(&report)
                    }
                } else {
                    await updateCopy(copyProvider, copyId: keep.id!, origin: o, expected: expected, originSide: originSide, fields: managed,
                                     changed: Transform.differingFields(actual: keep, expected: expected).intersection(managed),
                                     report: &report, note: "re-linked and refreshed")
                }
            }

            if var candidates = orphansByLink[key], !candidates.isEmpty {
                // State was lost (or a previous run crashed after creating the copy): re-link.
                candidates.sort { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
                let keep = candidates.removeFirst()
                orphansByLink[key] = candidates
                await link(keep, forceWrite: false)
                continue
            }

            // State lost and the origin's id changed as well: only the signature is left.
            if let strayKey = orphansByLink.keys.sorted().first(where: { k in
                !originLinkKeys.contains(k) && (orphansByLink[k]?.contains { Transform.sameSignature(expected, $0) } ?? false)
            }), let index = orphansByLink[strayKey]?.firstIndex(where: { Transform.sameSignature(expected, $0) }) {
                let keep = orphansByLink[strayKey]!.remove(at: index)
                await link(keep, forceWrite: true)
                continue
            }

            // The event is already there, for example because it was entered by hand, invited to both
            // addresses, or mirrored by another tool. Copying would duplicate it. Both stay out of the
            // sync for good: if only one of them changes later, the stale one must not look like a new
            // event and be copied across. When both are part of a series, that holds for the whole
            // series, because its later occurrences would go stale the same way.
            let day = Transform.startDay(of: o, in: timeZone)
            var match: (event: SyncEvent, reason: String)?
            for other in theirsByDay[day] ?? [] where match == nil {
                if let reason = Transform.alreadyThereReason(origin: o, other: other, timeZone: timeZone) {
                    match = (other, reason)
                } else if Transform.sameSignature(expected, other) {
                    // Copies that hide their title all look alike, so compare what would be created.
                    match = (other, "its copy would look the same as an event there")
                } else if Transform.looksLikeCopy(o, of: other, options: reverseDir) {
                    // A copy that lost its tag and its pair must never travel back.
                    match = (other, "looks like a copy of an event there")
                }
            }
            for other in relatedByDay[day] ?? [] where match == nil {
                if let reason = Transform.alreadyThereReason(origin: o, other: other, timeZone: timeZone) { match = (other, reason + ", in another calendar of that account") }
            }
            if match == nil, let echo = ownCopies.first(where: { Transform.sameSignature($0, o) }) {
                match = (echo, "same as one of the copies")
            }
            if let match {
                logger.info("Leaving \(o.summaryLine) alone: \(match.reason)")
                step(.leaveAlone, on: originSide, key: o.id.map { Mapping.key(originSide, $0) }, event: o, why: match.reason)
                report.actions.append("Leave alone \(o.summaryLine) on \(originProvider.displayName): \(match.reason)")
                report.alreadyOnBoth += 1
                report.alreadyThereReasons[match.reason, default: 0] += 1
                // Also in a dry run, whose state is restored at the end: a later occurrence of this
                // series is skipped by a real run, and the preview must show the same outcome.
                let wholeSeries = match.event.seriesMasterId != nil ? o.seriesMasterId : nil
                state.ignoredOrigins.insert(Mapping.key(originSide, wholeSeries ?? id))
                continue
            }

            pendingCreates.append((o, expected))
        }

        if let limit = options.createLimit, pendingCreates.count > limit {
            issue(&report, side: originSide.other, subject: "safety",
                  "\(pendingCreates.count) new events would be copied to \(copyProvider.displayName) at once, which is unusually many, so automatic sync did not copy them. If another sync tool is running, stop it first. Otherwise check the preview in Settings and press Sync Now.",
                  place: .createLimit, count: pendingCreates.count, of: limit)
        } else {
            for pending in pendingCreates {
                await createCopy(copyProvider, origin: pending.origin, expected: pending.expected, originSide: originSide, report: &report, note: nil)
            }
        }

        // Phase 3: tagged copies nobody claims (origin deleted while state was lost, or duplicates).
        if options.cleanUpOrphans {
            let mappedNow = Set(state.mappings.filter { $0.originSide == originSide }.map(\.copyId))
            let strays = orphansByLink.flatMap { key, list in
                list.filter { !mappedNow.contains($0.id!) }.map { (key: key, event: $0) }
            }
            if !options.allowMassDeletion, strays.count >= options.massDeletionMinimumCount,
               Double(strays.count) >= options.massDeletionFraction * Double(copies.count) {
                issue(&report, side: originSide.other, subject: "safety",
                      "\(strays.count) of \(copies.count) copies on \(copyProvider.displayName) have no known original; refusing to delete them. If this is intended, enable 'Allow mass deletion' once and sync again.",
                      place: .strayCopiesStop, count: strays.count, of: copies.count)
                for entry in state.pendingDeletions where !entry.paired && entry.originSide == originSide { open.insert(entry.id) }
            } else {
                for stray in strays {
                    let duplicate = originLinkKeys.contains(stray.key)
                    if !duplicate, options.originDeletionPolicy == .ask {
                        // No pair knows this copy and no original answers to its marker.
                        ask(PendingDeletion(kind: .originalGone, originSide: originSide, originId: stray.key, copyId: stray.event.id!, paired: false,
                                            title: stray.event.title, time: stray.event.time, detectedAt: now), on: copyProvider.displayName)
                        continue
                    }
                    let reason = duplicate ? "duplicate copy" : "orphaned copy (origin no longer exists)"
                    logger.info("Removing \(reason) \(stray.event.summaryLine) on \(copyProvider.displayName)")
                    step(.deleteStray, on: originSide.other, key: stray.event.id.map { Mapping.key(originSide.other, $0) }, event: stray.event, why: reason)
                    report.actions.append("Delete \(reason) \(stray.event.summaryLine) on \(copyProvider.displayName)")
                    if options.dryRun { report.orphansDeleted += 1; continue }
                    do {
                        try await copyProvider.deleteEvent(id: stray.event.id!)
                        report.orphansDeleted += 1
                        noteWrite(on: originSide.other, "Delete \(reason) \(stray.event.summaryLine) on \(copyProvider.displayName)")
                        if watched.contains(originSide.other) { save(&report) }
                    } catch {
                        issue(&report, side: originSide.other, subject: stray.event.title, "could not delete orphan: \(describe(error))", error: error,
                              step: .deleteStray, key: stray.event.id.map { Mapping.key(originSide.other, $0) }, start: stray.event.time.startInstant)
                    }
                }
            }
        }

        // A question that no longer arises is dropped: the missing event is there again, or the
        // pair has slid out of the window.
        state.pendingDeletions.removeAll { $0.originSide == originSide && !open.contains($0.id) }
    }

    // MARK: - Write operations

    private func createCopy(_ provider: CalendarProvider, origin o: SyncEvent, expected: SyncEvent, originSide: Side, report: inout SyncReport, note: String?) async {
        let key = o.id.map { Mapping.key(originSide, $0) }
        guard await mayCreate(on: originSide.other, provider: provider, report: &report) else {
            step(.holdBack, on: originSide.other, key: key, event: o)
            return
        }
        let details = [note, "from \(providers[originSide]!.displayName)"].compactMap { $0 }
        let action = "Create copy of \(o.summaryLine) on \(provider.displayName) (\(details.joined(separator: ", ")))"
        step(.create, on: originSide.other, key: key, event: o, why: note ?? "new")
        report.actions.append(action)
        logger.info(action)
        if options.dryRun {
            report.created += 1
            plannedCopies[originSide.other, default: []].append(expected)
            return
        }
        do {
            let stored = try await provider.createEvent(expected)
            guard let copyId = stored.id else { throw ProviderError.invalidResponse("created event has no id") }
            state.upsert(Mapping(originSide: originSide, originId: o.id!, copyId: copyId,
                                 originFingerprint: Fingerprint.content(of: o, includeAttendees: true),
                                 copyFingerprint: Fingerprint.content(of: stored, includeAttendees: false),
                                 originStart: o.time.startInstant, originTitle: o.title, lastSyncedAt: Date(), originTime: o.time))
            noteNewCopyWritten(on: originSide.other, originKey: Mapping.key(originSide, o.id!))
            gates[originSide.other]?.created(copyId)
            report.created += 1
            save(&report)
        } catch {
            issue(&report, side: originSide.other, subject: o.title, "could not create copy: \(describe(error))", error: error,
                  step: .create, key: key, start: o.time.startInstant)
        }
    }

    /// Writes `fields` of the copy. `changed` are those that differ, for the journal, and `why`
    /// says there why, where the note for the log names more than the journal may.
    private func updateCopy(_ provider: CalendarProvider, copyId: String, origin o: SyncEvent, expected: SyncEvent, originSide: Side, fields: Set<CopyField>,
                            changed: Set<CopyField>, drift: Int? = nil, report: inout SyncReport, note: String, why: String? = nil) async {
        let action = "Update copy of \(o.summaryLine) on \(provider.displayName) (\(note))"
        let key = o.id.map { Mapping.key(originSide, $0) }
        step(.update, on: originSide.other, key: key, event: o, fields: changed.map(\.rawValue), why: why ?? note)
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.updated += 1; return }
        do {
            let stored = try await provider.updateEvent(id: copyId, with: expected, fields: fields)
            state.upsert(Mapping(originSide: originSide, originId: o.id!, copyId: stored.id ?? copyId,
                                 originFingerprint: Fingerprint.content(of: o, includeAttendees: true),
                                 copyFingerprint: Fingerprint.content(of: stored, includeAttendees: false),
                                 originStart: o.time.startInstant, originTitle: o.title, lastSyncedAt: Date(), driftWrites: drift, originTime: o.time))
            noteCopyWritten(on: originSide.other, originKey: Mapping.key(originSide, o.id!), isNew: false)
            report.updated += 1
            save(&report)
        } catch {
            if case ProviderError.notFound = error {
                logger.warning("Copy of \(o.summaryLine) vanished while updating; it will be handled on the next run")
            }
            issue(&report, side: originSide.other, subject: o.title, "could not update copy: \(describe(error))", error: error,
                  step: .update, key: key, start: o.time.startInstant)
        }
    }

    /// Returns the origin's old id if writing to it gave it a new one, as a moved occurrence may get.
    @discardableResult
    private func writeBackOrRevert(mapping m: Mapping, origin o: SyncEvent, copy c: SyncEvent, expected: SyncEvent, dir: DirectionOptions, originSide: Side, report: inout SyncReport, note: String) async -> String? {
        let originProvider = providers[originSide]!
        let copyProvider = providers[originSide.other]!
        let managed = Transform.managedFields(options: dir)
        let diff = Transform.differingFields(actual: c, expected: expected).intersection(managed)
        var apply = diff.intersection(Transform.backPropagatableFields(options: dir))
        // Changing a meeting would email its attendees, and others' meetings are not ours to change.
        let isMeeting = !o.attendees.isEmpty || !o.isOrganizer
        if isMeeting { apply = [] }

        if apply.isEmpty {
            let drift = (m.driftWrites ?? 0) + 1
            guard drift <= Self.maxDriftWrites else {
                logger.warning("Copy of \(o.summaryLine) keeps changing on \(copyProvider.displayName); leaving it alone")
                if !options.dryRun {
                    var updated = m
                    updated.copyFingerprint = Fingerprint.content(of: c, includeAttendees: false)
                    state.upsert(updated)
                }
                report.unchanged += 1
                return nil
            }
            // For the log only; the journal has the fields and its own words.
            let detail = isMeeting ? "the original is a meeting" : "\(diff.map(\.rawValue).sorted().joined(separator: ", ")) not mirrored"
            await updateCopy(copyProvider, copyId: c.id!, origin: o, expected: expected, originSide: originSide, fields: managed, changed: diff,
                             drift: drift, report: &report, note: "reverting edit on copy: \(detail)",
                             why: isMeeting ? "reverting edit on copy, the original is a meeting" : "reverting edit on copy")
            return nil
        }

        let fields = apply.map(\.rawValue).sorted().joined(separator: ", ")
        let action = "Write \(fields) of \(c.summaryLine) back to \(originProvider.displayName) (\(note))"
        step(.writeBack, on: originSide, key: m.originKey, event: o, fields: apply.map(\.rawValue), why: note)
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.backPropagated += 1; return nil }
        do {
            let newOrigin = Transform.applyBack(fields: apply, from: c, to: o)
            let storedOrigin = try await originProvider.updateEvent(id: o.id!, with: newOrigin, fields: apply)
            report.backPropagated += 1
            noteWrite(on: originSide, action)
            let originIdChanged = storedOrigin.id != nil && storedOrigin.id != o.id
            let newKey = Mapping.key(originSide, storedOrigin.id ?? o.id!)
            if originIdChanged { step(.newId, on: originSide, key: newKey, event: storedOrigin, formerly: m.originKey) }
            // Fields that were edited on the copy but cannot flow back are reverted on the copy.
            let tag = SyncTag(originSide: originSide, originId: storedOrigin.id ?? o.id!, originSeriesId: storedOrigin.seriesMasterId, namespace: namespace)
            let expected2 = copyProvider.storedForm(of: Transform.makeCopy(of: storedOrigin, options: dir, tag: tag))
            var storedCopy = c
            var copyWritten = false
            let rest = Transform.differingFields(actual: c, expected: expected2).intersection(managed)
            if !rest.isEmpty {
                logger.info("Reverting non-mirrored edits on copy \(c.summaryLine)")
                step(.update, on: originSide.other, key: newKey, event: storedOrigin, fields: rest.map(\.rawValue), why: "reverting edit on copy")
                storedCopy = try await copyProvider.updateEvent(id: c.id!, with: expected2, fields: managed)
                report.updated += 1
                copyWritten = true
            } else if originIdChanged {
                // The copy's tag still names the old id.
                storedCopy = try await copyProvider.updateEvent(id: c.id!, with: expected2, fields: [])
                copyWritten = true
            }
            if originIdChanged {
                state.remove(originSide: originSide, originId: o.id!)
                state.moveRecords(from: Mapping.key(originSide, o.id!), to: Mapping.key(originSide, storedOrigin.id ?? o.id!))
            }
            state.upsert(Mapping(originSide: originSide, originId: storedOrigin.id ?? o.id!, copyId: storedCopy.id ?? c.id!,
                                 originFingerprint: Fingerprint.content(of: storedOrigin, includeAttendees: true),
                                 copyFingerprint: Fingerprint.content(of: storedCopy, includeAttendees: false),
                                 originStart: storedOrigin.time.startInstant, originTitle: storedOrigin.title, lastSyncedAt: Date(), originTime: storedOrigin.time))
            if copyWritten { noteCopyWritten(on: originSide.other, originKey: Mapping.key(originSide, storedOrigin.id ?? o.id!), isNew: false) }
            save(&report)
            return originIdChanged ? o.id! : nil
        } catch {
            // The original may have been written before the failure. Its record must not be lost.
            if watched.contains(originSide) { save(&report) }
            issue(&report, side: originSide, subject: o.title, "could not write edit back: \(describe(error))", error: error,
                  step: .writeBack, key: m.originKey, start: o.time.startInstant)
            return nil
        }
    }

    private func deleteCopy(_ provider: CalendarProvider, copyId: String, title: String, reason: String, mapping: Mapping, report: inout SyncReport) async {
        let action = "Delete copy of \"\(title)\" on \(provider.displayName) (\(reason))"
        step(.deleteCopy, on: mapping.copySide, mapping, why: reason)
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.deleted += 1; return }
        do {
            try await provider.deleteEvent(id: copyId)
            report.deleted += 1
            noteWrite(on: mapping.copySide, action)
            remove(mapping: mapping, report: &report)
        } catch {
            issue(&report, side: mapping.copySide, subject: title, "could not delete copy: \(describe(error))", error: error,
                  step: .deleteCopy, key: mapping.originKey, start: mapping.originStart)
        }
    }

    private func deleteOrigin(_ provider: CalendarProvider, origin o: SyncEvent, mapping: Mapping, report: inout SyncReport) async {
        let action = "Delete \(o.summaryLine) on \(provider.displayName) (its copy was deleted)"
        step(.deleteOriginal, on: mapping.originSide, key: mapping.originKey, event: o, why: "its copy was deleted")
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.deleted += 1; return }
        do {
            try await provider.deleteEvent(id: o.id!)
            report.deleted += 1
            noteWrite(on: mapping.originSide, action)
            remove(mapping: mapping, report: &report)
        } catch {
            issue(&report, side: mapping.originSide, subject: o.title, "could not delete origin: \(describe(error))", error: error,
                  step: .deleteOriginal, key: mapping.originKey, start: o.time.startInstant)
        }
    }

    // MARK: - Watched accounts

    /// Records that a copy was written into a calendar whose account the app watches. It counts as
    /// unconfirmed until it is seen to have reached the server; see `ExchangeWatch.delivery`.
    private func noteCopyWritten(on side: Side, originKey: String, isNew: Bool) {
        guard watched.contains(side) else {
            // Not watched just now, as with the check switched off. A new copy of this original
            // that still waits on record is no witness from here on and has none: the time on
            // record is no longer that of the copy in the calendar; see `SyncState.ownProofOnly`.
            state.settleByOwnProofOnly(originKey)
            return
        }
        let now = clock()
        state.noteUnconfirmedCopy(originKey, at: Self.toTheSecond(now), isNew: isNew, instant: now)
        watchedWrites += 1
    }

    /// The same for a new copy. One that the user once did not find in Outlook, and that the app
    /// makes again, is settled by its own id or the user only: why the earlier one was missing is
    /// not known, so whether this one arrives is not left to a neighbouring copy.
    private func noteNewCopyWritten(on side: Side, originKey: String) {
        noteCopyWritten(on: side, originKey: originKey, isNew: true)
        if state.remakesUnwritten.removeValue(forKey: originKey) != nil { state.settleByOwnProofOnly(originKey) }
    }

    /// Whether one more copy may be created on `side` now; see `CreateGate`. A copy that may not is
    /// counted as held back and left for a later sync, which finds its original without a copy.
    private func mayCreate(on side: Side, provider: CalendarProvider, report: inout SyncReport) async -> Bool {
        guard !options.dryRun, let gate = gates[side] else { return true }
        let allowed = await gate.mayCreate()
        // The account was seen failing while the gate waited. A copy written before may be one
        // that never leaves this Mac, so no neighbouring copy may speak for it. Noted at once, so
        // that it holds should the app quit before the sync is over.
        if gate.outage.isRaised, outageNoted.insert(side).inserted, state.noteOutOfReach() { save(&report) }
        if allowed { return true }
        report.deferred += 1
        if deferralSaid.insert(side).inserted {
            logger.warning("The first new copies on \(provider.displayName) have not reached the server yet. The others wait until they have.")
        }
        return false
    }

    /// The state is saved to the second, so the time is cut to the second here already. A write
    /// then counts as a little earlier than it was, which only makes its confirmation stricter.
    private func writeTime() -> Date {
        Self.toTheSecond(clock())
    }

    private static func toTheSecond(_ time: Date) -> Date {
        Date(timeIntervalSince1970: time.timeIntervalSince1970.rounded(.down))
    }

    /// The same for a write that cannot be made again: a change to an original, or a deletion.
    private func noteWrite(on side: Side, _ action: String) {
        guard watched.contains(side) else { return }
        state.unconfirmedWrites.append(UnconfirmedWrite(side: side, time: writeTime(), action: action))
        watchedWrites += 1
    }

    /// Only the user's answer marks a copy to be made again; see `SyncState.copiesInDoubt`. It is
    /// carried out also where the calendar is not watched, as with the check switched off: the
    /// user said so, and an answer that nothing ever acts on would stand there for good.
    private func remakeWanted(_ m: Mapping) -> Bool {
        state.remakesApproved[m.originKey] != nil
    }

    /// Makes a copy again that the user did not find on the server: the old one goes from this
    /// Mac and a new one is written, now that the account works. The app never does this on its
    /// own finding. A copy can be on the server without showing the server's id here, and deleting
    /// such a copy here may leave the one on the server where it is, next to the new one.
    private func remakeCopy(_ provider: CalendarProvider, mapping m: Mapping, origin o: SyncEvent, copy c: SyncEvent?, expected: SyncEvent, originSide: Side, report: inout SyncReport) async {
        // The new one is a new copy like any other, so the earlier one stays until it may be made.
        guard await mayCreate(on: originSide.other, provider: provider, report: &report) else {
            step(.holdBack, on: originSide.other, key: m.originKey, event: o)
            return
        }
        let action = "Make copy of \(o.summaryLine) again on \(provider.displayName) (you did not find the earlier one in Outlook)"
        step(.makeAgain, on: originSide.other, key: m.originKey, event: o, why: "you did not find the earlier one in Outlook")
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.remade += 1; return }
        do {
            if let c {
                try await provider.deleteEvent(id: c.id!)
                noteWrite(on: originSide.other, "Delete the earlier copy of \(o.summaryLine) on \(provider.displayName)")
            }
            // From here on the pair has no copy. Should creating fail, the next run finds an original
            // without a copy and makes one, which comes to the same.
            state.remove(originSide: originSide, originId: m.originId)
            state.remakesApproved.removeValue(forKey: m.originKey)
            state.copiesInDoubt.removeValue(forKey: m.originKey)
            state.forgetUnconfirmedCopy(m.originKey)
            // The user's answer is gone with the pair. Should the new copy be written only by a
            // later run, this is what says that it is one the user did not find before. Under
            // both ids the original may go by: the pair's, and the one it was read by now.
            for key in Set([m.originKey, Mapping.key(originSide, o.id!)]) { state.remakesUnwritten[key] = m.originStart }
            save(&report)
            let stored = try await provider.createEvent(expected)
            guard let copyId = stored.id else { throw ProviderError.invalidResponse("created event has no id") }
            state.upsert(Mapping(originSide: originSide, originId: o.id!, copyId: copyId,
                                 originFingerprint: Fingerprint.content(of: o, includeAttendees: true),
                                 copyFingerprint: Fingerprint.content(of: stored, includeAttendees: false),
                                 originStart: o.time.startInstant, originTitle: o.title, lastSyncedAt: Date(), originTime: o.time))
            noteNewCopyWritten(on: originSide.other, originKey: Mapping.key(originSide, o.id!))
            state.remakesUnwritten.removeValue(forKey: m.originKey)
            gates[originSide.other]?.created(copyId)
            report.remade += 1
            save(&report)
        } catch {
            issue(&report, side: originSide.other, subject: o.title, "could not make the copy again: \(describe(error))", error: error,
                  step: .makeAgain, key: m.originKey, start: o.time.startInstant)
        }
    }

    // MARK: - Helpers

    private func remove(mapping: Mapping, report: inout SyncReport) {
        guard !options.dryRun else { return }
        state.remove(originSide: mapping.originSide, originId: mapping.originId)
        save(&report)
    }

    private func save(_ report: inout SyncReport) {
        do {
            try persist(state)
        } catch {
            issue(&report, side: nil, subject: "state", "could not save state: \(describe(error))", error: error, place: .saveState)
        }
    }

    /// Notes a failure, or a safety stop, in the report, the log and the journal. For the journal,
    /// `step` says what was being done, `key` and `start` to which event, and `count` and `total`
    /// how much a stop held back, out of how many or the limit.
    private func issue(_ report: inout SyncReport, side: Side?, subject: String, _ message: String, error: Error? = nil,
                       place: JournalProblem.Place = .calendar, step: JournalProblem.Step? = nil, key: String? = nil,
                       start: Date? = nil, count: Int? = nil, of total: Int? = nil) {
        logger.error("\(subject): \(message)")
        report.issues.append(SyncIssue(side: side, subject: subject, message: message))
        journal?.write(JournalProblem(place, side: side, error: error, step: step, key: key, start: start, count: count, of: total))
    }

    /// Notes for the journal what is done to an event; see `SyncJournal`. A copy held back is noted
    /// once in a start of the app, not at every sync that finds it waiting.
    private func step(_ kind: JournalAction.Kind, on side: Side, key: String?, event e: SyncEvent, fields: [String]? = nil, why: String? = nil,
                      formerly: String? = nil) {
        guard let journal else { return }
        if kind == .holdBack, let key, !journal.firstTime("holdBack \(key)") { return }
        var action = JournalAction(kind, on: side, key: key, time: e.time, repeats: e.seriesMasterId != nil,
                                   meeting: !e.attendees.isEmpty || !e.isOrganizer, fields: fields, why: why, dryRun: options.dryRun)
        action.formerly = formerly.map(JournalCode.init)
        journal.write(action)
    }

    /// The same for a deletion the user is asked about, or has answered.
    private func step(_ kind: JournalAction.Kind, on side: Side, _ entry: PendingDeletion, why: String? = nil) {
        guard let journal else { return }
        journal.write(JournalAction(kind, on: side, key: entry.journalKey, time: entry.time, repeats: entry.repeats, why: why, dryRun: options.dryRun))
    }

    /// The same for the copy of a pair, of which only the record is at hand.
    private func step(_ kind: JournalAction.Kind, on side: Side, _ m: Mapping, why: String? = nil) {
        guard let journal else { return }
        var action = JournalAction(kind, on: side, key: m.originKey, time: m.originTime, why: why, dryRun: options.dryRun)
        if m.originTime == nil { action.start = m.originStart }
        journal.write(action)
    }

    private func describe(_ error: Error) -> String {
        if let p = error as? ProviderError { return p.errorDescription ?? "\(p)" }
        return (error as NSError).localizedDescription
    }
}
