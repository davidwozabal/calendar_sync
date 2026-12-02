import Foundation
import CalendarSyncCore

/// The sync journal: a record of every sync, without anything that names an event, a person or a
/// calendar; see `SyncJournal`.
enum JournalTests {
    static let all: [TestCase] = [
        TestCase(name: "journal: whole syncs leave nothing of the user's in the file") { try await nothingOfTheUsers() },
        TestCase(name: "journal: copies, their wait for the server, questions and answers") { try await copiesAndAnswers() },
        TestCase(name: "journal: how a changed copy and the questions about copies end") { try await copyEndings() },
        TestCase(name: "journal: a deletion asked about and answered") { try await deletionAnswered() },
        TestCase(name: "journal: answers given together come out one by one") { try await answersOneByOne() },
        TestCase(name: "journal: failures and safety stops name the step and the event") { try await problemsNamed() },
        TestCase(name: "journal: a copy held back is noted once") { try await heldBackOnce() },
        TestCase(name: "journal: taking a linked calendar out is a run of its own") { try await removalTraced() },
        TestCase(name: "journal: skipped syncs, settings, the start and the app") { try await skipsAndSettings() },
        TestCase(name: "journal: a start that only reports keeps none") { try await reportOnly() },
        TestCase(name: "journal: a journal that cannot be written does not stop a sync") { try await unwritable() },
        TestCase(name: "journal: codes are made with a secret that stays on the Mac") { try keyedCodes() },
        TestCase(name: "journal: a full file becomes the old one") { try rotation() },
        TestCase(name: "journal: a line cut off by a crash does not spoil the next") { try brokenLine() },
        TestCase(name: "journal: reasons, notices and errors only in the app's own words") { try words() },
        TestCase(name: "journal: every reason the engine gives is a word of the journal") { try reasonsCovered() },
    ]

    /// A coordinator over simulated calendars, as in `ExchangeWatchTests`, whose titles, notes,
    /// places, people and calendar names all hold the word "secret".
    @MainActor
    final class Setup {
        let coordinator: SyncCoordinator
        let work = FakeProvider(side: .a, name: "Secret Work Calendar")
        let base = FakeProvider(side: .b, name: "secret.base@example.org")
        let family = FakeProvider(side: .b, name: "Secret Family")
        let exchange: ExchangeWatchTests.FakeExchange
        let folder: URL
        let journal: SyncJournal

        init() {
            exchange = ExchangeWatchTests.FakeExchange(start: Date(timeIntervalSince1970: 1_800_000_000), calendar: work)
            exchange.others = [base, family]
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("calendarsync-test-\(UUID().uuidString)", isDirectory: true)
            coordinator = SyncCoordinator(paths: AppPaths(supportDirectory: folder), tokenStorage: InMemoryTokenStorage())
            coordinator.logger.printToStderr = false
            coordinator.logger.fileURL = nil
            let calendars = [
                CalendarInfo(id: "work", name: "Secret Work Calendar", isPrimary: false, canWrite: true, accountName: "secret.work@example.org"),
                CalendarInfo(id: "base", name: "secret.base@example.org", isPrimary: true, canWrite: true, accountName: "secret.base@example.org"),
                CalendarInfo(id: "family", name: "Secret Family", isPrimary: false, canWrite: true, accountName: "secret.base@example.org"),
            ]
            coordinator.enterDemoMode(calendars: calendars, counts: [:], report: nil)
            journal = SyncJournal(directory: folder)
            coordinator.journal = journal
            coordinator.updateConfig {
                $0.microsoft.appleCalendarId = "work"
                $0.microsoft.appleCalendarName = "Secret Work Calendar"
                $0.google.appleCalendarId = "base"
                $0.google.appleCalendarName = "secret.base@example.org"
                $0.sync.bToA.titleMode = .verbatim
            }
            coordinator.addLinkedCalendar(calendars[2])
            let providers = ["work": work, "base": base, "family": family]
            coordinator.appleProviderFactory = { id, _, _ in providers[id]! }
            coordinator.exchangeCalendarLookup = { ["work"] }
            coordinator.exchangeWatch = exchange.watch
            coordinator.followUpDelays = []
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func time(day: Int, hour: Int) -> EventTime {
            let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(day * 86400 + hour * 3600))
            return .timed(start: start, end: start.addingTimeInterval(3600), timeZone: TimeZone.current.identifier)
        }

        /// The id of the linked calendar's pair, which the app makes from the calendar's name.
        var familyPair: String { coordinator.config.linked.first!.id }

        /// The journal's lines, read as JSON.
        var lines: [[String: Any]] {
            journal.lines().compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        }

        func lines(_ type: String) -> [[String: Any]] { lines.filter { $0["type"] as? String == type } }

