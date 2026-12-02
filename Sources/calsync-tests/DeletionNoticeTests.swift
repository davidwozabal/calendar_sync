import Foundation
import CalendarSyncCore

/// The notification that every waiting deletion gets, and when it is shown and taken away.
enum DeletionNoticeTests {
    static let all: [TestCase] = [
        TestCase(name: "deletion notice: a deleted copy offers to delete or keep the original", body: copyDeletedOffersOriginal),
        TestCase(name: "deletion notice: a deleted original offers to delete or keep the copy", body: originalDeletedOffersCopy),
        TestCase(name: "deletion notice: it says what the list in Settings says", body: wording),
        TestCase(name: "deletion notice: every deletion gets one of its own, however many wait", body: onePerEvent),
        TestCase(name: "deletion notice: a question is shown once", body: shownOnce),
        TestCase(name: "deletion notice: a question whose event changed is shown again in its place", body: changedIsShownAgain),
        TestCase(name: "deletion notice: an answered question's notice is taken away", body: answeredGoes),
        TestCase(name: "deletion notice: switched off, nothing is shown and what was shown goes", body: switchedOff),
        TestCase(name: "deletion notice: a notice the system refused is tried again", body: refusedIsRetried),
        TestCase(name: "deletion notice: an answer counts only for the question as it was shown", body: answerNeedsSameQuestion),
        TestCase(name: "deletion notice: the setting is on unless switched off, and survives a save", body: setting),
        TestCase(name: "notifications: what macOS allows is said in the Sync tab and noted in the log", body: allowance),
        TestCase(name: "notifications: a test says what became of it", body: testResults),
    ]

    private static let vienna = TimeZone(identifier: "Europe/Vienna")!
    private static let seen = Date(timeIntervalSince1970: 1_800_000_000)

    private static func timed(_ hoursFromSeen: Double, length: Double = 1) -> EventTime {
        .timed(start: seen.addingTimeInterval(hoursFromSeen * 3600), end: seen.addingTimeInterval((hoursFromSeen + length) * 3600), timeZone: "Europe/Vienna")
    }

    /// A deleted copy at work whose original is in Family, or a deleted original at work whose copy
    /// is in Family.
    private static func check(_ kind: PendingDeletion.Kind, _ title: String, originId: String = "o1", time: EventTime? = nil,
                              repeats: Bool = false, paired: Bool = true, detectedAt: Date? = nil) -> DeletionCheck {
        let entry = PendingDeletion(kind: kind, originSide: kind == .copyGone ? .b : .a, originId: originId, copyId: "c-" + originId, paired: paired,
                                    title: title, time: time ?? timed(24), repeats: repeats, detectedAt: detectedAt ?? seen)
        return DeletionCheck(pairId: "family", entry: entry, remainingCalendar: "Family", deletedCalendar: "the work calendar")
    }

    static func copyDeletedOffersOriginal() async throws {
        let c = check(.copyGone, "Piano lesson")
        let n = DeletionNotice(c, timeZone: vienna)
        expectEqual(n.kind, .copyGone)
        expectEqual(n.deleteLabel, "Delete the Original")
        expectEqual(n.keepLabel, "Keep the Original")
        expectEqual(c.label(for: .delete), "Delete the Original")
        expectEqual(c.label(for: .keep), "Keep the Original")
        expectEqual(n.body, "The copy in the work calendar was deleted. The original in Family is still there.")
        // The notice answers the question it stands for, and no other.
        expectEqual(n.id, c.id)
        expectEqual(n.id, "family/copyGone:b:o1")
    }

    static func originalDeletedOffersCopy() async throws {
        let c = check(.originalGone, "Lecture")
        let n = DeletionNotice(c, timeZone: vienna)
        expectEqual(n.kind, .originalGone)
        expectEqual(n.deleteLabel, "Delete the Copy")
        expectEqual(n.keepLabel, "Keep the Copy")
        expectEqual(n.body, "The original in the work calendar was deleted. Its copy in Family is still there.")
        expectEqual(n.id, "family/originalGone:a:o1")
    }

