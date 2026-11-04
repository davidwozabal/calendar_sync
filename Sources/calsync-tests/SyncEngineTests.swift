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
    ]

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

        h.b.edit(c.id!) { $0.description = "I changed this" }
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