        func actions(_ kind: String) -> [[String: Any]] { lines("action").filter { $0["kind"] as? String == kind } }

        var text: String { (try? String(contentsOf: journal.url, encoding: .utf8)) ?? "" }

        /// The code the journal gives an event of the family calendar.
        func code(_ event: SyncEvent) -> String { journal.code(Mapping.key(.b, event.id!)) }
    }

    /// An event with something private in every field.
    @MainActor
    static func secretEvent(_ title: String, _ time: EventTime) -> SyncEvent {
        SyncEvent(title: "Secret \(title)", description: "secret note about \(title)", location: "Secret Street 1", time: time,
                  attendees: [Attendee(name: "Secret Person", email: "secret.person@example.org")],
                  categories: ["secret category"])
    }

    @MainActor
    static func expectNothingOfTheUsers(_ s: Setup, file: String = #filePath, line: Int = #line) {
        let text = s.text
        expect(!text.isEmpty, "the journal was written", file: file, line: line)
        expect(!text.lowercased().contains("secret"), "a title, note, place, person or calendar name got in", file: file, line: line)
        expect(!text.contains("@"), "an e-mail address got in", file: file, line: line)
        expect(!text.contains("example.org"), file: file, line: line)
        // Not even a pair's id, which the app makes from the calendar's name.
        expect(!text.contains(s.familyPair), file: file, line: line)
        for raw in s.journal.lines() {
            expect((try? JSONSerialization.jsonObject(with: Data(raw.utf8))) is [String: Any], "every line is a JSON object", file: file, line: line)
        }
    }

    // MARK: - Tests

    @MainActor
    private static func nothingOfTheUsers() async throws {
        let s = Setup()
        let c = s.coordinator
        c.updateConfig {
            $0.sync.aToB.titleMode = .prefix("Secret prefix ")
            $0.sync.bToA.ignoreTitlePattern = "Secret pattern"
            $0.sync.bToA.titleMode = .fixed("Secret busy")
        }
        c.journalStart(version: "1.0.0", build: "202612031200", commit: "abc1234")
        s.base.add(secretEvent("Dentist", s.time(day: 2, hour: 15)))
        s.family.add(secretEvent("Piano", s.time(day: 3, hour: 16)))
        s.family.add(secretEvent("Choir", s.time(day: 4, hour: 18)))
        s.work.add(secretEvent("Lecture", s.time(day: 1, hour: 10)))
        // A preview, the first sync, an edit that goes back, a sync that finds nothing new.
        let preview = await c.syncNow(dryRun: true)
        expectEqual(preview?.created, 4)
        let first = await c.syncNow()
        expectEqual(first?.created, 4)
        s.base.edit(s.base.copies[0].id!) {
            $0.title = "Secret Lecture moved"
            $0.location = "Secret Room 9"
        }
        _ = await c.syncNow(automatic: true)
        _ = await c.syncNow(automatic: true)
        expectNothingOfTheUsers(s)

        let types = Set(s.lines.compactMap { $0["type"] as? String })
        for type in ["start", "settings", "look", "wait", "pair", "action", "sync", "copy"] {
            expect(types.contains(type), "a \(type) line: \(types.sorted())")
        }
        for line in s.lines {
            expect(line["t"] is String && line["s"] is String && line["type"] is String, "\(line)")
        }
        let start = s.lines("start").first
        expectEqual(start?["commit"] as? String, "abc1234")
        let settings = start?["settings"] as? [String: Any]
        let pairs = settings?["pairs"] as? [[String: Any]]
        expectEqual(pairs?.count, 2)
        expectEqual(pairs?.last?["pair"] as? String, s.journal.code(s.familyPair))
        let toWork = pairs?.first?["toWork"] as? [String: Any]
        expectEqual(toWork?["title"] as? String, "fixed", "the kind of title, not its text")
        expectEqual(toWork?["ignoresTitles"] as? Bool, true)

        let syncs = s.lines("sync")
        expectEqual(syncs.map { $0["trigger"] as? String ?? "" }, ["preview", "manual", "automatic", "automatic"])
        expectEqual(syncs.map { $0["dryRun"] as? Bool ?? false }, [true, false, false, false])
        expectEqual(syncs.map { $0["outcome"] as? String ?? "" }, ["done", "done", "done", "done"])
        expectEqual(syncs.map { $0["run"] as? Int ?? 0 }, [1, 2, 3, 4])
        expectEqual(syncs.map { $0["watched"] as? Int ?? -1 }, [1, 1, 1, 1], "the work calendar is watched")
        expectEqual((syncs[1]["counts"] as? [String: Any])?["created"] as? Int, 4)
        let pairLines = s.lines("pair")
        expectEqual(pairLines.filter { $0["run"] as? Int == 2 }.count, 2, "one line for each pair of the sync")
        expect(pairLines.allSatisfy { ($0["seconds"] as? Double ?? -1) >= 0 }, "\(pairLines)")

        let creates = s.actions("create").filter { $0["run"] as? Int == 2 }
        expectEqual(creates.count, 4)
        expectEqual(Set(creates.compactMap { $0["calendar"] as? String }), ["work", "other"])
        expect(creates.allSatisfy { $0["event"] is String && $0["start"] is String && $0["meeting"] as? Bool == true }, "\(creates)")
        expectEqual(s.lines("action").filter { $0["run"] as? Int == 1 }.count, 4, "the preview's actions, marked as such")
        expect(s.lines("action").filter { $0["run"] as? Int == 1 }.allSatisfy { $0["dryRun"] as? Bool == true })
        expectEqual(s.actions("writeBack").count, 0, "the copy of a meeting is put back, not written back")
        let reverts = s.actions("update").filter { $0["run"] as? Int == 3 }
        expectEqual(reverts.count, 1)
        expectEqual(reverts.first?["why"] as? String, "reverting edit on copy, the original is a meeting")
        expectEqual(reverts.first?["calendar"] as? String, "other")
        expectEqual(reverts.first?["fields"] as? [String], ["location", "title"], "the fields that were put back, and no others")

        // The same event goes by the same code in every line, and the code is not its id.
        let dentist = s.base.origins.first { $0.title == "Secret Dentist" }!
        let code = s.journal.code(Mapping.key(.b, dentist.id!))
        expect(creates.contains { $0["event"] as? String == code })
        expect(!s.text.contains("\"\(dentist.id!)\""))
        let looks = s.lines("look")
        expect(looks.contains { $0["purpose"] as? String == "beforeSync" } && looks.contains { $0["purpose"] as? String == "afterSync" })
        expect(looks.allSatisfy { ($0["accounts"] as? [[String: Any]])?.first?["lastEnd"] is String }, "what the account notes")
    }

