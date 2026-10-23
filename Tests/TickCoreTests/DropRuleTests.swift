import Foundation
import XCTest
@testable import TickCore

/// Where a dropped row lands: ``TaskStore/dropRule(for:into:)`` is the one rule a drop
/// performs and a drag shows, so for every row, every group and every place, a move lands
/// exactly where the rule says it will, and changes nothing where the rule says nowhere.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles.
@MainActor
final class DropRuleTests: XCTestCase {
    private let today = Fixtures.date(2026, 9, 22)
    private let undo = UndoManager()

    private func task(
        _ title: String, due: Date? = nil, planned: Date? = nil, deadline: Date? = nil,
        completed: Date? = nil, sortKey: Double = 0
    ) -> TickTask {
        var task = Fixtures.task(title: title, dueAt: due, plannedFor: planned ?? due, completedAt: completed, sortKey: sortKey)
        task.deadlineAt = deadline
        return task
    }

    private func store(_ tasks: [TickTask], showing destination: Destination) -> TaskStore {
        let store = Fixtures.store(tasks: tasks)
        undo.groupsByEvent = false
        undo.removeAllActions()
        store.undoManager = undo
        store.destination = destination
        return store
    }

    /// Today: two deadlines, two rows carried from Friday, one from Monday, three planned for
    /// today, and two ticked off, today and yesterday, which no list shows.
    private var todayRows: [TickTask] {
        let friday = Fixtures.date(2026, 9, 18)
        let monday = Fixtures.date(2026, 9, 21)
        return [
            task("deadline today", deadline: Fixtures.date(2026, 9, 22)),
            task("deadline missed", deadline: Fixtures.date(2026, 9, 20)),
            task("friday 1", due: today, planned: friday, sortKey: 1),
            task("friday 2", due: today, planned: friday, sortKey: 2),
            task("monday", due: today, planned: monday, sortKey: 1),
            task("today 1", due: today, sortKey: 1),
            task("today 2", due: today, sortKey: 2),
            task("today 3", due: today, sortKey: 3),
            task("ticked off today", due: today, completed: Fixtures.date(2026, 9, 22, 9)),
            task("ticked off yesterday", due: Fixtures.date(2026, 9, 21), completed: Fixtures.date(2026, 9, 21, 9)),
        ]
    }

    /// The Inbox's days and months: two days, the rest of September, and October with two rows due its first
    /// and one later, and November with one row not on its first.
    private var dayRows: [TickTask] {
        [
            task("tomorrow 1", due: Fixtures.date(2026, 9, 23), sortKey: 1),
            task("tomorrow 2", due: Fixtures.date(2026, 9, 23), sortKey: 2),
            task("friday", due: Fixtures.date(2026, 9, 25), sortKey: 1),
            task("september 30", due: Fixtures.date(2026, 9, 30), sortKey: 1),
            task("october 1a", due: Fixtures.date(2026, 10, 1), sortKey: 1),
            task("october 1b", due: Fixtures.date(2026, 10, 1), sortKey: 2),
            task("october 15", due: Fixtures.date(2026, 10, 15), sortKey: 1),
            task("november 3", due: Fixtures.date(2026, 11, 3), sortKey: 1),
            task("ticked off tomorrow's", due: Fixtures.date(2026, 9, 23), completed: Fixtures.date(2026, 9, 22, 9)),
        ]
    }

    /// The Inbox's No date: three rows by hand, a tagged one among them, and one ticked
    /// off.
    private var noDateRows: [TickTask] {
        [task("inbox 1", sortKey: 1), task("inbox 2 #reading", sortKey: 2), task("inbox 3", sortKey: 3),
         task("inbox done", completed: Fixtures.date(2026, 9, 22, 9))]
    }

    private var pageRows: [TickTask] {
        [task("essay #school", sortKey: 1), task("pset #school", due: today, sortKey: 2),
         task("lab #school", due: Fixtures.date(2026, 9, 25), sortKey: 3), task("read #school", sortKey: 4)]
    }

    // MARK: - One rule

