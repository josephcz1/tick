import Foundation
import XCTest
@testable import TickCore

/// The Inbox's days and months: the tasks dated after today that Today does not show, a
/// group per day for a week and a group per month after that; the date a drop or a `Cmd`
/// arrow gives a row; and where a reschedule puts it.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles unless a test says otherwise.
@MainActor
final class InboxDaysTests: XCTestCase {
    private let undo = UndoManager()

    private func store(_ tasks: [TickTask], now: Date = Fixtures.now) -> TaskStore {
        let store = Fixtures.store(tasks: tasks, clock: FixedClock(now: now, calendar: Fixtures.calendar))
        undo.groupsByEvent = false
        store.undoManager = undo
        store.destination = .inbox
        return store
    }

    private func task(_ title: String, due: Date? = nil, deadline: Date? = nil, completed: Date? = nil,
                      sortKey: Double = 0, parent: UUID? = nil) -> TickTask {
        var task = Fixtures.task(title: title, dueAt: due, plannedFor: due, completedAt: completed, sortKey: sortKey)
        task.deadlineAt = deadline
        task.parentID = parent
        return task
    }

    /// The Inbox's days and months as they show: its Today and No date are
    /// ``InboxTests``'s.
    private func layout(_ store: TaskStore) -> [String] {
        store.groupedTasks().filter { store.isDayOrMonth($0.group) }
            .map { group, rows in "\(name(group)): \(rows.map(\.title).joined(separator: ", "))" }
    }

