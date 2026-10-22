import Foundation
import XCTest
@testable import TickCore

/// Today is a lens: which tasks the Today view shows, in what order, how its rows move,
/// what the badge counts, and what the sidebar shows beside it.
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
            "planned today", "carried from Saturday", "missed deadline",
            "deadline today, planned next week", "history essay", "orphan step, parent gone",
        ], "nothing ticked off, today or earlier, and no deadline days ahead")
        XCTAssertEqual(store.groupedTasks().map(\.group), [.section(.today)], "and no group below Today")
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
            task("deadline today", deadline: Fixtures.date(2026, 9, 22)),
            task("missed Sunday, made later", deadline: Fixtures.date(2026, 9, 20), created: Fixtures.now.addingTimeInterval(60)),
            task("missed Sunday", deadline: Fixtures.date(2026, 9, 20)),
            task("ticked off second", due: today, completed: Fixtures.date(2026, 9, 22, 9), sortKey: 0),
            task("ticked off first", due: today, completed: Fixtures.date(2026, 9, 22, 8), sortKey: 100),
        ])
        XCTAssertEqual(titles(store.todayRows()), [
            "missed Sunday", "missed Sunday, made later", "deadline today",
            "carried from Friday, key 5", "carried from Friday, key 50", "carried from Monday, key 9",
            "planned a", "planned b",
        ], "and nothing ticked off")
    }

    // MARK: - Moving rows

    private func dragStore() -> (TaskStore, deadline: TickTask, friday: [TickTask], monday: TickTask, planned: [TickTask]) {
        let deadline = task("deadline", deadline: Fixtures.date(2026, 9, 22))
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

    // MARK: - The list on screen, kept

    /// The list on screen is kept between reads (``TaskStore/shownCache``) and read afresh
    /// whenever anything it is drawn from changes: a task's date, a tag, the list, the
    /// search and the day. Each change alone, after a read that keeps the list, is checked
    /// against the rows worked out from scratch.
    func testTheListOnScreenIsReadAfreshWheneverWhatItIsDrawnFromChanges() {
        let essay = task("essay #school", due: Fixtures.date(2026, 9, 25))
        let dentist = task("dentist", due: Fixtures.date(2026, 9, 24))
        let store = store([essay, dentist, task("read dune #reading")])
        store.destination = .inbox
        func shown() -> [String] {
            store.groupedEntries().flatMap { group in group.entries.map { "\(group.group.id): \($0.task.title)" } }
        }
        func fresh() -> [String] {
            store.groupedTasks().flatMap { group in group.tasks.map { "\(group.group.id): \($0.title)" } }
        }
        func check(_ change: String, file: StaticString = #filePath, line: UInt = #line, _ body: () -> Void) {
            let before = shown()
            XCTAssertEqual(shown(), before, "kept between reads", file: file, line: line)
            body()
            XCTAssertEqual(shown(), fresh(), change, file: file, line: line)
            XCTAssertNotEqual(shown(), before, "\(change) changed what is shown", file: file, line: line)
        }
        check("a task's date") { store.reschedule(essay.id, to: Fixtures.date(2026, 10, 30), hasTime: false) }
        check("a tag") { store.editTitle(essay.id, to: "essay #history", reparse: false) }
        check("the list") { store.destination = .page("history") }
        store.destination = .inbox
        check("a search") { store.filterText = "dune" }
        store.filterText = ""
        // Nothing is due before the 24th, so the roll carries nothing: only the day changes.
        check("a new day") {
            store.clock = FixedClock(now: Fixtures.date(2026, 9, 24, 9), calendar: Fixtures.calendar)
            store.rollDayForwardIfNeeded()
        }
        XCTAssertEqual(store.task(id: dentist.id)?.dueAt, dentist.dueAt, "the roll changed no task")
    }

    // MARK: - The badge

    func testTheBadgeCountsTodaysOpenRowsWhateverTheFilter() {
        let parent = task("essay", due: today)
        let store = store([
            task("planned", due: today),
            task("carried", due: today, planned: Fixtures.date(2026, 9, 20)),
            task("deadline tomorrow", deadline: Fixtures.date(2026, 9, 23)),
            task("ticked", due: today, completed: Fixtures.date(2026, 9, 22, 8)),
            task("tomorrow", due: Fixtures.date(2026, 9, 23)),
            parent,
            task("a step", due: today, parent: parent.id),
        ])
        XCTAssertEqual(store.openTodayCount, 3, "a deadline tomorrow is not Today's yet")
        XCTAssertEqual(store.openCountOnScreen, 3, "the footer counts the list on screen")
        store.filterText = "nothing matches this"
        XCTAssertEqual(store.openTodayCount, 3)
        XCTAssertEqual(store.openCountOnScreen, 0, "a search's footer counts its results")
        store.filterText = ""
        store.destination = .inbox
        XCTAssertEqual(store.openCountOnScreen, 5, "the Inbox counts every open task")
    }

    // MARK: - The sidebar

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
}