    @MainActor
    private static func copiesAndAnswers() async throws {
        let s = Setup()
        let c = s.coordinator
        for (index, title) in ["Piano", "Choir", "Judo"].enumerated() {
            s.family.add(secretEvent(title, s.time(day: 2 + index, hour: 16)))
        }
        // The first copy never shows the server's id; the two after it do.
        s.exchange.stick(["a-1"])
        _ = await c.syncNow()
        let waits = s.lines("wait")
        expect(!waits.isEmpty, "the second copy waited for the first")
        expect(waits.allSatisfy { $0["calendar"] is String && ($0["seconds"] as? Double ?? -1) >= 0 }, "\(waits)")
        var copies = s.lines("copy")
        expectEqual(copies.map { $0["outcome"] as? String ?? "" }, ["idSeen", "idSeen"])
        expect(copies.allSatisfy { ($0["seconds"] as? Double ?? -1) >= 0 && $0["written"] is String && $0["reached"] as? Bool == true })
        expect(copies.allSatisfy { $0["newCopy"] as? Bool == true })
        let afterSync = s.lines("look").last
        expectEqual(afterSync?["stillWaiting"] as? Int, 1)

        // Its ten minutes are up: a copy written after it within a minute arrived, so no question.
        s.exchange.advance(700)
        _ = await c.syncNow(automatic: true)
        copies = s.lines("copy")
        expectEqual(copies.last?["outcome"] as? String, "spared")
        expectEqual(copies.last?["marked"] as? Bool, false)
        expect((copies.last?["seconds"] as? Double ?? 0) > 600)
        let piano = s.family.origins.first { $0.title == "Secret Piano" }!
        expectEqual(copies.last?["event"] as? String, s.code(piano))
        expectEqual(s.lines("look").last(where: { $0["purpose"] as? String == "beforeSync" })?["spared"] as? Int, 1)

        // A copy on its own that never shows the id is asked about, and the answer is noted.
        s.family.add(secretEvent("Swimming", s.time(day: 6, hour: 16)))
        s.exchange.stick(["a-4"])
        _ = await c.syncNow(automatic: true)
        s.exchange.advance(700)
        _ = await c.syncNow(automatic: true)
        expectEqual(s.lines("copy").last?["outcome"] as? String, "asked")
        expectEqual(s.lines("copy").last?["doubt"] as? String, "noId")
        guard let check = c.copyChecks.first else { return expect(false, "no question") }
        expectEqual(c.answer(check, .isThere), nil)
        let answer = s.lines("answer").last
        expectEqual(answer?["question"] as? String, "copy")
        expectEqual(answer?["answer"] as? String, "isThere")
        expectEqual(answer?["kind"] as? String, "noId")
        expectEqual(answer?["result"] as? String, "taken")
        expectEqual(answer?["from"] as? String, "window")
        expectEqual(answer?["event"] as? String, s.journal.code(check.key))
        // The same answer once more finds the question closed.
        expectEqual(c.answer(check, .isThere), nil)
        expectEqual(s.lines("answer").last?["result"] as? String, "notOpen")
        expectNothingOfTheUsers(s)
    }

