import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Timeframes and ideas pages through the controller: the header's timeframe field, the
/// Page menu, an idea's row menu, and why `Space` leaves an idea alone.
@MainActor
final class TimeframeIdeasControllerTests: XCTestCase {
    private var undo: UndoManager?

    private func makeController(tasks: [TickTask] = []) -> AppController {
        let made = AppFixtures.store(tasks: tasks)
        // `TaskStore.undoManager` is weak, so the test has to hold the manager itself.
        undo = made.undo
        return AppController(store: made.store)
    }

    // MARK: - The timeframe field

    func testTheTimeframeFieldSetsATimeframeFromAPhraseAndRefusesAnythingElse() {
        let controller = makeController(tasks: [AppFixtures.task("tent #camping")])
        controller.perform(.show(.page("camping")))
        controller.beginHeaderField(.timeframe, for: "camping")
        XCTAssertEqual(controller.headerField, AppController.HeaderField(tag: "camping", kind: .timeframe))
        XCTAssertNil(controller.goalEditingTag, "the timeframe field is not the goal field")
        XCTAssertEqual(controller.store.focus, .capturing, "the field holds the keyboard as the capture field does")
        XCTAssertTrue(controller.isSideFieldActive)

        controller.headerDraft = "whenever"
        controller.commitHeaderField()
        XCTAssertNotNil(controller.headerRefusal)
        XCTAssertNotNil(controller.headerField, "the field stays open")
        XCTAssertNil(controller.store.page("camping")?.timeframe)

        controller.headerDraft = "next summer"
        controller.commitHeaderField()
        XCTAssertNil(controller.headerField)
        XCTAssertEqual(controller.store.page("camping")?.timeframe?.label, "Summer 2027")
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertEqual(undo?.undoActionName, "Set Timeframe")
    }

    func testEscKeepsTheTimeframeAsItWas() {
        let controller = makeController(tasks: [AppFixtures.task("tent #camping")])
        controller.store.setPageTimeframe("camping", phrase: "next summer")
        controller.perform(.show(.page("camping")))
        controller.beginHeaderField(.timeframe, for: "camping")
        controller.headerDraft = "this winter"
        controller.cancelHeaderField()
        XCTAssertNil(controller.headerField)
        XCTAssertEqual(controller.store.page("camping")?.timeframe?.label, "Summer 2027")
    }

    func testOneHeaderFieldAtATime() {
        let controller = makeController(tasks: [AppFixtures.task("tent #camping")])
        controller.perform(.show(.page("camping")))
        controller.beginHeaderField(.goal, for: "camping")
        controller.headerDraft = "12"
        controller.beginHeaderField(.timeframe, for: "camping")
        XCTAssertEqual(controller.headerField?.kind, .timeframe)
        XCTAssertEqual(controller.headerDraft, "", "the timeframe field starts empty, not with the goal's draft")
        XCTAssertNil(controller.store.page("camping")?.goal, "the goal was not set")
    }

    func testThePageMenuSetsAndRemovesTheTimeframe() {
        let controller = makeController(tasks: [AppFixtures.task("tent #camping")])
        XCTAssertFalse(controller.canPerform(.editTimeframe), "only on a page")
        XCTAssertFalse(controller.canPerform(.toggleIdeasPage), "only on a page")
        controller.perform(.show(.page("camping")))
        XCTAssertFalse(controller.canPerform(.removeTimeframe), "no timeframe to remove")
        controller.perform(.editTimeframe)
        XCTAssertEqual(controller.headerField?.kind, .timeframe)
        controller.headerDraft = "by december"
        controller.commitHeaderField()
        XCTAssertEqual(controller.store.page("camping")?.timeframe?.label, "By December")
        XCTAssertTrue(controller.canPerform(.removeTimeframe))

        controller.perform(.removeTimeframe)
        XCTAssertNil(controller.store.page("camping")?.timeframe)
        XCTAssertEqual(undo?.undoActionName, "Remove Timeframe")
        controller.perform(.undo)
        XCTAssertEqual(controller.store.page("camping")?.timeframe?.label, "By December")
    }

    // MARK: - Ideas

    private func ideasPage() -> (AppController, idea: UUID, dated: UUID) {
        let idea = AppFixtures.task("a canoe trip #trips")
        let dated = AppFixtures.task("book the cabin #trips", dueAt: AppFixtures.date(2026, 10, 20))
        let controller = makeController(tasks: [idea, dated])
        controller.perform(.show(.page("trips")))
        controller.perform(.toggleIdeasPage)
        controller.store.focus = .browsing
        return (controller, idea.id, dated.id)
    }