    private func name(_ group: ListGroup) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Fixtures.calendar
        formatter.timeZone = Fixtures.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        switch group {
        case .day(let day): return "day \(formatter.string(from: day))"
        case .month(let month): return "month \(formatter.string(from: month))"
        case .section(let section): return section.rawValue
        case .noDate: return "no date"
        case .page(let tag): return "page \(tag)"
        }
    }

    // MARK: - Groups

    func testADayForEachDayOfTheWeekThenAMonthForEachMonth() {
        let store = store([
            task("today", due: Fixtures.date(2026, 9, 22)),
            task("tomorrow", due: Fixtures.date(2026, 9, 23)),
            task("thursday", due: Fixtures.date(2026, 9, 25, 15)),
            task("thursday, ticked off today", due: Fixtures.date(2026, 9, 25), completed: Fixtures.date(2026, 9, 22, 8)),
            task("a week out", due: Fixtures.date(2026, 9, 29)),
            task("eight days out", due: Fixtures.date(2026, 9, 30)),
            task("october", due: Fixtures.date(2026, 10, 20)),
            task("new year", due: Fixtures.date(2027, 1, 5)),
            task("undated", sortKey: 1),
            task("undated #reading"),
            task("undated orphan step", sortKey: 2, parent: UUID()),
            task("dated orphan step", due: Fixtures.date(2026, 9, 23), sortKey: 2, parent: UUID()),
            task("ticked off yesterday", due: Fixtures.date(2026, 9, 25), completed: Fixtures.date(2026, 9, 21)),
        ])
        XCTAssertEqual(layout(store), [
            "day 2026-09-23: tomorrow, dated orphan step",
            "day 2026-09-25: thursday",
            "day 2026-09-29: a week out",
            "month 2026-09-01: eight days out",
            "month 2026-10-01: october",
            "month 2027-01-01: new year",
        ])
    }

    /// The days and months hold exactly the tasks with a day after today, or with no day
    /// and a deadline after today, that Today does not show: a deadline ahead is under its
    /// day, not in Today, while a task planned for today or carried, one with no date, and
    /// a missed deadline are not here, whatever deadline they have.
    func testTheDaysAndMonthsHoldExactlyTheTasksDatedAfterTodayThatTodayDoesNotShow() {
        var carried = task("carried", due: Fixtures.date(2026, 9, 22))
        carried.plannedFor = Fixtures.date(2026, 9, 19)
        let store = store([
            task("today", due: Fixtures.date(2026, 9, 22)),
            carried,
            task("today, deadline next month", due: Fixtures.date(2026, 9, 22), deadline: Fixtures.date(2026, 10, 5)),
            task("tomorrow", due: Fixtures.date(2026, 9, 23)),
            task("deadline thursday", deadline: Fixtures.date(2026, 9, 24)),
            task("next monday, deadline thursday", due: Fixtures.date(2026, 9, 28), deadline: Fixtures.date(2026, 9, 24)),
            task("deadline next month", deadline: Fixtures.date(2026, 10, 12)),
            task("missed deadline", deadline: Fixtures.date(2026, 9, 18)),
            task("undated"),
            task("undated #reading"),
            task("tomorrow, ticked off yesterday", due: Fixtures.date(2026, 9, 23), completed: Fixtures.date(2026, 9, 21)),
        ])
        XCTAssertEqual(layout(store), [
            "day 2026-09-23: tomorrow",
            "day 2026-09-24: deadline thursday",
            "day 2026-09-28: next monday, deadline thursday",
            "month 2026-10-01: deadline next month",
        ])
        XCTAssertTrue(Set(store.todayRows().map(\.title)).isDisjoint(with: ["deadline thursday", "next monday, deadline thursday"]),
                      "Today shows a deadline only on its day")
        for task in store.tasks {
            let underADay = store.inboxGroup(of: task).map(store.isDayOrMonth) ?? false
            let datedAfterToday = (task.dueAt ?? task.deadlineAt).map { $0 >= Fixtures.date(2026, 9, 23) } ?? false
            XCTAssertEqual(underADay, datedAfterToday && task.completedAt == nil && store.todayGroup(of: task) == nil, task.title)
        }
        XCTAssertEqual(store.openCountOnScreen, 10, "the Inbox counts every open task")
    }

    func testTheWeekAndTheMonthsCrossTheYearEnd() {
        let store = store([
            task("new year's eve", due: Fixtures.date(2026, 12, 31)),
            task("january 2nd", due: Fixtures.date(2027, 1, 2)),
            task("january 10th", due: Fixtures.date(2027, 1, 10)),
            task("february", due: Fixtures.date(2027, 2, 14)),
        ], now: Fixtures.date(2026, 12, 28, 9))
        XCTAssertEqual(layout(store), [
            "day 2026-12-31: new year's eve",
            "day 2027-01-02: january 2nd",
            "month 2027-01-01: january 10th",
            "month 2027-02-01: february",
        ])
    }

    func testTheWeeksDaysFollowTheCalendarAcrossBothDaylightSavingChanges() {
        // Spring forward on Sunday 8 March, fall back on Sunday 1 November.
        let spring = store([task("monday", due: Fixtures.date(2026, 3, 9, 10))], now: Fixtures.date(2026, 3, 7, 23, 30))
        XCTAssertEqual(spring.groupedTasks().map(\.group), [.day(Fixtures.date(2026, 3, 9))])
        let fall = store([task("monday", due: Fixtures.date(2026, 11, 2, 0, 30))], now: Fixtures.date(2026, 10, 31, 23))
        XCTAssertEqual(fall.groupedTasks().map(\.group), [.day(Fixtures.date(2026, 11, 2))])
    }

    func testAMonthOrdersItsRowsByDayThenByHandAndCollapsesPastFifteen() {
        let store = store([
            task("20th", due: Fixtures.date(2026, 10, 20), sortKey: 1),
            task("5th, key 9", due: Fixtures.date(2026, 10, 5), sortKey: 9),
            task("5th, key 2", due: Fixtures.date(2026, 10, 5, 18), sortKey: 2),
        ])
        XCTAssertEqual(layout(store), ["month 2026-10-01: 5th, key 2, 5th, key 9, 20th"])
        let october = ListGroup.month(Fixtures.date(2026, 10, 1))
        XCTAssertFalse(october.isCollapsible(rowCount: 15))
        XCTAssertTrue(october.isCollapsible(rowCount: 16), "a month folds past fifteen rows, as Later did")
        XCTAssertFalse(ListGroup.day(Fixtures.date(2026, 9, 23)).isCollapsible(rowCount: 100), "a day never folds")
        XCTAssertFalse(ListGroup.noDate.isCollapsible(rowCount: 100), "No date never folds")
    }

    /// Undated tasks are no day's: they are all under No date, and no day or month shows.
    func testUndatedTasksMakeNoDayOrMonth() {
        let store = store([task("read Dune #reading"), task("call the bank")])
        XCTAssertEqual(layout(store), [])
        XCTAssertEqual(store.groupedTasks().map(\.group), [.noDate])
        XCTAssertEqual(store.openCountOnScreen, 2)
    }

    // MARK: - Drop dates

    func testEachKindOfGroupDropsItsOwnDate() {
        let store = store([])
        XCTAssertEqual(store.dropDate(for: .day(Fixtures.date(2026, 9, 25))), Fixtures.date(2026, 9, 25))
        XCTAssertEqual(store.dropDate(for: .month(Fixtures.date(2026, 11, 1))), Fixtures.date(2026, 11, 1))
        XCTAssertEqual(store.dropDate(for: .month(Fixtures.date(2026, 9, 1))), Fixtures.date(2026, 9, 30),
                       "this month's group holds the days past the week, so a drop lands on the first of them")
        for group in [ListGroup.section(.today), .noDate, .page("school")] {
            XCTAssertNil(store.dropDate(for: group), "\(group) gives no date")
        }
    }

    func testADropUnderAnotherGroupTakesItsDateAllDayAsOneUndoStep() throws {
        let thursday = task("thursday", due: Fixtures.date(2026, 9, 25), sortKey: 1)
        let moved = task("timed in october", due: Fixtures.date(2026, 10, 20, 15), sortKey: 50)
        let store = store([thursday, moved])
        store.move(moved.id, toIndex: 0, in: .day(Fixtures.date(2026, 9, 25)))
        let after = try XCTUnwrap(store.task(id: moved.id))
        XCTAssertEqual(after.dueAt, Fixtures.date(2026, 9, 25))
        XCTAssertEqual(after.plannedFor, after.dueAt)
        XCTAssertFalse(after.dueHasTime, "a drop lands all-day")
        XCTAssertEqual(layout(store), ["day 2026-09-25: timed in october, thursday"])

        store.undo()
        XCTAssertEqual(store.task(id: moved.id), moved)

        store.move(moved.id, toIndex: 0, in: .month(Fixtures.date(2026, 11, 1)))
        XCTAssertEqual(store.task(id: moved.id)?.dueAt, Fixtures.date(2026, 11, 1))
    }

    /// A drop under a page the row is not in changes nothing and records nothing: the Inbox
    /// shows no page's group, and a page's drops reorder its own rows only.
    func testADropUnderAPageItIsNotInChangesNothing() throws {
        let moved = task("thursday", due: Fixtures.date(2026, 9, 25), sortKey: 1)
        let store = store([moved])
        let canUndo = undo.canUndo
        for group in [ListGroup.page("school")] {
            store.move(moved.id, toIndex: 0, in: group)
            XCTAssertEqual(store.task(id: moved.id), moved, "\(group)")
        }
        XCTAssertEqual(undo.canUndo, canUndo)
    }

    func testADropWithinItsOwnGroupOnlyReorders() {
        let first = task("first", due: Fixtures.date(2026, 9, 25), sortKey: 1)
        let second = task("second", due: Fixtures.date(2026, 9, 25, 15), sortKey: 2)
        let store = store([first, second])
        store.move(second.id, toIndex: 0, in: .day(Fixtures.date(2026, 9, 25)))
        XCTAssertEqual(layout(store), ["day 2026-09-25: second, first"])
        XCTAssertEqual(store.task(id: second.id)?.dueAt, Fixtures.date(2026, 9, 25, 15), "the date is untouched")
    }

    // MARK: - Command arrows

    func testCommandArrowsCrossGroupEdgesWithTheSameDates() {
        let tomorrow = task("tomorrow", due: Fixtures.date(2026, 9, 23))
        let weekOut = task("a week out", due: Fixtures.date(2026, 9, 29))
        let october = task("october", due: Fixtures.date(2026, 10, 9))
        let store = store([tomorrow, weekOut, october])

        store.moveWithinSection(tomorrow.id, by: -1)
        XCTAssertEqual(store.task(id: tomorrow.id)?.dueAt, Fixtures.date(2026, 9, 23), "nothing above tomorrow among the days")
        store.moveWithinSection(tomorrow.id, by: 1)
        XCTAssertEqual(store.task(id: tomorrow.id)?.dueAt, Fixtures.date(2026, 9, 24), "into the next day, empty or not")

        store.moveWithinSection(weekOut.id, by: 1)
        XCTAssertEqual(store.task(id: weekOut.id)?.dueAt, Fixtures.date(2026, 9, 30), "past the week into this month's days")
        store.moveWithinSection(weekOut.id, by: -1)
        XCTAssertEqual(store.task(id: weekOut.id)?.dueAt, Fixtures.date(2026, 9, 29), "and back to the week's last day")

        store.moveWithinSection(october.id, by: -1)
        XCTAssertEqual(store.task(id: october.id)?.dueAt, Fixtures.date(2026, 9, 30), "up from October into September's days")
        store.moveWithinSection(october.id, by: 1)
        XCTAssertEqual(store.task(id: october.id)?.dueAt, Fixtures.date(2026, 10, 1), "down a month at a time")
        store.moveWithinSection(october.id, by: 1)
        XCTAssertEqual(store.task(id: october.id)?.dueAt, Fixtures.date(2026, 11, 1), "and from the last month into the next")
    }

    func testCommandArrowsReorderWithinAGroupAndAMonthsDay() {
        let a = task("a", due: Fixtures.date(2026, 9, 25), sortKey: 1)
        let b = task("b", due: Fixtures.date(2026, 9, 25), sortKey: 2)
        let fifth = task("5th", due: Fixtures.date(2026, 10, 5), sortKey: 1)
        let twentieth = task("20th", due: Fixtures.date(2026, 10, 20), sortKey: 0)
        let store = store([a, b, fifth, twentieth])
        store.moveWithinSection(a.id, by: 1)
        XCTAssertEqual(store.groupedTasks().first?.tasks.map(\.title), ["b", "a"])
        store.moveWithinSection(fifth.id, by: 1)
        XCTAssertEqual(store.task(id: fifth.id)?.dueAt, Fixtures.date(2026, 10, 5), "a month's rows step only among their own day's")
    }

    // MARK: - Where a reschedule puts a row

    func testARescheduleIntoADayPutsTheRowBelowThatDaysRows() throws {
        let thursday = [task("thursday 1", due: Fixtures.date(2026, 9, 25), sortKey: 10),
                        task("thursday 2", due: Fixtures.date(2026, 9, 25), sortKey: 20)]
        let moved = task("moved", due: Fixtures.date(2026, 9, 23), sortKey: -500)
        let store = store(thursday + [moved])
        store.reschedule(moved.id, to: Fixtures.date(2026, 9, 25), hasTime: false)
        XCTAssertEqual(store.task(id: moved.id)?.sortKey, 20 + SortKey.gap)
        XCTAssertEqual(layout(store), ["day 2026-09-25: thursday 1, thursday 2, moved"])

        store.undo()
        XCTAssertEqual(store.task(id: moved.id)?.sortKey, -500, "one undo puts the key back with the date")

        store.reschedule(thursday[0].id, to: Fixtures.date(2026, 9, 25, 9), hasTime: true)
        XCTAssertEqual(store.task(id: thursday[0].id)?.sortKey, 10, "a day it is already planned for keeps its key")
        store.clearDayAndDeadline(moved.id)
        XCTAssertEqual(store.task(id: moved.id)?.sortKey, -500, "losing its day keeps its key")
    }

    func testTodayOnACarriedRowPutsItBelowTodaysRows() throws {
        var carried = task("carried", due: Fixtures.date(2026, 9, 22), sortKey: 900)
        carried.plannedFor = Fixtures.date(2026, 9, 19)
        let planned = task("planned", due: Fixtures.date(2026, 9, 22), sortKey: 5)
        let store = store([carried, planned])
        store.reschedule(carried.id, to: Fixtures.date(2026, 9, 22), hasTime: false)
        XCTAssertEqual(store.task(id: carried.id)?.sortKey, 5 + SortKey.gap)
        store.destination = .today
        XCTAssertEqual(store.todayRows().map(\.title), ["planned", "carried"])
    }

    /// The key is worked out on the Mac that made the change and sent with the dates, so
    /// the other Mac stores the same key whatever rows it has.
    func testARescheduleSendsItsKeySoBothMacsStoreTheSame() async throws {
        let macs = try await TwoMacs.make()
        let thursday = macs.a.store.add(title: "thursday", dueAt: Fixtures.date(2026, 9, 25))
        let moved = macs.a.store.add(title: "moved", dueAt: Fixtures.date(2026, 9, 23))
        try await macs.sync()

        macs.a.store.reschedule(moved.id, to: Fixtures.date(2026, 9, 25), hasTime: false)
        let sent = macs.a.replica.state[moved.id]?.fields[.sortKey]?.value
        XCTAssertEqual(sent, .number((macs.a.store.task(id: thursday.id)?.sortKey ?? 0) + SortKey.gap))
        try await macs.sync()
        XCTAssertEqual(macs.b.store.task(id: moved.id)?.sortKey, macs.a.store.task(id: moved.id)?.sortKey)
        macs.a.store.destination = .inbox
        macs.b.store.destination = .inbox
        XCTAssertEqual(macs.a.store.groupedTasks().map { $0.tasks.map(\.id) }, macs.b.store.groupedTasks().map { $0.tasks.map(\.id) })
    }
}
