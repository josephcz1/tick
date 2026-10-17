import Foundation
import XCTest
@testable import TickCore

/// Today is a lens: which tasks the Today view shows, in what order, how its rows move,
/// what the badge counts, and what Upcoming and the sidebar show beside it.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles.
@MainActor
final class TodayLensTests: XCTestCase {
    private let today = Fixtures.date(2026, 9, 22)
    private let undo = UndoManager()

    private func store(_ tasks: [TickTask]) -> TaskStore {
        let store = Fixtures.store(tasks: tasks)
        undo.groupsByEvent = false
        store.undoManager = undo
        return store
    }

    private func task(
        _ title: String, due: Date? = nil, planned: Date? = nil, deadline: Date? = nil,
        completed: Date? = nil, sortKey: Double = 0, parent: UUID? = nil, created: Date = Fixtures.now
    ) -> TickTask {
        var task = Fixtures.task(title: title, dueAt: due, plannedFor: planned ?? due, completedAt: completed,
                                 sortKey: sortKey, createdAt: created)
        task.deadlineAt = deadline
        task.parentID = parent
        return task
    }

    private func titles(_ rows: [TickTask]) -> [String] { rows.map(\.title) }

    // MARK: - Membership

    func testTodayShowsOnlyWhatNeedsTheUserToday() {
        let parent = task("history essay", due: today)
        let store = store([
            task("planned today", due: today),
            task("carried from Saturday", due: today, planned: Fixtures.date(2026, 9, 19)),
            task("deadline in three days", deadline: Fixtures.date(2026, 9, 25)),
            task("deadline in four days", deadline: Fixtures.date(2026, 9, 26)),
            task("missed deadline", deadline: Fixtures.date(2026, 9, 18)),
            task("deadline today, planned next week", due: Fixtures.date(2026, 9, 29), deadline: today),
            task("undated"),
            task("undated #reading"),
            task("tomorrow", due: Fixtures.date(2026, 9, 23)),
            task("ticked off today", due: today, completed: Fixtures.date(2026, 9, 22, 9)),
            task("ticked off yesterday", due: Fixtures.date(2026, 9, 21), completed: Fixtures.date(2026, 9, 21, 9)),
            parent,
            task("draft, a step", due: today, parent: parent.id),
            task("orphan step, parent gone", due: today, parent: UUID()),
        ])

        XCTAssertEqual(Set(titles(store.todayRows())), [
            "planned today", "carried from Saturday", "deadline in three days", "missed deadline",
            "deadline today, planned next week", "ticked off today", "history essay", "orphan step, parent gone",
        ])
        XCTAssertEqual(titles(store.groupedTasks().first { $0.group == .section(.done) }?.tasks ?? []), ["ticked off yesterday"],
                       "an earlier day's ticked-off rows are Done, below Today")
    }

    func testAnUndatedTaskThatCarriesATagIsNeverInToday() {
        let store = store([task("read Dune #reading"), task("read Piranesi #reading", due: today)])
        XCTAssertEqual(titles(store.todayRows()), ["read Piranesi #reading"])
    }

    /// The lens reads the store's section date, not the wall clock, so a roll waiting on a
    /// drag leaves Today, and the badge, exactly as they were.
    func testTheLensFollowsTheSectionDateWhileARollWaits() {
        let store = store([task("tomorrow's", due: Fixtures.date(2026, 9, 23))])
        store.beginInteraction()
        store.clock = Fixtures.clock.advanced(by: 86_400)
        store.requestRollDayForward()
        XCTAssertTrue(store.todayRows().isEmpty)
        XCTAssertEqual(store.openTodayCount, 0)

        store.endInteraction()
        XCTAssertEqual(titles(store.todayRows()), ["tomorrow's"])
        XCTAssertEqual(store.openTodayCount, 1)
    }

    // MARK: - Order

