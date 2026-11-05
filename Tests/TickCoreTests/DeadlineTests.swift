import Foundation
import XCTest
@testable import TickCore

/// Deadlines: what `by`, `due` and `before` parse into, when a deadline enters Today, when
/// it is missed, that the day boundary never moves one, and that setting one touches only
/// the deadline.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles, unless a test says otherwise.
@MainActor
final class DeadlineTests: XCTestCase {
    private let parser = DueDateParser(calendar: Fixtures.calendar)
    private let undo = UndoManager()

    private func store(_ tasks: [TickTask], clock: FixedClock = Fixtures.clock) -> TaskStore {
        let store = Fixtures.store(tasks: tasks, clock: clock)
        undo.groupsByEvent = false
        store.undoManager = undo
        return store
    }

    private func task(_ title: String, due: Date? = nil, deadline: ResolvedDate? = nil) -> TickTask {
        var task = Fixtures.task(title: title, dueAt: due, plannedFor: due)
        task.deadlineAt = deadline?.date
        task.deadlineHasTime = deadline?.hasTime ?? false
        return task
    }

    private func allDay(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar = Fixtures.calendar) -> ResolvedDate {
        ResolvedDate(date: Fixtures.date(year, month, day, calendar: calendar), hasTime: false)
    }

    private func timed(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> ResolvedDate {
        ResolvedDate(date: Fixtures.date(year, month, day, hour, minute), hasTime: true)
    }

    // MARK: - The parser

    func testByDueAndBeforeNameADeadlineWithOrWithoutATime() {
        let cases: [(String, String, ResolvedDate)] = [
            ("essay by friday", "essay", allDay(2026, 9, 25)),
            ("essay due friday", "essay", allDay(2026, 9, 25)),
            ("essay before friday", "essay", allDay(2026, 9, 24)),
            ("essay by friday 3pm", "essay", timed(2026, 9, 25, 15)),
            ("essay due fri at 9am", "essay", timed(2026, 9, 25, 9)),
            ("essay before oct 15", "essay", allDay(2026, 10, 14)),
            ("submit by 5pm", "submit", timed(2026, 9, 22, 17)),
            ("submit due tomorrow", "submit", allDay(2026, 9, 23)),
            ("rent due in 2 weeks", "rent", allDay(2026, 10, 6)),
        ]
        for (input, title, deadline) in cases {
            let parse = parser.parse(input, now: Fixtures.now)
            XCTAssertEqual(parse.title, title, input)
            XCTAssertEqual(parse.deadline, deadline, input)
            XCTAssertNil(parse.dueAt, "a deadline leaves the day to do it unset: \(input)")
        }
    }

    func testAnyOtherPhraseNamesTheDayToDoIt() {
        for input in ["essay friday", "essay on friday", "essay at 3pm", "essay tomorrow at 6"] {
            let parse = parser.parse(input, now: Fixtures.now)
            XCTAssertNotNil(parse.dueAt, input)
            XCTAssertNil(parse.deadline, input)
        }
    }

    func testADeadlineBeforeTrailingTagsKeepsTheTags() {
        let parse = parser.parse("history essay by friday 3pm #school #writing", now: Fixtures.now)
        XCTAssertEqual(parse.title, "history essay #school #writing")
        XCTAssertEqual(parse.deadline, timed(2026, 9, 25, 15))
        XCTAssertNil(parse.dueAt)
        // A tag is never read as a deadline.
        let tagged = parser.parse("call mom #by", now: Fixtures.now)
        XCTAssertNil(tagged.deadline)
        XCTAssertEqual(tagged.title, "call mom #by")
    }

    func testTheFourNonMatchesStayNonMatches() {
        for input in ["read chapter 5", "buy 2 tickets", "section 3 review", "pay invoice 5", "stand by me", "due diligence",
                      "read the 2026-10-15 report again", "ship by 2026", "notes on 2026", "before 5 things", "due 2 reviews"] {
            let parse = parser.parse(input, now: Fixtures.now)
            XCTAssertFalse(parse.hasDate, input)
            XCTAssertEqual(parse.title, input)
        }
    }

    func testThePopoversFieldSaysWhetherAPhraseIsADeadline() {
        XCTAssertEqual(parser.parsePhrase("by friday", now: Fixtures.now),
                       DatePhrase(date: allDay(2026, 9, 25), isDeadline: true))
        XCTAssertEqual(parser.parsePhrase("due fri 3pm", now: Fixtures.now),
                       DatePhrase(date: timed(2026, 9, 25, 15), isDeadline: true))
        XCTAssertEqual(parser.parsePhrase("friday", now: Fixtures.now),
                       DatePhrase(date: allDay(2026, 9, 25), isDeadline: false))
        XCTAssertEqual(parser.parsePhrase("by October 15, 2026", now: Fixtures.now),
                       DatePhrase(date: allDay(2026, 10, 15), isDeadline: true))
    }

    // MARK: - Entering Today on its day

    /// For `now` and each deadline `offset` days later, all-day and late in the evening:
    /// in Today exactly when the deadline is today or missed, on the calendar on screen.
    private func assertLeadDays(now: Date, calendar: Calendar, file: StaticString = #filePath, line: UInt = #line) {
        let today = calendar.startOfDay(for: now)
        let window = Lens.Window(today: now, calendar: calendar)
        for offset in -2...6 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let evening = calendar.date(bySettingHour: 23, minute: 30, second: 0, of: day) else {
                return XCTFail("fixture day", file: file, line: line)
            }
            for deadline in [ResolvedDate(date: day, hasTime: false), ResolvedDate(date: evening, hasTime: true)] {
                let row = task("row", deadline: deadline)
                XCTAssertEqual(window.hasDeadlineInRange(row), offset <= Lens.deadlineLeadDays,
                               "offset \(offset), timed \(deadline.hasTime), now \(now)", file: file, line: line)
            }
        }
    }