    static func wording() async throws {
        let plain = DeletionNotice(check(.copyGone, "Piano lesson"), timeZone: vienna)
        expectEqual(plain.title, "Piano lesson")
        expectEqual(plain.subtitle, DeletionCheck.when(timed(24), timeZone: vienna))
        expect(!plain.subtitle.isEmpty)

        let untitled = DeletionNotice(check(.copyGone, ""), timeZone: vienna)
        expectEqual(untitled.title, "(No title)")

        // One date of a repeating event: only that date would go.
        let repeating = DeletionNotice(check(.copyGone, "Piano lesson", repeats: true), timeZone: vienna)
        expect(repeating.body.hasSuffix("It repeats, and deleting removes this date only."), repeating.body)

        // A copy that no pair knows.
        let stray = check(.originalGone, "School trip", originId: "key:0123456789abcdef", paired: false)
        expectEqual(DeletionNotice(stray, timeZone: vienna).body, "This copy in Family has no original in the work calendar any more.")
        expectEqual(DeletionNotice(stray, timeZone: vienna).deleteLabel, "Delete the Copy")

        let day = CalendarDay(year: 2027, month: 1, day: 15)
        let allDay = DeletionNotice(check(.originalGone, "Holiday", time: .allDay(start: day, endExclusive: CalendarDay(year: 2027, month: 1, day: 16))), timeZone: vienna)
        expect(allDay.subtitle.hasSuffix(", all day"), allDay.subtitle)
        expect(allDay.subtitle.contains("15"), allDay.subtitle)
    }

    static func onePerEvent() async throws {
        // A deleted series leaves one question per date.
        let series = (0..<12).map { check(.originalGone, "Seminar", originId: "o\($0)", time: timed(24.0 * Double($0 + 1))) }
        var board = DeletionNoticeBoard()
        let change = board.update(with: series, showing: true, timeZone: vienna)
        expectEqual(change.post.count, 12)
        expectEqual(Set(change.post.map(\.id)).count, 12, "each notice answers one event only")
        expectEqual(change.post.map(\.id), series.map(\.id), "earliest event first")
        expect(change.post.allSatisfy { $0.title == "Seminar" && $0.deleteLabel == "Delete the Copy" })
        expect(change.withdraw.isEmpty)
        expectEqual(board.shown.count, 12)
    }

    static func shownOnce() async throws {
        let a = check(.copyGone, "Piano lesson", originId: "o1")
        let b = check(.originalGone, "Lecture", originId: "o2")
        var board = DeletionNoticeBoard()
        expectEqual(board.update(with: [a], showing: true, timeZone: vienna).post.map(\.id), [a.id])
        // Every sync brings the same list again.
        expect(board.update(with: [a], showing: true, timeZone: vienna).isEmpty)
        expect(board.update(with: [a], showing: true, timeZone: vienna).isEmpty)
        // A second deletion is shown, the first one not once more.
        let next = board.update(with: [a, b], showing: true, timeZone: vienna)
        expectEqual(next.post.map(\.id), [b.id])
        expect(next.withdraw.isEmpty)
    }

    static func changedIsShownAgain() async throws {
        let before = check(.copyGone, "Piano lesson")
        var board = DeletionNoticeBoard()
        let first = board.update(with: [before], showing: true, timeZone: vienna).post
        // The original was moved by an hour while its question waits.
        let moved = check(.copyGone, "Piano lesson", time: timed(25))
        let second = board.update(with: [moved], showing: true, timeZone: vienna)
        expectEqual(second.post.count, 1)
        expectEqual(second.post.first?.id, first.first?.id, "the same id, so the new notice takes the old one's place")
        expect(second.post.first?.stamp != first.first?.stamp)
        expect(second.withdraw.isEmpty)
        expect(board.update(with: [moved], showing: true, timeZone: vienna).isEmpty)
    }

    static func answeredGoes() async throws {
        let a = check(.copyGone, "Piano lesson", originId: "o1")
        let b = check(.originalGone, "Lecture", originId: "o2")
        var board = DeletionNoticeBoard()
        _ = board.update(with: [a, b], showing: true, timeZone: vienna)
        // `a` was answered, in Settings or on its notice.
        let change = board.update(with: [b], showing: true, timeZone: vienna)
        expectEqual(change.withdraw, [a.id])
        expect(change.post.isEmpty)
        expectEqual(Array(board.shown.keys), [b.id])
        // The same event deleted once more later is a new question and is shown.
        let again = check(.copyGone, "Piano lesson", originId: "o1", detectedAt: seen.addingTimeInterval(3600))
        expectEqual(board.update(with: [again, b], showing: true, timeZone: vienna).post.map(\.id), [a.id])
    }

