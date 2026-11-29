import Foundation
import CalendarSyncCore

enum SyncEngineTests {
    static let all: [TestCase] = [
        TestCase(name: "engine: initial sync creates tagged copies both ways and is idempotent", body: initialSync),
        TestCase(name: "engine: origin edit propagates to copy", body: originEditPropagatesToCopy),
        TestCase(name: "engine: copy edit flows back for mirrored fields", body: copyEditFlowsBack),
        TestCase(name: "engine: edit of obfuscated title on copy is reverted", body: obfuscatedTitleReverted),
        TestCase(name: "engine: mixed copy edit writes back time and reverts title", body: mixedCopyEdit),
        TestCase(name: "engine: origin deletion deletes copy", body: originDeletion),
        TestCase(name: "engine: verify-deletion keeps copy when origin still exists", body: verifyDeletion),
        TestCase(name: "engine: copy deletion policy recreate", body: copyDeletionRecreate),
        TestCase(name: "engine: copy deletion policy deleteOrigin", body: copyDeletionDeleteOrigin),
        TestCase(name: "engine: copy deletion policy ignoreOrigin", body: copyDeletionIgnore),
        TestCase(name: "engine: conflict policies", body: conflictPolicies),
        TestCase(name: "engine: filters skip and remove copies", body: filters),
        TestCase(name: "engine: ignore title pattern", body: ignoreTitlePattern),
        TestCase(name: "engine: state loss re-links copies and removes duplicates", body: stateLoss),
        TestCase(name: "engine: orphan whose origin is gone is removed", body: orphanRemoved),
        TestCase(name: "engine: copies are never treated as origins", body: noCopiesOfCopies),
        TestCase(name: "engine: changing copy options refreshes all copies", body: optionsChange),
        TestCase(name: "engine: dry run writes nothing", body: dryRun),
        TestCase(name: "engine: server-side normalisation does not cause repeated writes", body: normalisation),
        TestCase(name: "engine: origin slid out of window is left alone", body: slidOutOfWindow),
        TestCase(name: "engine: one-way direction leaves other side untouched", body: oneWay),
        TestCase(name: "engine: listing failure aborts without changes", body: listingFailure),
        TestCase(name: "engine: write failure is reported and retried next run", body: writeFailure),
        TestCase(name: "engine: append attendees, link and privacy options", body: decorations),
        TestCase(name: "engine: all-day events round trip", body: allDay),
        TestCase(name: "engine: mass deletion is refused unless allowed", body: massDeletion),
        TestCase(name: "engine: write-back touches only the edited fields", body: fieldScopedWriteBack),
        TestCase(name: "engine: a copy with a new id keeps its pair", body: copyIdChange),
        TestCase(name: "engine: an origin with a new id keeps its copy", body: originIdChange),
        TestCase(name: "engine: copies tagged with only a link key re-link after state loss", body: hashedTagRelink),
        TestCase(name: "engine: state loss plus a new origin id re-links by signature", body: strayRelink),
        TestCase(name: "engine: a copy that lost its tag is not copied back", body: lostTag),
        TestCase(name: "engine: values the destination cannot store cause no repeated writes", body: storedFormNormalisation),
        TestCase(name: "engine: a server rewriting a copy causes no repeated writes", body: serverRewriteAtWrite),
        TestCase(name: "engine: server changes to soft fields are not treated as edits", body: softFieldChange),
        TestCase(name: "engine: edited copy of a meeting is reverted and the meeting left alone", body: meetingCopyEdit),
        TestCase(name: "engine: deleting a copy never deletes a meeting", body: meetingNotDeleted),
        TestCase(name: "engine: reverting stops when a copy keeps changing", body: driftLimit),
        TestCase(name: "engine: an event already on both calendars is not duplicated", body: twins),
        TestCase(name: "engine: events on both calendars stay out of the sync for good", body: twinsStayAlone),
        TestCase(name: "engine: removing all copies leaves the originals", body: removeAllCopies),
        TestCase(name: "engine: removing copies stops if a calendar cannot be read", body: removeAllCopiesFailure),
        TestCase(name: "engine: similar events count as already there", body: similarEvents),
        TestCase(name: "engine: an event in another calendar of the account counts as already there", body: siblingCalendars),
        TestCase(name: "engine: two events with one title on one day are both copied", body: sameTitleTwice),
        TestCase(name: "engine: recommended defaults sync edits both ways and leave meetings alone", body: recommendedIsTwoWay),
        TestCase(name: "engine: one title at two times on one day gives two events", body: oneTitleTwoTimes),
        TestCase(name: "engine: a Busy copy that lost its tag and pair is not copied back", body: lostTagBusy),
        TestCase(name: "engine: the preview shows what a real run does with a leftover series", body: previewMatchesRun),
        TestCase(name: "engine: automatic sync stops at an unusual wave of edited copies", body: writeBackLimit),
        TestCase(name: "engine: an origin that gets a new id when written to keeps its copy", body: writeBackNewId),
        TestCase(name: "linked: copies go into work only and never reach the calendar or Google", body: linkedOneWay),
        TestCase(name: "linked: an edit on a copy at work corrects the linked calendar", body: linkedEditsGoBack),
        TestCase(name: "linked: both ways, and nothing is passed on between linked calendars", body: linkedBothWays),
        TestCase(name: "linked: copies that lost their marker are not copied on by another pair", body: lostMarkerAcrossPairs),
        TestCase(name: "linked: the preview knows what earlier pairs would create", body: previewAcrossPairs),
        TestCase(name: "linked: deleting in the calendar removes the copy", body: linkedSourceDeleted),
        TestCase(name: "linked: details are shown only when switched on", body: linkedDetails),
        TestCase(name: "linked: an event already at work is not duplicated", body: linkedNoDuplicates),
        TestCase(name: "linked: removing copies respects and can span the pairs", body: linkedRemoval),
        TestCase(name: "linked: copies can be removed after a calendar was deleted", body: removalWithMissingCalendar),
        TestCase(name: "engine: the app's own copies in another calendar of the account do not count", body: relatedCopies),
        TestCase(name: "state: a state is tied to the calendars it was made for", body: stateBinding),
        TestCase(name: "report: several calendars merge into one report", body: reportParts),
        TestCase(name: "engine: automatic sync stops at an unusual wave of new copies", body: createLimit),
        TestCase(name: "engine: a mirroring service cannot cause a copy loop", body: mirrorLoop),
        TestCase(name: "engine: many copies without a known origin are not deleted", body: orphanGuard),
        TestCase(name: "engine: a copy moved out of the window is not duplicated", body: copyMovedOutOfWindow),
        TestCase(name: "engine: a dry run leaves state untouched even when healing", body: dryRunHealing),
    ]

