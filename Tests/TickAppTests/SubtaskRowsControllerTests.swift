import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Subtask rows through the controller, as the keys and the row menu reach them: the
/// arrows walk them, `Space` ticks one, `Return` edits one in place, `Cmd-Delete` deletes
/// one, `Cmd-Up` / `Cmd-Down` reorder one among its siblings, `Cmd-I` opens its task's
/// notes, and nothing that dates a row runs on one. A task's own row ticks the task.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles.
@MainActor
final class SubtaskRowsControllerTests: XCTestCase {
    private var undo: UndoManager?

    /// Today holding `history essay` with three subtasks, then `call mom`, the essay
    /// selected and the list holding the keyboard.
    private func essay() -> (AppController, TickTask, [TickTask], TickTask) {
        let today = AppFixtures.date(2026, 9, 22)
        let essay = AppFixtures.task("history essay", dueAt: today, sortKey: 0)
        let call = AppFixtures.task("call mom", dueAt: today, sortKey: SortKey.gap)
        let made = AppFixtures.store(tasks: [essay, call])
        // `TaskStore.undoManager` is weak, so the test has to hold the manager itself.
        undo = made.undo
        let controller = AppController(store: made.store)
        let steps = ["outline", "draft", "edit"].compactMap { controller.store.addStep(to: essay.id, title: $0) }
        undo?.removeAllActions()
        controller.store.selectedTaskID = essay.id
        controller.store.focus = .browsing
        return (controller, essay, steps, call)
    }

    private func selectedTitle(_ controller: AppController) -> String? {
        controller.selectedTask?.title
    }

    // MARK: - Moving around

    func testTheArrowsWalkThroughSubtaskRowsInOrder() {
        let (controller, _, _, _) = essay()
        var walked: [String?] = []
        for _ in 0..<4 {
            XCTAssertTrue(controller.handle(KeyChord(.downArrow)))
            walked.append(selectedTitle(controller))
        }
        XCTAssertEqual(walked, ["outline", "draft", "edit", "call mom"])
        XCTAssertTrue(controller.handle(KeyChord(.upArrow)))
        XCTAssertEqual(selectedTitle(controller), "edit", "Up from the next task lands on the last subtask")
    }

    // MARK: - Ticking

    func testSpaceTicksASubtaskAndTheLastOneTicksItsTaskInOneUndoStep() {
        let (controller, essay, steps, _) = essay()
        for step in steps {
            controller.store.selectedTaskID = step.id
            XCTAssertTrue(controller.handle(KeyChord(.space)))
        }
        XCTAssertTrue(steps.allSatisfy { controller.store.task(id: $0.id)?.completedAt != nil })
        XCTAssertNotNil(controller.store.task(id: essay.id)?.completedAt, "the last subtask ticks off its task")
        XCTAssertEqual(undo?.undoActionName, "Complete")

        controller.perform(.undo)
        XCTAssertNil(controller.store.task(id: essay.id)?.completedAt, "one undo reopens the task")
        XCTAssertNil(controller.store.task(id: steps[2].id)?.completedAt, "and the subtask with it")
        XCTAssertNotNil(controller.store.task(id: steps[1].id)?.completedAt)
    }

    /// The subtasks are on screen, so a task's own row stands for the task, in Today as
    /// everywhere: `Space` ticks the task and leaves its subtasks as they are.
    func testSpaceOnATaskInTodayTicksTheTaskItself() {
        let (controller, essay, steps, _) = essay()
        XCTAssertEqual(controller.store.destination, .today)
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        XCTAssertNotNil(controller.store.task(id: essay.id)?.completedAt)
        XCTAssertTrue(steps.allSatisfy { controller.store.task(id: $0.id)?.completedAt == nil })
    }

    // MARK: - Editing and deleting

    func testReturnEditsASubtaskInPlaceAndKeepsItsWordsAsTyped() {
        let (controller, _, steps, _) = essay()
        controller.store.selectedTaskID = steps[1].id
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        XCTAssertEqual(controller.store.focus, .editing(taskID: steps[1].id))
        XCTAssertEqual(controller.inlineEditText, "draft")

        controller.inlineEditText = "draft by friday"
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        let step = controller.store.task(id: steps[1].id)
        XCTAssertEqual(step?.title, "draft by friday", "a subtask's words are never read as a date")
        XCTAssertNil(step?.deadlineAt)
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertEqual(undo?.undoActionName, "Edit Title")
    }

