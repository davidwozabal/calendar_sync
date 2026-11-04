import Foundation

/// Two-way reconciliation between two calendars.
///
/// Model: every user-authored event ("origin") on one side gets exactly one "copy" on the
/// other side. Copies are stamped with a `SyncTag` so they are never mistaken for origins
/// (which would otherwise cause copies of copies). The state database remembers, per pair,
/// a content fingerprint of both ends as of the last write; comparing current fingerprints
/// against them tells the engine which side changed. Edits on a copy flow back to the origin
/// for fields that are mirrored verbatim; other edits are reverted.
public final class SyncEngine: @unchecked Sendable {
    private let providers: [Side: CalendarProvider]
    private let options: SyncOptions
    private(set) public var state: SyncState
    private let persist: (SyncState) throws -> Void
    private let logger: SyncLogger
    private let now: Date
    private let timeZone: TimeZone

    public init(
        providerA: CalendarProvider,
        providerB: CalendarProvider,
        options: SyncOptions,
        state: SyncState,
        persist: @escaping (SyncState) throws -> Void,
        logger: SyncLogger,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) {
        self.providers = [.a: providerA, .b: providerB]
        self.options = options
        self.state = state
        self.persist = persist
        self.logger = logger
        self.now = now
        self.timeZone = timeZone
    }

    // MARK: - Run

    public func run() async -> SyncReport {
        var report = SyncReport(started: now)
        report.dryRun = options.dryRun
        let window = options.window.interval(now: now, timeZone: timeZone)
        logger.info("Sync started (window \(ISO8601.string(window.start)) – \(ISO8601.string(window.end)))\(options.dryRun ? " [dry run]" : "")")
        state.lastRunStarted = now

        let eventsA: [SyncEvent]
        let eventsB: [SyncEvent]
        do {
            async let la = providers[.a]!.listEvents(in: window)
            async let lb = providers[.b]!.listEvents(in: window)
            (eventsA, eventsB) = try await (la, lb)
        } catch {
            report.fatalError = "Could not list events: \(describe(error))"
            logger.error(report.fatalError!)
            report.finished = Date()
            return report
        }
        report.listedA = eventsA.count
        report.listedB = eventsB.count
        logger.info("Listed \(eventsA.count) events on \(providers[.a]!.displayName), \(eventsB.count) on \(providers[.b]!.displayName)")

        let forceRefresh = state.contentOptionsHash != nil && state.contentOptionsHash != options.contentOptionsHash
        if forceRefresh { logger.info("Copy options changed; refreshing all copies") }

        let partitioned: [Side: Partition] = [.a: Partition(eventsA, side: .a, logger: logger), .b: Partition(eventsB, side: .b, logger: logger)]

        for originSide in Side.allCases {
            await syncDirection(
                originSide: originSide,
                origins: partitioned[originSide]!.origins,
                copies: partitioned[originSide.other]!.copies,
                window: window,
                forceRefresh: forceRefresh,
                report: &report
            )
        }

        if !options.dryRun {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            if let pruneBefore = cal.date(byAdding: .day, value: -(options.window.pastDays + 60), to: window.start) {
                state.prune(before: pruneBefore)
            }
            state.contentOptionsHash = options.contentOptionsHash
            if report.fatalError == nil && report.issues.isEmpty { state.lastSuccessfulSync = Date() }
            save(&report)
        }
        report.finished = Date()
        logger.info("Sync finished: \(report.summaryLine)")
        return report
    }

    // MARK: - One direction

    private struct Partition {
        var origins: [String: SyncEvent] = [:]
        var copies: [String: SyncEvent] = [:]

