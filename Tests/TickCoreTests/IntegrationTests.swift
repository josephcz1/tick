import Foundation
import XCTest
@testable import TickCore

/// The seam between the three core slices: the parser feeding the store, the store
/// grouping through `Sectioning`, and the day boundary rewriting rows underneath both.
///
/// Every slice is unit-tested on its own elsewhere. These tests only exercise the
/// joins, which is exactly where nobody could test before the merge.
@MainActor
final class IntegrationTests: XCTestCase {
    /// A database path in a fresh temporary directory, removed when the test ends.
    private func temporaryDatabaseURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tick-integration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("tasks.sqlite", isDirectory: false)
    }

    // MARK: - Capture bar: parser into store into section

    func testTheSpecsCaptureTableLandsInTheRightSectionWithTheRightTitle() throws {
        struct Row {
            let input: String
            let title: String
            let dueAt: Date?
            let hasTime: Bool
            let section: Section
        }

        let rows: [Row] = [
            Row(
                input: "ship the deck by friday 3pm",
                title: "ship the deck",
                dueAt: Fixtures.date(2026, 9, 25, 15, 0),
                hasTime: true,
                section: .next7
            ),
            Row(
                input: "call mom tomorrow at 6",
                title: "call mom",
                dueAt: Fixtures.date(2026, 9, 23, 18, 0),
                hasTime: true,
                section: .tomorrow
            ),
            Row(
                input: "taxes oct 15",
                title: "taxes",
                dueAt: Fixtures.date(2026, 10, 15),
                hasTime: false,
                section: .later
            ),
            Row(
                input: "standup in 2 days",
                title: "standup",
                dueAt: Fixtures.date(2026, 9, 24),
                hasTime: false,
                section: .next7
            ),
            Row(
                input: "water the plants tonight",
                title: "water the plants",
                dueAt: Fixtures.date(2026, 9, 22, 20, 0),
                hasTime: true,
                section: .today
            ),
            Row(
                input: "renew passport next thu",
                title: "renew passport",
                dueAt: Fixtures.date(2026, 10, 1),
                hasTime: false,
                section: .later
            ),
            Row(
                input: "dentist on 23/9",
                title: "dentist",
                dueAt: Fixtures.date(2026, 9, 23),
                hasTime: false,
                section: .tomorrow
            ),
            Row(
                input: "review at noon",
                title: "review",
                dueAt: Fixtures.date(2026, 9, 22, 12, 0),
                hasTime: true,
                section: .today
            ),
            Row(input: "read chapter 5", title: "read chapter 5", dueAt: nil, hasTime: false, section: .someday),
            Row(input: "buy 2 tickets", title: "buy 2 tickets", dueAt: nil, hasTime: false, section: .someday),
            Row(input: "section 3 review", title: "section 3 review", dueAt: nil, hasTime: false, section: .someday),
            Row(input: "pay invoice 5", title: "pay invoice 5", dueAt: nil, hasTime: false, section: .someday),
        ]

        for row in rows {
            let store = Fixtures.store()
            let added = store.add(store.parser.parse(row.input, now: store.now))

            XCTAssertEqual(added.title, row.title, "title for \(row.input)")
            XCTAssertEqual(added.dueAt, row.dueAt, "due date for \(row.input)")
            XCTAssertEqual(added.dueHasTime, row.hasTime, "time flag for \(row.input)")
            XCTAssertEqual(
                added.plannedFor,
                row.dueAt,
                "a new task starts at zero carried days, so plannedFor is its dueAt"
            )
            XCTAssertEqual(store.carriedDays(for: added), 0, "carry counter for \(row.input)")
            XCTAssertEqual(store.section(of: added), row.section, "section for \(row.input)")
            XCTAssertEqual(store.tasks(in: row.section).map(\.id), [added.id])
        }
    }

    func testOptionReturnAddsTheLineVerbatimWithNoDate() {
        let store = Fixtures.store()
        let added = store.add(DueDateParse.verbatim("ship the deck by friday 3pm"))

        XCTAssertEqual(added.title, "ship the deck by friday 3pm")
        XCTAssertNil(added.dueAt)
        XCTAssertEqual(store.section(of: added), .someday)
    }

    func testANewTaskIsPlacedChronologicallyAmongItsPeers() {
        let store = Fixtures.store()

        let evening = store.add(store.parser.parse("water the plants tonight", now: store.now))
        let allDay = store.add(store.parser.parse("sweep today", now: store.now))
        let noon = store.add(store.parser.parse("review at noon", now: store.now))

        XCTAssertEqual(
            store.tasks(in: .today).map(\.id),
            [allDay.id, noon.id, evening.id],
            "all-day sorts above timed on the same day, then by time"
        )
    }

    func testTheFilterRunsAcrossSectionsWithoutMovingAnything() {
        let store = Fixtures.store()
        let deck = store.add(store.parser.parse("ship the deck friday 3pm", now: store.now))
        store.add(store.parser.parse("water the plants tonight", now: store.now))
        store.add(store.parser.parse("call mom tomorrow", now: store.now))
        store.destination = .upcoming

        store.filterText = "deck"
        XCTAssertEqual(store.orderedTaskIDs(), [deck.id])
        XCTAssertTrue(store.tasks(in: .today).isEmpty)
        XCTAssertEqual(store.visibleSections(), [.today, .next7])
    }

    func testTodayIsShownEvenWhenEmptyAndEmptySectionsAreOmitted() {
        let store = Fixtures.store()
        XCTAssertEqual(store.visibleSections(), [.today])

        store.add(store.parser.parse("taxes oct 15", now: store.now))
        XCTAssertEqual(store.visibleSections(), [.today, .later])
    }

    // MARK: - Dragging across a section edge

    func testDroppingUnderADifferentHeaderAppliesThatSectionsDateAsOneUndoEntry() throws {
        let store = Fixtures.store()
        let manager = UndoManager()
        manager.groupsByEvent = false
        store.undoManager = manager
        let task = store.add(store.parser.parse("water the plants tonight", now: store.now))

        store.move(task.id, toIndex: 0, in: .day(Fixtures.date(2026, 9, 23)))

        let moved = store.task(id: task.id)
        XCTAssertEqual(moved?.dueAt, Fixtures.date(2026, 9, 23))
        XCTAssertEqual(moved?.dueHasTime, false, "a header drop always lands all-day")
        XCTAssertEqual(moved?.plannedFor, Fixtures.date(2026, 9, 23), "a drop is a fresh decision")
        XCTAssertEqual(store.section(of: try XCTUnwrap(moved)), .tomorrow)

        store.undo()
        let back = store.task(id: task.id)
        XCTAssertEqual(back?.dueAt, task.dueAt)
        XCTAssertEqual(back?.dueHasTime, true)
        XCTAssertEqual(back?.plannedFor, task.plannedFor)
        XCTAssertEqual(back?.sortKey, task.sortKey, "one Cmd-Z reverses the re-date and the reorder together")
    }

    func testDroppingWithinASectionIsAPureReorderAndNeverTouchesTheDate() {
        let store = Fixtures.store()
        let first = store.add(store.parser.parse("review at noon", now: store.now))
        let second = store.add(store.parser.parse("water the plants tonight", now: store.now))
        XCTAssertEqual(store.tasks(in: .today).map(\.id), [first.id, second.id])

        store.move(second.id, toIndex: 0, in: .section(.today))

        XCTAssertEqual(store.tasks(in: .today).map(\.id), [second.id, first.id])
        XCTAssertEqual(store.task(id: second.id)?.dueAt, second.dueAt)
        XCTAssertEqual(store.task(id: second.id)?.plannedFor, second.plannedFor)
        XCTAssertEqual(store.task(id: second.id)?.dueHasTime, true)
    }

    func testDoneIsNotADropTarget() {
        let store = Fixtures.store()
        let task = store.add(store.parser.parse("review at noon", now: store.now))

        store.move(task.id, toIndex: 0, in: .section(.done))

        XCTAssertEqual(store.task(id: task.id), task, "a drop on Done changes nothing at all")
    }

    // MARK: - Inline editing re-runs the parser

    func testCommittingAnInlineEditReparsesAndOneUndoPutsTitleAndDateBack() throws {
        let store = Fixtures.store()
        let manager = UndoManager()
        manager.groupsByEvent = false
        store.undoManager = manager
        let task = store.add(title: "ship the deck")
        XCTAssertEqual(store.section(of: task), .someday)

        store.editTitle(task.id, to: "ship the deck by friday 3pm")

        let edited = store.task(id: task.id)
        XCTAssertEqual(edited?.title, "ship the deck")
        XCTAssertEqual(edited?.dueAt, Fixtures.date(2026, 9, 25, 15, 0))
        XCTAssertEqual(edited?.dueHasTime, true)
        XCTAssertEqual(edited?.plannedFor, Fixtures.date(2026, 9, 25, 15, 0))
        XCTAssertEqual(store.section(of: try XCTUnwrap(edited)), .next7)

        store.undo()
        XCTAssertEqual(store.task(id: task.id), task)
    }

    func testAnEditThatIsOnlyADatePhraseKeepsTheTitleItHad() {
        let store = Fixtures.store()
        let task = store.add(title: "ship the deck")

        store.editTitle(task.id, to: "friday")

        XCTAssertEqual(
            store.task(id: task.id)?.title,
            "friday",
            "a phrase that would empty the title is the title, per the parser's frozen contract"
        )
    }

    func testEditingWithReparseOffLeavesTheDateAlone() {
        let store = Fixtures.store()
        let task = store.add(store.parser.parse("review at noon", now: store.now))

        store.editTitle(task.id, to: "review the numbers tomorrow", reparse: false)

        XCTAssertEqual(store.task(id: task.id)?.title, "review the numbers tomorrow")
        XCTAssertEqual(store.task(id: task.id)?.dueAt, task.dueAt)
    }

    // MARK: - Red past-time treatment

    func testOnlyATimedOpenRowWhoseHourHasPassedTodayGoesRed() throws {
        let store = Fixtures.store()
        let past = store.add(title: "stand up", dueAt: Fixtures.date(2026, 9, 22, 9, 0), hasTime: true)
        let later = store.add(title: "review", dueAt: Fixtures.date(2026, 9, 22, 12, 0), hasTime: true)
        let allDay = store.add(title: "sweep", dueAt: Fixtures.date(2026, 9, 22), hasTime: false)
        let tomorrow = store.add(title: "call", dueAt: Fixtures.date(2026, 9, 23, 9, 0), hasTime: true)

        XCTAssertTrue(store.isPastDue(past))
        XCTAssertFalse(store.isPastDue(later))
        XCTAssertFalse(store.isPastDue(allDay), "an all-day row can never go red")
        XCTAssertFalse(store.isPastDue(tomorrow))

        store.toggleComplete(past.id)
        XCTAssertFalse(store.isPastDue(try XCTUnwrap(store.task(id: past.id))), "a finished row is not late")
    }

    // MARK: - The day boundary through the store

    func testRollingTheDayCarriesTheRowMakesItAllDayAndCountsOneCarriedDay() throws {
        let yesterday = Fixtures.date(2026, 9, 21, 9, 30)
        let task = Fixtures.task(title: "ship the deck", dueAt: yesterday, dueHasTime: true, plannedFor: yesterday)
        let store = Fixtures.store(tasks: [task])
        let manager = UndoManager()
        manager.groupsByEvent = false
        store.undoManager = manager

        store.rollDayForward()

        let carried = store.task(id: task.id)
        XCTAssertEqual(carried?.dueAt, Fixtures.date(2026, 9, 22))
        XCTAssertEqual(carried?.dueHasTime, false, "the 9:30 appointment did not happen")
        XCTAssertEqual(carried?.plannedFor, yesterday, "the roll never touches the day the user chose")
        XCTAssertEqual(store.carriedDays(for: try XCTUnwrap(carried)), 1)
        XCTAssertFalse(store.isPastDue(try XCTUnwrap(carried)), "a carried row is all-day, so it cannot be red")
        XCTAssertEqual(store.section(of: try XCTUnwrap(carried)), .today, "there is no Overdue section")

        store.undo()
        XCTAssertEqual(store.task(id: task.id), task, "one Cmd-Z reverses the whole day")
    }

    func testTheCarryCounterResetsWheneverTheUserMakesAFreshDecision() throws {
        let chosen = Fixtures.date(2026, 9, 19)
        let task = Fixtures.task(title: "ship the deck", dueAt: chosen, plannedFor: chosen)
        let store = Fixtures.store(tasks: [task])

        store.rollDayForward()
        XCTAssertEqual(store.carriedDays(for: try XCTUnwrap(store.task(id: task.id))), 3)

        store.reschedule(task.id, to: Fixtures.date(2026, 9, 23), hasTime: false, undoName: "Tomorrow")
        XCTAssertEqual(store.carriedDays(for: try XCTUnwrap(store.task(id: task.id))), 0)
    }

    func testWorkCompletedOnAnEarlierDayMovesToDoneAndIsCountedInTheFooter() {
        let yesterday = Fixtures.date(2026, 9, 21, 16, 0)
        let done = Fixtures.task(
            title: "filed it",
            dueAt: Fixtures.date(2026, 9, 21),
            completedAt: yesterday
        )
        let stale = Fixtures.task(
            title: "ancient history",
            dueAt: Fixtures.date(2026, 9, 10),
            completedAt: Fixtures.date(2026, 9, 10, 12, 0)
        )
        let store = Fixtures.store(tasks: [done, stale])

        store.rollDayForward()

        XCTAssertEqual(store.tasks(in: .done).map(\.id), [done.id])
        XCTAssertNil(store.task(id: stale.id), "entries older than seven days are pruned")
    }

    func testCompletingATaskSlidesItBelowTheOpenRowsUntilTheNextBoundary() {
        let store = Fixtures.store()
        let first = store.add(title: "sweep", dueAt: Fixtures.date(2026, 9, 22))
        let second = store.add(title: "review", dueAt: Fixtures.date(2026, 9, 22, 12, 0), hasTime: true)

        store.toggleComplete(first.id)

        XCTAssertEqual(store.tasks(in: .today).map(\.id), [second.id, first.id])
        XCTAssertTrue(store.tasks(in: .done).isEmpty, "completing does not make the row disappear")
    }

    func testCompletedRowsSitInCompletionOrderAndReopeningRestoresThePlace() {
        let store = Fixtures.store()
        let manager = UndoManager()
        manager.groupsByEvent = false
        store.undoManager = manager
        let a = store.add(title: "a", dueAt: Fixtures.date(2026, 9, 22, 13, 0), hasTime: true)
        let b = store.add(title: "b", dueAt: Fixtures.date(2026, 9, 22, 14, 0), hasTime: true)
        let c = store.add(title: "c", dueAt: Fixtures.date(2026, 9, 22, 15, 0), hasTime: true)

        store.toggleComplete(b.id)
        store.clock = Fixtures.clock.advanced(by: 60)
        store.toggleComplete(a.id)

        XCTAssertEqual(store.tasks(in: .today).map(\.id), [c.id, b.id, a.id], "the row just ticked off is last")

        store.toggleComplete(b.id)
        XCTAssertEqual(store.tasks(in: .today).map(\.id), [b.id, c.id, a.id], "reopening puts it back by its sort key")

        store.undo()
        XCTAssertEqual(store.tasks(in: .today).map(\.id), [c.id, b.id, a.id])
    }

    func testReorderingOnlyMovesOpenRowsAndNeverBelowACompletedOne() throws {
        let store = Fixtures.store()
        let a = store.add(title: "a", dueAt: Fixtures.date(2026, 9, 22, 13, 0), hasTime: true)
        let b = store.add(title: "b", dueAt: Fixtures.date(2026, 9, 22, 14, 0), hasTime: true)
        let done = store.add(title: "done", dueAt: Fixtures.date(2026, 9, 22, 15, 0), hasTime: true)
        store.toggleComplete(done.id)
        let doneKey = store.task(id: done.id)?.sortKey

        store.moveWithinSection(done.id, by: -1)
        store.move(done.id, toIndex: 0, in: .section(.today))
        XCTAssertEqual(store.task(id: done.id)?.sortKey, doneKey, "a completed row has nothing to reorder")

        store.move(a.id, toIndex: 5, in: .section(.today))
        XCTAssertEqual(store.tasks(in: .today).map(\.id), [b.id, a.id, done.id], "an index past the open rows clamps above the completed ones")

        store.moveWithinSection(a.id, by: 1)
        XCTAssertEqual(store.section(of: try XCTUnwrap(store.task(id: a.id))), .today, "the Today view has nothing below it to step into")

        let added = store.add(title: "new", dueAt: Fixtures.date(2026, 9, 22, 23, 0), hasTime: true)
        XCTAssertEqual(store.tasks(in: .today).map(\.id), [b.id, a.id, added.id, done.id], "a new row lands above the completed ones")
    }

    func testARollArrivingDuringADragIsDeferredUntilTheInteractionEnds() {
        let yesterday = Fixtures.date(2026, 9, 21, 9, 30)
        let task = Fixtures.task(title: "ship the deck", dueAt: yesterday, dueHasTime: true, plannedFor: yesterday)
        let store = Fixtures.store(tasks: [task])
        store.lastSeenAt = Fixtures.date(2026, 9, 21, 23, 0)

        store.beginInteraction()
        store.rollDayForwardIfNeeded()

        XCTAssertTrue(store.hasPendingRoll)
        XCTAssertEqual(store.task(id: task.id), task, "rows are never yanked out from under the cursor")

        store.endInteraction()
        XCTAssertFalse(store.hasPendingRoll)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 22))
    }

    func testASecondLookOnTheSameDayRollsNothing() {
        let task = Fixtures.task(title: "review", dueAt: Fixtures.date(2026, 9, 22, 12, 0), dueHasTime: true)
        let store = Fixtures.store(tasks: [task])
        store.lastSeenAt = Fixtures.date(2026, 9, 22, 9, 0)

        store.rollDayForwardIfNeeded()

        XCTAssertEqual(store.task(id: task.id), task)
        XCTAssertNil(store.awaySummary)
    }

    func testALongAbsenceReportsAwayDaysAndCarriedCount() throws {
        let chosen = Fixtures.date(2026, 9, 18, 9, 30)
        let task = Fixtures.task(title: "ship the deck", dueAt: chosen, dueHasTime: true, plannedFor: chosen)
        let store = Fixtures.store(tasks: [task])
        store.lastSeenAt = Fixtures.date(2026, 9, 18, 18, 0)

        store.rollDayForwardIfNeeded()

        XCTAssertEqual(store.awaySummary, AwaySummary(days: 4, carried: 1))
        XCTAssertEqual(store.carriedDays(for: try XCTUnwrap(store.task(id: task.id))), 4)

        store.clearAwaySummary()
        XCTAssertNil(store.awaySummary, "the footer clears on the first interaction")
    }

    // MARK: - Launch: disk, then the roll that was missed while the app was closed

    func testReopeningAfterThreeDaysCarriesTheRowsThatWereSittingOnDisk() async throws {
        let url = try temporaryDatabaseURL()
        let database = try TaskDatabase.open(at: url)
        let queue = WriteQueue(database: database)
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: queue)

        let appointment = store.add(store.parser.parse("standup at 9:30", now: store.now))
        let someday = store.add(store.parser.parse("read chapter 5", now: store.now))
        try await store.flush()
        try await queue.shutdown()
        try database.close()

        let reopened = try TaskDatabase.open(at: url)
        defer { try? reopened.close() }
        let fresh = TaskStore(clock: Fixtures.clock.advanced(byDays: 3), database: reopened)
        try await fresh.load()

        let carried = fresh.task(id: appointment.id)
        XCTAssertEqual(
            carried?.dueAt,
            Fixtures.date(2026, 9, 25),
            "rows that sat on disk over a closed night are still carried: nothing is caught up, the day is just read"
        )
        XCTAssertEqual(carried?.dueHasTime, false)
        XCTAssertEqual(fresh.carriedDays(for: try XCTUnwrap(carried)), 3)
        XCTAssertEqual(fresh.section(of: try XCTUnwrap(carried)), .today)
        XCTAssertEqual(fresh.task(id: someday.id)?.dueAt, nil, "Someday is never carried")
        XCTAssertNil(fresh.awaySummary, "with no record of a previous session no absence is invented")
        XCTAssertEqual(fresh.lastSeenAt, fresh.now)
    }

    func testTheCarriedRowsAreWrittenBackSoTheNextLaunchStartsFromThem() async throws {
        let url = try temporaryDatabaseURL()
        let database = try TaskDatabase.open(at: url)
        let queue = WriteQueue(database: database)
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: queue)
        let task = store.add(store.parser.parse("standup at 9:30", now: store.now))
        try await store.flush()
        try await queue.shutdown()
        try database.close()

        let second = try TaskDatabase.open(at: url)
        let secondQueue = WriteQueue(database: second)
        let rolled = TaskStore(
            clock: Fixtures.clock.advanced(byDays: 3),
            database: second,
            writeQueue: secondQueue
        )
        try await rolled.load()
        try await rolled.flush()
        try await secondQueue.shutdown()
        try second.close()

        let third = try TaskDatabase.open(at: url)
        defer { try? third.close() }
        let rows = try third.loadAll()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.id, task.id)
        XCTAssertEqual(rows.first?.dueAt, Fixtures.date(2026, 9, 25))
        XCTAssertEqual(rows.first?.dueHasTime, false)
        XCTAssertEqual(rows.first?.plannedFor, task.plannedFor, "plannedFor survives the roll untouched")
    }
}