    @MainActor
    private static func copyEndings() async throws {
        let s = Setup()
        let c = s.coordinator
        s.family.add(secretEvent("Piano", s.time(day: 3, hour: 16)))
        _ = await c.syncNow()
        expectEqual(s.lines("copy").map { $0["outcome"] as? String ?? "" }, ["idSeen"])

        // A change to the copy: only the time is written, and the account's round confirms it.
        let piano = s.family.origins.first!
        s.family.edit(piano.id!) { $0.time = s.time(day: 3, hour: 17) }
        _ = await c.syncNow(automatic: true)
        let update = s.actions("update").last
        expectEqual(update?["fields"] as? [String], ["time"])
        expectEqual(update?["why"] as? String, "origin changed")
        let sent = s.lines("copy").last
        expectEqual(sent?["outcome"] as? String, "sent")
        expectEqual(sent?["newCopy"] as? Bool, false)
        expectEqual(sent?["event"] as? String, s.code(piano))

        // A copy is asked about; the user says it is not in Outlook; then it shows the id after
        // all, before a sync makes it again. Nothing is made again, and that is noted.
        s.family.add(secretEvent("Choir", s.time(day: 4, hour: 16)))
        s.exchange.stick(titled: ["Secret Choir"])
        _ = await c.syncNow(automatic: true)
        s.exchange.advance(700)
        _ = await c.syncNow(automatic: true)
        expectEqual(s.lines("copy").last?["outcome"] as? String, "asked")
        guard let choir = c.copyChecks.first else { return expect(false, "no question about the choir") }
        expectEqual(c.answer(choir, .makeAgain), nil)
        s.exchange.unstick()
        let remade = await c.syncNow(automatic: true)
        expectEqual(remade?.remade, 0)
        let ended = s.lines("copy").last
        expectEqual(ended?["outcome"] as? String, "remakeEnded")
        expectEqual(ended?["remake"] as? Bool, true)
        expectEqual(ended?["doubt"] as? String, "noId")
        expectEqual(ended?["event"] as? String, s.journal.code(choir.key))

        // A copy asked about that is deleted at work: its question ends with it.
        s.family.add(secretEvent("Judo", s.time(day: 5, hour: 16)))
        s.exchange.stick(titled: ["Secret Judo"])
        _ = await c.syncNow(automatic: true)
        s.exchange.advance(700)
        _ = await c.syncNow(automatic: true)
        guard let judo = c.copyChecks.first else { return expect(false, "no question about judo") }
        s.work.remove(s.work.copies.first { $0.title == "Secret Judo" }!.id!)
        _ = await c.syncNow(automatic: true)
        let gone = s.lines("copy").last { $0["event"] as? String == s.journal.code(judo.key) }
        expectEqual(gone?["outcome"] as? String, "questionGone")

        // Each copy line follows the look that settled it.
        let all = s.lines
        for (index, line) in all.enumerated() where line["type"] as? String == "copy" {
            var before = index - 1
            while before >= 0, all[before]["type"] as? String == "copy" { before -= 1 }
            expectEqual(before >= 0 ? all[before]["type"] as? String : nil, "look")
        }
        expectNothingOfTheUsers(s)
    }

    @MainActor
    private static func deletionAnswered() async throws {
        let s = Setup()
        let c = s.coordinator
        s.family.add(secretEvent("Piano", s.time(day: 3, hour: 16)))
        _ = await c.syncNow()
        // The original goes. With "Ask me" the app asks before it deletes the copy.
        let piano = s.family.origins.first!
        s.family.remove(piano.id!)
        _ = await c.syncNow(automatic: true)
        let asked = s.actions("askBeforeDeleting")
        expectEqual(asked.count, 1)
        expectEqual(asked.first?["calendar"] as? String, "work", "the copy that would be deleted is at work")
        expectEqual(asked.first?["why"] as? String, "its original was deleted")
        guard let check = c.deletionChecks.first else { return expect(false, "no question") }
        expectEqual(await c.decide(check, .delete, from: .notification), nil)
        let answer = s.lines("answer").last
        expectEqual(answer?["question"] as? String, "deletion")
        expectEqual(answer?["answer"] as? String, "delete")
        expectEqual(answer?["kind"] as? String, "originalGone")
        expectEqual(answer?["result"] as? String, "taken")
        expectEqual(answer?["from"] as? String, "notification")
        expect((answer?["seconds"] as? Double ?? -1) >= 0)
        let code = s.code(piano)
        expectEqual(answer?["event"] as? String, code)
        expectEqual(asked.first?["event"] as? String, code, "the question and its answer name the same event")
        let carried = s.lines("action").last
        expectEqual(carried?["kind"] as? String, "deletedAsChosen")
        expectEqual(carried?["event"] as? String, code)
        expectEqual(s.lines("look").last?["purpose"] as? String, "beforeAnswer")

        // An answer from a notification whose question is gone.
        c.journalNotificationAnswer(nil, .keep, result: .notOpen)
        let late = s.lines("answer").last
        expectEqual(late?["result"] as? String, "notOpen")
        expectEqual(late?["from"] as? String, "notification")
        expect(late?["event"] == nil)
        expectNothingOfTheUsers(s)
    }

