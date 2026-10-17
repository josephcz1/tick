import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The two seams the UI slices could not compile against each other across: the list's
/// sectioned read, and the single inline-edit session shared by the row and the
/// controller.
@MainActor
final class MergeSeamTests: XCTestCase {
    // MARK: - The sectioned read

    private func populated() -> (store: TaskStore, undo: UndoManager) {
        AppFixtures.store(tasks: [
            AppFixtures.task("overdue standup", dueAt: AppFixtures.date(2026, 9, 19), sortKey: 0),
            AppFixtures.task(
                "today deck",
                dueAt: AppFixtures.date(2026, 9, 22, 15, 0),
                hasTime: true,
                sortKey: 1
            ),
            AppFixtures.task("call mom", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 2),
            AppFixtures.task("renew passport", dueAt: AppFixtures.date(2026, 9, 25), sortKey: 3),
            AppFixtures.task("taxes", dueAt: AppFixtures.date(2026, 10, 15), sortKey: 4),
            AppFixtures.task("read chapter 5", sortKey: 5),
        ])
    }

    /// The one-pass read must return exactly what six `tasks(in:)` calls did, in the
    /// same order. That equivalence is the whole justification for replacing them.
    func testSectionedTasksMatchesSixPerSectionReads() {
        let (store, undo) = populated()
        withExtendedLifetime(undo) {
            for needle in ["", "a", "ta", "zzz", "READ", "  mom  "] {
                store.filterText = needle

                let onePass = store.sectionedTasks()
                let sixPasses = TickCore.Section.displayOrder.compactMap {
                    section -> (TickCore.Section, [TickTask])? in
                    let rows = store.tasks(in: section)
                    guard section.isAlwaysVisible || !rows.isEmpty else { return nil }
                    return (section, rows)
                }

                XCTAssertEqual(
                    onePass.map(\.section), sixPasses.map(\.0),
                    "sections differ for filter \(needle.debugDescription)"
                )
                XCTAssertEqual(
                    onePass.map { $0.tasks.map(\.id) }, sixPasses.map { $0.1.map(\.id) },
                    "rows differ for filter \(needle.debugDescription)"
                )
            }
        }
    }

    func testSectionedTasksPlacesEveryFixtureRow() {
        let (store, undo) = populated()
        withExtendedLifetime(undo) {
            let byName = Dictionary(
                uniqueKeysWithValues: store.sectionedTasks().flatMap { section, rows in
                    rows.map { ($0.title, section) }
                }
            )
            // The overdue row carries forward into Today; there is no Overdue section.
            XCTAssertEqual(byName["overdue standup"], .today)
            XCTAssertEqual(byName["today deck"], .today)
            XCTAssertEqual(byName["call mom"], .tomorrow)
            XCTAssertEqual(byName["renew passport"], .next7)
            XCTAssertEqual(byName["taxes"], .later)
            XCTAssertEqual(byName["read chapter 5"], .someday)
        }
    }

    /// Today is always shown; everything else empty is dropped.
    func testTodayIsVisibleEvenWhenEmpty() {
        let (store, undo) = AppFixtures.store()
        withExtendedLifetime(undo) {
            XCTAssertEqual(store.sectionedTasks().map(\.section), [.today])
            XCTAssertEqual(store.sectionedTasks()[0].tasks, [])
        }
    }

    /// `orderedTaskIDs` is what `Up`/`Down` walks, so it must be the flattened read of the
    /// list on screen and not some second opinion about it.
    func testOrderedTaskIDsIsTheFlattenedReadOfTheListOnScreen() {
        let (store, undo) = populated()
        withExtendedLifetime(undo) {
            store.filterText = "a"
            XCTAssertEqual(
                store.orderedTaskIDs(),
                store.groupedTasks().flatMap { $0.tasks.map(\.id) }
            )
        }
    }

    // MARK: - One inline-edit session

    /// The row's text field binds to the controller's draft, so what the keyboard's
    /// `Return` commits is exactly what the field holds.
    func testDoubleClickSeedsTheSameDraftTheKeyboardWouldUse() {
        let (store, undo) = populated()
        withExtendedLifetime(undo) {
            let controller = AppController(store: store)
            guard let target = store.tasks.first(where: { $0.title == "taxes" }) else {
                return XCTFail("fixture missing")
            }

            controller.beginInlineEdit(for: target.id)

            XCTAssertEqual(store.focus, .editing(taskID: target.id))
            XCTAssertEqual(store.selectedTaskID, target.id)
            XCTAssertEqual(controller.inlineEditText, "taxes")
            XCTAssertTrue(store.isInteracting)
        }
    }

    /// Committing re-runs the parser: reschedule path five.
    func testCommittingTheDraftReparsesTheTitle() {
        let (store, undo) = populated()
        withExtendedLifetime(undo) {
            let controller = AppController(store: store)
            guard let target = store.tasks.first(where: { $0.title == "read chapter 5" }) else {
                return XCTFail("fixture missing")
            }

            controller.beginInlineEdit(for: target.id)
            controller.inlineEditText = "read chapter 5 tomorrow"
            controller.perform(.commitInlineEdit)

            guard let edited = store.task(id: target.id) else { return XCTFail("task vanished") }
            XCTAssertEqual(edited.title, "read chapter 5")
            XCTAssertEqual(edited.dueAt, AppFixtures.date(2026, 9, 23))
            XCTAssertEqual(store.focus, .browsing)
            XCTAssertEqual(controller.inlineEditText, "")
            XCTAssertFalse(store.isInteracting)
        }
    }