        init(_ events: [SyncEvent], side: Side, logger: SyncLogger) {
            for e in events {
                guard let id = e.id else { continue }
                if let tag = e.syncTag {
                    if tag.originSide == side {
                        logger.warning("Event \(e.summaryLine) on side \(side.rawValue) claims its origin is on the same side; ignoring it")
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

        // Copies that carry a tag but are unknown to the state: candidates for re-linking.
        var mappedCopyIds = Set(state.mappings.filter { $0.originSide == originSide }.map(\.copyId))
        var orphansByOrigin: [String: [SyncEvent]] = [:]
        for (id, c) in copies where !mappedCopyIds.contains(id) {
            if let tag = c.syncTag { orphansByOrigin[tag.originId, default: []].append(c) }
        }

        // Phase 1: known pairs.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let slideOutCutoff = cal.date(byAdding: .day, value: 1, to: window.start)!

        // Mass-deletion guard: if most mapped origins vanished at once, something is wrong
        // (wrong calendar selected, listing bug, account change). Refuse to delete.
        let inWindow = state.mappings.filter { $0.originSide == originSide && $0.originStart >= slideOutCutoff }
        let missing = inWindow.filter { origins[$0.originId] == nil }
        var deletionsSuspended = false
        if !options.allowMassDeletion, missing.count >= options.massDeletionMinimumCount,
           Double(missing.count) >= options.massDeletionFraction * Double(inWindow.count) {
            deletionsSuspended = true
            issue(&report, side: originSide, subject: "safety",
                  "\(missing.count) of \(inWindow.count) synced events disappeared from \(originProvider.displayName) at once; refusing to delete their copies. If this is intended, enable 'Allow mass deletion' once and sync again.")
        }

        for m in state.mappings where m.originSide == originSide {
            var origin = origins[m.originId]
            let copy = copies[m.copyId]

            if origin == nil {
                if m.originStart < slideOutCutoff {
                    // The origin has slid out of the past edge of the window; leave the pair alone.
                    continue
                }
                if deletionsSuspended { continue }
                if options.verifyDeletions {
                    do {
                        if let fetched = try await originProvider.getEvent(id: m.originId),
                           !fetched.isCancelled,
                           DateInterval(start: fetched.time.startInstant, end: max(fetched.time.endInstant, fetched.time.startInstant)).intersects(window) {
                            logger.debug("Origin \(fetched.summaryLine) missing from listing but still exists; using fetched version")
                            origin = fetched
                        }
                    } catch {
                        issue(&report, side: originSide, subject: m.originTitle, "could not verify deletion: \(describe(error))")
                        continue
                    }
                }
                if origin == nil {
                    await deleteCopy(copyProvider, copyId: m.copyId, title: m.originTitle, reason: "origin deleted", mapping: m, report: &report)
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

            let tag = SyncTag(originSide: originSide, originId: o.id!, originSeriesId: o.seriesMasterId)
            let expected = Transform.makeCopy(of: o, options: dir, tag: tag)

            guard let c = copy else {
                switch options.copyDeletionPolicy {
                case .recreateCopy:
                    logger.info("Copy of \(o.summaryLine) was deleted on \(copyProvider.displayName); re-creating it")
                    await createCopy(copyProvider, origin: o, expected: expected, originSide: originSide, report: &report, note: "re-created")
                case .deleteOrigin:
                    await deleteOrigin(originProvider, origin: o, mapping: m, report: &report)
                    origins.removeValue(forKey: o.id!)
                case .ignoreOrigin:
                    logger.info("Copy of \(o.summaryLine) was deleted; origin will no longer be synced")
                    if !options.dryRun {
                        state.ignoredOrigins.insert(Mapping.key(originSide, o.id!))
                        state.remove(originSide: originSide, originId: o.id!)
                        save(&report)
                    }
                    report.actions.append("Stop syncing \(o.summaryLine) (its copy was deleted)")
                }
                continue
            }

            let originFp = Fingerprint.content(of: o, includeAttendees: true)
            let copyFp = Fingerprint.content(of: c, includeAttendees: false)
            let originChanged = forceRefresh || originFp != m.originFingerprint
            let copyChanged = copyFp != m.copyFingerprint
            let copyDiff = Transform.differingFields(actual: c, expected: expected)

            if copyDiff.isEmpty {
                // Copy already matches. Refresh fingerprints silently so that server-side
                // normalisation or irrelevant origin edits do not trigger writes later.
                if originChanged || copyChanged, !options.dryRun {
                    var updated = m
                    updated.originFingerprint = originFp
                    updated.copyFingerprint = copyFp
                    updated.originStart = o.time.startInstant
                    updated.originTitle = o.title
                    state.upsert(updated)
                }
                report.unchanged += 1
                continue
            }

            switch (originChanged, copyChanged) {
            case (false, true):
                await writeBackOrRevert(origin: o, copy: c, expected: expected, dir: dir, originSide: originSide, report: &report, note: "edited on \(copyProvider.displayName)")
            case (true, true):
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
                    await writeBackOrRevert(origin: o, copy: c, expected: expected, dir: dir, originSide: originSide, report: &report, note: "conflict, copy wins")
                } else {
                    await updateCopy(copyProvider, copyId: c.id!, origin: o, expected: expected, originSide: originSide, report: &report, note: "conflict, origin wins")
                }
            default:
                await updateCopy(copyProvider, copyId: c.id!, origin: o, expected: expected, originSide: originSide, report: &report, note: originChanged ? "origin changed" : "copy drifted")
            }
        }

        // Phase 2: origins without a mapping.
        mappedCopyIds = Set(state.mappings.filter { $0.originSide == originSide }.map(\.copyId))
        for (id, o) in origins.sorted(by: { $0.value.time.startInstant < $1.value.time.startInstant }) {
            guard state.mapping(originSide: originSide, originId: id) == nil else { continue }
            if state.ignoredOrigins.contains(Mapping.key(originSide, id)) { continue }
            if let reason = Transform.filterReason(for: o, options: dir) {
                logger.debug("Skipping \(o.summaryLine): \(reason)")
                report.skipped += 1
                continue
            }
            let tag = SyncTag(originSide: originSide, originId: id, originSeriesId: o.seriesMasterId)
            let expected = Transform.makeCopy(of: o, options: dir, tag: tag)

            if var candidates = orphansByOrigin[id], !candidates.isEmpty {
                // State was lost (or a previous run crashed after creating the copy): re-link.
                candidates.sort { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
                let keep = candidates.removeFirst()
                orphansByOrigin[id] = candidates
                logger.info("Re-linking existing copy of \(o.summaryLine)")
                report.orphansAdopted += 1
                mappedCopyIds.insert(keep.id!)
                if Transform.differingFields(actual: keep, expected: expected).isEmpty {
                    if !options.dryRun {
                        state.upsert(Mapping(originSide: originSide, originId: id, copyId: keep.id!,
                                             originFingerprint: Fingerprint.content(of: o, includeAttendees: true),
                                             copyFingerprint: Fingerprint.content(of: keep, includeAttendees: false),
                                             originStart: o.time.startInstant, originTitle: o.title, lastSyncedAt: Date()))
                        save(&report)
                    }
                } else {
                    await updateCopy(copyProvider, copyId: keep.id!, origin: o, expected: expected, originSide: originSide, report: &report, note: "re-linked and refreshed")
                }
                continue
            }
            await createCopy(copyProvider, origin: o, expected: expected, originSide: originSide, report: &report, note: nil)
        }

        // Phase 3: tagged copies nobody claims (origin deleted while state was lost, or duplicates).
        if options.cleanUpOrphans {
            for (originId, list) in orphansByOrigin {
                for orphan in list where !mappedCopyIds.contains(orphan.id!) {
                    let known = origins[originId] != nil
                    let reason = known ? "duplicate copy" : "orphaned copy (origin no longer exists)"
                    logger.info("Removing \(reason) \(orphan.summaryLine) on \(copyProvider.displayName)")
                    report.actions.append("Delete \(reason) \(orphan.summaryLine) on \(copyProvider.displayName)")
                    if options.dryRun { report.orphansDeleted += 1; continue }
                    do {
                        try await copyProvider.deleteEvent(id: orphan.id!)
                        report.orphansDeleted += 1
                    } catch {
                        issue(&report, side: originSide.other, subject: orphan.title, "could not delete orphan: \(describe(error))")
                    }
                }
            }
        }
    }

    // MARK: - Write operations

    private func createCopy(_ provider: CalendarProvider, origin o: SyncEvent, expected: SyncEvent, originSide: Side, report: inout SyncReport, note: String?) async {
        let action = "Create copy of \(o.summaryLine) on \(provider.displayName)" + (note.map { " (\($0))" } ?? "")
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.created += 1; return }
        do {
            let stored = try await provider.createEvent(expected)
            guard let copyId = stored.id else { throw ProviderError.invalidResponse("created event has no id") }
            state.upsert(Mapping(originSide: originSide, originId: o.id!, copyId: copyId,
                                 originFingerprint: Fingerprint.content(of: o, includeAttendees: true),
                                 copyFingerprint: Fingerprint.content(of: stored, includeAttendees: false),
                                 originStart: o.time.startInstant, originTitle: o.title, lastSyncedAt: Date()))
            report.created += 1
            save(&report)
        } catch {
            issue(&report, side: originSide.other, subject: o.title, "could not create copy: \(describe(error))")
        }
    }

    private func updateCopy(_ provider: CalendarProvider, copyId: String, origin o: SyncEvent, expected: SyncEvent, originSide: Side, report: inout SyncReport, note: String) async {
        let action = "Update copy of \(o.summaryLine) on \(provider.displayName) (\(note))"
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.updated += 1; return }
        do {
            let stored = try await provider.updateEvent(id: copyId, with: expected, fields: Set(CopyField.allCases))
            state.upsert(Mapping(originSide: originSide, originId: o.id!, copyId: stored.id ?? copyId,
                                 originFingerprint: Fingerprint.content(of: o, includeAttendees: true),
                                 copyFingerprint: Fingerprint.content(of: stored, includeAttendees: false),
                                 originStart: o.time.startInstant, originTitle: o.title, lastSyncedAt: Date()))
            report.updated += 1
            save(&report)
        } catch {
            if case ProviderError.notFound = error {
                logger.warning("Copy of \(o.summaryLine) vanished while updating; it will be handled on the next run")
            }
            issue(&report, side: originSide.other, subject: o.title, "could not update copy: \(describe(error))")
        }
    }

    private func writeBackOrRevert(origin o: SyncEvent, copy c: SyncEvent, expected: SyncEvent, dir: DirectionOptions, originSide: Side, report: inout SyncReport, note: String) async {
        let originProvider = providers[originSide]!
        let copyProvider = providers[originSide.other]!
        let diff = Transform.differingFields(actual: c, expected: expected)
        let apply = diff.intersection(Transform.backPropagatableFields(options: dir))

        if apply.isEmpty {
            await updateCopy(copyProvider, copyId: c.id!, origin: o, expected: expected, originSide: originSide, report: &report, note: "reverting edit on copy: \(diff.map(\.rawValue).sorted().joined(separator: ", ")) not mirrored")
            return
        }

        let fields = apply.map(\.rawValue).sorted().joined(separator: ", ")
        let action = "Write \(fields) of \(c.summaryLine) back to \(originProvider.displayName) (\(note))"
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.backPropagated += 1; return }
        do {
            let newOrigin = Transform.applyBack(fields: apply, from: c, to: o)
            let storedOrigin = try await originProvider.updateEvent(id: o.id!, with: newOrigin, fields: apply)
            report.backPropagated += 1
            // Fields that were edited on the copy but cannot flow back are reverted on the copy.
            let tag = SyncTag(originSide: originSide, originId: storedOrigin.id ?? o.id!, originSeriesId: storedOrigin.seriesMasterId)
            let expected2 = Transform.makeCopy(of: storedOrigin, options: dir, tag: tag)
            var storedCopy = c
            if !Transform.differingFields(actual: c, expected: expected2).isEmpty {
                logger.info("Reverting non-mirrored edits on copy \(c.summaryLine)")
                storedCopy = try await copyProvider.updateEvent(id: c.id!, with: expected2, fields: Set(CopyField.allCases))
                report.updated += 1
            }
            state.upsert(Mapping(originSide: originSide, originId: storedOrigin.id ?? o.id!, copyId: storedCopy.id ?? c.id!,
                                 originFingerprint: Fingerprint.content(of: storedOrigin, includeAttendees: true),
                                 copyFingerprint: Fingerprint.content(of: storedCopy, includeAttendees: false),
                                 originStart: storedOrigin.time.startInstant, originTitle: storedOrigin.title, lastSyncedAt: Date()))
            save(&report)
        } catch {
            issue(&report, side: originSide, subject: o.title, "could not write edit back: \(describe(error))")
        }
    }

    private func deleteCopy(_ provider: CalendarProvider, copyId: String, title: String, reason: String, mapping: Mapping, report: inout SyncReport) async {
        let action = "Delete copy of \"\(title)\" on \(provider.displayName) (\(reason))"
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.deleted += 1; return }
        do {
            try await provider.deleteEvent(id: copyId)
            report.deleted += 1
            remove(mapping: mapping, report: &report)
        } catch {
            issue(&report, side: mapping.copySide, subject: title, "could not delete copy: \(describe(error))")
        }
    }

    private func deleteOrigin(_ provider: CalendarProvider, origin o: SyncEvent, mapping: Mapping, report: inout SyncReport) async {
        let action = "Delete \(o.summaryLine) on \(provider.displayName) (its copy was deleted)"
        report.actions.append(action)
        logger.info(action)
        if options.dryRun { report.deleted += 1; return }
        do {
            try await provider.deleteEvent(id: o.id!)
            report.deleted += 1
            remove(mapping: mapping, report: &report)
        } catch {
            issue(&report, side: mapping.originSide, subject: o.title, "could not delete origin: \(describe(error))")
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
            issue(&report, side: nil, subject: "state", "could not save state: \(describe(error))")
        }
    }

    private func issue(_ report: inout SyncReport, side: Side?, subject: String, _ message: String) {
        logger.error("\(subject): \(message)")
        report.issues.append(SyncIssue(side: side, subject: subject, message: message))
    }

    private func describe(_ error: Error) -> String {
        if let p = error as? ProviderError { return p.errorDescription ?? "\(p)" }
        return (error as NSError).localizedDescription
    }
}