    @MainActor
    private static func answersOneByOne() async throws {
        let s = Setup()
        let c = s.coordinator
        s.family.add(secretEvent("Piano", s.time(day: 3, hour: 16)))
        s.family.add(secretEvent("Choir", s.time(day: 4, hour: 16)))
        _ = await c.syncNow()
        for event in s.family.origins { s.family.remove(event.id!) }
        _ = await c.syncNow(automatic: true)
        expectEqual(c.deletionChecks.count, 2)
        // Both answered at once. The first deletion at work fails, the second is carried out.
        s.work.failNextCall = ProviderError.http(status: 500, message: "Secret reply")
        expect(await c.decide(c.deletionChecks, .delete) != nil, "the failure is reported")
        let answers = Array(s.lines("answer").suffix(2))
        expectEqual(answers.map { $0["result"] as? String ?? "" }.sorted(), ["refused", "taken"])
        let taken = answers.first { $0["result"] as? String == "taken" }?["event"] as? String
        let refused = answers.first { $0["result"] as? String == "refused" }?["event"] as? String
        expect(taken != nil && refused != nil && taken != refused)
        expectEqual(s.actions("deletedAsChosen").compactMap { $0["event"] as? String }, [taken].compactMap { $0 })
        let problem = s.lines("problem").last
        expectEqual(problem?["step"] as? String, "answer")
        expectEqual(problem?["event"] as? String, refused)
        expectEqual((problem?["error"] as? [String: Any])?["code"] as? Int, 500)
        expectEqual(c.deletionChecks.count, 1, "the other question stays")
        expectNothingOfTheUsers(s)
    }

    @MainActor
    private static func problemsNamed() async throws {
        let s = Setup()
        let c = s.coordinator
        s.family.add(secretEvent("Piano", s.time(day: 3, hour: 16)))
        s.family.add(secretEvent("Choir", s.time(day: 4, hour: 16)))
        s.work.failNextCreate = ProviderError.http(status: 503, message: "Secret reply")
        _ = await c.syncNow()
        let problem = s.lines("problem").first
        expectEqual(problem?["place"] as? String, "calendar")
        expectEqual(problem?["step"] as? String, "create")
        expectEqual(problem?["calendar"] as? String, "work")
        let error = problem?["error"] as? [String: Any]
        expectEqual(error?["domain"] as? String, "ProviderError.http")
        expectEqual(error?["code"] as? Int, 503)
        let failed = problem?["event"] as? String
        expect(failed != nil && s.actions("create").contains { $0["event"] as? String == failed },
               "the create that failed and its problem name the same event")

        // An automatic sync stops at its limit of new copies, and says by how much. The copy that
        // failed before is made, by the pair of its own.
        for index in 0..<31 { s.base.add(secretEvent("Talk \(index)", s.time(day: 5 + index % 11, hour: 8 + index / 11))) }
        let automatic = await c.syncNow(automatic: true)
        expectEqual(automatic?.created, 1)
        let stop = s.lines("problem").last
        expectEqual(stop?["place"] as? String, "createLimit")
        expectEqual(stop?["count"] as? Int, 31)
        expectEqual(stop?["of"] as? Int, 30)
        expect(stop?["error"] == nil)
        expectNothingOfTheUsers(s)
    }

    @MainActor
    private static func heldBackOnce() async throws {
        let s = Setup()
        let c = s.coordinator
        for (index, title) in ["Piano", "Choir", "Judo", "Chess"].enumerated() {
            s.family.add(secretEvent(title, s.time(day: 3 + index, hour: 16)))
        }
        // The server takes nothing, so the first two copies never show the id and the others wait.
        s.exchange.deliver(false)
        let first = await c.syncNow()
        expectEqual(first?.deferred, 2)
        s.exchange.advance(300)
        let second = await c.syncNow(automatic: true)
        expectEqual(second?.deferred, 2)
        let held = s.actions("holdBack")
        expectEqual(held.count, 2, "once for each event, not at every sync")
        expectEqual(Set(held.compactMap { $0["event"] as? String }).count, 2)
        let family = s.lines("pair").last { $0["main"] as? Bool == false }
        expectEqual((family?["counts"] as? [String: Any])?["heldBack"] as? Int, 2, "the counts say it at every sync")
    }

