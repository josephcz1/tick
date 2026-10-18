import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Goals through the controller and the footer: the header's goal field, Remove Goal, and
/// the footer line the Today view shows for the goal furthest behind.
@MainActor
final class GoalControllerTests: XCTestCase {
    private var undo: UndoManager?

    private func makeController(tasks: [TickTask] = []) -> AppController {
        let made = AppFixtures.store(tasks: tasks)
        // `TaskStore.undoManager` is weak, so the test has to hold the manager itself.
        undo = made.undo
        return AppController(store: made.store)
    }

    // MARK: - The goal field

    func testTheGoalFieldSetsAGoalFromAPhraseAndRefusesAnythingElse() {
        let controller = makeController(tasks: [AppFixtures.task("dune #reading")])
        controller.perform(.show(.page("reading")))
        controller.beginHeaderField(.goal, for: "reading")
        XCTAssertEqual(controller.goalEditingTag, "reading")
        XCTAssertEqual(controller.store.focus, .capturing, "the field holds the keyboard as the capture field does")
        XCTAssertTrue(controller.isSideFieldActive)
        XCTAssertFalse(controller.handle(.letter("t")), "typed letters go to the field")

        controller.headerDraft = "lots of books"
        controller.commitHeaderField()
        XCTAssertNotNil(controller.headerRefusal)
        XCTAssertEqual(controller.goalEditingTag, "reading", "the field stays open")
        XCTAssertNil(controller.store.page("reading")?.goal)

        controller.headerDraft = "12 this year"
        controller.commitHeaderField()
        XCTAssertNil(controller.goalEditingTag)
        XCTAssertEqual(controller.store.page("reading")?.goal?.target, 12)
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertEqual(undo?.undoActionName, "Set Goal")
    }

    func testEscOrMovingOnKeepsTheGoalAsItWas() {
        let controller = makeController(tasks: [AppFixtures.task("dune #reading")])
        controller.perform(.show(.page("reading")))
        controller.beginHeaderField(.goal, for: "reading")
        controller.headerDraft = "12"
        controller.cancelHeaderField()
        XCTAssertNil(controller.goalEditingTag)
        XCTAssertNil(controller.store.page("reading"))

        controller.beginHeaderField(.goal, for: "reading")
        controller.headerDraft = "12"
        XCTAssertTrue(controller.handle(.letter("1", .command)))
        XCTAssertNil(controller.goalEditingTag, "another list closes the field")
        XCTAssertNil(controller.store.page("reading"))

        controller.perform(.show(.page("reading")))
        controller.beginHeaderField(.goal, for: "reading")
        controller.perform(.newPage)
        XCTAssertNil(controller.goalEditingTag, "only one side field at a time")
        XCTAssertEqual(controller.pageNaming, .new)
    }

    func testClickingIntoThePagesNotesClosesTheGoalField() {
        let controller = makeController(tasks: [AppFixtures.task("dune #reading")])
        controller.perform(.show(.page("reading")))
        controller.beginHeaderField(.goal, for: "reading")
        controller.headerDraft = "12"
        controller.beginPageNotes()
        XCTAssertNil(controller.goalEditingTag)
        XCTAssertFalse(controller.isSideFieldActive)
        controller.endPageNotes()
        XCTAssertNil(controller.goalEditingTag, "it does not come back when the notes let go")
    }

    func testThePageMenuSetsAndRemovesTheGoal() {
        let controller = makeController(tasks: [AppFixtures.task("dune #reading")])
        XCTAssertFalse(controller.canPerform(.editGoal), "only on a page")
        controller.perform(.show(.page("reading")))
        XCTAssertFalse(controller.canPerform(.removeGoal), "no goal to remove")
        controller.perform(.editGoal)
        XCTAssertEqual(controller.goalEditingTag, "reading")
        controller.headerDraft = "12"
        controller.commitHeaderField()
        XCTAssertTrue(controller.canPerform(.removeGoal))
        controller.perform(.removeGoal)
        XCTAssertNil(controller.store.page("reading")?.goal)
    }

    func testTheFooterYieldsToWhatElseItHasToSay() {
        let controller = makeController(tasks: [AppFixtures.task("dune #reading")])
        controller.store.setPageGoal("reading", phrase: "12")
        let footer = FooterView(store: controller.store, syncProblem: .iCloudDriveOff)
        XCTAssertFalse(footer.status.isEmpty, "a sync problem comes first; the goal line shows only when the status is empty")
        XCTAssertNotNil(footer.goalLine)
    }

    func testRemoveGoalIsOneUndoStep() {
        let controller = makeController(tasks: [AppFixtures.task("dune #reading")])
        controller.store.setPageGoal("reading", phrase: "12")
        controller.removeGoal(of: "reading")
        XCTAssertNil(controller.store.page("reading")?.goal)
        XCTAssertEqual(undo?.undoActionName, "Remove Goal")
        controller.perform(.undo)
        XCTAssertEqual(controller.store.page("reading")?.goal?.target, 12)
    }

    // MARK: - The footer

    func testTheFooterNamesTheGoalFurthestBehindOnlyInTheTodayView() {
        let controller = makeController(tasks: [AppFixtures.task("dune #reading")])
        let store = controller.store
        store.setPageGoal("reading", phrase: "12")
        store.renamePage("reading", to: "Reading")
        let footer = FooterView(store: store)
        let line = footer.goalLine
        XCTAssertEqual(line?.tag, "reading")
        let expected = store.goalProgress()["reading"]
        XCTAssertEqual(line?.text, "Reading 0/12 · \(expected?.behind ?? -1) behind")

        controller.perform(.show(.page("reading")))
        XCTAssertNil(FooterView(store: store).goalLine, "only the Today view")
        controller.perform(.show(.upcoming))
        XCTAssertNil(FooterView(store: store).goalLine)
        controller.perform(.show(.today))
        store.filterText = "dune"
        XCTAssertNil(FooterView(store: store).goalLine, "not during a search")
    }

    func testTheFooterSaysNothingNewWhenNoGoalIsBehind() {
        var done = AppFixtures.task("dune #reading")
        done.completedAt = AppFixtures.date(2026, 2, 1, 9)
        let controller = makeController(tasks: [done])
        controller.store.setPageGoal("reading", phrase: "1 this year")
        XCTAssertNil(FooterView(store: controller.store).goalLine)
    }
}
