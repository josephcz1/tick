import Foundation
import Observation
import XCTest
@testable import TickCore

/// ``TaskStore/openTodayCount``: the number the Dock badge shows.
///
/// Every transition runs on the pinned clock. Time moves by assigning a new
/// ``FixedClock``; nothing sleeps and nothing reads the wall clock.
@MainActor
final class OpenTodayCountTests: XCTestCase {
    private let today = Fixtures.date(2026, 9, 22)
    private let tomorrow = Fixtures.date(2026, 9, 23)

    /// A store with a strongly held undo manager that gives each command its own group.
    private func makeStore(tasks: [TickTask] = []) -> (store: TaskStore, undo: UndoManager) {
        let store = Fixtures.store(tasks: tasks)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        store.lastSeenAt = Fixtures.now
        return (store, undo)
    }

    // MARK: - The rule

    func testCountsOpenTodayAndCarriedRowsOnly() {
        let rows = [
            Fixtures.task(title: "due today", dueAt: today, plannedFor: today),
            Fixtures.task(title: "timed, already past", dueAt: Fixtures.date(2026, 9, 22, 8, 0), dueHasTime: true),
            Fixtures.task(title: "timed, tonight", dueAt: Fixtures.date(2026, 9, 22, 23, 30), dueHasTime: true),
            Fixtures.task(title: "overdue, not yet rolled", dueAt: Fixtures.date(2026, 9, 18)),
            Fixtures.task(title: "completed today", dueAt: today, completedAt: Fixtures.now),
            Fixtures.task(title: "done yesterday", dueAt: Fixtures.date(2026, 9, 21), completedAt: Fixtures.date(2026, 9, 21, 12, 0)),
            Fixtures.task(title: "tomorrow", dueAt: tomorrow),
            Fixtures.task(title: "later", dueAt: Fixtures.date(2026, 10, 30)),
            Fixtures.task(title: "undated"),
        ]
        let store = Fixtures.store(tasks: rows)
        XCTAssertEqual(store.openTodayCount, 4)
    }

    func testEmptyStoreCountsZero() {
        XCTAssertEqual(Fixtures.store().openTodayCount, 0)
    }

    func testIgnoresTheFilter() {
        let store = Fixtures.store(tasks: [
            Fixtures.task(title: "ship the deck", dueAt: today),
            Fixtures.task(title: "call mom", dueAt: today),
        ])
        store.filterText = "deck"
        XCTAssertEqual(store.tasks(in: .today).count, 1, "the filter narrows the list")
        XCTAssertEqual(store.openTodayCount, 2, "but not the badge")
    }

    // MARK: - Transitions

    func testAddUndoRedo() {
        let (store, undo) = makeStore()
        store.add(title: "today", dueAt: today)
        store.add(title: "tomorrow", dueAt: tomorrow)
        store.add(title: "undated")
        XCTAssertEqual(store.openTodayCount, 1)

        undo.undo()
        undo.undo()
        undo.undo()
        XCTAssertEqual(store.openTodayCount, 0)
        undo.redo()
        XCTAssertEqual(store.openTodayCount, 1)
    }

    func testCompleteReopenAndUndo() {
        let task = Fixtures.task(dueAt: today)
        let (store, undo) = makeStore(tasks: [task, Fixtures.task(dueAt: today)])
        XCTAssertEqual(store.openTodayCount, 2)

        store.toggleComplete(task.id)
        XCTAssertEqual(store.openTodayCount, 1, "a completed row stays in Today, dimmed, but is not left to do")
        store.toggleComplete(task.id)
        XCTAssertEqual(store.openTodayCount, 2)

        undo.undo()
        XCTAssertEqual(store.openTodayCount, 1)
        undo.redo()
        XCTAssertEqual(store.openTodayCount, 2)
    }

    func testDeleteAndUndo() {
        let task = Fixtures.task(dueAt: today)
        let (store, undo) = makeStore(tasks: [task])
        store.delete(task.id)
        XCTAssertEqual(store.openTodayCount, 0)
        undo.undo()
        XCTAssertEqual(store.openTodayCount, 1)
    }