    @MainActor
    private static func removalTraced() async throws {
        let s = Setup()
        let c = s.coordinator
        s.family.add(secretEvent("Piano", s.time(day: 3, hour: 16)))
        s.family.add(secretEvent("Choir", s.time(day: 4, hour: 16)))
        _ = await c.syncNow()
        let made = Set(s.actions("create").compactMap { $0["event"] as? String })
        expectEqual(made.count, 2)

        // Taking the calendar out waits while Exchange is out of reach, and that is a run of its own.
        s.exchange.advance(600)
        s.exchange.be(.failing(7))
        expect(await c.removeLinkedCalendar(s.familyPair) != nil)
        let held = s.lines("sync").last
        expectEqual(held?["trigger"] as? String, "unlink")
        expectEqual(held?["outcome"] as? String, "held")
        expectEqual(held?["why"] as? String, "exchangeOut")
        expectEqual(held?["run"] as? Int, 2)
        expectEqual(held?["watched"] as? Int, 1)
        let look = s.lines("look").last
        expectEqual(look?["purpose"] as? String, "beforeRemoval")
        expectEqual(look?["run"] as? Int, 2)

        // What the removal does to each copy. Without calendar access in the tests, the engine is
        // asked directly, as the coordinator asks it.
        let state = try c.stateStore(forLinked: s.familyPair).load()
        let engine = SyncEngine(providerA: s.work, providerB: s.family, options: c.config.sync, state: state, persist: { _ in },
                                logger: c.logger, namespace: s.familyPair)
        engine.journal = JournalContext(journal: s.journal, run: 7, pairId: s.familyPair)
        let window = SyncWindow(pastDays: 400, futureDays: 400).interval(now: Date(), timeZone: .current)
        s.work.failNextCall = ProviderError.http(status: 500, message: "Secret reply")
        let failed = await engine.removeAllCopies(in: window)
        expect(failed.fatalError != nil)
        let problem = s.lines("problem").last
        expectEqual(problem?["step"] as? String, "list")
        expectEqual(problem?["calendar"] as? String, "work")
        expectEqual(problem?["run"] as? Int, 7)
        let report = await engine.removeAllCopies(in: window)
        expectEqual(report.deleted, 2)
        let removed = s.actions("removeCopy")
        expectEqual(Set(removed.compactMap { $0["event"] as? String }), made, "the copies go by their originals' codes")
        expect(removed.allSatisfy { $0["calendar"] as? String == "work" && $0["run"] as? Int == 7 && $0["start"] is String }, "\(removed)")
        expectNothingOfTheUsers(s)
    }

    @MainActor
    private static func skipsAndSettings() async throws {
        let s = Setup()
        let c = s.coordinator
        c.journalStart(version: "1.0.0", build: "1", commit: nil)
        expectEqual(s.lines("start").count, 1)
        // A change of a setting is noted; a change to something else is not.
        c.updateConfig { $0.sync.window.futureDays = 90 }
        let changed = s.lines("settings").last?["settings"] as? [String: Any]
        expectEqual(changed?["futureDays"] as? Int, 90)
        let count = s.lines("settings").count
        c.updateConfig { $0.microsoft.accountEmail = "secret.person@example.org" }
        expectEqual(s.lines("settings").count, count)
        // A sync that cannot start yet.
        c.updateConfig { $0.microsoft.appleCalendarId = nil }
        _ = await c.syncNow(automatic: true)
        expectEqual(s.lines("skip").last?["why"] as? String, "setupIncomplete")
        expectEqual(s.lines("skip").last?["trigger"] as? String, "automatic")
        // What happens to the app itself.
        c.journalApp(.sleep)
        c.journalApp(.wake)
        c.journalApp(.quit)
        expectEqual(s.lines("app").map { $0["what"] as? String ?? "" }, ["sleep", "wake", "quit"])
        expectNothingOfTheUsers(s)
    }

    @MainActor
    private static func reportOnly() async throws {
        let s = Setup()
        let c = s.coordinator
        c.observesOnly = true
        s.family.add(secretEvent("Piano", s.time(day: 3, hour: 16)))
        c.journalStart(version: "1.0.0", build: "1", commit: nil)
        _ = await c.syncNow()
        _ = await c.syncNow(dryRun: true)
        c.journalApp(.quit)
        expect(!FileManager.default.fileExists(atPath: s.journal.url.path), "no line at all")
    }