    func testTodaysGroupsComeInTheirOrder() {
        let store = store([
            task("planned b", due: today, sortKey: 2),
            task("planned a", due: today, sortKey: 1),
            task("carried from Monday, key 9", due: today, planned: Fixtures.date(2026, 9, 21), sortKey: 9),
            task("carried from Friday, key 50", due: today, planned: Fixtures.date(2026, 9, 18, 15), sortKey: 50),
            task("carried from Friday, key 5", due: today, planned: Fixtures.date(2026, 9, 18, 9), sortKey: 5),
            task("deadline Thursday", deadline: Fixtures.date(2026, 9, 24)),
            task("deadline Wednesday, made later", deadline: Fixtures.date(2026, 9, 23), created: Fixtures.now.addingTimeInterval(60)),
            task("deadline Wednesday", deadline: Fixtures.date(2026, 9, 23)),
            task("ticked off second", due: today, completed: Fixtures.date(2026, 9, 22, 9), sortKey: 0),
            task("ticked off first", due: today, completed: Fixtures.date(2026, 9, 22, 8), sortKey: 100),
        ])
        XCTAssertEqual(titles(store.todayRows()), [
            "deadline Wednesday", "deadline Wednesday, made later", "deadline Thursday",
            "carried from Friday, key 5", "carried from Friday, key 50", "carried from Monday, key 9",
            "planned a", "planned b",
            "ticked off first", "ticked off second",
        ])
    }

    // MARK: - Moving rows

    private func dragStore() -> (TaskStore, deadline: TickTask, friday: [TickTask], monday: TickTask, planned: [TickTask]) {
        let deadline = task("deadline", deadline: Fixtures.date(2026, 9, 24))
        let friday = [
            task("friday 1", due: today, planned: Fixtures.date(2026, 9, 18), sortKey: 1),
            task("friday 2", due: today, planned: Fixtures.date(2026, 9, 18), sortKey: 2),
        ]
        let monday = task("monday", due: today, planned: Fixtures.date(2026, 9, 21), sortKey: 1)
        let planned = [task("today 1", due: today, sortKey: 1), task("today 2", due: today, sortKey: 2)]
        return (store([deadline] + friday + [monday] + planned), deadline, friday, monday, planned)
    }

    func testACarriedRowReordersOnlyAmongTheRowsCarriedFromItsDay() {
        let (store, _, friday, _, _) = dragStore()
        // Open rows: deadline, friday 1, friday 2, monday, today 1, today 2.
        store.move(friday[1].id, toIndex: 1, in: .section(.today))
        XCTAssertEqual(titles(store.todayRows()), ["deadline", "friday 2", "friday 1", "monday", "today 1", "today 2"])

        // Dropped among Monday's rows, Friday's row stays at the end of Friday's.
        store.move(friday[1].id, toIndex: 2, in: .section(.today))
        XCTAssertEqual(titles(store.todayRows()), ["deadline", "friday 1", "friday 2", "monday", "today 1", "today 2"])
        XCTAssertEqual(store.task(id: friday[1].id)?.plannedFor, Fixtures.date(2026, 9, 18), "a reorder never touches the dates")
    }

    func testACarriedRowDroppedAmongTodaysIsRescheduledToTodayAsOneUndoStep() throws {
        let (store, _, _, monday, _) = dragStore()
        // After taking Monday's row out: deadline, friday 1, friday 2, today 1, today 2.
        store.move(monday.id, toIndex: 4, in: .section(.today))

        let moved = try XCTUnwrap(store.task(id: monday.id))
        XCTAssertEqual(moved.plannedFor, today, "rescheduled to today, as T does")
        XCTAssertEqual(store.carriedDays(for: moved), 0, "which resets its carry")
        XCTAssertEqual(store.todayGroup(of: moved), .planned)
        XCTAssertEqual(titles(store.todayRows()), ["deadline", "friday 1", "friday 2", "today 1", "monday", "today 2"])

        store.undo()
        XCTAssertEqual(store.task(id: monday.id)?.plannedFor, Fixtures.date(2026, 9, 21))
        XCTAssertEqual(titles(store.todayRows()), ["deadline", "friday 1", "friday 2", "monday", "today 1", "today 2"])
    }