    func testADeadlineEntersTodayOnItsDayAcrossSpringForward() {
        // Los Angeles springs forward on Sunday 8 March 2026.
        for day in 4...9 {
            assertLeadDays(now: Fixtures.date(2026, 3, day, 10), calendar: Fixtures.calendar)
        }
    }

    func testADeadlineEntersTodayOnItsDayAcrossFallBack() {
        // Los Angeles falls back on Sunday 1 November 2026.
        for day in 28...31 {
            assertLeadDays(now: Fixtures.date(2026, 10, day, 10), calendar: Fixtures.calendar)
        }
        assertLeadDays(now: Fixtures.date(2026, 11, 1, 0, 30), calendar: Fixtures.calendar)
        assertLeadDays(now: Fixtures.date(2026, 11, 1, 23, 30), calendar: Fixtures.calendar)
    }

    /// A deadline set in Berlin and read in Los Angeles counts the calendar days of Los
    /// Angeles, as a carried task does: its day is the calendar on screen's.
    func testADeadlineEntersTodayByTheCalendarOnScreenAfterAWestwardHop() {
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        let friday = allDay(2026, 9, 25, calendar: berlin)
        let row = task("essay", deadline: friday)
        for day in 20...24 {
            let now = Fixtures.date(2026, 9, day, 10)
            let window = Lens.Window(today: now, calendar: Fixtures.calendar)
            let days = Sectioning.dayDelta(from: now, to: friday.date, calendar: Fixtures.calendar)
            XCTAssertEqual(window.hasDeadlineInRange(row), days <= Lens.deadlineLeadDays, "on the \(day)")
        }
        // The same rule in Berlin, before the hop.
        assertLeadDays(now: Fixtures.date(2026, 9, 22, 10, calendar: berlin), calendar: berlin)
    }

    /// And the other way: set in Los Angeles, read in Berlin, nine hours ahead.
    func testADeadlineEntersTodayByTheCalendarOnScreenAfterAnEastwardHop() {
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        let row = task("essay", deadline: allDay(2026, 9, 25))
        // Friday 00:00 in Los Angeles is Friday 09:00 in Berlin: still Friday there.
        let expected = [20: false, 21: false, 22: false, 23: false, 24: false, 25: true]
        for (day, inToday) in expected {
            let now = Fixtures.date(2026, 9, day, 10, calendar: berlin)
            XCTAssertEqual(Lens.Window(today: now, calendar: berlin).hasDeadlineInRange(row), inToday, "on the \(day)")
        }
    }

    // MARK: - Missed