    @MainActor
    private static func unwritable() async throws {
        let s = Setup()
        let c = s.coordinator
        // Where the journal's folder should be, there is a file.
        let blocker = s.folder.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at: s.folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocker)
        c.journal = SyncJournal(directory: blocker.appendingPathComponent("journal"))
        s.family.add(secretEvent("Piano", s.time(day: 3, hour: 16)))
        let report = await c.syncNow()
        expectEqual(report?.created, 1)
        expect(report?.issues.isEmpty == true)
    }

    private static func keyedCodes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("calendarsync-test-\(UUID().uuidString)", isDirectory: true)
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("calendarsync-test-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        let one = SyncJournal(directory: folder)
        let again = SyncJournal(directory: folder)
        expectEqual(one.code("family"), again.code("family"), "the secret on record is used again, so codes hold across starts")
        expect(one.code("family") != SyncJournal(directory: elsewhere).code("family"), "another Mac, other codes")
        expect(one.code("family") != one.code("familx"))
        expectEqual(one.code("family").count, 10)
        let keyFile = folder.appendingPathComponent(SyncJournal.keyFileName)
        let permissions = (try FileManager.default.attributesOfItem(atPath: keyFile.path)[.posixPermissions] as? NSNumber)?.intValue
        expectEqual(permissions, 0o600, "only the user may read the secret")
        let secret = try String(contentsOf: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        expectEqual(secret.count, 64)

        one.write(JournalAction(.create, on: .a, key: "family", time: nil, dryRun: false))
        let text = try String(contentsOf: one.url, encoding: .utf8)
        expect(text.contains(one.code("family")))
        // Trying a name without the secret finds nothing.
        expect(!text.contains(String(Fingerprint.sha256("calendarsync journal family").prefix(10))))
        expect(!text.contains(String(Fingerprint.sha256("family").prefix(10))))
        expect(!text.contains("family") && !text.contains(secret))
        // The command that collects the journal takes the .jsonl files only.
        expect(!SyncJournal.keyFileName.hasSuffix(".jsonl"))
    }

    private static func rotation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("calendarsync-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = SyncJournal(directory: folder, maxBytes: 400, session: "abcdef")
        for _ in 0..<3 { journal.write(JournalSkip(trigger: .automatic, why: .busy)) }
        let one = try String(contentsOf: journal.url, encoding: .utf8)
        expectEqual(one.split(separator: "\n").count, 3)
        expect(!FileManager.default.fileExists(atPath: journal.oldURL.path))
        // The line that would take the file past its size starts a new one.
        for _ in 0..<5 { journal.write(JournalSkip(trigger: .manual, why: .setupIncomplete)) }
        let old = try String(contentsOf: journal.oldURL, encoding: .utf8)
        let new = try String(contentsOf: journal.url, encoding: .utf8)
        expect(old.utf8.count <= 400 && new.utf8.count <= 400, "\(old.utf8.count) \(new.utf8.count)")
        let kept = old.split(separator: "\n").count + new.split(separator: "\n").count
        expect(kept >= 4 && kept <= 8, "\(kept)")
        expect(new.contains("setupIncomplete") && !new.contains("busy"), "the new file holds the latest lines only")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        expectEqual(files, [SyncJournal.keyFileName, SyncJournal.oldFileName, SyncJournal.fileName].sorted(), "two files at most, and the secret")
        // Each line holds its time to the millisecond, the start of the app, and its type.
        let first = new.split(separator: "\n").first.map(String.init) ?? ""
        expect(first.contains("\"t\":\"20") && first.contains("\"s\":\"abcdef\"") && first.contains("\"type\":\"skip\""), first)
        expect(first.hasPrefix("{\"s\":"), "keys in a fixed order: \(first)")
        expect(first.range(of: #"\.\d{3}Z"#, options: .regularExpression) != nil, first)
    }

    private static func brokenLine() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("calendarsync-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The app stopped in the middle of a line.
        try Data(#"{"s":"aaaaaa","t":"2026-12"#.utf8).write(to: folder.appendingPathComponent(SyncJournal.fileName))
        let journal = SyncJournal(directory: folder, session: "bbbbbb")
        journal.write(JournalSkip(trigger: .manual, why: .busy))
        journal.write(JournalSkip(trigger: .automatic, why: .busy))
        let lines = journal.lines()
        expectEqual(lines.count, 3)
        let whole = lines.filter { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) is [String: Any] }
        expectEqual(whole.count, 2, "both new lines stand on their own: \(lines)")
    }

    private static func words() throws {
        func why(_ reason: String?) -> String? {
            JournalAction(.update, on: .a, key: nil, time: nil, why: reason, dryRun: false).why
        }
        expectEqual(why("origin changed"), "origin changed")
        expectEqual(why("origin now declined"), "origin now declined")
        expectEqual(why("same time and title, in another calendar of that account"), "same time and title, in another calendar of that account")
        expectEqual(why("looks like a copy of an event there"), "looks like a copy of an event there")
        expectEqual(why("edited on Secret Family"), "edited on copy")
        expectEqual(why("reverting edit on copy: location, title not mirrored"), "reverting edit on copy")
        expectEqual(why("Secret Dentist"), "other")
        expectEqual(why(nil), nil)
        let fields = JournalAction(.update, on: .b, key: "b:1", time: nil, fields: ["title", "Secret field"], dryRun: false).fields
        expectEqual(fields, ["title"], "only the names the app gives fields")
        expectEqual(JournalNotice(.handed, about: "copy", count: 2).about, "copy")
        expectEqual(JournalNotice(.handed, about: "Secret Dentist").about, "other")
        expectEqual(JournalNotice(.clicked, about: "deletion", action: "delete").action, "delete")
        expectEqual(JournalNotice(.clicked, about: "deletion", action: "Secret").action, "other")
        expectEqual(JournalSide(.a), .work)
        expectEqual(JournalCode("b:1"), JournalCode("b:1"))
        expect(JournalCode("b:1") != JournalCode("b:2"))

        // Errors: the case and the status, never the message.
        let http = JournalError(ProviderError.http(status: 503, message: "Secret reply"))
        expectEqual(http.domain, "ProviderError.http")
        expectEqual(http.code, 503)
        let network = JournalError(ProviderError.network(NSError(domain: NSURLErrorDomain, code: -1009)))
        expectEqual(network.domain, "ProviderError.network")
        expectEqual(network.underDomain, NSURLErrorDomain)
        expectEqual(network.underCode, -1009)
        let wrapped = JournalError(NSError(domain: "EKErrorDomain", code: 1,
                                           userInfo: [NSLocalizedDescriptionKey: "Secret", NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: 13)]))
        expectEqual(wrapped.domain, "EKErrorDomain")
        expectEqual(wrapped.underCode, 13)
        let encoded = String(decoding: try JSONEncoder().encode(wrapped), as: UTF8.self)
        expect(!encoded.contains("Secret"), encoded)
    }

    /// Reads the engine's own source for the reasons it gives, so that a reason added later cannot
    /// go into the journal as `other` unnoticed.
    private static func reasonsCovered() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CalendarSyncCore/Engine")
        let engine = try String(contentsOf: sources.appendingPathComponent("SyncEngine.swift"), encoding: .utf8)
        let transform = try String(contentsOf: sources.appendingPathComponent("Transform.swift"), encoding: .utf8)
        let literal = try NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
        func literals(_ line: String) -> [String] {
            literal.matches(in: line, range: NSRange(line.startIndex..., in: line))
                .compactMap { Range($0.range(at: 1), in: line).map { String(line[$0]) } }
                // A reason put together with a name is worded by `JournalAction.word`, and a part
                // that goes after another reason is covered with that one.
                .filter { !$0.contains("\\(") && !$0.hasPrefix(", ") }
        }
        var reasons = Set<String>()
        for line in engine.split(separator: "\n").map(String.init) {
            let code = line.trimmingCharacters(in: .whitespaces)
            guard !code.hasPrefix("//"), !code.contains("logger."), !code.contains("report.actions"), !code.hasPrefix("let action") else { continue }
            guard ["why: ", "note: ", "reason: ", "match = (", "let reason = ", "let why = "].contains(where: code.contains) else { continue }
            reasons.formUnion(literals(code))
        }
        // What the skip and already-there checks return.
        for name in ["func alreadyThereReason", "func filterReason"] {
            guard let start = transform.range(of: name) else { expect(false, "\(name) not found"); continue }
            let rest = transform[start.upperBound...]
            let body = rest[..<(rest.range(of: "\n    }\n")?.lowerBound ?? rest.endIndex)]
            for line in body.split(separator: "\n") where line.contains("return") {
                for reason in literals(String(line)) {
                    reasons.insert(reason)
                    if name == "func filterReason" { reasons.insert("origin now " + reason) }
                }
            }
        }
        expect(reasons.count >= 30, "the reasons were found: \(reasons.sorted())")
        for reason in reasons.sorted() {
            let written = JournalAction(.leaveAlone, on: .a, key: nil, time: nil, why: reason, dryRun: false).why
            expectEqual(written, reason, "the journal would write \(written ?? "nil") for this reason")
        }
    }
}