    func testRescheduleOutOfAndIntoToday() {
        let task = Fixtures.task(dueAt: today)
        let later = Fixtures.task(dueAt: Fixtures.date(2026, 10, 30))
        let (store, undo) = makeStore(tasks: [task, later])
        XCTAssertEqual(store.openTodayCount, 1)

        store.reschedule(task.id, to: tomorrow, hasTime: false)
        XCTAssertEqual(store.openTodayCount, 0)
        store.clearDayAndDeadline(later.id)
        store.reschedule(later.id, to: today, hasTime: false)
        XCTAssertEqual(store.openTodayCount, 1)
        store.nudge(task.id, byDays: -1)
        XCTAssertEqual(store.openTodayCount, 2)

        undo.undo()
        XCTAssertEqual(store.openTodayCount, 1)
        undo.undo()
        XCTAssertEqual(store.openTodayCount, 0)
    }

    func testClearDoneLeavesTheCountAlone() {
        let open = Fixtures.task(dueAt: today)
        let done = Fixtures.task(dueAt: Fixtures.date(2026, 9, 20), completedAt: Fixtures.date(2026, 9, 20, 12, 0))
        let (store, undo) = makeStore(tasks: [open, done])
        XCTAssertEqual(store.openTodayCount, 1)

        store.clearDone()
        XCTAssertNil(store.task(id: done.id))
        XCTAssertEqual(store.openTodayCount, 1)
        undo.undo()
        XCTAssertEqual(store.openTodayCount, 1)
    }

    func testMidnightRollCarriesIntoTodayAndUndoRestores() {
        let dueToday = Fixtures.task(dueAt: today, plannedFor: today)
        let dueTomorrow = Fixtures.task(dueAt: tomorrow, plannedFor: tomorrow)
        let finished = Fixtures.task(dueAt: today, completedAt: Fixtures.now)
        let (store, undo) = makeStore(tasks: [dueToday, dueTomorrow, finished])
        XCTAssertEqual(store.openTodayCount, 1)

        store.clock = Fixtures.clock.advanced(byDays: 1)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.openTodayCount, 2, "yesterday's open task is carried, tomorrow's is now today")
        XCTAssertEqual(store.section(of: finished), .done, "completed rows move to Done and still do not count")

        undo.undo()
        XCTAssertEqual(store.openTodayCount, 1, "undo restores the old section date with the old rows")
    }

    func testDeferredRollFollowsTheSectionDateNotTheWallClock() {
        let dueTomorrow = Fixtures.task(dueAt: tomorrow, plannedFor: tomorrow)
        let (store, _) = makeStore(tasks: [dueTomorrow])
        store.beginInteraction()
        store.clock = Fixtures.clock.advanced(byDays: 1)
        store.rollDayForwardIfNeeded()
        XCTAssertTrue(store.hasPendingRoll)
        XCTAssertEqual(store.openTodayCount, 0, "the list still shows it under Tomorrow, so the badge agrees")

        store.endInteraction()
        XCTAssertFalse(store.hasPendingRoll)
        XCTAssertEqual(store.openTodayCount, 1)
    }

    // MARK: - Observation

    /// The badge recomputes on observation of this property. It must fire for task and
    /// section-date changes and stay quiet for the filter, focus and selection, which is
    /// what keeps capture-field keystrokes free of an O(n) pass.
    func testObservationTracksTasksAndSectionContextOnly() {
        let task = Fixtures.task(dueAt: today)
        let (store, _) = makeStore(tasks: [task])

        final class Flag: @unchecked Sendable { var fired = false }
        func observe() -> Flag {
            let flag = Flag()
            withObservationTracking { _ = store.openTodayCount } onChange: { flag.fired = true }
            return flag
        }

        var flag = observe()
        store.filterText = "anything"
        store.focus = .browsing
        store.selectedTaskID = task.id
        store.clearAwaySummary()
        XCTAssertFalse(flag.fired)

        store.toggleComplete(task.id)
        XCTAssertTrue(flag.fired, "a task change fires")

        flag = observe()
        store.clock = Fixtures.clock.advanced(byDays: 1)
        XCTAssertFalse(flag.fired, "moving the clock alone does not fire; the roll does")
        store.rollDayForward()
        XCTAssertTrue(flag.fired)
    }
}