    func testAnAllDayDeadlineIsMissedOnceItsDayIsOver() {
        let friday = allDay(2026, 9, 25)
        let calendar = Fixtures.calendar
        XCTAssertEqual(DeadlineState(deadline: friday, now: Fixtures.date(2026, 9, 22, 10), calendar: calendar), .ahead(daysLeft: 3))
        XCTAssertEqual(DeadlineState(deadline: friday, now: Fixtures.date(2026, 9, 25, 0, 1), calendar: calendar), .dueToday)
        XCTAssertEqual(DeadlineState(deadline: friday, now: Fixtures.date(2026, 9, 25, 23, 59), calendar: calendar), .dueToday)
        XCTAssertEqual(DeadlineState(deadline: friday, now: Fixtures.date(2026, 9, 26, 0, 0), calendar: calendar), .missed(daysSince: 1))
        XCTAssertEqual(DeadlineState(deadline: friday, now: Fixtures.date(2026, 9, 30, 9), calendar: calendar), .missed(daysSince: 5))
    }

    func testATimedDeadlineIsMissedOnceItsTimeIsPast() {
        let threePM = timed(2026, 9, 25, 15)
        let calendar = Fixtures.calendar
        XCTAssertEqual(DeadlineState(deadline: threePM, now: Fixtures.date(2026, 9, 24, 23), calendar: calendar), .ahead(daysLeft: 1))
        XCTAssertEqual(DeadlineState(deadline: threePM, now: Fixtures.date(2026, 9, 25, 14, 59), calendar: calendar), .dueToday)
        XCTAssertEqual(DeadlineState(deadline: threePM, now: Fixtures.date(2026, 9, 25, 15, 0), calendar: calendar), .missed(daysSince: 0))
        XCTAssertTrue(DeadlineState(deadline: threePM, now: Fixtures.date(2026, 9, 25, 15, 0), calendar: calendar).isMissed)
        XCTAssertEqual(DeadlineState(deadline: threePM, now: Fixtures.date(2026, 9, 27, 8), calendar: calendar), .missed(daysSince: 2))
    }

    func testDaysLeftCountCalendarDaysAcrossFallBack() {
        // 25 hours from Saturday 31 October to Sunday 1 November are still one day.
        let sunday = allDay(2026, 11, 1)
        XCTAssertEqual(DeadlineState(deadline: sunday, now: Fixtures.date(2026, 10, 31, 0, 30), calendar: Fixtures.calendar),
                       .ahead(daysLeft: 1))
        XCTAssertEqual(DeadlineState(deadline: allDay(2026, 3, 9), now: Fixtures.date(2026, 3, 7, 23), calendar: Fixtures.calendar),
                       .ahead(daysLeft: 2))
    }

    // MARK: - The day boundary

    func testTheDayBoundaryNeverMovesADeadlineAndNeverCarriesADeadlineOnlyTask() {
        let deadlineOnly = task("essay", deadline: allDay(2026, 9, 23))
        let both = task("draft", due: Fixtures.date(2026, 9, 22), deadline: allDay(2026, 9, 25))
        let store = store([deadlineOnly, both])
        store.lastSeenAt = Fixtures.now
        store.clock = Fixtures.clock.advanced(byDays: 4)
        store.rollDayForwardIfNeeded()

        XCTAssertEqual(store.task(id: deadlineOnly.id)?.deadlineAt, Fixtures.date(2026, 9, 23))
        XCTAssertNil(store.task(id: deadlineOnly.id)?.dueAt, "a deadline-only task has no day to carry")
        XCTAssertEqual(store.task(id: deadlineOnly.id).map(store.carriedDays(for:)), 0)
        XCTAssertEqual(store.task(id: both.id)?.deadlineAt, Fixtures.date(2026, 9, 25), "the carry moves the day, never the deadline")
        XCTAssertEqual(store.task(id: both.id)?.dueAt, Fixtures.date(2026, 9, 26))
        XCTAssertEqual(store.todayGroup(of: try XCTUnwrap(store.task(id: deadlineOnly.id))), .deadline, "missed, so still in Today")
    }

    // MARK: - The badge

    func testTheBadgeCountsDeadlinesDueTodayAndMissedOnes() {
        let store = store([
            task("missed", deadline: allDay(2026, 9, 18)),
            task("due today", deadline: timed(2026, 9, 22, 17)),
            task("in three days", deadline: allDay(2026, 9, 25)),
            task("in four days", deadline: allDay(2026, 9, 26)),
            task("planned, deadline far", due: Fixtures.date(2026, 9, 22), deadline: allDay(2026, 10, 30)),
        ])
        XCTAssertEqual(store.openTodayCount, 3, "a deadline days away is not Today's yet")
        store.toggleComplete(store.tasks[0].id)
        XCTAssertEqual(store.openTodayCount, 2, "a ticked-off deadline is done")
    }