    /// Every open row of every list, dropped at every place of every group the list shows,
    /// before its first and far past its last: it lands where the rule says, the place
    /// counted among the group's rows with it taken out, or nothing changes at all.
    func testEveryDropLandsWhereTheRuleSays() throws {
        // The Inbox holds every kind at once: Today's, the days and months, and No date.
        let lists: [(Destination, [TickTask])] = [(.today, todayRows), (.inbox, todayRows + dayRows + noDateRows),
                                                   (.page("school"), pageRows)]
        var landed = 0
        var refused = 0
        for (destination, tasks) in lists {
            let shown = store(tasks, showing: destination).groupedTasks()
            let groups = shown.map(\.group)
            for dragged in shown.flatMap(\.tasks) {
                let whole = store(tasks, showing: destination).dropRule(for: dragged.id, into: groups)
                for group in groups {
                    let count = shown.first { $0.group == group }?.tasks.count ?? 0
                    for index in [-1] + Array(0...count + 1) + [Int.max] {
                        let store = store(tasks, showing: destination)
                        let rule = store.dropRule(for: dragged.id, into: [group])
                        let landing = rule.landing(at: index, in: group)
                        XCTAssertEqual(whole.landing(at: index, in: group), landing,
                                       "\(dragged.title) at \(index) in \(group): one rule whatever else is asked")
                        let before = store.tasks
                        store.move(dragged.id, toIndex: index, in: group)
                        guard let landing else {
                            XCTAssertEqual(store.tasks, before, "\(dragged.title) at \(index) in \(group) lands nowhere")
                            refused += 1
                            continue
                        }
                        let rows = try XCTUnwrap(store.groupedTasks().first { $0.group == landing.group }?.tasks,
                                                 "\(dragged.title) at \(index) in \(group): \(landing.group) is shown")
                        XCTAssertEqual(rows.firstIndex { $0.id == dragged.id }, landing.index,
                                       "\(dragged.title) at \(index) in \(group) lands at \(landing.index) of \(landing.group)")
                        landed += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(landed, 200, "the sweep moved rows")
        XCTAssertGreaterThan(refused, 30, "and refused some")
    }

    // MARK: - Today

    private func places(of title: String, in tasks: [TickTask], showing destination: Destination = .today,
                        group: ListGroup = .section(.today)) throws -> [Int: Int?] {
        let store = store(tasks, showing: destination)
        let dragged = try XCTUnwrap(store.tasks.first { $0.title == title })
        let rule = store.dropRule(for: dragged.id, into: [group])
        let count = store.groupedTasks().first { $0.group == group }?.tasks.count ?? 0
        return Dictionary(uniqueKeysWithValues: (0..<count).map { index in (index, rule.landing(at: index, in: group)?.index) })
    }

    /// Open, with `today 2` taken out: 0 and 1 the deadlines, 2 and 3 Friday's, 4 Monday's,
    /// then today's from 5. Above them all it lands at the top of today's.
    func testARowPlannedForTodayLandsOnlyAmongTodaysRows() throws {
        let landing = try places(of: "today 2", in: todayRows)
        for index in 0...5 { XCTAssertEqual(landing[index], 5, "a drop at \(index) lands at the top of today's") }
        XCTAssertEqual(landing[6], 6)
        XCTAssertEqual(landing[7], 7, "below the last of today's")
    }

    /// Friday's second row, taken out: Friday's first at 2, Monday's at 3, today's from 4.
    /// Among the deadlines it lands at the top of Friday's; past Friday's it joins today's.
    func testACarriedRowLandsAmongItsOwnDaysRowsOrJoinsTodays() throws {
        let landing = try places(of: "friday 2", in: todayRows)
        XCTAssertEqual(landing[0], 2)
        XCTAssertEqual(landing[1], 2)
        XCTAssertEqual(landing[2], 2)
        XCTAssertEqual(landing[3], 3, "below Friday's first, before Monday's: the end of Friday's")
        XCTAssertEqual(landing[4], 4, "past the carried rows it joins today's, at their top")
        XCTAssertEqual(landing[5], 5)
    }

    /// Monday's row is alone on its day: there is nothing among the carried rows to order it
    /// against, so a drop there does nothing, while today's still take it.
    func testACarriedRowAloneOnItsDayLandsNowhereAmongTheCarriedRows() throws {
        let landing = try places(of: "monday", in: todayRows)
        for index in 0...3 { XCTAssertEqual(landing[index], .some(nil), "a drop at \(index) does nothing") }
        XCTAssertEqual(landing[4], 4)
        XCTAssertEqual(landing[6], 6)
    }

    /// Dropped among today's, a carried row is rescheduled to today, so its carry badge goes:
    /// its carry count is back to zero. The reschedule and the move are one undo step, which
    /// puts back its day, its badge and its place among Friday's.
    func testACarriedRowDroppedAmongTodaysLosesItsCarryBadgeInOneUndoStep() throws {
        let store = store(todayRows, showing: .today)
        let carried = try XCTUnwrap(store.tasks.first { $0.title == "friday 2" })
        XCTAssertEqual(store.carriedDays(for: carried), 4, "carried from Friday")
        let before = store.tasks

        // Taken out: Friday's first at 2, Monday's at 3, today's from 4, so 5 is under today 1.
        store.move(carried.id, toIndex: 5, in: .section(.today))
        let dropped = try XCTUnwrap(store.task(id: carried.id))
        XCTAssertEqual(store.carriedDays(for: dropped), 0, "no carry badge")
        XCTAssertEqual(dropped.plannedFor, today)
        XCTAssertEqual(store.todayGroup(of: dropped), .planned)
        XCTAssertEqual(store.groupedTasks().first { $0.group == .section(.today) }?.tasks.firstIndex { $0.id == carried.id }, 5)
        XCTAssertEqual(undo.undoActionName, "Move Task")

        store.undo()
        XCTAssertEqual(store.tasks, before, "one undo puts it back carried from Friday, among Friday's")
        XCTAssertEqual(store.task(id: carried.id).map(store.carriedDays(for:)), 4)
        XCTAssertFalse(undo.canUndo, "the reschedule and the move were one step")
    }

    func testDeadlinesAndTickedOffRowsHaveNoPlaceAtAll() throws {
        for title in ["deadline today", "ticked off today", "ticked off yesterday"] {
            let landing = try places(of: title, in: todayRows)
            XCTAssertTrue(landing.values.allSatisfy { $0 == nil }, "\(title) is never dropped: \(landing)")
        }
    }

    // MARK: - The Inbox's days and months

    /// October orders by day first. From tomorrow, a drop anywhere in October takes the
    /// first of the month and lands among the rows due that day; into November, whose rows
    /// fall later, it lands where the first of November sorts, its top.
    func testADropIntoAMonthLandsAmongTheRowsDueItsFirst() throws {
        let tasks = dayRows
        let store = store(tasks, showing: .inbox)
        let dragged = try XCTUnwrap(store.tasks.first { $0.title == "tomorrow 1" })
        let october = ListGroup.month(Fixtures.date(2026, 10, 1))
        let november = ListGroup.month(Fixtures.date(2026, 11, 1))
        let rule = store.dropRule(for: dragged.id, into: [october, november])
        XCTAssertEqual((0...3).map { rule.landing(at: $0, in: october)?.index }, [0, 1, 2, 2],
                       "never after October 15")
        XCTAssertEqual((0...1).map { rule.landing(at: $0, in: november)?.index }, [0, 0])
    }

    /// Within its own month a row stays among the rows due its day, and alone on its day a
    /// drop does nothing.
    func testADropWithinItsOwnMonthStaysOnItsDay() throws {
        let october = ListGroup.month(Fixtures.date(2026, 10, 1))
        let alone = try places(of: "october 15", in: dayRows, showing: .inbox, group: october)
        XCTAssertTrue(alone.values.allSatisfy { $0 == nil }, "alone on its day: \(alone)")
        let first = try places(of: "october 1a", in: dayRows, showing: .inbox, group: october)
        XCTAssertEqual(first[0], 0)
        XCTAssertEqual(first[1], 1)
        XCTAssertEqual(first[2], 1, "not past the rows due its day")
    }

    // MARK: - No date and a page

    func testNoDateAndAPageTakeEveryPlaceAmongTheirOpenRows() throws {
        let inbox = try places(of: "inbox 3", in: noDateRows, showing: .inbox, group: .noDate)
        XCTAssertEqual(inbox[0], 0)
        XCTAssertEqual(inbox[2], 2)
        XCTAssertEqual(inbox.count, 3, "the ticked-off row is no place")
        let page = try places(of: "essay #school", in: pageRows, showing: .page("school"), group: .page("school"))
        XCTAssertEqual((0...3).map { page[$0] }, [0, 1, 2, 3])
    }
}
