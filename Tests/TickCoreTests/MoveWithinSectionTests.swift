import Foundation
import XCTest
@testable import TickCore

/// `Cmd-Up` / `Cmd-Down`: move within the section, re-date when crossing an edge.
///
/// The rule under test is that the arithmetic runs on the *unfiltered* section. A
/// `Cmd-F` filter changes what is on screen, not where a row sits, and the store's
/// placement arithmetic has always meant a position in the real section - the drag path
/// refuses to reorder while filtering for exactly this reason.
@MainActor
final class MoveWithinSectionTests: XCTestCase {
    /// Four rows due today, in a known order. `three` and `four` are the two that a
    /// filter of `"r"` leaves visible; `two` is the only one matching `"w"`.
    private func todayStore() -> (store: TaskStore, ids: [UUID]) {
        let today = Fixtures.date(2026, 9, 22)
        let titles = ["one", "two", "three", "four"]
        let tasks = titles.enumerated().map { index, title in
            Fixtures.task(
                title: title,
                dueAt: today,
                plannedFor: today,
                sortKey: Double(index) * 1024
            )
        }
        return (Fixtures.store(tasks: tasks), tasks.map(\.id))
    }

    private func order(_ store: TaskStore, _ section: Section = .today) -> [String] {
        store.rows(in: section).map(\.title)
    }

    // MARK: - The filter must not move the row

    func testMovingDownPlacesTheRowAmongItsRealNeighboursNotItsVisibleOnes() {
        let (store, ids) = todayStore()
        store.filterText = "r"
        XCTAssertEqual(store.tasks(in: .today).map(\.title), ["three", "four"])

        // `three` is the first visible row and the third real one.
        store.moveWithinSection(ids[2], by: 1)

        XCTAssertEqual(
            order(store),
            ["one", "two", "four", "three"],
            "the index means a position in the real section, never in what the filter shows"
        )
    }

    /// The worst form of the bug: a filter that leaves one row visible makes that row
    /// look like the last row of its section, and the edge branch is a `Reschedule` the
    /// user never asked for.
    func testAnEdgeTheFilterInventedIsNotAnEdge() {
        let (store, ids) = todayStore()
        store.filterText = "w"
        XCTAssertEqual(store.tasks(in: .today).map(\.title), ["two"])

        let before = store.task(id: ids[1])
        store.moveWithinSection(ids[1], by: 1)
        guard let after = store.task(id: ids[1]) else { return XCTFail("the row vanished") }

        XCTAssertEqual(after.dueAt, before?.dueAt, "a filter artifact rescheduled the row")
        XCTAssertEqual(after.plannedFor, before?.plannedFor)
        XCTAssertEqual(store.section(of: after), .today, "the row was pushed out of Today")
        XCTAssertEqual(order(store), ["one", "three", "two", "four"])
    }

    func testMovingUpFromTheFirstVisibleRowStillMovesInsideTheSection() {
        let (store, ids) = todayStore()
        store.filterText = "r"

        let before = store.task(id: ids[2])
        store.moveWithinSection(ids[2], by: -1)

        XCTAssertEqual(store.task(id: ids[2])?.dueAt, before?.dueAt)
        XCTAssertEqual(
            order(store),
            ["one", "three", "two", "four"],
            "the first visible row is not the first row"
        )
    }

    // MARK: - A real edge

    /// Upcoming starts at tomorrow, so the Today view has nothing below it to step into.
    func testMovingDownFromTheRealLastRowOfTodayStaysInToday() {
        let (store, ids) = todayStore()

        store.moveWithinSection(ids[3], by: 1)

        XCTAssertEqual(store.task(id: ids[3])?.dueAt, Fixtures.date(2026, 9, 22))
        XCTAssertEqual(order(store), ["one", "two", "three", "four"])
    }

    func testMovingDownFromTheRealLastRowOfAnUpcomingSectionCrossesIntoTheNext() {
        let store = Fixtures.store()
        let tomorrow = store.add(title: "tomorrow's last", dueAt: Fixtures.date(2026, 9, 23))
        store.destination = .upcoming

        store.moveWithinSection(tomorrow.id, by: 1)

        let moved = store.task(id: tomorrow.id)
        XCTAssertEqual(moved?.dueAt, Fixtures.date(2026, 9, 24), "crossing an edge re-dates the row")
        XCTAssertEqual(moved?.plannedFor, moved?.dueAt, "a crossing is a fresh decision")
        XCTAssertEqual(moved?.dueHasTime, false)
    }

    func testMovingUpFromTheFirstRowOfTodayDoesNothing() {
        let (store, ids) = todayStore()
        let before = store.tasks

        store.moveWithinSection(ids[0], by: -1)

        XCTAssertEqual(store.tasks, before, "there is no section above Today")
    }

    func testAPlainReorderNeverTouchesTheDate() {
        let (store, ids) = todayStore()
        let before = store.task(id: ids[0])

        store.moveWithinSection(ids[0], by: 1)

        let after = store.task(id: ids[0])
        XCTAssertEqual(after?.dueAt, before?.dueAt)
        XCTAssertEqual(after?.plannedFor, before?.plannedFor)
        XCTAssertEqual(order(store), ["two", "one", "three", "four"])
    }
}
