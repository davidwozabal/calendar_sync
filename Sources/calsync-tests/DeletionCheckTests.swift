import Foundation
import CalendarSyncCore

/// Deletions that wait for the user's decision instead of being carried over.
enum DeletionCheckTests {
    static let all: [TestCase] = [
        TestCase(name: "deletion check: a deleted original leaves its copy until the user decides", body: originalDeletedAsks),
        TestCase(name: "deletion check: a kept copy stays for good and is never copied on", body: keptCopyStays),
        TestCase(name: "deletion check: an original that is back ends the question", body: originalComesBack),
        TestCase(name: "deletion check: a deleted copy leaves its original until the user decides", body: copyDeletedAsks),
        TestCase(name: "deletion check: a meeting is never deleted, whatever was chosen", body: meetingsStay),
        TestCase(name: "deletion check: a copy that is back under a new id saves its original", body: copyComesBack),
        TestCase(name: "deletion check: an original moved out of the window raises no question", body: movedOutOfWindow),
        TestCase(name: "deletion check: many originals vanishing at once stop at the safety guard", body: massDisappearance),
        TestCase(name: "deletion check: a copy without a known original waits too", body: strayCopyAsks),
        TestCase(name: "deletion check: a question ends when its event slides out of the window", body: slidesOut),
        TestCase(name: "deletion check: the preview reports the question and writes nothing", body: previewReports),
        TestCase(name: "deletion check: a failed lookup keeps the question", body: lookupFailureKeepsQuestion),
        TestCase(name: "deletion check: both events gone leaves nothing to ask", body: bothGone),
        TestCase(name: "deletion check: a linked calendar asks, and a kept copy never reaches Google", body: linkedCalendarAsks),
        TestCase(name: "deletion check: a copy deleted at work can delete the linked original", body: linkedCopyDeleted),
        TestCase(name: "deletion check: with asking switched off deletions run as before", body: automaticPoliciesUnchanged),
        TestCase(name: "deletion check: removing all copies leaves the events the user kept", body: removalSparesKeptCopies),
        TestCase(name: "deletion check: nothing is carried out while dry run is on", body: dryRunDecidesNothing),
        TestCase(name: "deletion check: settings and records from before still load", body: olderFilesLoad),
    ]

    private static func asking() -> Harness {
        let h = Harness()
        h.options.originDeletionPolicy = .ask
        h.options.copyDeletionPolicy = .ask
        return h
    }

    private struct NoQuestion: Error, CustomStringConvertible {
        var description: String { "no deletion is waiting for a decision" }
    }

    /// The waiting deletion, by the title of the event that is still there. Fails the test, instead
    /// of stopping the whole run, when nothing waits.
    private static func question(_ state: SyncState, _ title: String? = nil) throws -> PendingDeletion {
        guard let entry = state.pendingDeletions.first(where: { title == nil || $0.title == title }) else { throw NoQuestion() }
        return entry
    }