    // MARK: - Where deadline rows sit

    func testTodaysBlockIsMissedAndDueTodayByDeadlineThenCreatedAboveEverythingElse() {
        func made(_ title: String, _ deadline: ResolvedDate, _ minutes: Double) -> TickTask {
            var row = task(title, deadline: deadline)
            row.createdAt = Fixtures.now.addingTimeInterval(minutes * 60)
            return row
        }
        let store = store([
            task("planned", due: Fixtures.date(2026, 9, 22)),
            made("friday, made later", allDay(2026, 9, 25), 10),
            made("friday, made first", allDay(2026, 9, 25), 1),
            made("missed", allDay(2026, 9, 20), 5),
            made("today at three", timed(2026, 9, 22, 15), 2),
        ])
        XCTAssertEqual(store.todayRows().map(\.title), ["missed", "today at three", "planned"])
        store.lastSeenAt = Fixtures.now
        store.clock = FixedClock(now: Fixtures.date(2026, 9, 25, 9), calendar: Fixtures.calendar)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.todayRows().map(\.title),
                       ["missed", "today at three", "friday, made first", "friday, made later", "planned"],
                       "on Friday, by deadline, then the one made first")
    }

    func testRowsEnterTheBlockAtMidnightAndATickedOffOneIsNeverThere() {
        let saturday = task("essay", deadline: allDay(2026, 9, 26))
        var done = task("quiz", deadline: allDay(2026, 9, 23))
        done.completedAt = Fixtures.date(2026, 9, 22, 9)
        let store = store([saturday, done])
        store.lastSeenAt = Fixtures.now
        XCTAssertNil(store.todayGroup(of: saturday), "four days out")
        XCTAssertNil(store.todayGroup(of: done), "ticked off, it has left Today")

        store.clock = FixedClock(now: Fixtures.date(2026, 9, 25, 23, 59), calendar: Fixtures.calendar)
        store.rollDayForwardIfNeeded()
        XCTAssertNil(store.todayGroup(of: try XCTUnwrap(store.task(id: saturday.id))), "the evening before, not yet")
        store.clock = FixedClock(now: Fixtures.date(2026, 9, 26, 0, 1), calendar: Fixtures.calendar)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.todayGroup(of: try XCTUnwrap(store.task(id: saturday.id))), .deadline, "its day, after midnight")
        XCTAssertNil(store.todayGroup(of: try XCTUnwrap(store.task(id: done.id))), "nor does it come back")
    }

    func testTheInboxFilesADeadlineOnlyRowUnderItsDeadlinesDay() {
        let saturday = task("essay #school", deadline: allDay(2026, 9, 26))
        let november = task("application", deadline: allDay(2026, 11, 2))
        let both = task("draft", due: Fixtures.date(2026, 9, 24), deadline: allDay(2026, 10, 20))
        let store = store([saturday, november, both])
        store.destination = .inbox
        let groups = store.groupedTasks()
        XCTAssertEqual(groups.map(\.group), [
            .day(Fixtures.date(2026, 9, 24)), .day(Fixtures.date(2026, 9, 26)), .month(Fixtures.date(2026, 11, 1)),
        ])
        XCTAssertEqual(groups.map { $0.tasks.map(\.title) }, [["draft"], ["essay #school"], ["application"]],
                       "a tag does not send a dated row to its page only; a row with a day sits under its day")
    }

    func testASearchShowsADeadlineOnlyTaggedRowOnceUnderItsDay() {
        let essay = task("essay #school", deadline: allDay(2026, 10, 2))
        let store = store([essay, task("essay outline #school")])
        store.filterText = "essay"
        let groups = store.groupedTasks()
        XCTAssertEqual(groups.flatMap(\.tasks).filter { $0.id == essay.id }.count, 1, "no row is on screen twice")
        XCTAssertEqual(groups.first { $0.tasks.contains { $0.id == essay.id } }?.group, .month(Fixtures.date(2026, 10, 1)))
        XCTAssertEqual(groups.last?.group, .noDate, "the undated one is under No date")
    }

    /// A deadline-only row dropped under No date loses its deadline, and one undo gives it
    /// back.
    func testDroppingADeadlineOnlyRowUnderNoDateTakesItsDeadline() {
        let essay = task("essay", deadline: allDay(2026, 9, 30))
        let store = store([essay])
        store.destination = .inbox
        store.move(essay.id, toIndex: 0, in: .noDate)
        XCTAssertNil(store.task(id: essay.id)?.deadlineAt)
        XCTAssertEqual(store.groupedTasks().map(\.group), [.noDate])
        store.undo()
        XCTAssertEqual(store.task(id: essay.id), essay)
    }

    func testADaysRowsAreOrderedAmongThatDaysDeadlineRowsToo() {
        let essay = task("essay", deadline: allDay(2026, 9, 30))
        let draft = task("draft", due: Fixtures.date(2026, 9, 30))
        let store = store([essay, draft])
        XCTAssertEqual(store.dayPeers(of: draft).map(\.id), [essay.id], "a deadline row shares the day's group")
        XCTAssertEqual(store.dayPeers(of: essay).map(\.id), [draft.id])
    }

    func testReorderingADeadlineRowInItsDayGivesItNoDay() {
        let first = task("essay", deadline: allDay(2026, 9, 26))
        var second = task("reading", due: Fixtures.date(2026, 9, 26))
        second.sortKey = 1
        let store = store([first, second])
        store.destination = .inbox
        store.move(first.id, toIndex: 1, in: .day(Fixtures.date(2026, 9, 26)))
        XCTAssertNil(store.task(id: first.id)?.dueAt, "a reorder within its own day is only a reorder")
        XCTAssertEqual(store.groupedTasks().first?.tasks.map(\.title), ["reading", "essay"])
    }

    // MARK: - Setting and clearing

    func testSetDeadlineTouchesOnlyTheDeadlineAndIsOneUndoStep() {
        let row = task("essay", due: Fixtures.date(2026, 9, 24))
        let store = store([row])
        store.setDeadline(row.id, to: allDay(2026, 9, 30))
        let set = store.task(id: row.id)
        XCTAssertEqual(set?.deadline, allDay(2026, 9, 30))
        XCTAssertEqual(set?.dueAt, row.dueAt)
        XCTAssertEqual(set?.plannedFor, row.plannedFor, "the carry counter is not reset")
        XCTAssertEqual(set?.sortKey, row.sortKey)
        XCTAssertEqual(undo.undoActionName, "Set Deadline")

        store.setDeadline(row.id, to: allDay(2026, 9, 30))
        XCTAssertEqual(undo.undoActionName, "Set Deadline", "setting the same deadline records nothing")
        store.setDeadline(row.id, to: nil)
        XCTAssertNil(store.task(id: row.id)?.deadlineAt)
        XCTAssertEqual(undo.undoActionName, "Clear Deadline")
        store.undo()
        XCTAssertEqual(store.task(id: row.id)?.deadline, allDay(2026, 9, 30))
        store.undo()
        XCTAssertEqual(store.task(id: row.id), row)
    }

    func testTheDateKeysAndNudgesLeaveTheDeadlineAlone() {
        let row = task("essay", due: Fixtures.date(2026, 9, 24), deadline: allDay(2026, 9, 30))
        let store = store([row])
        store.reschedule(row.id, to: Fixtures.date(2026, 9, 23), hasTime: false)
        store.nudge(row.id, byDays: 7)
        store.reschedule(row.id, to: nil, hasTime: false)
        XCTAssertEqual(store.task(id: row.id)?.deadline, allDay(2026, 9, 30))
        XCTAssertNil(store.task(id: row.id)?.dueAt)
    }

    /// A day past the deadline takes the deadline along, by every path that gives a day,
    /// in the same undo step.
    func testEveryPathGivingADayPastTheDeadlineMovesTheDeadlineToIt() {
        let paths: [(String, (TaskStore, UUID) -> Void)] = [
            ("key", { store, id in store.reschedule(id, to: Fixtures.date(2026, 10, 5), hasTime: false) }),
            ("nudge", { store, id in store.nudge(id, byDays: 11) }),
            ("drag", { store, id in
                store.destination = .inbox
                store.move(id, toIndex: 0, in: .day(Fixtures.date(2026, 10, 5)))
            }),
            ("inline edit", { store, id in store.editTitle(id, to: "essay oct 5") }),
        ]
        for (path, give) in paths {
            let row = task("essay", due: Fixtures.date(2026, 9, 24), deadline: allDay(2026, 9, 30))
            let store = store([row])
            give(store, row.id)
            XCTAssertEqual(store.task(id: row.id)?.dueAt, Fixtures.date(2026, 10, 5), path)
            XCTAssertEqual(store.task(id: row.id)?.deadline, allDay(2026, 10, 5), "\(path) takes the deadline along")
            store.undo()
            XCTAssertEqual(store.task(id: row.id), row, "\(path): one undo brings both back")
            XCTAssertFalse(store.canUndo, path)
        }
    }

    /// A drag onto a day that already has rows goes through the rule's other branch, a reorder
    /// that also gives the day: it moves the deadline too, in the one undo step.
    func testADragAmongADaysRowsMovesTheDeadlineInOneUndoStep() {
        let day = Fixtures.date(2026, 10, 5)
        let row = task("essay", due: Fixtures.date(2026, 9, 24), deadline: allDay(2026, 9, 30))
        let peer = task("peer", due: day)
        let store = store([row, peer])
        store.destination = .inbox
        store.move(row.id, toIndex: 0, in: .day(day))
        XCTAssertEqual(store.task(id: row.id)?.dueAt, day)
        XCTAssertEqual(store.task(id: row.id)?.deadline, allDay(2026, 10, 5))
        store.undo()
        XCTAssertEqual(store.task(id: row.id), row)
        XCTAssertFalse(store.canUndo)
    }

    /// By a drag and an inline edit too, a day on or before the deadline's leaves it, timed or
    /// not: days are compared by the calendar, so 5 PM on a 3 PM deadline's day is no later day.
    func testADragOrAnEditGivingADayOnOrBeforeTheDeadlineLeavesIt() {
        let threePM = timed(2026, 9, 30, 15)
        let paths: [(String, ResolvedDate, (TaskStore, UUID) -> Void)] = [
            ("drag before", allDay(2026, 9, 30), { store, id in
                store.destination = .inbox
                store.move(id, toIndex: 0, in: .day(Fixtures.date(2026, 9, 29)))
            }),
            ("drag onto its day", threePM, { store, id in
                store.destination = .inbox
                store.move(id, toIndex: 0, in: .day(Fixtures.date(2026, 9, 30)))
            }),
            ("edit before", allDay(2026, 9, 30), { store, id in store.editTitle(id, to: "essay sep 29") }),
            ("a later hour of its day", threePM, { store, id in
                store.reschedule(id, to: Fixtures.date(2026, 9, 30, 17), hasTime: true)
            }),
        ]
        for (path, deadline, give) in paths {
            let row = task("essay", due: Fixtures.date(2026, 9, 24), deadline: deadline)
            let store = store([row])
            give(store, row.id)
            XCTAssertNotEqual(store.task(id: row.id)?.dueAt, row.dueAt, "\(path) gave the day")
            XCTAssertEqual(store.task(id: row.id)?.deadline, deadline, path)
        }
    }

    /// A timed deadline keeps its time on the clock, not its hours since midnight, on the
    /// days the clocks change.
    func testADeadlineMovedOntoAClockChangeDayKeepsItsTimeOfDay() {
        let cases: [(ResolvedDate, Date, ResolvedDate)] = [
            (timed(2026, 10, 30, 15), Fixtures.date(2026, 11, 1), timed(2026, 11, 1, 15)),
            (timed(2027, 3, 10, 15), Fixtures.date(2027, 3, 14), timed(2027, 3, 14, 15)),
        ]
        for (deadline, day, moved) in cases {
            let row = task("essay", deadline: deadline)
            let store = store([row])
            store.reschedule(row.id, to: day, hasTime: false)
            XCTAssertEqual(store.task(id: row.id)?.deadline, moved)
        }
    }

    /// A timed deadline whose time would already be past moves as an all-day one, so it
    /// reads as due today rather than still missed. Its time is kept while that is ahead.
    func testADeadlineMovedPastItsTimeTodayBecomesAllDayAndIsNoLongerMissed() {
        let now = Fixtures.date(2026, 9, 22, 17)
        let clock = FixedClock(now: now, calendar: Fixtures.calendar)
        let today = Fixtures.date(2026, 9, 22)

        let threePM = task("essay", deadline: timed(2026, 9, 21, 15))
        let passed = store([threePM], clock: clock)
        passed.reschedule(threePM.id, to: today, hasTime: false)
        let moved = passed.task(id: threePM.id)?.deadline
        XCTAssertEqual(moved, allDay(2026, 9, 22))
        XCTAssertEqual(moved.map { DeadlineState(deadline: $0, now: now, calendar: Fixtures.calendar) }, .dueToday)
        passed.undo()
        XCTAssertEqual(passed.task(id: threePM.id), threePM, "one undo brings the timed deadline back")

        let sixPM = task("slides", deadline: timed(2026, 9, 21, 18))
        let ahead = store([sixPM], clock: clock)
        ahead.reschedule(sixPM.id, to: today, hasTime: false)
        XCTAssertEqual(ahead.task(id: sixPM.id)?.deadline, timed(2026, 9, 22, 18), "6 PM has not passed")
    }

    /// No Date means one thing everywhere: it takes away the day and the deadline, as one
    /// undo step, and a task with neither records nothing.
    func testNoDateTakesAwayTheDayAndTheDeadlineInOneUndoStep() {
        let both = task("essay", due: Fixtures.date(2026, 9, 24), deadline: allDay(2026, 9, 30))
        let deadlineOnly = task("report", deadline: allDay(2026, 9, 30))
        let dayOnly = task("laundry", due: Fixtures.date(2026, 9, 23))
        let undated = task("call mom")
        let store = store([both, deadlineOnly, dayOnly, undated])
        for row in [both, deadlineOnly, dayOnly] {
            store.clearDayAndDeadline(row.id)
            let cleared = store.task(id: row.id)
            XCTAssertNil(cleared?.dueAt, row.title)
            XCTAssertNil(cleared?.plannedFor, row.title)
            XCTAssertNil(cleared?.deadlineAt, row.title)
            XCTAssertEqual(cleared?.isUndated, true, row.title)
            XCTAssertEqual(undo.undoActionName, "Clear Date", row.title)
            store.undo()
            XCTAssertEqual(store.task(id: row.id), row, "one undo brings back what \(row.title) had")
        }
        XCTAssertFalse(undo.canUndo)
        store.clearDayAndDeadline(undated.id)
        XCTAssertFalse(undo.canUndo, "nothing to take away records nothing")
    }

    func testAnEditNamingADeadlineSetsItAndLeavesTheDayToDoIt() {
        let row = task("essay", due: Fixtures.date(2026, 9, 24))
        let store = store([row])
        store.editTitle(row.id, to: "history essay by fri 3pm")
        let edited = store.task(id: row.id)
        XCTAssertEqual(edited?.title, "history essay")
        XCTAssertEqual(edited?.deadline, timed(2026, 9, 25, 15))
        XCTAssertEqual(edited?.dueAt, Fixtures.date(2026, 9, 24))
        store.undo()
        XCTAssertEqual(store.task(id: row.id), row, "title and deadline come back in one undo step")
    }

    func testNamingTheDeadlineATaskAlreadyHasRecordsNoDeadlineChange() {
        let row = task("essay", deadline: allDay(2026, 9, 25))
        let store = store([row])
        store.editTitle(row.id, to: "essay by fri")
        XCTAssertEqual(store.task(id: row.id), row, "same title, same deadline: nothing to record")
        XCTAssertFalse(undo.canUndo)
        store.editTitle(row.id, to: "history essay by fri")
        XCTAssertEqual(store.task(id: row.id)?.title, "history essay")
        XCTAssertEqual(undo.undoActionName, "Edit Title")
    }

    func testACaptureNamingADeadlineHasNoDayToDoIt() {
        let store = store([])
        let added = store.add(store.parser.parse("essay by fri #school", now: store.now))
        XCTAssertEqual(added.title, "essay #school")
        XCTAssertEqual(added.deadline, allDay(2026, 9, 25))
        XCTAssertNil(added.dueAt)
        XCTAssertNil(added.plannedFor)
        XCTAssertNil(store.todayGroup(of: added), "three days out, it waits under its day")
    }

    func testSetDeadlineSendsOnlyTheDeadlineFields() async throws {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        try await store.startSync(SyncReplica(device: SyncDeviceID(rawValue: "mac-a")))
        let added = store.add(title: "essay")
        try await store.flush()
        let before = try database.loadOutbox().count

        store.setDeadline(added.id, to: timed(2026, 9, 25, 15))
        store.setDeadline(added.id, to: nil)
        try await store.flush()
        let fields = try database.loadOutbox().dropFirst(before).compactMap(\.taskOp).compactMap { op -> SyncField? in
            if case .set(let field, _) = op.action { return field }
            return nil
        }
        XCTAssertEqual(Set(fields), [.deadlineAt, .deadlineHasTime])
    }
}