    static func switchedOff() async throws {
        let a = check(.copyGone, "Piano lesson", originId: "o1")
        let b = check(.originalGone, "Lecture", originId: "o2")
        var board = DeletionNoticeBoard()
        // Off from the start: nothing is shown.
        expect(board.update(with: [a, b], showing: false, timeZone: vienna).isEmpty)
        expectEqual(board.update(with: [a, b], showing: true, timeZone: vienna).post.count, 2)
        // Switched off: what was shown goes. The questions themselves stay in Settings.
        let off = board.update(with: [a, b], showing: false, timeZone: vienna)
        expect(off.post.isEmpty)
        expectEqual(Set(off.withdraw), [a.id, b.id])
        expect(board.shown.isEmpty)
        // Switched on again: every open question is shown.
        expectEqual(board.update(with: [a, b], showing: true, timeZone: vienna).post.count, 2)
    }

    static func refusedIsRetried() async throws {
        let a = check(.copyGone, "Piano lesson")
        var board = DeletionNoticeBoard()
        expectEqual(board.update(with: [a], showing: true, timeZone: vienna).post.count, 1)
        board.forget(a.id)
        expectEqual(board.update(with: [a], showing: true, timeZone: vienna).post.count, 1)
        expect(board.update(with: [a], showing: true, timeZone: vienna).isEmpty)
    }

    static func answerNeedsSameQuestion() async throws {
        let shown = check(.copyGone, "Piano lesson")
        let stamp = DeletionNotice(shown, timeZone: vienna).stamp
        expect(DeletionNotice.answer(stampedWith: stamp, appliesTo: shown))
        // The time zone the notice was written in does not matter.
        expectEqual(DeletionNotice(shown, timeZone: TimeZone(identifier: "UTC")!).stamp, stamp)

        // Moved, renamed, or deleted anew since: the answer was given for something else.
        expect(!DeletionNotice.answer(stampedWith: stamp, appliesTo: check(.copyGone, "Piano lesson", time: timed(25))))
        expect(!DeletionNotice.answer(stampedWith: stamp, appliesTo: check(.copyGone, "Piano exam")))
        expect(!DeletionNotice.answer(stampedWith: stamp, appliesTo: check(.copyGone, "Piano lesson", detectedAt: seen.addingTimeInterval(60))))
        // Another event, or the other kind of question for this one.
        expect(!DeletionNotice.answer(stampedWith: stamp, appliesTo: check(.copyGone, "Piano lesson", originId: "o2")))
        expect(!DeletionNotice.answer(stampedWith: stamp, appliesTo: check(.originalGone, "Piano lesson")))
        // A notice without a stamp answers nothing.
        expect(!DeletionNotice.answer(stampedWith: nil, appliesTo: shown))
        expect(!DeletionNotice.answer(stampedWith: "", appliesTo: shown))

        // What a question keeps through a save and a load still matches its notice.
        var state = SyncState()
        state.pendingDeletions = [shown.entry]
        let reread = try JSONDecoder.sync.decode(SyncState.self, from: JSONEncoder.sync.encode(state))
        let loaded = DeletionCheck(pairId: shown.pairId, entry: reread.pendingDeletions[0], remainingCalendar: shown.remainingCalendar, deletedCalendar: shown.deletedCalendar)
        expect(DeletionNotice.answer(stampedWith: stamp, appliesTo: loaded))
    }