    func testUseAsIdeasPageTurnsItsUndatedTasksIntoIdeasAndBack() throws {
        let (controller, ideaID, datedID) = ideasPage()
        let store = controller.store
        XCTAssertEqual(store.page("trips")?.isIdeas, true)
        XCTAssertTrue(store.isIdea(try XCTUnwrap(store.task(id: ideaID))))
        XCTAssertFalse(store.isIdea(try XCTUnwrap(store.task(id: datedID))), "a dated task stays a task")

        controller.perform(.show(.upcoming))
        XCTAssertFalse(store.isIdea(try XCTUnwrap(store.task(id: ideaID))), "it is a task in any other list")

        controller.perform(.show(.page("trips")))
        controller.perform(.toggleIdeasPage)
        XCTAssertEqual(store.page("trips")?.isIdeas, false)
        XCTAssertFalse(store.isIdea(try XCTUnwrap(store.task(id: ideaID))))
    }

    func testSpaceLeavesAnIdeaAloneAndMakeItATaskPlansItForToday() throws {
        let (controller, ideaID, datedID) = ideasPage()
        let store = controller.store
        store.selectedTaskID = datedID
        XCTAssertTrue(controller.canPerform(.toggleComplete), "a dated task in the page is a task")
        store.selectedTaskID = ideaID
        XCTAssertFalse(controller.canPerform(.toggleComplete), "an idea has no checkbox")
        _ = controller.handle(KeyChord(.space))
        XCTAssertFalse(try XCTUnwrap(store.task(id: ideaID)).isCompleted)

        XCTAssertTrue(controller.canPerform(.makeItATask))
        controller.perform(.makeItATask)
        let task = try XCTUnwrap(store.task(id: ideaID))
        XCTAssertEqual(task.dueAt, store.calendar.startOfDay(for: store.now))
        XCTAssertFalse(store.isIdea(task), "a task from now on")
        XCTAssertEqual(undo?.undoActionName, "Make it a Task")
        XCTAssertTrue(controller.canPerform(.toggleComplete))

        controller.perform(.undo)
        XCTAssertTrue(store.isIdea(try XCTUnwrap(store.task(id: ideaID))))
    }

    func testAnIdeasRowMenuOffersMakeItATaskInPlaceOfComplete() throws {
        let (controller, ideaID, datedID) = ideasPage()
        let store = controller.store
        let ideaMenu = controller.rowMenu(for: try XCTUnwrap(store.task(id: ideaID))).flatMap { $0 }
        XCTAssertEqual(ideaMenu.first?.title, "Make it a Task")
        XCTAssertFalse(ideaMenu.contains { $0.action == .toggleComplete })

        let taskMenu = controller.rowMenu(for: try XCTUnwrap(store.task(id: datedID))).flatMap { $0 }
        XCTAssertEqual(taskMenu.first?.title, "Complete")
        XCTAssertFalse(taskMenu.contains { $0.action == .makeItATask })

        controller.perform(.makeItATask, onRow: ideaID)
        XCTAssertNotNil(store.task(id: ideaID)?.dueAt, "the menu's choice reaches the row")
    }

    func testTheHeaderCountsIdeasApartFromOpenTasks() {
        XCTAssertEqual(PageHeaderView.meta(open: 3, done: 0, ideas: 0), "3 open")
        XCTAssertEqual(PageHeaderView.meta(open: 0, done: 2, ideas: 0), "0 open · 2 done")
        XCTAssertEqual(PageHeaderView.meta(open: 1, done: 0, ideas: 3), "3 ideas · 1 open")
        XCTAssertEqual(PageHeaderView.meta(open: 0, done: 0, ideas: 1), "1 idea", "no `0 open` beside ideas")
        XCTAssertEqual(PageHeaderView.meta(open: 0, done: 1, ideas: 2), "2 ideas · 1 done")
    }

    func testMakeItATaskIsRefusedForATask() throws {
        let (controller, _, datedID) = ideasPage()
        controller.store.selectedTaskID = datedID
        XCTAssertFalse(controller.canPerform(.makeItATask))
        controller.perform(.makeItATask)
        XCTAssertEqual(controller.store.task(id: datedID)?.dueAt, AppFixtures.date(2026, 10, 20))
    }
}