    func testCommandDeleteRemovesASubtaskAsOneUndoStepAndSelectsTheNextRow() {
        let (controller, essay, steps, _) = essay()
        controller.store.selectedTaskID = steps[1].id
        XCTAssertTrue(controller.handle(KeyChord(.delete, .command)))
        XCTAssertNil(controller.store.task(id: steps[1].id))
        XCTAssertNotNil(controller.store.task(id: essay.id), "its task stays")
        XCTAssertEqual(controller.store.selectedTaskID, steps[2].id, "the row below takes its place")

        controller.perform(.undo)
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.id), steps.map(\.id))
        XCTAssertFalse(undo?.canUndo ?? true, "one undo step")
    }

    func testCommandArrowsReorderASubtaskAmongItsSiblings() {
        let (controller, essay, steps, _) = essay()
        controller.store.selectedTaskID = steps[0].id
        XCTAssertTrue(controller.handle(KeyChord(.downArrow, .command)))
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["draft", "outline", "edit"])
        XCTAssertEqual(controller.store.selectedTaskID, steps[0].id, "the selection moves with it")
        XCTAssertTrue(controller.handle(KeyChord(.upArrow, .command)))
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "draft", "edit"])
    }

    // MARK: - What a subtask does not have

    func testCommandIOnASubtaskOpensItsTasksNotes() {
        let (controller, essay, steps, _) = essay()
        controller.store.selectedTaskID = steps[1].id
        XCTAssertTrue(controller.handle(KeyChord.letter("i", .command)))
        XCTAssertEqual(controller.notesTaskID, essay.id, "a subtask has no notes: its task's open")
        controller.notesDraft = "rubric at example.edu"
        controller.closeNotes()
        XCTAssertEqual(controller.store.task(id: essay.id)?.notes, "rubric at example.edu")
        XCTAssertNil(controller.store.task(id: steps[1].id)?.notes)
        XCTAssertEqual(controller.store.selectedTaskID, steps[1].id)
    }

    func testDateKeysAndTheDatePopoverDoNothingOnASubtask() {
        let (controller, _, steps, _) = essay()
        controller.store.selectedTaskID = steps[1].id
        let before = controller.store.tasks
        for letter in ["t", "m", "w", "n", "x", "d"] {
            XCTAssertFalse(controller.handle(KeyChord.letter(Character(letter))), "\(letter) acts on a subtask")
        }
        XCTAssertFalse(controller.handle(KeyChord(.rightArrow, .command)))
        XCTAssertNil(controller.datePopoverTaskID, "no popover opens with no date cell to point at")
        XCTAssertFalse(controller.canPerform(.openDatePopover), "the Date menu's items are off too")
        XCTAssertFalse(controller.canPerform(.schedule(.today)))
        XCTAssertEqual(controller.store.tasks, before)
        XCTAssertEqual(controller.captureText, "", "nor does a date key start a capture")
    }

    /// VoiceOver names the row a checkbox ticks, so a list of subtasks is not a column of
    /// identical "Mark as done" buttons.
    func testACheckboxNamesItsRowForVoiceOver() {
        XCTAssertEqual(RowCheckbox.accessibilityLabel(title: "draft", isDone: false), "Mark draft as done")
        XCTAssertEqual(RowCheckbox.accessibilityLabel(title: "draft", isDone: true), "Mark draft as not done")
    }

    /// A task's checkbox says the title its row shows, without the tags drawn beside it; a
    /// title that is nothing but tags is shown and named whole, never as "Mark  as done".
    /// A subtask's row shows its title as typed, and its checkbox says that.
    func testACheckboxNamesARowWhoseTitleIsOnlyTagsByItsTags() {
        func label(_ title: String) -> String {
            RowCheckbox.accessibilityLabel(title: TaskRowView.shownTitle(of: AppFixtures.task(title)), isDone: false)
        }
        XCTAssertEqual(label("math pset #school"), "Mark math pset as done")
        XCTAssertEqual(label("#school"), "Mark #school as done")
        XCTAssertEqual(label("#school #math"), "Mark #school #math as done")
        XCTAssertEqual(RowCheckbox.accessibilityLabel(title: "#reading", isDone: true), "Mark #reading as not done")
    }

    func testASubtasksRowMenuOffersOnlyWhatASubtaskHas() {
        let (controller, essay, steps, _) = essay()
        let menu = controller.rowMenu(for: steps[0]).map { $0.map(\.action) }
        XCTAssertEqual(menu, [[.toggleComplete, .beginInlineEdit], [.deleteSelection]])
        let taskMenu = controller.rowMenu(for: essay).flatMap { $0 }.map(\.action)
        XCTAssertTrue(taskMenu.contains(.openNotes) && taskMenu.contains(.openDatePopover), "a task's menu is as before")

        controller.rowMenuPresenter.perform(.toggleComplete, steps[0].id)
        XCTAssertNotNil(controller.store.task(id: steps[0].id)?.completedAt)
        XCTAssertEqual(controller.store.selectedTaskID, steps[0].id)
    }
}