    static func originalDeletedAsks() async throws {
        let h = asking()
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 2, hour: 10)))
        let other = h.a.add(SyncEvent(title: "Seminar", time: h.timed(dayOffset: 3, hour: 14)))
        await h.run()
        let copy = h.b.copies.first { $0.title == "Lecture" }!
        h.a.remove(lecture.id!)

        let r = await h.run()
        expectEqual(r.deleted, 0, "\(r.actions)")
        expect(h.b.event(copy.id!) != nil, "the copy must stay until the user decides")
        expectEqual(r.awaitingCheck, 1)
        expectEqual(r.checksAdded, 1)
        expect(r.changeSummary.contains("1 waiting for your check"), r.changeSummary)
        expect(r.actions.contains { $0.hasPrefix("Ask before deleting \"Lecture\" @ 20") && $0.contains("Z on Google") }, "\(r.actions)")
        expectEqual(h.state.pendingDeletions.count, 1)
        let entry = try question(h.state)
        expectEqual(entry.kind, .originalGone)
        expectEqual(entry.remainingSide, .b)
        expectEqual(entry.remainingId, copy.id!)
        expectEqual(entry.title, "Lecture")
        expectEqual(entry.time, h.timed(dayOffset: 2, hour: 10))
        expectEqual(h.state.mappings.count, 2, "the pair is kept while the question stands")

        // Later runs ask nothing new and write nothing.
        h.b.calls.removeAll()
        let r2 = await h.run()
        expectEqual(r2.awaitingCheck, 1)
        expectEqual(r2.checksAdded, 0)
        expectEqual(r2.changes, 0, "\(r2.actions)")
        expect(h.b.calls.allSatisfy { $0 == "list" || $0.hasPrefix("get:") }, "wrote to the calendar: \(h.b.calls)")
        expectEqual(h.state.pendingDeletions.map(\.detectedAt), [entry.detectedAt])

        // The rest of the sync goes on meanwhile.
        h.a.edit(other.id!) { $0.title = "Seminar (moved)" }
        let r3 = await h.run()
        expectEqual(r3.updated, 1)
        expectEqual(r3.awaitingCheck, 1)

        // The user's choice deletes exactly that copy.
        let done = await h.resolve([entry.id: .delete])
        expectEqual(done.deleted, 1, "\(done.actions)")
        expect(done.issues.isEmpty)
        expect(h.b.event(copy.id!) == nil)
        expectEqual(h.b.copies.map(\.title), ["Seminar (moved)"])
        expect(h.state.pendingDeletions.isEmpty)
        expectEqual(h.state.mappings.count, 1)
        let r4 = await h.run()
        expectEqual(r4.changes, 0, "\(r4.actions)")
        expectEqual(r4.awaitingCheck, 0)
    }

    static func keptCopyStays() async throws {
        let h = asking()
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 2, hour: 10)))
        await h.run()
        let copy = h.b.copies[0]
        h.a.remove(lecture.id!)
        await h.run()
        let entry = try question(h.state)

        let done = await h.resolve([entry.id: .keep])
        expectEqual(done.deleted, 0)
        expect(h.b.event(copy.id!) != nil)
        expect(h.state.pendingDeletions.isEmpty)
        expect(h.state.mappings.isEmpty)
        expectEqual(h.state.keptIds(on: .b), [copy.id!])
        expect(!h.state.isInUse, "a kept event does not tie the pair to its calendars")

        // It is neither cleaned up as a stray copy nor copied back as a new event, and nobody asks again.
        for _ in 0..<2 {
            let r = await h.run()
            expectEqual(r.changes, 0, "\(r.actions)")
            expectEqual(r.awaitingCheck, 0)
            expect(h.b.event(copy.id!) != nil)
            expect(h.a.all.isEmpty, "copied back: \(h.a.all.map(\.title))")
        }

        // Apple Calendar may give it a new id. Its marker still says that it was kept, also when
        // copies of deleted originals are removed without asking.
        h.b.rename(copy.id!, to: "b-renamed")
        h.options.originDeletionPolicy = .deleteCopy
        let renamed = await h.run()
        expectEqual(renamed.changes, 0, "\(renamed.actions)")
        expectEqual(renamed.awaitingCheck, 0)
        expect(h.b.event("b-renamed") != nil, "a kept event was removed as a stray copy")
        expect(h.a.all.isEmpty)
        h.options.originDeletionPolicy = .ask
        h.b.rename("b-renamed", to: copy.id!)

        // Without its marker it still stays where it is.
        h.b.edit(copy.id!) { $0.syncTag = nil }
        let bare = await h.run()
        expectEqual(bare.created, 0, "\(bare.actions)")
        expect(h.a.all.isEmpty)

        // Entered again at work, the event is already there and gets no second copy.
        h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 2, hour: 10)))
        let again = await h.run()
        expectEqual(again.created, 0, "\(again.actions)")
        expectEqual(again.alreadyOnBoth, 1)
        expectEqual(h.b.all.count, 1)
    }

    static func originalComesBack() async throws {
        let h = asking()
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 2, hour: 10)))
        await h.run()
        let copy = h.b.copies[0]

        // Missing for one run, for example while an account is being reloaded, then there again.
        h.a.remove(lecture.id!)
        await h.run()
        expectEqual(h.state.pendingDeletions.count, 1)
        h.a.add(lecture)
        let r = await h.run()
        expect(h.state.pendingDeletions.isEmpty, "the question no longer arises")
        expectEqual(r.awaitingCheck, 0)
        expectEqual(r.changes, 0, "\(r.actions)")
        expect(h.b.event(copy.id!) != nil)
        expectEqual(h.state.mappings.count, 1)

        // Back between the question and the answer: the answer deletes nothing.
        h.a.remove(lecture.id!)
        await h.run()
        let entry = try question(h.state)
        h.a.add(lecture)
        let done = await h.resolve([entry.id: .delete])
        expectEqual(done.deleted, 0, "\(done.actions)")
        expect(h.b.event(copy.id!) != nil, "deleted the copy of an event that exists")
        expect(h.state.pendingDeletions.isEmpty)
        expectEqual(h.state.mappings.count, 1)
        let after = await h.run()
        expectEqual(after.changes, 0, "\(after.actions)")
    }

    static func copyDeletedAsks() async throws {
        let h = asking()
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        let haircut = h.b.add(SyncEvent(title: "Haircut", time: h.timed(dayOffset: 4, hour: 9)))
        await h.run()
        h.a.remove(h.a.copies.first { $0.title == "Dentist" }!.id!)
        h.a.remove(h.a.copies.first { $0.title == "Haircut" }!.id!)

        let r = await h.run()
        expectEqual(r.created, 0, "the copy is not brought back: \(r.actions)")
        expectEqual(r.deleted, 0)
        expectEqual(r.awaitingCheck, 2)
        expect(h.b.event(dentist.id!) != nil && h.b.event(haircut.id!) != nil)
        expectEqual(Set(h.state.pendingDeletions.map(\.kind)), [.copyGone])
        expect(h.state.pendingDeletions.allSatisfy { !$0.repeats })
        expectEqual(Set(h.state.pendingDeletions.map(\.remainingSide)), [.b])
        let again = await h.run()
        expectEqual(again.changes, 0, "\(again.actions)")
        expectEqual(again.checksAdded, 0)

        // One original goes as well, the other is kept. Each choice touches its own event only.
        let goes = try question(h.state, "Dentist")
        let stays = try question(h.state, "Haircut")
        let first = await h.resolve([goes.id: .delete])
        expectEqual(first.deleted, 1, "\(first.actions)")
        expect(h.b.event(dentist.id!) == nil)
        expect(h.b.event(haircut.id!) != nil)
        expectEqual(h.state.pendingDeletions.map(\.id), [stays.id])

        let second = await h.resolve([stays.id: .keep])
        expectEqual(second.deleted, 0)
        expect(h.b.event(haircut.id!) != nil)
        expect(h.state.pendingDeletions.isEmpty)
        expect(h.state.mappings.isEmpty)

        // The kept original is not copied again.
        let after = await h.run()
        expectEqual(after.created, 0, "\(after.actions)")
        expect(h.a.all.isEmpty)
        expectEqual(after.awaitingCheck, 0)
    }

    static func meetingsStay() async throws {
        let h = asking()
        let meeting = h.a.add(SyncEvent(title: "Faculty meeting", time: h.timed(dayOffset: 1, hour: 10), attendees: [Attendee(name: "Bob", email: "bob@x.org")]))
        let invited = h.a.add(SyncEvent(title: "Colloquium", time: h.timed(dayOffset: 1, hour: 14), isOrganizer: false))
        await h.run()
        for copy in h.b.copies { h.b.remove(copy.id!) }

        // Nothing to ask: the app cannot delete these, so they stay and are no longer synced.
        let r = await h.run()
        expectEqual(r.awaitingCheck, 0, "\(r.actions)")
        expectEqual(r.created, 0)
        expectEqual(r.deleted, 0)
        expect(h.a.event(meeting.id!) != nil && h.a.event(invited.id!) != nil)
        expect(h.state.pendingDeletions.isEmpty)
        let r2 = await h.run()
        expectEqual(r2.created, 0, "\(r2.actions)")

        // An event that became a meeting after the question was raised stays as well.
        let h2 = asking()
        let plain = h2.a.add(SyncEvent(title: "Reading group", time: h2.timed(dayOffset: 1, hour: 10)))
        await h2.run()
        h2.b.remove(h2.b.copies[0].id!)
        await h2.run()
        let entry = try question(h2.state)
        h2.a.edit(plain.id!) { $0.attendees = [Attendee(name: "Ann", email: "ann@x.org")] }
        let done = await h2.resolve([entry.id: .delete])
        expectEqual(done.deleted, 0, "deleting would send cancellations: \(done.actions)")
        expect(h2.a.event(plain.id!) != nil)
        expect(h2.state.pendingDeletions.isEmpty)
        let after = await h2.run()
        expectEqual(after.created, 0, "\(after.actions)")
    }

    static func copyComesBack() async throws {
        let h = asking()
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        let copy = h.a.copies[0]
        h.a.remove(copy.id!)
        await h.run()
        let entry = try question(h.state)

        // The copy was only away: it is back under a new id, known by its marker alone.
        var returned = copy
        returned.id = "a-returned"
        h.a.add(returned)
        let done = await h.resolve([entry.id: .delete])
        expectEqual(done.deleted, 0, "\(done.actions)")
        expect(h.b.event(dentist.id!) != nil, "deleted an original whose copy exists")
        expect(h.state.pendingDeletions.isEmpty)

        let r = await h.run()
        expectEqual(r.changes, 0, "\(r.actions)")
        expectEqual(h.state.mappings.map(\.copyId), ["a-returned"])
        expectEqual(h.a.all.count, 1)
    }

    static func movedOutOfWindow() async throws {
        let h = asking()
        let trip = h.a.add(SyncEvent(title: "Trip", time: h.timed(dayOffset: 2, hour: 10)))
        await h.run()
        // Postponed by half a year: the original exists, so its stale copy goes without a question.
        h.a.edit(trip.id!) { $0.time = h.timed(dayOffset: 200, hour: 10) }
        let r = await h.run()
        expectEqual(r.awaitingCheck, 0, "\(r.actions)")
        expectEqual(r.deleted, 1)
        expect(r.actions.contains { $0.contains("moved out of the sync window") }, "\(r.actions)")
        expect(h.b.all.isEmpty)
        expect(h.a.event(trip.id!) != nil)
    }

    static func massDisappearance() async throws {
        let h = asking()
        for i in 0..<6 { h.a.add(SyncEvent(title: "Meeting \(i)", time: h.timed(dayOffset: 1, hour: 8 + i))) }
        await h.run()
        for e in h.a.origins { h.a.remove(e.id!) }

        // Six questions at once would bury the real problem, so the guard speaks instead.
        var r = await h.run()
        expectEqual(r.deleted, 0)
        expectEqual(r.awaitingCheck, 0)
        expectEqual(r.issues.count, 1)
        expectEqual(h.b.copies.count, 6)

        h.options.allowMassDeletion = true
        r = await h.run()
        expectEqual(r.deleted, 0, "still nothing without the user's say")
        expectEqual(r.awaitingCheck, 6)
        expectEqual(h.b.copies.count, 6)

        // With the guard back on, the questions already asked stay.
        h.options.allowMassDeletion = false
        r = await h.run()
        expectEqual(h.state.pendingDeletions.count, 6)
        expectEqual(r.checksAdded, 0)
    }

    static func strayCopyAsks() async throws {
        let h = asking()
        let ghost = h.b.add(SyncEvent(title: "Ghost", time: h.timed(dayOffset: 1, hour: 10), syncTag: SyncTag(originSide: .a, originId: "a-does-not-exist")))
        let r = await h.run()
        expectEqual(r.orphansDeleted, 0, "\(r.actions)")
        expect(h.b.event(ghost.id!) != nil)
        expectEqual(r.awaitingCheck, 1)
        let entry = try question(h.state)
        expect(!entry.paired)
        expectEqual(entry.remainingId, ghost.id!)
        let r2 = await h.run()
        expectEqual(r2.checksAdded, 0)
        expectEqual(h.state.pendingDeletions.count, 1)

        let done = await h.resolve([entry.id: .delete])
        expectEqual(done.deleted, 1)
        expect(h.b.all.isEmpty)
        expect(h.state.pendingDeletions.isEmpty)

        // Many at once: the guard speaks, and questions that were already asked stay.
        let h3 = asking()
        for i in 0..<6 {
            h3.b.add(SyncEvent(title: "Ghost \(i)", time: h3.timed(dayOffset: 1, hour: 8 + i), syncTag: SyncTag(originSide: .a, originId: "a-gone-\(i)")))
        }
        var many = await h3.run()
        expectEqual(many.awaitingCheck, 0)
        expectEqual(many.issues.count, 1)
        h3.options.allowMassDeletion = true
        many = await h3.run()
        expectEqual(many.awaitingCheck, 6)
        expectEqual(many.orphansDeleted, 0)
        h3.options.allowMassDeletion = false
        many = await h3.run()
        expectEqual(h3.state.pendingDeletions.count, 6)
        expectEqual(h3.b.all.count, 6)

        // Kept instead: it stays, and is not asked about again.
        let h2 = asking()
        let ghost2 = h2.b.add(SyncEvent(title: "Ghost", time: h2.timed(dayOffset: 1, hour: 10), syncTag: SyncTag(originSide: .a, originId: "a-does-not-exist")))
        await h2.run()
        await h2.resolve([try question(h2.state).id: .keep])
        let after = await h2.run()
        expectEqual(after.changes, 0, "\(after.actions)")
        expectEqual(after.awaitingCheck, 0)
        expect(h2.b.event(ghost2.id!) != nil)
        expect(h2.a.all.isEmpty)
    }

    static func slidesOut() async throws {
        let h = asking()
        h.options.window = SyncWindow(pastDays: 1, futureDays: 30)
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 1, hour: 10)))
        await h.run()
        let copy = h.b.copies[0]
        h.a.remove(lecture.id!)
        await h.run()
        expectEqual(h.state.pendingDeletions.count, 1)

        // Four days on, the event lies before the window. It is past, and nothing is decided any more.
        h.now = h.now.addingTimeInterval(4 * 86400)
        let r = await h.run()
        expect(h.state.pendingDeletions.isEmpty)
        expectEqual(r.awaitingCheck, 0)
        expectEqual(r.deleted, 0)
        expect(h.b.event(copy.id!) != nil)
    }

    static func previewReports() async throws {
        let h = asking()
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 2, hour: 10)))
        await h.run()
        h.a.remove(lecture.id!)
        h.options.dryRun = true
        h.b.calls.removeAll()
        let saved = h.persistCount
        let r = await h.run()
        expect(r.dryRun)
        expectEqual(r.awaitingCheck, 1)
        expectEqual(r.checksAdded, 1)
        expectEqual(r.deleted, 0)
        expect(h.state.pendingDeletions.isEmpty, "a preview leaves no trace")
        expectEqual(h.persistCount, saved)
        expect(h.b.calls.allSatisfy { $0 == "list" || $0.hasPrefix("get:") }, "\(h.b.calls)")
    }

    static func lookupFailureKeepsQuestion() async throws {
        let h = asking()
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 2, hour: 10)))
        await h.run()
        h.a.remove(lecture.id!)
        await h.run()
        expectEqual(h.state.pendingDeletions.count, 1)
        // The listing works, the look-up of the missing original fails.
        h.a.failAfterListing = ProviderError.http(status: 503, message: "busy")
        let r = await h.run()
        expectEqual(r.issues.count, 1, "\(r.issues)")
        expectEqual(h.state.pendingDeletions.count, 1, "a question must not vanish because a look-up failed")
        expectEqual(r.deleted, 0)
        expectEqual(h.b.copies.count, 1)

        // The same for a deleted copy, when looking it up fails.
        let h2 = asking()
        h2.b.add(SyncEvent(title: "Dentist", time: h2.timed(dayOffset: 2, hour: 15)))
        await h2.run()
        h2.a.remove(h2.a.copies[0].id!)
        await h2.run()
        expectEqual(h2.state.pendingDeletions.count, 1)
        h2.a.failAfterListing = ProviderError.http(status: 503, message: "busy")
        let r2 = await h2.run()
        expectEqual(r2.issues.count, 1, "\(r2.issues)")
        expectEqual(h2.state.pendingDeletions.count, 1)
        expectEqual(h2.b.all.count, 1)
    }

    static func bothGone() async throws {
        let h = asking()
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 2, hour: 10)))
        await h.run()
        h.a.remove(lecture.id!)
        h.b.remove(h.b.copies[0].id!)
        let r = await h.run()
        expectEqual(r.awaitingCheck, 0, "\(r.actions)")
        expect(r.issues.isEmpty)
        expect(h.state.mappings.isEmpty)
        expect(h.state.pendingDeletions.isEmpty)

        // Gone between the question and the answer.
        let h2 = asking()
        let talk = h2.b.add(SyncEvent(title: "Talk", time: h2.timed(dayOffset: 2, hour: 10)))
        await h2.run()
        h2.a.remove(h2.a.copies[0].id!)
        await h2.run()
        let entry = try question(h2.state)
        h2.b.remove(talk.id!)
        let done = await h2.resolve([entry.id: .delete])
        expectEqual(done.deleted, 0)
        expect(done.issues.isEmpty)
        expect(h2.state.pendingDeletions.isEmpty && h2.state.mappings.isEmpty)
    }

    static func linkedCalendarAsks() async throws {
        let h = asking()
        h.familyToWork = DirectionOptions()
        let work = h.a.add(SyncEvent(title: "Faculty board", time: h.timed(dayOffset: 1, hour: 9)))
        let judo = h.family.add(SyncEvent(title: "Judo", time: h.timed(dayOffset: 3, hour: 16)))
        await h.run()
        await h.runFamily()
        let copy = h.a.all.first { $0.syncTag?.namespace == Harness.familyNamespace }!
        h.family.remove(judo.id!)

        let main = await h.run()
        let r = await h.runFamily()
        expectEqual(main.changes + main.awaitingCheck, 0, "\(main.actions)")
        expectEqual(r.deleted, 0)
        expectEqual(r.awaitingCheck, 1)
        expect(h.a.event(copy.id!) != nil)
        expect(h.state.pendingDeletions.isEmpty)
        let entry = try question(h.familyState)
        expectEqual(entry.remainingSide, .a)

        // Kept at work: it is an event of that calendar now, and still never reaches Google.
        await h.resolveFamily([entry.id: .keep])
        expect(h.a.event(copy.id!) != nil)
        for _ in 0..<2 {
            let m = await h.run()
            let f = await h.runFamily()
            expectEqual(m.changes + f.changes, 0, "\(m.actions) \(f.actions)")
        }
        expectEqual(h.b.all.map(\.title), ["Faculty board"])
        // Not even when its marker is lost.
        h.a.edit(copy.id!) { $0.syncTag = nil }
        let m = await h.run()
        let f = await h.runFamily()
        expectEqual(m.created + f.created, 0, "\(m.actions) \(f.actions)")
        expectEqual(h.b.all.map(\.title), ["Faculty board"])
        expect(h.family.all.isEmpty)
        expectEqual(h.a.event(work.id!), work)
    }

    static func linkedCopyDeleted() async throws {
        let h = asking()
        h.familyToWork = DirectionOptions()
        // One date of a repeating event, as Apple Calendar lists it.
        let judo = h.family.add(SyncEvent(id: "series|1", title: "Judo", time: h.timed(dayOffset: 3, hour: 16), seriesMasterId: "series"))
        let piano = h.family.add(SyncEvent(title: "Piano", time: h.timed(dayOffset: 4, hour: 17)))
        await h.run()
        await h.runFamily()
        h.a.remove(h.a.all.first { $0.title == "Judo" }!.id!)

        await h.run()
        let r = await h.runFamily()
        expectEqual(r.awaitingCheck, 1, "\(r.actions)")
        expect(try question(h.familyState).repeats, "the list must say that only this date would go")
        expect(h.family.event(judo.id!) != nil, "nothing is deleted before the user decides")
        expect(h.family.calls.allSatisfy { $0 == "list" || $0.hasPrefix("get:") }, "wrote to the linked calendar: \(h.family.calls)")

        let done = await h.resolveFamily([try question(h.familyState).id: .delete])
        expectEqual(done.deleted, 1, "\(done.actions)")
        expect(h.family.event(judo.id!) == nil)
        expect(h.family.event(piano.id!) != nil)
        await h.run()
        let after = await h.runFamily()
        expectEqual(after.changes, 0, "\(after.actions)")
        expectEqual(h.a.all.map(\.title), ["Piano"])
    }

    static func automaticPoliciesUnchanged() async throws {
        let h = Harness()
        expectEqual(h.options.originDeletionPolicy, .deleteCopy)
        h.options.copyDeletionPolicy = .ignoreOrigin
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 2, hour: 10)))
        let dentist = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 15)))
        await h.run()
        h.a.remove(lecture.id!)
        h.a.remove(h.a.copies[0].id!)
        let r = await h.run()
        expectEqual(r.deleted, 1, "\(r.actions)")
        expectEqual(r.awaitingCheck, 0)
        expect(h.b.copies.isEmpty)
        expect(h.b.event(dentist.id!) != nil)
        expect(h.state.pendingDeletions.isEmpty)
        expect(h.state.mappings.isEmpty)

        // A stray copy is cleaned up without a question as well.
        h.b.add(SyncEvent(title: "Ghost", time: h.timed(dayOffset: 1, hour: 10), syncTag: SyncTag(originSide: .a, originId: "a-does-not-exist")))
        let r2 = await h.run()
        expectEqual(r2.orphansDeleted, 1)
        expectEqual(r2.awaitingCheck, 0)
    }

    static func removalSparesKeptCopies() async throws {
        let h = asking()
        h.familyToWork = DirectionOptions()
        let lecture = h.b.add(SyncEvent(title: "Dentist", time: h.timed(dayOffset: 2, hour: 10)))
        h.b.add(SyncEvent(title: "Haircut", time: h.timed(dayOffset: 2, hour: 14)))
        let judo = h.family.add(SyncEvent(title: "Judo", time: h.timed(dayOffset: 3, hour: 16)))
        h.family.add(SyncEvent(title: "Piano", time: h.timed(dayOffset: 4, hour: 17)))
        await h.run()
        await h.runFamily()
        // One original goes in each calendar, and the user keeps both copies at work.
        h.b.remove(lecture.id!)
        h.family.remove(judo.id!)
        await h.run()
        await h.runFamily()
        await h.resolve([try question(h.state).id: .keep])
        await h.resolveFamily([try question(h.familyState).id: .keep])
        expectEqual(Set(h.a.all.map(\.title)), ["Dentist", "Haircut", "Judo", "Piano"])
        let keptAtWork = h.state.keptIds(on: .a).union(h.familyState.keptIds(on: .a))
        expectEqual(keptAtWork.count, 2)

        // The kept events may have new ids by then, as after an account was set up again.
        for id in keptAtWork { h.a.rename(id, to: id + "-new") }

        // Remove All Copies, as the app runs it: linked pairs first, then the main pair over every marker.
        let window = DateInterval(start: h.now.addingTimeInterval(-86400 * 30), end: h.now.addingTimeInterval(86400 * 30))
        let linked = SyncEngine(providerA: h.a, providerB: h.family, options: h.options, state: h.familyState, persist: { _ in }, logger: h.logger, now: h.now, timeZone: h.tz, namespace: Harness.familyNamespace)
        let r1 = await linked.removeAllCopies(in: window)
        let main = SyncEngine(providerA: h.a, providerB: h.b, options: h.options, state: h.state, persist: { _ in }, logger: h.logger, now: h.now, timeZone: h.tz)
        let r2 = await main.removeAllCopies(in: window, includingOtherPairs: true, protecting: [.a: h.familyState.keptMarks(on: .a, namespace: Harness.familyNamespace)])
        expectEqual(r1.deleted + r2.deleted, 2, "the two copies whose originals exist")
        expectEqual(Set(h.a.all.map(\.title)), ["Dentist", "Judo"], "a kept event is the only one left of its kind")
        h.state = main.state
        h.familyState = linked.state
        expect(h.state.mappings.isEmpty && h.familyState.mappings.isEmpty)
        expect(!h.state.isInUse && !h.familyState.isInUse, "the calendars can be chosen anew")
        expectEqual(h.state.keptIds(on: .a).union(h.familyState.keptIds(on: .a)), keptAtWork, "still on record")
        expectEqual(h.state.keptLinks.count + h.familyState.keptLinks.count, 2)

        // The next sync brings the copies back and leaves the kept events alone.
        let m = await h.run()
        let f = await h.runFamily()
        expectEqual(m.created + f.created, 2, "\(m.actions) \(f.actions)")
        expectEqual(m.awaitingCheck + f.awaitingCheck, 0)
        expectEqual(m.orphansDeleted + f.orphansDeleted, 0)
        expectEqual(h.a.all.count, 4)
        expectEqual(h.b.all.map(\.title), ["Haircut"])
        expectEqual(h.family.all.map(\.title), ["Piano"])

        // Forgetting all pairs keeps the record as well, and other calendars start without it.
        var bound = h.state
        expect(bound.bind(to: ["apple:WORK", "apple:GOOGLE"]))
        let rest = bound.afterReset()
        expectEqual(rest.keptCopies, h.state.keptCopies)
        expect(rest.mappings.isEmpty && rest.ignoredOrigins.isEmpty)
        var same = rest
        expect(same.bind(to: ["apple:WORK", "apple:GOOGLE"]))
        expectEqual(same.keptCopies, h.state.keptCopies)
        var moved = rest
        expect(moved.bind(to: ["apple:OTHER", "apple:CALENDARS"]))
        expect(moved.keptCopies.isEmpty)
        expect(SyncState().afterReset().calendars == nil)
    }

    static func dryRunDecidesNothing() async throws {
        let h = asking()
        let lecture = h.a.add(SyncEvent(title: "Lecture", time: h.timed(dayOffset: 2, hour: 10)))
        await h.run()
        h.a.remove(lecture.id!)
        await h.run()
        let entry = try question(h.state)
        h.options.dryRun = true
        let done = await h.resolve([entry.id: .delete])
        expectEqual(done.deleted, 0)
        expectEqual(done.issues.count, 1)
        expectEqual(h.b.copies.count, 1)
        expectEqual(h.state.pendingDeletions.count, 1)
    }

    static func olderFilesLoad() async throws {
        // A record as the version before this one wrote it.
        let oldState = #"""
        {
          "calendars" : ["apple:WORK", "apple:GOOGLE"],
          "contentOptionsHash" : "abc",
          "ignoredOrigins" : ["a:X:1", "b:Y:2@google.com"],
          "lastRunStarted" : "2026-11-10T12:17:51Z",
          "lastSuccessfulSync" : "2026-11-10T12:17:51Z",
          "mappings" : [
            {
              "copyFingerprint" : "f1", "copyId" : "C:1", "lastSyncedAt" : "2026-11-10T12:06:39Z",
              "originFingerprint" : "f2", "originId" : "O:1|1794241800", "originSide" : "a",
              "originStart" : "2026-11-09T08:00:00Z", "originTitle" : "Lecture"
            }
          ],
          "version" : 1
        }
        """#
        let state = try JSONDecoder.sync.decode(SyncState.self, from: Data(oldState.utf8))
        expectEqual(state.mappings.count, 1)
        expectEqual(state.ignoredOrigins.count, 2)
        expectEqual(state.calendars ?? [], ["apple:WORK", "apple:GOOGLE"])
        expect(state.pendingDeletions.isEmpty && state.keptCopies.isEmpty)

        // Settings as the version before this one wrote them: no key for deleted originals.
        let direction = #"""
        { "allowEditsOnCopy" : true, "appendAttendees" : false, "appendOriginLink" : false, "copyAvailability" : true,
          "copyDescription" : true, "copyLocation" : true, "enabled" : true, "markPrivate" : false, "reminders" : { "none" : {} },
          "skipAllDay" : false, "skipDeclined" : true, "skipFree" : false, "skipPrivate" : false, "skipTentative" : false,
          "titleMode" : { "verbatim" : {} } }
        """#
        func settings(version: Int, extra: String) -> String {
            #"""
            {
              "autoSync" : true,
              "google" : { "appleCalendarId" : "GOOGLE", "appleCalendarName" : "Base", "calendarId" : "primary", "clientId" : "", "clientSecret" : "", "connection" : "appleCalendar" },
              "intervalMinutes" : 10,
              "linked" : [ { "appleCalendarId" : "FAMILY", "appleCalendarName" : "Family", "confirmed" : true, "fromWork" : DIRECTION, "id" : "family", "readOnly" : false, "toWork" : DIRECTION } ],
              "logLevel" : 1,
              "microsoft" : { "appleCalendarId" : "WORK", "appleCalendarName" : "Calendar", "clientId" : "", "connection" : "appleCalendar", "tenant" : "common" },
              "setupConfirmed" : true,
              "sync" : {
                "aToB" : DIRECTION, "allowMassDeletion" : false, "bToA" : DIRECTION, "cleanUpOrphans" : true, "conflictPolicy" : "latestWins",
                "copyDeletionPolicy" : "ignoreOrigin", EXTRA "dryRun" : false, "massDeletionFraction" : 0.5, "massDeletionMinimumCount" : 5,
                "verifyDeletions" : true, "window" : { "futureDays" : 21, "pastDays" : 1 }
              },
              "syncDefaultsVersion" : VERSION
            }
            """#.replacingOccurrences(of: "DIRECTION", with: direction).replacingOccurrences(of: "EXTRA", with: extra).replacingOccurrences(of: "VERSION", with: "\(version)")
        }
        let old = try JSONDecoder.sync.decode(AppConfig.self, from: Data(settings(version: 2, extra: "").utf8))
        expectEqual(old.microsoft.appleCalendarId, "WORK")
        expectEqual(old.google.appleCalendarId, "GOOGLE")
        expectEqual(old.linked.map(\.id), ["family"])
        expect(old.setupConfirmed)
        expectEqual(old.sync.window, SyncWindow(pastDays: 1, futureDays: 21))
        expectEqual(old.sync.originDeletionPolicy, .ask, "from now on nothing is deleted without a question")
        expectEqual(old.sync.copyDeletionPolicy, .ask)
        expectEqual(old.syncDefaultsVersion, AppConfig.currentSyncDefaultsVersion)

        // A choice made under the current version stays.
        let current = try JSONDecoder.sync.decode(AppConfig.self, from: Data(settings(version: 3, extra: #""originDeletionPolicy" : "deleteCopy","#).utf8))
        expectEqual(current.sync.originDeletionPolicy, .deleteCopy)
        expectEqual(current.sync.copyDeletionPolicy, .ignoreOrigin)

        // A waiting deletion with only the keys it cannot do without.
        let bare = try JSONDecoder.sync.decode(PendingDeletion.self, from: Data(#"""
        { "kind" : "originalGone", "originSide" : "a", "originId" : "o", "copyId" : "c",
          "time" : { "timed" : { "start" : "2026-11-12T09:00:00Z", "end" : "2026-11-12T10:00:00Z" } } }
        """#.utf8))
        expect(bare.paired && !bare.repeats && bare.title.isEmpty)

        // What waits and what was kept survives a save.
        var s = SyncState()
        s.pendingDeletions = [PendingDeletion(kind: .copyGone, originSide: .b, originId: "o", copyId: "c", title: "Judo",
                                              time: .timed(start: Date(timeIntervalSince1970: 1_800_000_000), end: Date(timeIntervalSince1970: 1_800_003_600), timeZone: "Europe/Vienna"),
                                              detectedAt: Date(timeIntervalSince1970: 1_800_000_000))]
        s.keep(copyId: "kept", link: "key:0123456789abcdef", on: .a, start: Date(timeIntervalSince1970: 1_800_000_000))
        let reread = try JSONDecoder.sync.decode(SyncState.self, from: JSONEncoder.sync.encode(s))
        expectEqual(reread.pendingDeletions, s.pendingDeletions)
        expectEqual(reread.keptCopies, s.keptCopies)
        expectEqual(reread.keptLinks, ["a:key:0123456789abcdef": Date(timeIntervalSince1970: 1_800_000_000)])
        expectEqual(reread.keptMarks(on: .a, namespace: "family"), ["kept", "link:family/key:0123456789abcdef"])
        expectEqual(reread.copyIds(on: .a), ["kept"])
        expect(reread.copyIds(on: .b).isEmpty)
    }
}
