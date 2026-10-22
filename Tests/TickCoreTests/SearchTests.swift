import Foundation
import XCTest
@testable import TickCore

/// `Cmd-F` searches every task, whatever list is on screen, and shows the matches grouped by
/// where they live.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles.
@MainActor
final class SearchTests: XCTestCase {
    private func task(_ title: String, due: Date? = nil, completed: Date? = nil, notes: String? = nil,
                      sortKey: Double = 0, parent: UUID? = nil) -> TickTask {
        var task = Fixtures.task(title: title, notes: notes, dueAt: due, plannedFor: due, completedAt: completed, sortKey: sortKey)
        task.parentID = parent
        return task
    }

    private var essay: TickTask { task("history essay #school", due: Fixtures.date(2026, 9, 25)) }

    private func store() -> (TaskStore, essay: TickTask) {
        let essay = self.essay
        let store = Fixtures.store(tasks: [
            task("essay outline", due: Fixtures.date(2026, 9, 22), sortKey: 1),
            essay,
            task("draft the essay intro", parent: essay.id),
            task("essays by Montaigne #reading", sortKey: 1),
            task("essay on Kyoto #japan-trip #reading", sortKey: 2),
            task("old essay", due: Fixtures.date(2026, 9, 1), completed: Fixtures.date(2026, 9, 1)),
            task("inbox essay", sortKey: 9),
            task("next month", due: Fixtures.date(2026, 10, 20), notes: "an essay in the notes"),
            task("call mom", due: Fixtures.date(2026, 9, 22), sortKey: 2),
        ])
        return (store, essay)
    }

    private func layout(_ store: TaskStore) -> [String] {
        store.groupedTasks().map { group, rows in
            let name: String
            switch group {
            case .section(let section): name = section.rawValue
            case .inbox: name = "inbox"
            case .day: name = "day"
            case .month: name = "month"
            case .page(let tag): name = "page \(tag)"
            }
            return "\(name): \(rows.map(\.title).joined(separator: ", "))"
        }
    }

    func testASearchFindsATaskInEveryListAndGroupsItWhereItLives() {
        let (store, _) = store()
        store.filterText = "essay"
        let expected = [
            "today: essay outline",
            "inbox: inbox essay",
            "day: history essay #school",
            "month: next month",
            "page japan-trip: essay on Kyoto #japan-trip #reading",
            "page reading: essays by Montaigne #reading",
        ]
        XCTAssertEqual(layout(store), expected, "and not the old essay, which was ticked off")

        // Whatever list is on screen.
        for destination in [Destination.inbox, .scheduled, .page("school")] {
            store.destination = destination
            XCTAssertEqual(layout(store), expected, "from \(destination)")
        }
        XCTAssertFalse(store.groupedTasks().flatMap(\.tasks).map(\.title).contains("call mom"))
    }

    /// A task Today shows for its deadline is also in Scheduled under its day; a search
    /// shows it once, under Today.
    func testATaskInTodayAndScheduledShowsOnceUnderToday() {
        var essay = task("essay draft", due: Fixtures.date(2026, 9, 28))
        essay.deadlineAt = Fixtures.date(2026, 9, 24)
        let store = Fixtures.store(tasks: [essay])
        store.destination = .scheduled
        XCTAssertEqual(store.groupedTasks().map(\.group), [.day(Fixtures.date(2026, 9, 28))], "Scheduled shows it under its day")
        store.filterText = "essay"
        XCTAssertEqual(layout(store), ["today: essay draft"])
    }

    func testAMatchingStepShowsAsTheTaskItBelongsTo() {
        let (store, essay) = store()
        store.filterText = "intro"
        XCTAssertEqual(store.groupedTasks().flatMap(\.tasks).map(\.id), [essay.id])
    }

    func testASearchForOneTagFindsThatTagOnly() {
        let (store, _) = store()
        store.add(title: "japan trip notes #japan")
        store.filterText = "#japan"
        XCTAssertEqual(store.groupedTasks().flatMap(\.tasks).map(\.title), ["japan trip notes #japan"])
    }

    func testNoMatchShowsNothingAndAnEmptySearchShowsTheList() {
        let (store, _) = store()
        store.filterText = "nothing matches this"
        XCTAssertTrue(store.groupedTasks().isEmpty)
        store.filterText = ""
        XCTAssertEqual(store.groupedTasks().first?.group, .section(.today))
        XCTAssertFalse(store.isSearching)
    }
}