    static func setting() async throws {
        expect(AppConfig().notifyDeletions)
        // Settings saved before the notification existed.
        let older = try JSONDecoder.sync.decode(AppConfig.self, from: Data(#"{ "intervalMinutes" : 10 }"#.utf8))
        expect(older.notifyDeletions)
        var config = AppConfig()
        config.notifyDeletions = false
        let reread = try JSONDecoder.sync.decode(AppConfig.self, from: JSONEncoder.sync.encode(config))
        expect(!reread.notifyDeletions)
        expectEqual(reread, config)
    }

    static func allowance() async throws {
        let unanswered = NoticeAllowance(permission: .notAsked)
        let denied = NoticeAllowance(permission: .denied)
        let banners = NoticeAllowance(permission: .allowed, style: .banner)
        let alerts = NoticeAllowance(permission: .allowed, style: .alert)
        let quiet = NoticeAllowance(permission: .allowed, style: .none)
        let nowhere = NoticeAllowance(permission: .allowed, style: .none, inCenter: false, sound: false)
        let all = [unanswered, denied, banners, alerts, quiet, nowhere]

        // The state macOS was in on a Mac where the question was never answered: nothing is shown,
        // and until now nothing said so. It is a warning, like a refusal.
        expect(unanswered.advice.isWarning && unanswered.advice.text.contains("no answer yet"), unanswered.advice.text)
        expect(denied.advice.isWarning && denied.advice.text.contains("does not let"), denied.advice.text)
        // Allowed, and still nothing on the screen.
        expect(quiet.advice.isWarning && quiet.advice.text.contains("only wait in Notification Center"), quiet.advice.text)
        expect(nowhere.advice.isWarning && nowhere.advice.text.contains("on the screen or in Notification Center"), nowhere.advice.text)
        // Shown: no warning, and it says how long macOS keeps a question on the screen.
        expect(!banners.advice.isWarning && banners.advice.text.contains("for a few seconds") && banners.advice.text.contains("Persistent"), banners.advice.text)
        expect(!alerts.advice.isWarning && alerts.advice.text.contains("until you answer"), alerts.advice.text)
        // Wherever something is to be changed, the place is named as System Settings names it.
        for one in all where one.advice.isWarning || one == banners {
            expect(one.advice.text.contains("System Settings, Notifications, CalendarSync"), one.advice.text)
        }

        // The log: one line for each state, all different, all beginning alike, so that they can
        // be picked out of a log that also holds event titles.
        let lines = all.map(\.logLine)
        expectEqual(Set(lines).count, all.count)
        for line in lines { expect(line.hasPrefix(NoticeAllowance.logPrefix), line) }
        expectEqual(banners.logLine, "Notifications: allowed, shown for a few seconds (alert style Temporary), kept in Notification Center, sound on")
        expectEqual(nowhere.logLine, "Notifications: allowed, not shown on the screen, not kept in Notification Center, sound off")
        expect(unanswered.logLine.contains("no answer yet") && denied.logLine.contains("does not let"))
    }

    static func testResults() async throws {
        let banners = NoticeAllowance(permission: .allowed, style: .banner)
        // Taken and listed: it worked as far as the app can tell. What the app cannot see is
        // whether it was on the screen, and the two things that hide it are named.
        let fine = banners.testResult(refusal: nil, listed: true)
        expect(fine.hasPrefix("macOS took the test notification.") && fine.contains("Focus") && fine.contains("screen is shared") && fine.contains("waits in Notification Center"), fine)
        // Not listed two seconds later, which also happens when it was clicked away at once. The
        // text must not say that it waits where macOS does not list it, whatever the settings say.
        let gone = NoticeAllowance(permission: .allowed, style: .banner, inCenter: false).testResult(refusal: nil, listed: false)
        expect(gone.hasPrefix("macOS took the test notification.") && !gone.contains("waits in Notification Center"), gone)
        let unlisted = banners.testResult(refusal: nil, listed: false)
        expect(unlisted.contains("does not list it in Notification Center") && !unlisted.contains("waits in Notification Center"), unlisted)
        expect(unlisted.contains("held it back") && unlisted.contains("System Settings, Notifications, CalendarSync") && unlisted.contains("Focus"), unlisted)
        let quietUnlisted = NoticeAllowance(permission: .allowed, style: .none).testResult(refusal: nil, listed: false)
        expect(quietUnlisted.contains("shows none on the screen") && !quietUnlisted.contains("waits in Notification Center"), quietUnlisted)
        // macOS said no.
        let refused = banners.testResult(refusal: "Notifications are not allowed for this application", listed: false)
        expectEqual(refused, "macOS did not take the test notification: Notifications are not allowed for this application")
        // Allowed and never on the screen.
        let quiet = NoticeAllowance(permission: .allowed, style: .none).testResult(refusal: nil, listed: true)
        expect(quiet.contains("shows none on the screen") && quiet.contains("It waits in Notification Center") && quiet.contains("Temporary or Persistent"), quiet)
        // Not allowed: nothing was shown, and the text says what to do.
        expect(NoticeAllowance(permission: .notAsked).testResult(refusal: nil, listed: false).contains("Answer the question from macOS"))
        expectEqual(NoticeAllowance(permission: .denied).testResult(refusal: nil, listed: false), NoticeAllowance(permission: .denied).advice.text)
    }
}