    func testARowPlannedForTodayNeverJoinsTheCarriedRows() {
        let (store, _, _, _, planned) = dragStore()
        store.move(planned[1].id, toIndex: 1, in: .section(.today))
        XCTAssertEqual(titles(store.todayRows()), ["deadline", "friday 1", "friday 2", "monday", "today 2", "today 1"],
                       "it lands at the top of its own group")
        XCTAssertEqual(store.task(id: planned[1].id)?.plannedFor, today)
    }

    func testADeadlineRowIsNeverMovedByHand() {
        let (store, deadline, _, _, _) = dragStore()
        let before = store.todayRows()
        store.move(deadline.id, toIndex: 4, in: .section(.today))
        store.moveWithinSection(deadline.id, by: 1)
        XCTAssertEqual(store.todayRows(), before)
    }

    func testCommandArrowsStepWithinTheirGroupAndOnlyTheLastCarriedDayStepsDownIntoToday() throws {
        let (store, _, friday, monday, planned) = dragStore()
        store.moveWithinSection(friday[0].id, by: 1)
        XCTAssertEqual(titles(store.todayRows()), ["deadline", "friday 2", "friday 1", "monday", "today 1", "today 2"])

        store.moveWithinSection(friday[0].id, by: 1)
        XCTAssertEqual(titles(store.todayRows()), ["deadline", "friday 2", "friday 1", "monday", "today 1", "today 2"],
                       "below Friday's rows are Monday's: a carried row never jumps over another day's")
        XCTAssertEqual(store.task(id: friday[0].id)?.plannedFor, Fixtures.date(2026, 9, 18))

        store.moveWithinSection(monday.id, by: 1)
        XCTAssertEqual(titles(store.todayRows()), ["deadline", "friday 2", "friday 1", "monday", "today 1", "today 2"],
                       "past the last carried day's rows it joins the top of today's")
        XCTAssertEqual(store.task(id: monday.id)?.plannedFor, today)
        XCTAssertEqual(store.todayGroup(of: try XCTUnwrap(store.task(id: monday.id))), .planned)

        store.moveWithinSection(monday.id, by: -1)
        XCTAssertEqual(store.todayGroup(of: try XCTUnwrap(store.task(id: monday.id))), .planned, "nothing steps up into the carried rows")
        store.moveWithinSection(friday[1].id, by: -1)
        XCTAssertEqual(store.task(id: friday[1].id)?.plannedFor, Fixtures.date(2026, 9, 18))
        store.moveWithinSection(planned[1].id, by: 1)
        XCTAssertEqual(store.task(id: planned[1].id)?.dueAt, today, "nothing below Today to step into")
    }

    // MARK: - Two Macs