    static func oneTitleTwoTimes() async throws {
        let h = Harness()
        h.options = .recommended
        h.b.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 1, hour: 10)))
        h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 1, hour: 14)))
        let r = await h.run()
        expectEqual(r.created, 2, "\(r.actions)")
        expectEqual(r.alreadyOnBoth, 0)
        expectEqual(h.a.copies.map(\.time), [h.timed(dayOffset: 1, hour: 10)])
        expectEqual(h.b.copies.map(\.time), [h.timed(dayOffset: 1, hour: 14)])
        expectEqual(h.b.copies[0].title, "Lecture")
        let r2 = await h.run()
        expectEqual(r2.changes, 0, "copies never travel back: \(r2.actions)")
        expectEqual(h.a.all.count, 2)
        expectEqual(h.b.all.count, 2)
    }

    static func lostTagBusy() async throws {
        let h = Harness()
        h.options = .recommended
        h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        // Someone cleared its notes and Apple Calendar gave it a new id, so neither its tag nor the
        // pair table says it is a copy any more. Copied on, it would appear in Google as "Busy".
        let copy = h.a.copies[0]
        h.a.edit(copy.id!) { $0.syncTag = nil }
        h.a.rename(copy.id!, to: "new-id")
        let r = await h.run()
        expectEqual(r.created, 0, "\(r.actions)")
        expectEqual(h.b.all.map(\.title), ["Dentist"])
        expectEqual(h.a.all.count, 1)
    }

    static func previewMatchesRun() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Weekly", time: h.timed(dayOffset: 3, hour: 9), seriesMasterId: "work-series"))
        h.b.add(SyncEvent(title: "Weekly", time: h.timed(dayOffset: 3, hour: 9), seriesMasterId: "google-series"))
        // The leftover at work has no such occurrence, but the whole series stays out of the sync.
        h.b.add(SyncEvent(title: "Weekly", time: h.timed(dayOffset: 10, hour: 9), seriesMasterId: "google-series"))
        h.options.dryRun = true
        let preview = await h.run()
        expect(h.state.ignoredOrigins.isEmpty, "a dry run records nothing")
        h.options.dryRun = false
        let real = await h.run()
        expectEqual(preview.created, real.created)
        expectEqual(real.created, 0, "\(real.actions)")
        expectEqual(preview.alreadyOnBoth, real.alreadyOnBoth)
    }

    static func writeBackLimit() async throws {
        let h = Harness()
        for i in 0..<4 { h.a.add(SyncEvent(title: "Event \(i)", time: h.timed(dayOffset: i + 1, hour: 9))) }
        await h.run()
        for c in h.b.copies { h.b.edit(c.id!) { $0.location = "Rewritten" } }

        h.options.writeBackLimit = 3
        let automatic = await h.run()
        expectEqual(automatic.backPropagated, 0)
        expectEqual(automatic.updated, 0, "the copies are not put back either")
        expectEqual(automatic.issues.count, 1)
        expect(h.a.origins.allSatisfy { $0.location == nil })
        expect(h.b.copies.allSatisfy { $0.location == "Rewritten" })

        // A few edits are normal.
        h.options.writeBackLimit = 4
        let few = await h.run()
        expectEqual(few.backPropagated, 4)
        expect(few.issues.isEmpty)
        expect(h.a.origins.allSatisfy { $0.location == "Rewritten" })

        // A manual sync has no limit.
        for c in h.b.copies { h.b.edit(c.id!) { $0.location = "Again" } }
        h.options.writeBackLimit = nil
        let manual = await h.run()
        expectEqual(manual.backPropagated, 4)
        expect(h.a.origins.allSatisfy { $0.location == "Again" })
    }

    static func writeBackNewId() async throws {
        let h = Harness()
        let origin = h.b.add(SyncEvent(title: "Weekly", time: h.timed(dayOffset: 2, hour: 15), seriesMasterId: "series"))
        await h.run()
        let copy = h.a.copies[0]
        h.a.edit(copy.id!) { $0.time = h.timed(dayOffset: 2, hour: 16) }
        h.b.newIdOnUpdate[origin.id!] = "moved-occurrence"

        let r1 = await h.run()
        expectEqual(r1.backPropagated, 1)
        expectEqual(r1.created, 0, "\(r1.actions)")
        expectEqual(h.state.mappings.map(\.originId), ["moved-occurrence"])
        expectEqual(h.a.all.count, 1)
        expectEqual(h.b.event("moved-occurrence")?.time, h.timed(dayOffset: 2, hour: 16))

        let r2 = await h.run()
        expectEqual(r2.changes, 0, "\(r2.actions)")
        expectEqual(h.a.all.count, 1)
        expectEqual(h.b.all.count, 1)
    }

    static func linkedOneWay() async throws {
        let h = Harness()
        h.options = .recommended
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        let kid = h.family.add(SyncEvent(title: "Judo", description: "Bring the belt", location: "Gym", time: h.timed(dayOffset: 3, hour: 16)))
        await h.run()
        let r1 = await h.runFamily()
        expectEqual(r1.created, 1)
        expect(r1.actions.contains { $0.hasPrefix("Create copy") && $0.hasSuffix("(from Family)") }, "\(r1.actions)")
        let copy = h.a.all.first { $0.syncTag?.namespace == Harness.familyNamespace }!
        expectEqual(copy.title, "Busy")
        expect(copy.description == nil && copy.location == nil)

        // Run after run, neither pair copies on the other's copies, and neither cleans them up.
        for _ in 0..<2 {
            let main = await h.run()
            expectEqual(main.changes, 0, "\(main.actions)")
            let second = await h.runFamily()
            expectEqual(second.changes, 0, "\(second.actions)")
        }
        expectEqual(h.a.all.count, 3, "the meeting and two Busy blocks")
        expectEqual(h.b.all.count, 2, "nothing from the linked calendar reaches Google")
        expectEqual(h.state.mappings.count, 2)
        expectEqual(h.familyState.mappings.count, 1)

        // A change in the calendar reaches the copy.
        h.family.edit(kid.id!) { $0.time = h.timed(dayOffset: 3, hour: 17) }
        let r2 = await h.runFamily()
        expectEqual(r2.updated, 1)
        expectEqual(h.a.event(copy.id!)?.time, h.timed(dayOffset: 3, hour: 17))

        // With write-back switched off, an edit on the copy stays out of the calendar and is undone.
        h.a.edit(copy.id!) { $0.time = h.timed(dayOffset: 4, hour: 9) }
        let r3 = await h.runFamily()
        expectEqual(r3.backPropagated, 0)
        expectEqual(h.a.event(copy.id!)?.time, h.timed(dayOffset: 3, hour: 17))
        expectEqual(h.family.event(kid.id!)?.time, h.timed(dayOffset: 3, hour: 17))

        // Deleting the copy leaves the original and does not bring the copy back.
        h.a.remove(copy.id!)
        let r4 = await h.runFamily()
        expectEqual(r4.created, 0)
        expect(h.family.event(kid.id!) != nil)
        expect(!h.a.all.contains { $0.syncTag?.namespace == Harness.familyNamespace })

        expect(h.family.calls.allSatisfy { $0 == "list" || $0.hasPrefix("get:") }, "wrote to the linked calendar: \(h.family.calls)")
    }

    static func linkedEditsGoBack() async throws {
        let h = Harness()
        h.options = .recommended
        h.familyToWork = DirectionOptions() // real title, location and notes, and edits go back
        let work = h.a.add(SyncEvent(title: "Faculty board", time: h.timed(dayOffset: 1, hour: 9)))
        let kid = h.family.add(SyncEvent(title: "Judo", location: "Gym", time: h.timed(dayOffset: 3, hour: 16)))
        await h.run()
        await h.runFamily()
        let copy = h.a.all.first { $0.syncTag?.namespace == Harness.familyNamespace }!
        expectEqual(copy.title, "Judo")
        expectEqual(copy.location, "Gym")

        // Corrected in the work calendar: the event in the linked calendar follows.
        h.a.edit(copy.id!) { $0.title = "Judo exam"; $0.time = h.timed(dayOffset: 3, hour: 17) }
        let main = await h.run()
        let r = await h.runFamily()
        expectEqual(main.changes, 0, "the main pair leaves that copy alone: \(main.actions)")
        expectEqual(r.backPropagated, 1, "\(r.actions)")
        expectEqual(h.family.event(kid.id!)?.title, "Judo exam")
        expectEqual(h.family.event(kid.id!)?.time, h.timed(dayOffset: 3, hour: 17))
        expectEqual(h.family.event(kid.id!)?.location, "Gym")
        expectEqual(h.a.event(copy.id!)?.title, "Judo exam")

        // Work events never reach the linked calendar, and its events never reach Google.
        expectEqual(h.family.all.map(\.id), [kid.id])
        expectEqual(h.b.all.map(\.title), ["Faculty board"])
        expectEqual(h.a.event(work.id!), work)

        let again = await h.run()
        let stable = await h.runFamily()
        expectEqual(again.changes + stable.changes, 0, "\(again.actions) \(stable.actions)")
    }

    static func linkedBothWays() async throws {
        let h = Harness()
        h.familyToWork = DirectionOptions()
        h.familyFromWork = DirectionOptions()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        h.family.add(SyncEvent(title: "Judo", time: h.timed(dayOffset: 3, hour: 16)))
        for round in 0..<3 {
            let main = await h.run()
            let linked = await h.runFamily()
            if round > 0 { expectEqual(main.changes + linked.changes, 0, "\(main.actions) \(linked.actions)") }
        }
        // The work event is in both linked calendars. Neither passes anything on to the other.
        expectEqual(h.a.all.map(\.title).sorted(), ["Dentist", "Judo", "Team meeting"])
        expectEqual(h.b.all.map(\.title).sorted(), ["Dentist", "Team meeting"])
        expectEqual(h.family.all.map(\.title).sorted(), ["Judo", "Team meeting"])
    }

    static func lostMarkerAcrossPairs() async throws {
        let h = Harness()
        h.familyToWork = DirectionOptions()
        h.familyFromWork = DirectionOptions()
        h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        h.family.add(SyncEvent(title: "Judo", time: h.timed(dayOffset: 3, hour: 16)))
        await h.run()
        await h.runFamily()
        // Someone clears the notes of both copies in the work calendar, and the markers with them.
        // Each pair still knows its own copy, but to the other pair it now looks like a work event.
        for c in h.a.all { h.a.edit(c.id!) { $0.syncTag = nil } }
        let main = await h.run()
        let linked = await h.runFamily()
        expectEqual(main.created + linked.created, 0, "\(main.actions) \(linked.actions)")
        expectEqual(h.b.all.map(\.title), ["Dentist"])
        expectEqual(h.family.all.map(\.title), ["Judo"])
        expectEqual(h.a.all.count, 2)
    }

    static func previewAcrossPairs() async throws {
        let h = Harness()
        h.familyToWork = DirectionOptions()
        // In both calendars: the main pair copies it, so the linked calendar must not copy it again.
        h.b.add(SyncEvent(title: "Concert", time: h.timed(dayOffset: 3, hour: 20)))
        h.family.add(SyncEvent(title: "Concert", time: h.timed(dayOffset: 3, hour: 20)))
        h.family.add(SyncEvent(title: "Judo", time: h.timed(dayOffset: 4, hour: 16)))

        h.options.dryRun = true
        let p1 = await h.run()
        let p2 = await h.runFamily()
        expectEqual(p1.created, 1)
        expectEqual(p2.created, 1, "\(p2.actions)")
        expectEqual(p2.alreadyOnBoth, 1)
        expect(h.a.all.isEmpty, "a preview writes nothing")

        h.options.dryRun = false
        let r1 = await h.run()
        let r2 = await h.runFamily()
        expectEqual(r1.created, p1.created)
        expectEqual(r2.created, p2.created)
        expectEqual(r2.alreadyOnBoth, p2.alreadyOnBoth)
        expectEqual(h.a.all.map(\.title).sorted(), ["Concert", "Judo"])
    }

    static func linkedSourceDeleted() async throws {
        let h = Harness()
        let kid = h.family.add(SyncEvent(title: "Judo", time: h.timed(dayOffset: 3, hour: 16)))
        await h.runFamily()
        expectEqual(h.a.all.count, 1)
        h.family.remove(kid.id!)
        let r = await h.runFamily()
        expectEqual(r.deleted, 1)
        expect(h.a.all.isEmpty)
    }

    static func linkedDetails() async throws {
        let h = Harness()
        h.family.add(SyncEvent(title: "Judo", description: "Bring the belt", location: "Gym", time: h.timed(dayOffset: 3, hour: 16)))
        await h.runFamily()
        expectEqual(h.a.copies[0].title, "Busy")

        // Switching details on updates the copy that is already there.
        h.familyToWork.titleMode = .verbatim
        h.familyToWork.copyDescription = true
        h.familyToWork.copyLocation = true
        let r = await h.runFamily()
        expectEqual(r.updated, 1)
        expectEqual(r.created, 0)
        let copy = h.a.copies[0]
        expectEqual(copy.title, "Judo")
        expectEqual(copy.description, "Bring the belt")
        expectEqual(copy.location, "Gym")
    }

    static func linkedNoDuplicates() async throws {
        let h = Harness()
        h.options = .recommended
        // Already a real event at work.
        h.a.add(SyncEvent(title: "School party", time: h.timed(dayOffset: 2, hour: 18)))
        h.family.add(SyncEvent(title: "School party", time: h.timed(dayOffset: 2, hour: 18)))
        // In both Google calendars: its copy from the main pair is a Busy block already.
        h.b.add(SyncEvent(title: "Concert", time: h.timed(dayOffset: 3, hour: 20)))
        h.family.add(SyncEvent(title: "Concert", time: h.timed(dayOffset: 3, hour: 20)))
        // Only in the linked calendar.
        h.family.add(SyncEvent(title: "Judo", time: h.timed(dayOffset: 4, hour: 16)))
        await h.run()
        let r = await h.runFamily()
        expectEqual(r.created, 1, "\(r.actions)")
        expectEqual(r.alreadyOnBoth, 2, "\(r.actions)")
        expectEqual(h.a.all.filter { $0.time == h.timed(dayOffset: 3, hour: 20) }.count, 1)
    }

    static func linkedRemoval() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        let personal = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        let kid = h.family.add(SyncEvent(title: "Judo", time: h.timed(dayOffset: 3, hour: 16)))
        await h.run()
        await h.runFamily()
        expectEqual(h.a.all.count, 3)
        let window = DateInterval(start: h.now.addingTimeInterval(-86400 * 30), end: h.now.addingTimeInterval(86400 * 30))

        // One pair alone leaves the other's copies.
        let linked = SyncEngine(providerA: h.a, providerB: h.family, options: h.options, state: h.familyState, persist: { _ in }, logger: h.logger, now: h.now, timeZone: h.tz, namespace: Harness.familyNamespace)
        let r1 = await linked.removeAllCopies(in: window)
        expectEqual(r1.deleted, 1)
        expectEqual(h.a.all.count, 2)
        expectEqual(h.b.all.count, 2)

        // Copies that still carry a marker can be removed whichever pair made them.
        h.familyState = linked.state
        await h.runFamily()
        expectEqual(h.a.all.count, 3)
        let main = SyncEngine(providerA: h.a, providerB: h.b, options: h.options, state: h.state, persist: { _ in }, logger: h.logger, now: h.now, timeZone: h.tz)
        let r2 = await main.removeAllCopies(in: window, includingOtherPairs: true)
        expectEqual(r2.deleted, 3)
        expectEqual(h.a.all.map(\.id), [work.id])
        expectEqual(h.b.all.map(\.id), [personal.id])
        expectEqual(h.family.all.map(\.id), [kid.id])
    }

    static func removalWithMissingCalendar() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        let personal = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        expectEqual(h.b.all.count, 2)
        // The work calendar was deleted, and its events with it. The copy in Google can still go.
        let gone = MissingCalendarProvider(side: .a, displayName: "Work")
        let engine = SyncEngine(providerA: gone, providerB: h.b, options: h.options, state: h.state, persist: { _ in }, logger: h.logger, now: h.now, timeZone: h.tz)
        let window = DateInterval(start: h.now.addingTimeInterval(-86400 * 30), end: h.now.addingTimeInterval(86400 * 30))
        let r = await engine.removeAllCopies(in: window)
        expectEqual(r.deleted, 1, "only the copy that still existed counts")
        expect(r.issues.isEmpty && r.fatalError == nil, "\(r.issues)")
        expectEqual(h.b.all.map(\.id), [personal.id])
        expect(!engine.state.isInUse)
    }

    static func relatedCopies() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        // Another calendar of the Google account holds this app's copy of the meeting, made for
        // another linked calendar. That says nothing about the calendar being synced here.
        h.b.related = [SyncEvent(id: "other", title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10),
                                 syncTag: SyncTag(originSide: .a, originId: "x", namespace: "other"))]
        let r = await h.run()
        expectEqual(r.created, 1, "\(r.actions)")
        expectEqual(r.alreadyOnBoth, 0)
    }

    static func stateBinding() async throws {
        var s = SyncState()
        expect(s.bind(to: ["apple:work", "apple:google"]))
        expect(s.bind(to: ["apple:other", "apple:google"]), "a state that holds nothing can move")
        expectEqual(s.calendars, ["apple:other", "apple:google"])

        s.mappings.append(Mapping(originSide: .a, originId: "o", copyId: "c", originFingerprint: "", copyFingerprint: "",
                                  originStart: Date(), originTitle: "x", lastSyncedAt: Date()))
        expect(s.isInUse)
        expect(s.bind(to: ["apple:other", "apple:google"]))
        expect(!s.bind(to: ["apple:work", "apple:google"]), "its copies were made for other calendars")
        expectEqual(s.calendars, ["apple:other", "apple:google"])

        // The calendars survive a round trip, and a file from before they were recorded still loads.
        let data = try JSONEncoder.sync.encode(s)
        expectEqual(try JSONDecoder.sync.decode(SyncState.self, from: data).calendars, s.calendars)
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json.removeValue(forKey: "calendars")
        var legacy = try JSONDecoder.sync.decode(SyncState.self, from: JSONSerialization.data(withJSONObject: json))
        expect(legacy.calendars == nil && legacy.isInUse)
        expect(legacy.bind(to: ["apple:work", "apple:google"]), "such a state is taken as matching")
    }

    static func reportParts() async throws {
        var main = SyncReport(started: Date())
        main.created = 2
        main.listedA = 5
        main.listedB = 3
        var part = SyncReport(started: Date())
        part.created = 1
        part.alreadyOnBoth = 4
        part.listedA = 5
        part.listedB = 7
        part.issues = [SyncIssue(side: nil, subject: "Family", message: "x")]
        main.merge(part, label: "Family")
        expectEqual(main.created, 3)
        expectEqual(main.listedA, 5, "the work calendar is scanned once")
        expectEqual(main.listedB, 10)
        expectEqual(main.parts, ["Family: 1 created, 4 already on both calendars, 1 errors"])
        expectEqual(main.summaryLine, "3 created, 4 already on both calendars, 1 errors (5 + 10 events scanned)")
    }

    static func copyIdChange() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.b.rename(h.b.copies[0].id!, to: "server-assigned")
        let r = await h.run()
        expectEqual(r.changes, 0, "\(r.actions)")
        expectEqual(h.b.all.count, 1)
        expectEqual(h.state.mappings.first?.copyId, "server-assigned")
    }

    static func originIdChange() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", description: "Agenda", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        let copyId = h.b.copies[0].id!
        h.a.rename(work.id!, to: "a-new-id")

        let r = await h.run()
        expectEqual(r.deleted, 0)
        expectEqual(r.created, 0)
        expectEqual(r.orphansAdopted, 1)
        expectEqual(h.b.all.map(\.id), [copyId], "the same copy survives")
        expectEqual(h.state.mappings.first?.originId, "a-new-id")
        expectEqual(h.b.copies[0].syncTag?.originId, "a-new-id", "the copy's tag follows the new id")
        let r2 = await h.run()
        expectEqual(r2.changes, 0)
    }

    static func hashedTagRelink() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        h.b.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10),
                          syncTag: SyncTag(originSide: .a, originId: SyncTag.hashedPrefix + SyncTag.linkKey(forOriginId: work.id!))))
        let r = await h.run()
        expectEqual(r.orphansAdopted, 1)
        expectEqual(r.created, 0)
        expectEqual(r.orphansDeleted, 0)
        expectEqual(h.b.all.count, 1)
    }

    static func strayRelink() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.a.rename(work.id!, to: "a-new-id")
        h.state = SyncState()
        let r = await h.run()
        expectEqual(r.created, 0)
        expectEqual(r.orphansDeleted, 0)
        expectEqual(r.orphansAdopted, 1)
        expectEqual(h.b.all.count, 1)
        expectEqual(h.b.copies[0].syncTag?.originId, "a-new-id")
    }

    static func lostTag() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.b.edit(h.b.copies[0].id!) { $0.syncTag = nil }
        let r = await h.run()
        expectEqual(r.created, 0, "\(r.actions)")
        expectEqual(h.a.all.count, 1)
        expectEqual(h.b.all.count, 1)
    }

    static func storedFormNormalisation() async throws {
        let h = Harness()
        // Like a calendar that only knows busy and free.
        let normalise: (SyncEvent) -> SyncEvent = { e in
            var e = e
            if e.availability != .free { e.availability = .busy }
            return e
        }
        h.b.storedFormHook = normalise
        h.b.mutateOnStore = normalise
        h.a.add(SyncEvent(title: "Maybe", time: h.timed(dayOffset: 1, hour: 10), availability: .tentative))
        let r1 = await h.run()
        expectEqual(r1.created, 1)
        expectEqual(h.b.copies[0].availability, .busy)
        let r2 = await h.run()
        expectEqual(r2.changes, 0, "\(r2.actions)")
    }

    static func serverRewriteAtWrite() async throws {
        let h = Harness()
        // The server changes the title in a way the app does not know about.
        h.b.mutateOnStore = { e in var e = e; e.title += " (external)"; return e }
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        let writes = h.b.calls.filter { $0.hasPrefix("update") || $0.hasPrefix("create") }.count
        let r = await h.run()
        expectEqual(r.changes, 0, "\(r.actions)")
        expectEqual(h.b.calls.filter { $0.hasPrefix("update") || $0.hasPrefix("create") }.count, writes)
    }

    static func softFieldChange() async throws {
        let h = Harness()
        let dentist = h.b.add(SyncEvent(title: "Dentist", description: "Original notes", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        // After syncing, a server reformats the body and adds a default reminder.
        let copy = h.a.copies[0]
        h.a.edit(copy.id!) { $0.description = "Original notes, reformatted"; $0.reminderMinutes = [30] }
        let r = await h.run()
        expectEqual(r.changes, 0, "\(r.actions)")
        expectEqual(h.b.event(dentist.id!)?.description, "Original notes", "descriptions never flow back")
        let r2 = await h.run()
        expectEqual(r2.changes, 0)

        // When the origin changes later, the copy is brought back in line.
        h.b.edit(dentist.id!) { $0.description = "New notes" }
        let r3 = await h.run()
        expectEqual(r3.updated, 1)
        expectEqual(h.a.event(copy.id!)?.description, "New notes")
    }

    static func meetingCopyEdit() async throws {
        let h = Harness()
        let meeting = h.a.add(SyncEvent(title: "Faculty meeting", time: h.timed(dayOffset: 1, hour: 10), attendees: [Attendee(name: "Bob", email: "bob@x.org")]))
        await h.run()
        let copy = h.b.copies[0]
        h.b.edit(copy.id!) { $0.time = h.timed(dayOffset: 1, hour: 11) }
        let r = await h.run()
        expectEqual(r.backPropagated, 0)
        expectEqual(r.updated, 1)
        expect(!h.a.calls.contains { $0.hasPrefix("update") }, "the meeting itself must not be written")
        expectEqual(h.a.event(meeting.id!)?.time, h.timed(dayOffset: 1, hour: 10))
        expectEqual(h.b.event(copy.id!)?.time, h.timed(dayOffset: 1, hour: 10))

        // The same holds for a meeting organised by someone else, even without a guest list.
        let h2 = Harness()
        h2.a.add(SyncEvent(title: "Their meeting", time: h2.timed(dayOffset: 1, hour: 10), isOrganizer: false))
        await h2.run()
        h2.b.edit(h2.b.copies[0].id!) { $0.time = h2.timed(dayOffset: 1, hour: 11) }
        let r2 = await h2.run()
        expectEqual(r2.backPropagated, 0)
        expect(!h2.a.calls.contains { $0.hasPrefix("update") })
    }

    static func meetingNotDeleted() async throws {
        let h = Harness()
        h.options.copyDeletionPolicy = .deleteOrigin
        let meeting = h.a.add(SyncEvent(title: "Faculty meeting", time: h.timed(dayOffset: 1, hour: 10), attendees: [Attendee(name: "Bob", email: "bob@x.org")]))
        await h.run()
        h.b.remove(h.b.copies[0].id!)
        let r = await h.run()
        expect(h.a.event(meeting.id!) != nil, "deleting would send cancellations")
        expectEqual(r.deleted, 0)
        expectEqual(r.created, 1)
    }

    static func driftLimit() async throws {
        let h = Harness()
        h.options.aToB.titleMode = .fixed("Busy")
        h.a.add(SyncEvent(title: "Secret", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        let id = h.b.copies[0].id!
        var reverts = 0
        for attempt in 0..<(SyncEngine.maxDriftWrites + 3) {
            h.b.edit(id) { $0.title = "Rewritten \(attempt)" }
            reverts += await h.run().updated
        }
        expectEqual(reverts, SyncEngine.maxDriftWrites)
        expect(h.logger.lines.contains { $0.contains("keeps changing") })
    }

    static func twins() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Conference dinner", time: h.timed(dayOffset: 3, hour: 19)))
        h.b.add(SyncEvent(title: "conference  dinner", time: h.timed(dayOffset: 3, hour: 19)))
        h.a.add(SyncEvent(title: "Only at work", time: h.timed(dayOffset: 3, hour: 9)))
        let r = await h.run()
        expectEqual(r.created, 1)
        expectEqual(r.alreadyOnBoth, 2)
        expectEqual(r.actions.filter { $0.hasPrefix("Leave alone") }.count, 2, "the preview names them")
        expectEqual(h.b.all.count, 2)
        expectEqual(h.a.all.count, 2)
    }

    static func twinsStayAlone() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Conference dinner", time: h.timed(dayOffset: 3, hour: 19)))
        let personal = h.b.add(SyncEvent(title: "Conference dinner", time: h.timed(dayOffset: 3, hour: 19)))
        let r1 = await h.run()
        expectEqual(r1.created, 0)

        // One side moves. The other is now stale, but neither may start to look like a new event.
        h.b.edit(personal.id!) { $0.time = h.timed(dayOffset: 3, hour: 20) }
        let r2 = await h.run()
        expectEqual(r2.created, 0, "\(r2.actions)")
        expectEqual(h.a.all.count, 1)
        expectEqual(h.b.all.count, 1)
        expectEqual(h.a.event(work.id!)?.time, h.timed(dayOffset: 3, hour: 19), "the other event is not touched")

        // Leftovers of a series: later occurrences must not be copied once the two have diverged.
        let series = Harness()
        series.a.add(SyncEvent(title: "Weekly", time: series.timed(dayOffset: 3, hour: 9), seriesMasterId: "work-series"))
        series.b.add(SyncEvent(title: "Weekly", time: series.timed(dayOffset: 3, hour: 9), seriesMasterId: "google-series"))
        await series.run()
        series.a.add(SyncEvent(title: "Weekly", time: series.timed(dayOffset: 10, hour: 9), seriesMasterId: "work-series"))
        series.b.add(SyncEvent(title: "Weekly", time: series.timed(dayOffset: 10, hour: 11), seriesMasterId: "google-series"))
        let r3 = await series.run()
        expectEqual(r3.created, 0, "\(r3.actions)")

        // A single event that happens to match one occurrence does not exclude the whole series.
        let single = Harness()
        single.a.add(SyncEvent(title: "Weekly", time: single.timed(dayOffset: 3, hour: 9)))
        single.b.add(SyncEvent(title: "Weekly", time: single.timed(dayOffset: 3, hour: 9), seriesMasterId: "google-series"))
        await single.run()
        single.b.add(SyncEvent(title: "Weekly", time: single.timed(dayOffset: 10, hour: 9), seriesMasterId: "google-series"))
        let r4 = await single.run()
        expectEqual(r4.created, 1)

        // A dry run must not record anything.
        let h2 = Harness()
        h2.a.add(SyncEvent(title: "Dinner", time: h2.timed(dayOffset: 3, hour: 19)))
        h2.b.add(SyncEvent(title: "Dinner", time: h2.timed(dayOffset: 3, hour: 19)))
        h2.options.dryRun = true
        await h2.run()
        expect(h2.state.ignoredOrigins.isEmpty)
    }

    static func removeAllCopies() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        let personal = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        expectEqual(h.a.all.count, 2)
        expectEqual(h.b.all.count, 2)
        // A tagged copy the pair table does not know about goes as well.
        h.b.add(SyncEvent(title: "Stray", time: h.timed(dayOffset: 4, hour: 9), syncTag: SyncTag(originSide: .a, originId: "gone")))

        let engine = SyncEngine(providerA: h.a, providerB: h.b, options: h.options, state: h.state, persist: { _ in }, logger: h.logger, now: h.now, timeZone: h.tz)
        let window = DateInterval(start: h.now.addingTimeInterval(-86400 * 30), end: h.now.addingTimeInterval(86400 * 30))
        let r = await engine.removeAllCopies(in: window)
        expectEqual(r.deleted, 3)
        expectEqual(h.a.all.map(\.id), [work.id])
        expectEqual(h.b.all.map(\.id), [personal.id])
        expect(engine.state.mappings.isEmpty)
    }

    static func removeAllCopiesFailure() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.a.failNextCall = ProviderError.http(status: 503, message: "down")
        let engine = SyncEngine(providerA: h.a, providerB: h.b, options: h.options, state: h.state, persist: { _ in }, logger: h.logger, now: h.now, timeZone: h.tz)
        let r = await engine.removeAllCopies(in: DateInterval(start: h.now.addingTimeInterval(-86400 * 30), end: h.now.addingTimeInterval(86400 * 30)))
        expect(r.fatalError != nil)
        expectEqual(r.deleted, 0)
        expectEqual(h.b.copies.count, 1)
        expectEqual(engine.state.mappings.count, 1)
    }

    static func similarEvents() async throws {
        let h = Harness()
        // Same time, title changed by another tool.
        h.a.add(SyncEvent(title: "Canceled: Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        h.b.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        // Not the same: one title on one day, but at different times.
        h.a.add(SyncEvent(title: "Seminar", time: h.timed(dayOffset: 2, hour: 10)))
        h.b.add(SyncEvent(title: "Seminar", time: h.timed(dayOffset: 2, hour: 14)))
        // Same start, end differs, nearly the same title.
        h.a.add(SyncEvent(title: "Faculty board meeting", time: h.timed(dayOffset: 3, hour: 9, duration: 3600)))
        h.b.add(SyncEvent(title: "Faculty board", time: h.timed(dayOffset: 3, hour: 9, duration: 7200)))
        // Not the same: at the same time, but about something else.
        h.a.add(SyncEvent(title: "Exam board", time: h.timed(dayOffset: 4, hour: 9)))
        h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 4, hour: 9)))
        // Not the same: one title, different days.
        h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 5, hour: 9)))
        h.b.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 6, hour: 9)))
        let r = await h.run()
        expectEqual(r.alreadyOnBoth, 4)
        expectEqual(r.created, 6)
        expectEqual(Set(h.b.copies.map(\.title)), ["Exam board", "Lecture", "Seminar"])
        expectEqual(Set(h.a.copies.map(\.title)), ["Dentist", "Lecture", "Seminar"])
    }

    static func siblingCalendars() async throws {
        let h = Harness()
        h.b.add(SyncEvent(title: "Weekly", time: h.timed(dayOffset: 1, hour: 10), seriesMasterId: "google-series"))
        // The work account holds it in another calendar, not in the one being synced.
        h.a.related = [SyncEvent(id: "other", title: "Weekly", time: h.timed(dayOffset: 1, hour: 10), seriesMasterId: "other-series")]
        let r = await h.run()
        expectEqual(r.created, 0)
        expectEqual(r.alreadyOnBoth, 1)
        expect(h.a.all.isEmpty)
    }

    static func sameTitleTwice() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Office hours", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        // Added later on the same day: its only look-alike is our own copy of the first one.
        h.a.add(SyncEvent(title: "Office hours", time: h.timed(dayOffset: 1, hour: 15)))
        let r = await h.run()
        expectEqual(r.created, 1)
        expectEqual(h.b.copies.count, 2)
    }

    static func recommendedIsTwoWay() async throws {
        let h = Harness()
        h.options = .recommended
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        let personal = h.b.add(SyncEvent(title: "Dentist", description: "Secret", location: "Downtown", time: h.timed(dayOffset: 2, hour: 15)))
        let meeting = h.a.add(SyncEvent(title: "Faculty board", time: h.timed(dayOffset: 3, hour: 9), attendees: [Attendee(name: "Bob", email: "bob@x.org")]))
        let r1 = await h.run()
        expectEqual(r1.created, 3)
        let busy = h.a.copies[0]
        let workCopy = h.b.copies.first { $0.title == "Team meeting" }!
        let meetingCopy = h.b.copies.first { $0.title == "Faculty board" }!
        expectEqual(busy.title, "Busy")
        expect(busy.description == nil && busy.location == nil, "no private details at work")

        // Moving the Busy block at work moves the Google event, whose other details stay.
        h.a.edit(busy.id!) { $0.time = h.timed(dayOffset: 2, hour: 16) }
        // Renaming and moving a work event's copy in Google changes the work event.
        h.b.edit(workCopy.id!) { $0.title = "Renamed"; $0.time = h.timed(dayOffset: 1, hour: 11) }
        // A meeting with other people is never changed, so nobody gets an email. Its copy is put back.
        h.b.edit(meetingCopy.id!) { $0.time = h.timed(dayOffset: 3, hour: 10) }
        let r2 = await h.run()
        expectEqual(r2.backPropagated, 2, "\(r2.actions)")
        let moved = h.b.event(personal.id!)
        expectEqual(moved?.time, h.timed(dayOffset: 2, hour: 16))
        expectEqual(moved?.title, "Dentist")
        expectEqual(moved?.description, "Secret")
        expectEqual(moved?.location, "Downtown")
        expectEqual(h.a.event(busy.id!)?.title, "Busy")
        expectEqual(h.a.event(work.id!)?.title, "Renamed")
        expectEqual(h.a.event(work.id!)?.time, h.timed(dayOffset: 1, hour: 11))
        expectEqual(h.a.event(meeting.id!), meeting)
        expectEqual(h.b.event(meetingCopy.id!)?.time, h.timed(dayOffset: 3, hour: 9))

        // A Busy block does not show the real title, so a title typed on it is undone, not written back.
        h.a.edit(busy.id!) { $0.title = "Typed at work" }
        let r3 = await h.run()
        expectEqual(r3.backPropagated, 0)
        expectEqual(h.a.event(busy.id!)?.title, "Busy")
        expectEqual(h.b.event(personal.id!)?.title, "Dentist")

        // Deleting a copy leaves the original and does not bring the copy back.
        h.b.remove(workCopy.id!)
        let r4 = await h.run()
        expectEqual(r4.created, 0)
        expectEqual(r4.deleted, 0)
        expect(h.a.event(work.id!) != nil)
        expect(!h.b.copies.contains { $0.title == "Renamed" })

        let r5 = await h.run()
        expectEqual(r5.changes, 0, "\(r5.actions)")
    }

    static func createLimit() async throws {
        let h = Harness()
        h.options.createLimit = 3
        for i in 0..<3 { h.a.add(SyncEvent(title: "Meeting \(i)", time: h.timed(dayOffset: 1 + i, hour: 10))) }
        let r1 = await h.run()
        expectEqual(r1.created, 3, "up to the limit is fine")

        for i in 0..<4 { h.a.add(SyncEvent(title: "New \(i)", time: h.timed(dayOffset: 10 + i, hour: 10))) }
        let r2 = await h.run()
        expectEqual(r2.created, 0)
        expectEqual(h.b.copies.count, 3)
        expectEqual(r2.issues.count, 1)

        // A manual sync has no limit.
        h.options.createLimit = nil
        let r3 = await h.run()
        expectEqual(r3.created, 4)
    }

    static func mirrorLoop() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        expectEqual(h.b.copies.count, 1)
        // Another service mirrors the Google calendar into the work calendar and drops the notes.
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        for _ in 0..<3 {
            let r = await h.run()
            expectEqual(r.created, 0, "\(r.actions)")
        }
        expectEqual(h.b.all.count, 1, "the echo must not be copied back")

        // An echo that keeps the notes carries a tag from its own side and is ignored as well.
        let h2 = Harness()
        let work = h2.a.add(SyncEvent(title: "Seminar", time: h2.timed(dayOffset: 2, hour: 10)))
        await h2.run()
        h2.a.add(SyncEvent(title: "Seminar", time: h2.timed(dayOffset: 2, hour: 10), syncTag: SyncTag(originSide: .a, originId: work.id!)))
        let r2 = await h2.run()
        expectEqual(r2.created, 0)
        expectEqual(h2.b.all.count, 1)
    }

    static func orphanGuard() async throws {
        let h = Harness()
        for i in 0..<6 {
            h.b.add(SyncEvent(title: "Copy \(i)", time: h.timed(dayOffset: 1, hour: 8 + i), syncTag: SyncTag(originSide: .a, originId: "gone-\(i)")))
        }
        var r = await h.run()
        expectEqual(r.orphansDeleted, 0)
        expectEqual(h.b.all.count, 6)
        expectEqual(r.issues.count, 1)
        h.options.allowMassDeletion = true
        r = await h.run()
        expectEqual(r.orphansDeleted, 6)
    }

    static func copyMovedOutOfWindow() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.b.edit(h.b.copies[0].id!) { $0.time = h.timed(dayOffset: 200, hour: 10) }
        let r = await h.run()
        expectEqual(r.created, 0)
        expectEqual(r.backPropagated, 1)
        expectEqual(h.b.all.count, 1)
    }

    static func dryRunHealing() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        let before = h.state.mappings
        let copyId = h.b.copies[0].id!
        h.b.rename(copyId, to: "server-assigned")
        h.a.rename(work.id!, to: "a-new-id")
        let calls = h.b.calls.count
        h.options.dryRun = true
        await h.run()
        expectEqual(h.state.mappings, before)
        expect(!h.b.calls.dropFirst(calls).contains { $0.hasPrefix("update") || $0.hasPrefix("create") || $0.hasPrefix("delete") })
    }

    static func massDeletion() async throws {
        let h = Harness()
        for i in 0..<6 { h.a.add(SyncEvent(title: "Meeting \(i)", time: h.timed(dayOffset: 1, hour: 8 + i))) }
        await h.run()
        expectEqual(h.b.copies.count, 6)
        for e in h.a.origins { h.a.remove(e.id!) }

        var r = await h.run()
        expectEqual(r.deleted, 0)
        expectEqual(h.b.copies.count, 6)
        expectEqual(r.issues.count, 1)
        expect(r.issues[0].message.contains("refusing to delete"))

        h.options.allowMassDeletion = true
        r = await h.run()
        expectEqual(r.deleted, 6)
        expect(h.b.copies.isEmpty)

        // A small number of deletions is fine without the override.
        let h2 = Harness()
        let keep = h2.a.add(SyncEvent(title: "Keep", time: h2.timed(dayOffset: 1, hour: 8)))
        let gone = h2.a.add(SyncEvent(title: "Gone", time: h2.timed(dayOffset: 1, hour: 9)))
        await h2.run()
        h2.a.remove(gone.id!)
        let r2 = await h2.run()
        expectEqual(r2.deleted, 1)
        expectEqual(h2.b.copies.count, 1)
        _ = keep
    }

    static func fieldScopedWriteBack() async throws {
        let h = Harness()
        h.b.add(SyncEvent(title: "Dentist", description: "Rich body", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let copy = h.a.copies[0]
        h.a.edit(copy.id!) { $0.time = h.timed(dayOffset: 2, hour: 16) }
        let r = await h.run()
        expectEqual(r.backPropagated, 1)
        expectEqual(h.b.lastUpdateFields, [.time])
        expectEqual(h.b.origins[0].description, "Rich body")
    }

    static func initialSync() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", description: "Agenda", location: "Room 1", time: h.timed(dayOffset: 1, hour: 10), attendees: [Attendee(name: "Bob", email: "bob@x.org")]))
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))

        let r1 = await h.run()
        expectEqual(r1.created, 2)
        expect(r1.succeeded, "\(r1.issues)")
        expectEqual(h.b.copies.count, 1)
        expectEqual(h.a.copies.count, 1)
        let copyOnGoogle = h.b.copies[0]
        expectEqual(copyOnGoogle.title, "Team meeting")
        expectEqual(copyOnGoogle.description, "Agenda")
        expectEqual(copyOnGoogle.location, "Room 1")
        expectEqual(copyOnGoogle.syncTag, SyncTag(originSide: .a, originId: work.id!))
        expect(copyOnGoogle.attendees.isEmpty, "copies must never carry attendees")
        expectEqual(h.a.copies[0].syncTag?.originId, dentist.id)
        expectEqual(h.state.mappings.count, 2)

        let r2 = await h.run()
        expectEqual(r2.changes, 0)
        expectEqual(r2.unchanged, 2)
        expectEqual(h.a.all.count, 2)
        expectEqual(h.b.all.count, 2)
    }

    static func originEditPropagatesToCopy() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.a.edit(work.id!) { $0.title = "Team meeting (moved)"; $0.time = h.timed(dayOffset: 1, hour: 11) }

        let r = await h.run()
        expectEqual(r.updated, 1)
        expectEqual(r.created, 0)
        let copy = h.b.copies[0]
        expectEqual(copy.title, "Team meeting (moved)")
        expectEqual(copy.time, h.timed(dayOffset: 1, hour: 11))
    }

    static func copyEditFlowsBack() async throws {
        let h = Harness()
        let dentist = h.b.add(SyncEvent(title: "Dentist", location: "Downtown", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let copy = h.a.copies[0]
        h.a.edit(copy.id!) { $0.time = h.timed(dayOffset: 2, hour: 16); $0.location = "Uptown" }

        let r = await h.run()
        expectEqual(r.backPropagated, 1)
        expectEqual(r.updated, 0)
        let origin = h.b.event(dentist.id!)!
        expectEqual(origin.time, h.timed(dayOffset: 2, hour: 16))
        expectEqual(origin.location, "Uptown")
        expectEqual(origin.title, "Dentist")

        let r2 = await h.run()
        expectEqual(r2.changes, 0, "no ping-pong after a write-back")
    }

    static func obfuscatedTitleReverted() async throws {
        let h = Harness()
        h.options.bToA.titleMode = .fixed("Busy")
        h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let copy = h.a.copies[0]
        expectEqual(copy.title, "Busy")
        h.a.edit(copy.id!) { $0.title = "Busy - dentist?" }

        let r = await h.run()
        expectEqual(r.updated, 1)
        expectEqual(r.backPropagated, 0)
        expectEqual(h.a.event(copy.id!)?.title, "Busy")
        expectEqual(h.b.origins[0].title, "Dentist")
    }

    static func mixedCopyEdit() async throws {
        let h = Harness()
        h.options.bToA.titleMode = .prefix("[P] ")
        h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let copy = h.a.copies[0]
        h.a.edit(copy.id!) { $0.title = "Something else"; $0.time = h.timed(dayOffset: 3, hour: 9) }

        let r = await h.run()
        expectEqual(r.backPropagated, 1)
        expectEqual(r.updated, 1)
        expectEqual(h.b.origins[0].time, h.timed(dayOffset: 3, hour: 9))
        expectEqual(h.a.event(copy.id!)?.title, "[P] Dentist")
    }

    static func originDeletion() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        expectEqual(h.b.copies.count, 1)
        h.a.remove(work.id!)

        let r = await h.run()
        expectEqual(r.deleted, 1)
        expect(h.b.all.isEmpty)
        expect(h.state.mappings.isEmpty)
        expect(h.a.calls.contains("get:\(work.id!)"), "deletion is verified with a GET before acting")
    }

    final class FlakyProvider: FakeProvider {
        var hide: Set<String> = []
        override func listEvents(in window: DateInterval) async throws -> [SyncEvent] {
            try await super.listEvents(in: window).filter { !hide.contains($0.id!) }
        }
    }

    static func verifyDeletion() async throws {
        let flaky = FlakyProvider(side: .a, name: "Exchange")
        let h = Harness()
        let work = flaky.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        var state = SyncState()
        func run() async -> SyncReport {
            let e = SyncEngine(providerA: flaky, providerB: h.b, options: h.options, state: state, persist: { state = $0 }, logger: h.logger, now: h.now, timeZone: h.tz)
            let r = await e.run(); state = e.state; return r
        }
        await run()
        expectEqual(h.b.copies.count, 1)
        flaky.hide = [work.id!]
        let r = await run()
        expectEqual(r.deleted, 0)
        expectEqual(h.b.copies.count, 1)
    }

    static func copyDeletionRecreate() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.b.remove(h.b.copies[0].id!)
        let r = await h.run()
        expectEqual(r.created, 1)
        expectEqual(h.b.copies.count, 1)
    }

    static func copyDeletionDeleteOrigin() async throws {
        let h = Harness()
        h.options.copyDeletionPolicy = .deleteOrigin
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.b.remove(h.b.copies[0].id!)
        let r = await h.run()
        expectEqual(r.deleted, 1)
        expect(h.a.event(work.id!) == nil)
        expect(h.state.mappings.isEmpty)
    }

    static func copyDeletionIgnore() async throws {
        let h = Harness()
        h.options.copyDeletionPolicy = .ignoreOrigin
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.b.remove(h.b.copies[0].id!)
        var r = await h.run()
        expectEqual(r.changes, 0)
        expect(h.a.event(work.id!) != nil)
        expect(h.b.copies.isEmpty)
        r = await h.run()
        expectEqual(r.created, 0, "ignored origins are not re-copied")
    }

    static func conflictPolicies() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        let copy = h.b.copies[0]
        h.a.edit(work.id!) { $0.time = h.timed(dayOffset: 1, hour: 11) }
        h.b.clock = h.a.clock.addingTimeInterval(600)
        h.b.edit(copy.id!) { $0.time = h.timed(dayOffset: 1, hour: 14) }

        var r = await h.run()
        expectEqual(r.conflicts, 1)
        expectEqual(r.backPropagated, 1)
        expectEqual(h.a.event(work.id!)?.time, h.timed(dayOffset: 1, hour: 14))

        h.options.conflictPolicy = .originWins
        h.a.edit(work.id!) { $0.time = h.timed(dayOffset: 1, hour: 9) }
        h.b.clock = h.a.clock.addingTimeInterval(600)
        h.b.edit(copy.id!) { $0.time = h.timed(dayOffset: 1, hour: 16) }
        r = await h.run()
        expectEqual(r.conflicts, 1)
        expectEqual(r.updated, 1)
        expectEqual(h.b.event(copy.id!)?.time, h.timed(dayOffset: 1, hour: 9))
    }

    static func filters() async throws {
        let h = Harness()
        h.options.aToB.skipPrivate = true
        h.a.add(SyncEvent(title: "Therapy", time: h.timed(dayOffset: 1, hour: 10), sensitivity: .private))
        h.a.add(SyncEvent(title: "Boring", time: h.timed(dayOffset: 1, hour: 12), myResponse: .declined))
        let normal = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 1, hour: 14)))
        var r = await h.run()
        expectEqual(r.created, 1)
        expectEqual(r.skipped, 2)
        expectEqual(h.b.copies.map(\.title), ["Lecture"])

        h.a.edit(normal.id!) { $0.sensitivity = .private }
        r = await h.run()
        expectEqual(r.deleted, 1)
        expect(h.b.copies.isEmpty)
        expect(h.state.mappings.isEmpty)
    }

    static func ignoreTitlePattern() async throws {
        let h = Harness()
        h.options.aToB.ignoreTitlePattern = "^(lunch|focus time)"
        h.a.add(SyncEvent(title: "Lunch with Anna", time: h.timed(dayOffset: 1, hour: 12)))
        h.a.add(SyncEvent(title: "Seminar", time: h.timed(dayOffset: 1, hour: 14)))
        let r = await h.run()
        expectEqual(r.created, 1)
        expectEqual(h.b.copies.map(\.title), ["Seminar"])
    }

    static func stateLoss() async throws {
        let h = Harness()
        let work = h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        h.b.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10), syncTag: SyncTag(originSide: .a, originId: work.id!)))
        expectEqual(h.b.copies.count, 2)
        h.state = SyncState()

        let r = await h.run()
        expectEqual(r.orphansAdopted, 1)
        expectEqual(r.orphansDeleted, 1)
        expectEqual(r.created, 0)
        expectEqual(h.b.copies.count, 1)
        expectEqual(h.state.mappings.count, 1)
    }

    static func orphanRemoved() async throws {
        let h = Harness()
        h.b.add(SyncEvent(title: "Ghost", time: h.timed(dayOffset: 1, hour: 10), syncTag: SyncTag(originSide: .a, originId: "a-does-not-exist")))
        let r = await h.run()
        expectEqual(r.orphansDeleted, 1)
        expect(h.b.all.isEmpty)
    }

    static func noCopiesOfCopies() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        await h.run()
        await h.run()
        expectEqual(h.a.all.count, 1)
        expectEqual(h.b.all.count, 1)
    }

    static func optionsChange() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        expectEqual(h.b.copies[0].title, "Team meeting")
        h.options.aToB.titleMode = .fixed("Busy")
        let r = await h.run()
        expectEqual(r.updated, 1)
        expectEqual(h.b.copies[0].title, "Busy")
        let r2 = await h.run()
        expectEqual(r2.changes, 0)
    }

    static func dryRun() async throws {
        let h = Harness()
        h.options.dryRun = true
        h.a.add(SyncEvent(title: "Team meeting", time: h.timed(dayOffset: 1, hour: 10)))
        let r = await h.run()
        expectEqual(r.created, 1)
        expect(h.b.all.isEmpty)
        expect(h.state.mappings.isEmpty)
        expectEqual(r.actions.count, 1)
        expect(r.actions[0].hasPrefix("Create copy"))
    }

    static func normalisation() async throws {
        let h = Harness()
        h.b.mutateOnStore = { e in
            var e = e
            if let d = e.description { e.description = "  " + d.replacingOccurrences(of: "\n", with: "\n\n") + " \n" }
            return e
        }
        h.a.add(SyncEvent(title: "Team meeting", description: "Line 1\nLine 2", time: h.timed(dayOffset: 1, hour: 10)))
        let r1 = await h.run()
        expectEqual(r1.created, 1)
        let r2 = await h.run()
        expectEqual(r2.changes, 0, "normalised description must compare equal")
        let r3 = await h.run()
        expectEqual(r3.changes, 0)
    }

    static func slidOutOfWindow() async throws {
        let h = Harness()
        let past = h.timed(dayOffset: -30, hour: 10)
        h.state.upsert(Mapping(originSide: .a, originId: "old", copyId: "b-old", originFingerprint: "x", copyFingerprint: "y", originStart: past.startInstant, originTitle: "Old", lastSyncedAt: h.now))
        let r = await h.run()
        expectEqual(r.deleted, 0)
        expectEqual(h.state.mappings.count, 1)
        expect(!h.a.calls.contains("get:old"))
    }

    static func oneWay() async throws {
        let h = Harness()
        h.options.bToA.enabled = false
        h.a.add(SyncEvent(title: "Work", time: h.timed(dayOffset: 1, hour: 10)))
        h.b.add(SyncEvent(title: "Personal", time: h.timed(dayOffset: 1, hour: 18)))
        let r = await h.run()
        expectEqual(r.created, 1)
        expectEqual(h.a.all.count, 1)
        expectEqual(h.b.all.count, 2)
    }

    static func listingFailure() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Work", time: h.timed(dayOffset: 1, hour: 10)))
        h.b.failNextCall = ProviderError.http(status: 503, message: "down")
        let r = await h.run()
        expect(r.fatalError != nil)
        expect(h.b.all.isEmpty)
    }

    static func writeFailure() async throws {
        let h = Harness()
        h.a.add(SyncEvent(title: "Work", time: h.timed(dayOffset: 1, hour: 10)))
        h.b.failAfterListing = ProviderError.rateLimited(retryAfter: 5)
        let r1 = await h.run()
        expect(r1.fatalError == nil)
        expectEqual(r1.issues.count, 1)
        expect(h.b.copies.isEmpty)
        let r2 = await h.run()
        expect(r2.succeeded, "\(r2.issues)")
        expectEqual(h.b.copies.count, 1)
    }

    static func decorations() async throws {
        let h = Harness()
        h.options.aToB.appendAttendees = true
        h.options.aToB.appendOriginLink = true
        h.options.aToB.markPrivate = true
        h.options.aToB.copyAvailability = false
        h.options.aToB.reminders = .fixed(minutes: 10)
        h.a.add(SyncEvent(title: "Team meeting", description: "Agenda", time: h.timed(dayOffset: 1, hour: 10), availability: .tentative,
                          organizer: Attendee(name: "Alice", email: "alice@x.org"),
                          attendees: [Attendee(name: "Bob", email: "bob@x.org"), Attendee(email: "carol@x.org")],
                          reminderMinutes: [30], webLink: "https://outlook.example/evt"))
        await h.run()
        let c = h.b.copies[0]
        expectEqual(c.sensitivity, .private)
        expectEqual(c.availability, .busy)
        expectEqual(c.reminderMinutes, [10])
        let d = c.description ?? ""
        expect(d.contains("Agenda"))
        expect(d.contains("Organizer: Alice <alice@x.org>"))
        expect(d.contains("Attendees: Bob <bob@x.org>, carol@x.org"))
        expect(d.contains("Original event: https://outlook.example/evt"))

        // A changed title cannot flow back while the copy has decorations of its own, and
        // the copy is rewritten as a whole, which restores its description too.
        h.b.edit(c.id!) { $0.description = "I changed this"; $0.location = "Somewhere else" }
        h.options.aToB.copyLocation = false
        let r = await h.run()
        expectEqual(r.updated, 1)
        expectEqual(r.backPropagated, 0)
        expect((h.b.event(c.id!)?.description ?? "").contains("Agenda"))
    }

    static func allDay() async throws {
        let h = Harness()
        let day = CalendarDay(date: h.now, in: h.tz).adding(days: 3)
        h.a.add(SyncEvent(title: "Conference", time: .allDay(start: day, endExclusive: day.adding(days: 2))))
        let r = await h.run()
        expectEqual(r.created, 1)
        expectEqual(h.b.copies[0].time, .allDay(start: day, endExclusive: day.adding(days: 2)))
    }
}
