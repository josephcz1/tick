import Foundation
import XCTest
@testable import TickCore

/// Proves the target builds, links and runs, and that the pinned fixtures really are
/// the instant the spec's tables are written against.
final class SmokeTests: XCTestCase {
    func testPinnedNowIsTuesday22September2026At10() {
        let components = Fixtures.calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .weekday],
            from: Fixtures.now
        )
        XCTAssertEqual(components.year, 2026)
        XCTAssertEqual(components.month, 9)
        XCTAssertEqual(components.day, 22)
        XCTAssertEqual(components.hour, 10)
        XCTAssertEqual(components.minute, 0)
        // Gregorian weekday 3 is Tuesday.
        XCTAssertEqual(components.weekday, 3)
    }

    func testFixedClockAdvancesWithoutSleeping() {
        let tomorrow = Fixtures.clock.advanced(byDays: 1)
        let day = Fixtures.calendar.dateComponents([.day], from: tomorrow.now)
        XCTAssertEqual(day.day, 23)
        XCTAssertEqual(Fixtures.clock.now, Fixtures.now, "advancing must not mutate the original clock")
    }

    func testTaskDefaultsToSomedayAndOpen() {
        let task = Fixtures.task(title: "read chapter 5")
        XCTAssertNil(task.dueAt)
        XCTAssertTrue(task.isSomeday)
        XCTAssertFalse(task.isCompleted)
        XCTAssertFalse(task.dueHasTime)
    }

    func testSectionDisplayOrderCoversEveryCase() {
        XCTAssertEqual(Section.displayOrder.count, Section.allCases.count)
        XCTAssertEqual(Set(Section.displayOrder), Set(Section.allCases))
        XCTAssertEqual(Section.displayOrder.first, .today)
        XCTAssertEqual(Section.displayOrder.last, .done)
        XCTAssertTrue(Section.today.isAlwaysVisible)
        XCTAssertFalse(ListGroup.section(.done).acceptsDrop)
        XCTAssertEqual(Section.later.collapseThreshold, 15)
    }

    func testNamedTimesOfDay() {
        XCTAssertEqual(TimeOfDay.noon.hour, 12)
        XCTAssertEqual(TimeOfDay.midnight.minutesSinceMidnight, 0)
        XCTAssertEqual(TimeOfDay.tonight.hour, 20)
        XCTAssertTrue(TimeOfDay.morning < TimeOfDay.evening)
        XCTAssertNil(TimeOfDay(hour: 24, minute: 0))
        XCTAssertNil(TimeOfDay(hour: 9, minute: 60))
        XCTAssertNotNil(TimeOfDay(hour: 23, minute: 59))
    }

    func testVerbatimParseKeepsTheWholeTitle() {
        let parse = DueDateParse.verbatim("  buy 2 tickets  ")
        XCTAssertEqual(parse.title, "buy 2 tickets")
        XCTAssertFalse(parse.hasDate)
        XCTAssertNil(parse.resolved)
    }

    func testSortKeyConstants() {
        XCTAssertEqual(SortKey.gap, 1024)
        XCTAssertEqual(SortKey.minimumGap, 1e-4)
    }

    @MainActor
    func testStorePrimitivesMutateInMemory() {
        let store = Fixtures.store()
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertEqual(store.now, Fixtures.now)

        let task = Fixtures.task(title: "ship the deck")
        store.upsert(task)
        XCTAssertEqual(store.tasks.count, 1)
        XCTAssertEqual(store.task(id: task.id)?.title, "ship the deck")

        store.mutate(id: task.id) { $0.title = "ship the deck v2" }
        XCTAssertEqual(store.task(id: task.id)?.title, "ship the deck v2")

        XCTAssertEqual(store.remove(id: task.id)?.id, task.id)
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertNil(store.remove(id: task.id))
    }

    @MainActor
    func testFocusMachineGatesSingleLetterShortcuts() {
        let store = Fixtures.store()
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertFalse(store.focus.allowsSingleLetterShortcuts)

        store.focus = .browsing
        XCTAssertTrue(store.focus.allowsSingleLetterShortcuts)

        let id = UUID()
        store.focus = .editing(taskID: id)
        XCTAssertFalse(store.focus.allowsSingleLetterShortcuts)
        XCTAssertEqual(store.focus.editingTaskID, id)
    }
}