    /// The roll carries rows on each Mac by itself, sending nothing, and the carried order
    /// comes from synced keys and days alone, so both Macs show the same order after it.
    func testCarriedRowsOrderIdenticallyOnBothMacsAfterARoll() async throws {
        let macs = try await TwoMacs.make()
        let monday = macs.a.store.add(title: "monday's", dueAt: Fixtures.date(2026, 9, 21))
        _ = macs.a.store.add(title: "today's", dueAt: today)
        let tomorrow = macs.a.store.add(title: "tomorrow's a", dueAt: Fixtures.date(2026, 9, 23))
        _ = macs.a.store.add(title: "tomorrow's b", dueAt: Fixtures.date(2026, 9, 23))
        macs.b.advance(by: 60)
        try await macs.sync()
        macs.b.store.move(tomorrow.id, toIndex: 1, in: .day(Fixtures.date(2026, 9, 23)))
        _ = monday
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            mac.advance(by: 2 * 86_400)
        }
        try await macs.sync()
        let orderA = macs.a.store.todayRows().map(\.title)
        XCTAssertEqual(orderA, macs.b.store.todayRows().map(\.title))
        XCTAssertEqual(orderA, ["monday's", "today's", "tomorrow's b", "tomorrow's a"])
    }

    // MARK: - The badge

    func testTheBadgeCountsTodaysOpenRowsWhateverTheFilter() {
        let parent = task("essay", due: today)
        let store = store([
            task("planned", due: today),
            task("carried", due: today, planned: Fixtures.date(2026, 9, 20)),
            task("due soon", deadline: Fixtures.date(2026, 9, 23)),
            task("ticked", due: today, completed: Fixtures.date(2026, 9, 22, 8)),
            task("tomorrow", due: Fixtures.date(2026, 9, 23)),
            parent,
            task("a step", due: today, parent: parent.id),
        ])
        XCTAssertEqual(store.openTodayCount, 4)
        XCTAssertEqual(store.openCountOnScreen, 4, "the footer counts the list on screen")
        store.filterText = "nothing matches this"
        XCTAssertEqual(store.openTodayCount, 4)
        XCTAssertEqual(store.openCountOnScreen, 0, "a search's footer counts its results")
        store.filterText = ""
        store.destination = .upcoming
        XCTAssertEqual(store.openCountOnScreen, 1, "tomorrow's")
    }

    // MARK: - Upcoming and the sidebar

    func testUpcomingLeavesOutWhatTodayShows() {
        let store = store([
            task("today", due: today),
            task("tomorrow", due: Fixtures.date(2026, 9, 23)),
            task("next week, deadline Thursday", due: Fixtures.date(2026, 9, 28), deadline: Fixtures.date(2026, 9, 24)),
            task("next month", due: Fixtures.date(2026, 10, 20)),
            task("someday"),
        ])
        store.destination = .upcoming
        XCTAssertEqual(store.groupedTasks().map(\.group),
                       [.day(Fixtures.date(2026, 9, 23)), .month(Fixtures.date(2026, 10, 1)), .section(.someday)])
        XCTAssertEqual(store.groupedTasks().flatMap(\.tasks).map(\.title), ["tomorrow", "next month", "someday"])
    }

    func testTheSidebarListsEveryTagAndEveryRecordAlphabeticallyWithOpenCounts() {
        let parent = task("essay #school", due: today)
        let store = store([
            task("math pset #school", due: today),
            parent,
            task("draft #school", parent: parent.id),
            task("done #school", due: today, completed: Fixtures.date(2026, 9, 22, 8)),
            task("rail pass #japan-trip"),
            task("old #archive", due: Fixtures.date(2026, 9, 1), completed: Fixtures.date(2026, 9, 1)),
        ])
        store.upsertPage(Page(tag: "zines", title: "Art zines", createdAt: Fixtures.now, updatedAt: Fixtures.now))
        store.upsertPage(Page(tag: "school", title: "Classes", createdAt: Fixtures.now, updatedAt: Fixtures.now))

        let pages = store.sidebarPages()
        XCTAssertEqual(pages.map(\.displayName), ["Archive", "Art zines", "Classes", "Japan trip"])
        XCTAssertEqual(pages.map(\.openCount), [0, 0, 2, 1], "open tasks, steps left out")
        XCTAssertEqual(pages.map(\.hasRecord), [false, true, true, false])
    }

    func testTheListOnScreenRoundTripsThroughItsStoredForm() {
        for destination in [Destination.today, .upcoming, .page("japan-trip")] {
            XCTAssertEqual(Destination(rawValue: destination.rawValue), destination)
        }
        XCTAssertNil(Destination(rawValue: "page:Not A Tag"))
        XCTAssertNil(Destination(rawValue: "day"))
    }
}
