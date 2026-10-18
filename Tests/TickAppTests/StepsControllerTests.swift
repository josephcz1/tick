import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Steps through the controller: the notes box's checklist and its keys, the single undo
/// step on close, the next step a Today row stands for, and Turn into Page.
@MainActor
final class StepsControllerTests: XCTestCase {
    private var undo: UndoManager?

    private func makeController(tasks: [TickTask] = []) -> AppController {
        let made = AppFixtures.store(tasks: tasks)
        // `TaskStore.undoManager` is weak, so the test has to hold the manager itself.
        undo = made.undo
        return AppController(store: made.store)
    }

    /// A controller whose store holds `essay`, due today, with three steps, selected.
    private func essay() -> (AppController, TickTask, [TickTask]) {
        let essay = AppFixtures.task("history essay", dueAt: AppFixtures.date(2026, 9, 22))
        let controller = makeController(tasks: [essay])
        let steps = ["outline", "draft", "edit"].compactMap { controller.store.addStep(to: essay.id, title: $0) }
        undo?.removeAllActions()
        controller.store.selectedTaskID = essay.id
        controller.store.focus = .browsing
        return (controller, essay, steps)
    }

    // MARK: - The notes box

    func testTheBoxOpensWithTheStepsAndWritesNothingUntilItCloses() {
        let (controller, essay, steps) = essay()
        controller.perform(.openNotes)
        XCTAssertEqual(controller.stepDrafts.map(\.title), ["outline", "draft", "edit"])
        XCTAssertEqual(controller.stepDrafts.map(\.stepID), steps.map(\.id))
        XCTAssertNil(controller.stepFocus, "the notes have the keyboard, as before")

        // Return in a step adds one below it, which takes the keyboard.
        controller.insertStep(after: controller.stepDrafts[0].id)
        let inserted = controller.stepDrafts[1]
        XCTAssertEqual(controller.stepFocus, .step(inserted.id))
        controller.stepDrafts[1].title = "find sources"
        // Command-Return ticks a step; a click on its circle does the same.
        controller.toggleStepDraft(controller.stepDrafts[0].id)
        // Add a step.
        controller.newStepText = "proofread"
        controller.commitNewStep()
        XCTAssertEqual(controller.newStepText, "")
        XCTAssertEqual(controller.store.steps(of: essay.id).count, 3, "nothing is written while the box is open")

        controller.closeNotes()
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "find sources", "draft", "edit", "proofread"])
        XCTAssertNotNil(controller.store.steps(of: essay.id).first?.completedAt)
        XCTAssertEqual(undo?.undoActionName, "Edit Steps")
        controller.perform(.undo)
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "draft", "edit"],
                       "one undo step takes the whole session back")
    }

    func testBackspaceInAnEmptyStepDeletesItAndTheArrowsWalkTheLines() {
        let (controller, essay, _) = essay()
        controller.perform(.openNotes)
        let lines = controller.stepDrafts.map(\.id)
        controller.setStepFocus(.step(lines[0]))
        XCTAssertTrue(controller.moveStepFocus(from: .step(lines[0]), by: 1))
        XCTAssertEqual(controller.stepFocus, .step(lines[1]))
        XCTAssertFalse(controller.moveStepFocus(from: .step(lines[0]), by: -1), "nothing above the first")
        XCTAssertTrue(controller.moveStepFocus(from: .step(lines[2]), by: 1))
        XCTAssertEqual(controller.stepFocus, .adder)
        XCTAssertTrue(controller.moveStepFocus(from: .adder, by: 1))
        XCTAssertNil(controller.stepFocus, "Down from Add a step goes into the notes")

        controller.deleteEmptyStep(lines[1])
        XCTAssertEqual(controller.stepDrafts.count, 3, "Backspace deletes only an empty step")
        controller.stepDrafts[1].title = ""
        controller.deleteEmptyStep(lines[1])
        XCTAssertEqual(controller.stepDrafts.map(\.title), ["outline", "edit"])
        XCTAssertEqual(controller.stepFocus, .step(lines[0]), "the line above takes the keyboard")
        controller.closeNotes()
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "edit"])
    }

    func testClosingTheBoxWithEveryStepTickedOffTicksTheTaskOff() {
        let (controller, essay, _) = essay()
        controller.perform(.openNotes)
        for line in controller.stepDrafts { controller.toggleStepDraft(line.id) }
        controller.closeNotes()
        XCTAssertNotNil(controller.store.task(id: essay.id)?.completedAt)
        controller.perform(.undo)
        XCTAssertNil(controller.store.task(id: essay.id)?.completedAt)
    }

    func testAStepTypedButNotEnteredIsKeptWhenTheBoxCloses() {
        let (controller, essay, _) = essay()
        controller.perform(.openNotes)
        controller.newStepText = "proofread"
        controller.closeNotes()
        XCTAssertEqual(controller.store.steps(of: essay.id).last?.title, "proofread")
    }

    func testClosingAnUntouchedBoxRecordsNothing() {
        let (controller, _, _) = essay()
        controller.perform(.openNotes)
        controller.closeNotes()
        XCTAssertFalse(undo?.canUndo ?? true)
    }

    func testBackspaceInAnEmptyAddAStepGoesBackToTheLastStepAndUpFromTheNotesComesIn() {
        let (controller, _, _) = essay()
        controller.perform(.openNotes)
        controller.setStepFocus(.adder)
        XCTAssertTrue(controller.leaveEmptyAdder())
        XCTAssertEqual(controller.stepFocus, controller.stepDrafts.last.map { .step($0.id) })
        controller.newStepText = "half typed"
        XCTAssertFalse(controller.leaveEmptyAdder(), "Backspace deletes text first")
        controller.setStepFocus(nil)
        controller.moveUpFromNotes()
        XCTAssertEqual(controller.stepFocus, .adder)
        controller.newStepText = ""
        controller.closeNotes()
    }

    func testClosingTheBoxKeepsAStepTheOtherMacAddedWhileItWasOpen() {
        let (controller, essay, _) = essay()
        controller.perform(.openNotes)
        let late = controller.store.addStep(to: essay.id, title: "added on the other Mac")
        controller.stepDrafts[0].title = "outline, again"
        controller.closeNotes()
        XCTAssertNotNil(late.flatMap { controller.store.task(id: $0.id) })
        XCTAssertEqual(controller.store.steps(of: essay.id).count, 4)
    }

    func testTurnIntoPageIsOfferedOnlyForATitleThatNamesAPage() {
        let task = AppFixtures.task("!!!")
        let controller = makeController(tasks: [task])
        controller.store.selectedTaskID = task.id
        controller.store.focus = .browsing
        XCTAssertFalse(controller.canPerform(.turnIntoPage))
    }

    // MARK: - Today's next step

    func testSpaceOnATodayRowTicksItsNextStepAndTheLastTicksTheTask() {
        let (controller, essay, steps) = essay()
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        XCTAssertNotNil(controller.store.task(id: steps[0].id)?.completedAt, "Space ticks the next step")
        XCTAssertNil(controller.store.task(id: essay.id)?.completedAt)
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        XCTAssertNotNil(controller.store.task(id: essay.id)?.completedAt, "the last step ticks the task")
        controller.perform(.undo)
        XCTAssertNil(controller.store.task(id: essay.id)?.completedAt)
        XCTAssertNil(controller.store.task(id: steps[2].id)?.completedAt)
    }

    func testSpaceElsewhereTicksTheTaskItself() {
        let (controller, essay, steps) = essay()
        controller.perform(.show(.upcoming))
        controller.perform(.show(.today))
        controller.store.filterText = "essay"
        controller.store.selectedTaskID = essay.id
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        XCTAssertNotNil(controller.store.task(id: essay.id)?.completedAt, "in a search a row is its task")
        XCTAssertNil(controller.store.task(id: steps[0].id)?.completedAt)
    }

    // MARK: - Turn into Page

    func testTurnIntoPageMakesThePageAndShowsIt() {
        let (controller, essay, steps) = essay()
        XCTAssertTrue(controller.canPerform(.turnIntoPage))
        controller.perform(.turnIntoPage)
        XCTAssertEqual(controller.store.destination, .page("history-essay"))
        XCTAssertEqual(controller.store.page("history-essay")?.title, "history essay")
        XCTAssertTrue(steps.allSatisfy { controller.store.task(id: $0.id)?.parentID == nil })
        XCTAssertEqual(controller.store.task(id: essay.id)?.title, "history essay #history-essay")
        controller.perform(.undo)
        XCTAssertNil(controller.store.page("history-essay"))
        XCTAssertEqual(controller.store.steps(of: essay.id).count, 3)
    }
}