    func testCancellingLeavesTheTitleAlone() {
        let (store, undo) = populated()
        withExtendedLifetime(undo) {
            let controller = AppController(store: store)
            guard let target = store.tasks.first(where: { $0.title == "taxes" }) else {
                return XCTFail("fixture missing")
            }

            controller.beginInlineEdit(for: target.id)
            controller.inlineEditText = "something else entirely"
            controller.perform(.cancelInlineEdit)

            XCTAssertEqual(store.task(id: target.id)?.title, "taxes")
            XCTAssertEqual(store.focus, .browsing)
            XCTAssertFalse(store.isInteracting)
        }
    }

    /// An inline edit holds an interaction open so a day roll cannot yank the row out
    /// from under the cursor. Leaving the edit by *any* route has to close it again -
    /// an interaction left open defers the day roll forever. This is the invariant that
    /// lives in the single focus writer rather than in each command.
    func testEveryRouteOutOfAnEditClosesItsInteraction() {
        let routes: [(String, (AppController) -> Void)] = [
            ("commit", { $0.perform(.commitInlineEdit) }),
            ("cancel", { $0.perform(.cancelInlineEdit) }),
            ("Cmd-N to the capture bar", { $0.perform(.focusCapture) }),
            ("Cmd-F to the filter", { $0.perform(.beginFilter) }),
            ("a click selecting another row", { $0.setFocus(.browsing) }),
        ]

        for (name, leave) in routes {
            let (store, undo) = populated()
            withExtendedLifetime(undo) {
                let controller = AppController(store: store)
                guard let target = store.tasks.first else { return XCTFail("fixture missing") }

                controller.beginInlineEdit(for: target.id)
                XCTAssertTrue(store.isInteracting, "\(name): edit should hold an interaction")

                leave(controller)

                XCTAssertNil(store.focus.editingTaskID, "\(name): left focus in .editing")
                XCTAssertFalse(store.isInteracting, "\(name): stranded the interaction")
                XCTAssertEqual(controller.inlineEditText, "", "\(name): left a stale draft")
            }
        }
    }

    /// The other half of that invariant: closing an edit must not close somebody else's
    /// interaction. A drag begun while an edit is open holds its own guard, and the
    /// edit's commit - which the drag itself triggers by selecting the row - must leave
    /// it standing, or a wake notification arriving mid-gesture rolls the day under the
    /// pointer.
    func testADragBegunDuringAnEditKeepsItsOwnGuard() {
        let (store, undo) = populated()
        withExtendedLifetime(undo) {
            let controller = AppController(store: store)
            guard let edited = store.tasks.first(where: { $0.title == "taxes" }) else {
                return XCTFail("fixture missing")
            }
            guard let dragged = store.tasks.first(where: { $0.title == "overdue standup" }) else {
                return XCTFail("fixture missing")
            }

            controller.beginInlineEdit(for: edited.id)
            XCTAssertTrue(store.isInteracting)

            // What the list does when a drag starts: open a guard, then select the row,
            // which commits whatever edit was open.
            store.beginInteraction()
            controller.setFocus(.browsing)

            XCTAssertTrue(store.isInteracting, "the edit's close released the drag's guard")

            store.lastSeenAt = AppFixtures.date(2026, 9, 21, 18, 0)
            store.rollDayForwardIfNeeded()
            XCTAssertTrue(store.hasPendingRoll, "the roll ran mid-drag")
            XCTAssertEqual(store.task(id: dragged.id)?.dueAt, AppFixtures.date(2026, 9, 19))

            // The drag ends.
            store.endInteraction()
            XCTAssertFalse(store.isInteracting)
            XCTAssertEqual(store.task(id: dragged.id)?.dueAt, AppFixtures.date(2026, 9, 22))
        }
    }

    /// The reason the invariant matters: a deferred day roll must actually run once the
    /// edit ends, rather than waiting for an interaction that is never closed.
    func testADayRollDeferredByAnEditRunsWhenTheEditEnds() {
        let (store, undo) = populated()
        withExtendedLifetime(undo) {
            let controller = AppController(store: store)
            guard let target = store.tasks.first(where: { $0.title == "taxes" }) else {
                return XCTFail("fixture missing")
            }
            guard let overdue = store.tasks.first(where: { $0.title == "overdue standup" }) else {
                return XCTFail("fixture missing")
            }

            controller.beginInlineEdit(for: target.id)

            // The clock is pinned and nothing sleeps: the boundary is reached by saying
            // the app was last seen yesterday, not by waiting for one.
            store.lastSeenAt = AppFixtures.date(2026, 9, 21, 18, 0)
            store.rollDayForwardIfNeeded()

            XCTAssertTrue(store.hasPendingRoll, "the roll should be deferred, not run")
            XCTAssertEqual(store.task(id: overdue.id)?.dueAt, AppFixtures.date(2026, 9, 19))

            controller.perform(.cancelInlineEdit)

            XCTAssertFalse(store.isInteracting)
            XCTAssertFalse(store.hasPendingRoll)
            XCTAssertEqual(store.task(id: overdue.id)?.dueAt, AppFixtures.date(2026, 9, 22))
        }
    }
}
