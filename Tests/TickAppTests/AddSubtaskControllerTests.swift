import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The add row a task's `+` opens, through the controller, as the keys reach it: `Return`
/// adds a subtask, its words kept as typed, and leaves an empty row open under it;
/// `Return` on an empty row or `Esc` closes it; each subtask is one undo step, and `Cmd-Z`
/// in the empty row takes back the last one, never anything older; the window moving on
/// keeps a typed draft as a subtask; single letters and the arrows stay in the row.
///
/// The `+` itself, the click on it and typing into the row are proved in a mounted window
/// by ``AddSubtaskRowTests``.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles.
@MainActor
final class AddSubtaskControllerTests: XCTestCase {
    private var undo: UndoManager?

    /// Today holding `history essay` with two subtasks, then `call mom`, then a ticked-off
    /// `water the plants`; `call mom` selected and the list holding the keyboard.
    private func today() -> (AppController, essay: TickTask, steps: [TickTask], call: TickTask, done: TickTask) {
        let day = AppFixtures.date(2026, 9, 22)
        let essay = AppFixtures.task("history essay", dueAt: day, sortKey: 0)
        let call = AppFixtures.task("call mom", dueAt: day, sortKey: SortKey.gap)
        let water = AppFixtures.task("water the plants", dueAt: day, sortKey: SortKey.gap * 2)
        let made = AppFixtures.store(tasks: [essay, call, water])
        // `TaskStore.undoManager` is weak, so the test has to hold the manager itself.
        undo = made.undo
        let controller = AppController(store: made.store)
        let steps = ["outline", "draft"].compactMap { controller.store.addStep(to: essay.id, title: $0) }
        controller.store.toggleComplete(water.id)
        undo?.removeAllActions()
        controller.store.selectedTaskID = call.id
        controller.store.focus = .browsing
        let done = controller.store.task(id: water.id) ?? water
        return (controller, essay, steps, call, done)
    }

    private func titles(_ controller: AppController, of task: TickTask) -> [String] {
        controller.store.steps(of: task.id).map(\.title)
    }

    // MARK: - Opening

    func testThePlusOpensAnEmptyRowHoldingTheKeyboardAndSelectsItsTask() throws {
        let (controller, essay, _, _, _) = today()
        controller.beginAddingSubtask(to: essay.id)

        let draft = try XCTUnwrap(controller.subtaskDraft)
        XCTAssertEqual(draft.parentID, essay.id)
        XCTAssertEqual(controller.store.focus, .editing(taskID: draft.rowID), "the focus machine knows the row holds the keyboard")
        XCTAssertNil(controller.store.task(id: draft.rowID), "the row is no task until Return adds it")
        XCTAssertEqual(controller.inlineEditText, "")
        XCTAssertEqual(controller.store.selectedTaskID, essay.id)
        XCTAssertTrue(controller.store.isInteracting, "a day roll waits while the row is open")
        XCTAssertFalse(controller.store.canUndo, "opening the row is no change")
    }

    func testNoAddRowOpensUnderASubtaskOrATickedOffTask() {
        let (controller, _, steps, _, done) = today()
        controller.beginAddingSubtask(to: steps[0].id)
        XCTAssertNil(controller.subtaskDraft, "a subtask has no subtasks")
        controller.beginAddingSubtask(to: done.id)
        XCTAssertNil(controller.subtaskDraft, "a ticked-off task is reopened before it takes more to do")
        XCTAssertEqual(controller.store.focus, .browsing)
    }

    // MARK: - Return and Esc

    func testReturnAddsTheSubtaskAsTypedAndOpensAnotherUnderIt() throws {
        let (controller, essay, _, _, _) = today()
        controller.beginAddingSubtask(to: essay.id)
        let row = try XCTUnwrap(controller.subtaskDraft?.rowID)

        controller.inlineEditText = "  edit by friday  "
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft", "edit by friday"], "added last, its words kept")
        let added = try XCTUnwrap(controller.store.steps(of: essay.id).last)
        XCTAssertNil(added.deadlineAt, "a subtask's words are never read as a date")
        XCTAssertNil(added.dueAt)
        XCTAssertEqual(undo?.undoActionName, "Add Subtask")
        XCTAssertEqual(controller.store.focus, .editing(taskID: row), "the row stays open, under the subtask just added")
        XCTAssertEqual(controller.subtaskDraft?.parentID, essay.id)
        XCTAssertEqual(controller.inlineEditText, "", "and empty")

        controller.inlineEditText = "print it"
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft", "edit by friday", "print it"])
        XCTAssertEqual(controller.store.selectedTaskID, essay.id, "the task stays selected")
    }

    func testReturnOnAnEmptyRowClosesItAndAddsNothing() {
        let (controller, essay, _, _, _) = today()
        for empty in ["", "   "] {
            controller.beginAddingSubtask(to: essay.id)
            controller.inlineEditText = empty
            XCTAssertTrue(controller.handle(KeyChord(.return)))
            XCTAssertNil(controller.subtaskDraft, "\(empty.debugDescription) closes the row")
            XCTAssertEqual(controller.store.focus, .browsing)
            XCTAssertFalse(controller.store.isInteracting)
            XCTAssertEqual(titles(controller, of: essay), ["outline", "draft"])
            XCTAssertFalse(controller.store.canUndo)
        }
        XCTAssertEqual(controller.store.selectedTaskID, essay.id, "the list keeps the keyboard on the task")
    }

    func testEscClosesTheRowAndDropsWhatWasTyped() {
        let (controller, essay, _, _, _) = today()
        controller.beginAddingSubtask(to: essay.id)
        controller.inlineEditText = "find sources"
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        XCTAssertNil(controller.subtaskDraft)
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft"])
        XCTAssertEqual(controller.inlineEditText, "")
        XCTAssertFalse(controller.store.isInteracting)
    }

    // MARK: - Undo

    func testEachSubtaskIsOneUndoStepAndCommandZInTheEmptyRowTakesBackTheLast() {
        let (controller, essay, _, _, _) = today()
        controller.beginAddingSubtask(to: essay.id)
        for title in ["edit", "print it"] {
            controller.inlineEditText = title
            XCTAssertTrue(controller.handle(KeyChord(.return)))
        }

        XCTAssertTrue(controller.canPerform(.undo), "the empty row has no text to undo")
        XCTAssertTrue(controller.handle(KeyChord.letter("z", .command)))
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft", "edit"], "one subtask per step")
        XCTAssertNotNil(controller.subtaskDraft, "the row stays open for the next")

        controller.inlineEditText = "pri"
        XCTAssertFalse(controller.canPerform(.undo), "with text typed, Cmd-Z is the field's")
        XCTAssertFalse(controller.handle(KeyChord.letter("z", .command)), "the key goes to the field")
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft", "edit"])

        controller.inlineEditText = ""
        XCTAssertTrue(controller.handle(KeyChord.letter("z", .command)))
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft"])
        XCTAssertFalse(controller.handle(KeyChord.letter("z", .command)), "nothing older to undo")
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft"])

        XCTAssertTrue(controller.handle(KeyChord.letter("z", [.command, .shift])))
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft", "edit"], "redo brings it back")
    }

    /// `Cmd-Z` in the empty row reaches only the subtasks this opening of the row added:
    /// never what came before it, such as a task ticked off just before, and not past
    /// the last of its own once they are all taken back.
    func testCommandZInTheEmptyRowTakesBackOnlyTheSubtasksItAdded() {
        let (controller, essay, _, call, _) = today()
        XCTAssertTrue(controller.handle(KeyChord(.space)), "call mom is ticked off")
        XCTAssertEqual(controller.store.task(id: call.id)?.isCompleted, true)

        controller.beginAddingSubtask(to: essay.id)
        XCTAssertFalse(controller.canPerform(.undo), "a row that has added nothing reaches nothing")
        XCTAssertFalse(controller.handle(KeyChord.letter("z", .command)), "the key goes to the field")
        XCTAssertEqual(controller.store.task(id: call.id)?.isCompleted, true, "the tick before the row stays")

        controller.inlineEditText = "edit"
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        XCTAssertTrue(controller.handle(KeyChord.letter("z", .command)))
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft"], "its own subtask is taken back")
        XCTAssertFalse(controller.canPerform(.undo), "and nothing older")
        XCTAssertFalse(controller.handle(KeyChord.letter("z", .command)))
        XCTAssertEqual(controller.store.task(id: call.id)?.isCompleted, true)
        XCTAssertNotNil(controller.subtaskDraft, "the row stays open")

        XCTAssertTrue(controller.handle(KeyChord.letter("z", [.command, .shift])), "Cmd-Shift-Z brings it back")
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft", "edit"])
        XCTAssertFalse(controller.canPerform(.redo), "and only it")

        // Closed and opened again, the row reaches none of its earlier subtasks.
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        controller.beginAddingSubtask(to: essay.id)
        XCTAssertFalse(controller.handle(KeyChord.letter("z", .command)))
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft", "edit"])
    }

    /// Once anything else is the history's last step, the row lets the history be: `Cmd-Z`
    /// there would take back that, not the row's subtask.
    func testCommandZInTheEmptyRowLetsTheHistoryBeOnceSomethingElseCameLast() {
        let (controller, essay, _, call, _) = today()
        controller.beginAddingSubtask(to: essay.id)
        controller.inlineEditText = "edit"
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        // Any other step while the row is open, as a change made elsewhere would be.
        controller.store.toggleComplete(call.id)
        XCTAssertFalse(controller.canPerform(.undo))
        XCTAssertFalse(controller.handle(KeyChord.letter("z", .command)))
        XCTAssertEqual(controller.store.task(id: call.id)?.isCompleted, true)
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft", "edit"])
        XCTAssertNotNil(controller.subtaskDraft)
    }

    /// A capture made just before the row opened is out of its reach, so `Cmd-Z` there
    /// can never take away the very task the row adds to.
    func testCommandZInAFreshRowLeavesTheTaskItAddsTo() {
        let (controller, _, _, _, _) = today()
        controller.captureText = "plan the trip"
        controller.store.focus = .capturing
        controller.perform(.commitCapture(verbatim: false))
        guard let trip = controller.store.tasks.first(where: { $0.title == "plan the trip" }) else {
            return XCTFail("the capture landed nowhere")
        }
        controller.beginAddingSubtask(to: trip.id)
        XCTAssertFalse(controller.handle(KeyChord.letter("z", .command)))
        XCTAssertNotNil(controller.store.task(id: trip.id), "the capture stays")
        XCTAssertEqual(controller.subtaskDraft?.parentID, trip.id, "and the row stays open under it")
    }

    // MARK: - Ticking off

    /// The row never stays open under a ticked-off task. Its task's row menu moves on from
    /// it first, as any click away does, keeping a typed draft as a subtask before the tick;
    /// `Space` and the Task menu's Complete wait while the row holds the keyboard. A click on
    /// a checkbox is proved in a mounted window by ``AddSubtaskRowTests``.
    func testTickingTheTaskOffFromItsMenuKeepsTheDraftAndClosesTheRow() {
        for draft in ["find sources", ""] {
            let (controller, essay, _, _, _) = today()
            controller.beginAddingSubtask(to: essay.id)
            controller.inlineEditText = draft
            XCTAssertFalse(controller.canPerform(.toggleComplete), "the Task menu's Complete waits for the row")
            XCTAssertFalse(controller.handle(KeyChord(.space)), "Space is typed into the row")

            controller.rowMenuPresenter.perform(.toggleComplete, essay.id)
            XCTAssertEqual(controller.store.task(id: essay.id)?.isCompleted, true)
            XCTAssertEqual(titles(controller, of: essay), draft.isEmpty ? ["outline", "draft"] : ["outline", "draft", draft],
                           "kept first, or nothing added: \(draft.debugDescription)")
            XCTAssertNil(controller.subtaskDraft)
            XCTAssertEqual(controller.store.focus, .browsing)
            XCTAssertFalse(controller.store.isInteracting)
        }
    }

    // MARK: - Keys in the row

    func testSingleLettersSpaceAndArrowsStayInTheRow() throws {
        let (controller, essay, _, _, _) = today()
        controller.beginAddingSubtask(to: essay.id)
        let row = try XCTUnwrap(controller.subtaskDraft?.rowID)
        let before = controller.store.tasks
        let keys = ["t", "m", "w", "n", "x", "d", "?", "a"].map { KeyChord.letter(Character($0)) }
            + [KeyChord(.space), KeyChord(.upArrow), KeyChord(.downArrow), KeyChord(.delete, .command)]
        for key in keys {
            XCTAssertFalse(controller.handle(key), "\(key) was taken from the row")
        }
        XCTAssertEqual(controller.store.tasks, before)
        XCTAssertEqual(controller.store.focus, .editing(taskID: row), "Up and Down move the caret, as in an inline edit")
        XCTAssertEqual(controller.store.selectedTaskID, essay.id)
        XCTAssertEqual(controller.captureText, "")
        XCTAssertFalse(controller.isShowingShortcuts)
    }

    // MARK: - Moving on

    /// Clicking elsewhere, another list, the capture field, `Cmd-F`, a menu, another `+`,
    /// a date cell, Quick Capture: each keeps a typed draft as a subtask, as a click away
    /// from an inline edit keeps its title, and closes the row.
    func testMovingOnKeepsTheDraftAsASubtaskAndClosesTheRow() {
        let routes: [(String, (AppController, TickTask) -> Void)] = [
            ("a click on another row", { controller, call in
                InlineEditor(controller: controller).finish()
                controller.setFocus(.browsing)
                controller.store.selectedTaskID = call.id
            }),
            ("Cmd-1, the list on screen", { controller, _ in XCTAssertTrue(controller.handle(KeyChord.letter("1", .command))) }),
            ("Cmd-2, another list", { controller, _ in XCTAssertTrue(controller.handle(KeyChord.letter("2", .command))) }),
            ("Cmd-N or a click in the capture field", { controller, _ in XCTAssertTrue(controller.handle(KeyChord.letter("n", .command))) }),
            ("Cmd-F", { controller, _ in XCTAssertTrue(controller.handle(KeyChord.letter("f", .command))) }),
            ("the row menu on another row", { controller, call in controller.rowMenuPresenter.perform(.toggleComplete, call.id) }),
            ("another task's +", { controller, call in controller.beginAddingSubtask(to: call.id) }),
            ("a date cell", { controller, call in controller.requestDatePopover(for: call.id) }),
            ("Help > Keyboard Shortcuts", { controller, _ in controller.perform(.showShortcutSheet) }),
            ("Quick Capture", { controller, _ in controller.summonCapture() }),
        ]
        for (name, moveOn) in routes {
            let (controller, essay, _, call, _) = today()
            controller.beginAddingSubtask(to: essay.id)
            controller.inlineEditText = "find sources"

            moveOn(controller, call)

            XCTAssertEqual(titles(controller, of: essay), ["outline", "draft", "find sources"], "\(name): the draft was lost")
            XCTAssertNotEqual(controller.subtaskDraft?.parentID, essay.id, "\(name): the row stayed open")
            if controller.subtaskDraft == nil {
                XCTAssertNil(controller.store.focus.editingTaskID, "\(name): left the focus in the row")
                XCTAssertFalse(controller.store.isInteracting, "\(name): stranded the row's interaction")
            }
        }
    }

    func testMovingOnFromAnEmptyRowAddsNothing() {
        let (controller, essay, _, _, _) = today()
        controller.beginAddingSubtask(to: essay.id)
        XCTAssertTrue(controller.handle(KeyChord.letter("2", .command)))
        XCTAssertNil(controller.subtaskDraft)
        XCTAssertEqual(titles(controller, of: essay), ["outline", "draft"])
        XCTAssertFalse(controller.store.canUndo)
    }

    /// A click into the capture field or `Cmd-N` moves on from an inline edit of a title
    /// the same way: what was typed is kept, as a click on another row keeps it.
    func testCommandNMidInlineEditKeepsTheTitleTyped() {
        let (controller, _, _, call, _) = today()
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        XCTAssertEqual(controller.store.focus, .editing(taskID: call.id))
        controller.inlineEditText = "call mom back"
        XCTAssertTrue(controller.handle(KeyChord.letter("n", .command)))
        XCTAssertEqual(controller.store.task(id: call.id)?.title, "call mom back")
        XCTAssertEqual(controller.store.focus, .capturing)
        XCTAssertFalse(controller.store.isInteracting)
    }

    func testOpeningTheRowKeepsAHalfTypedCapture() {
        let (controller, essay, _, _, _) = today()
        controller.perform(.focusCapture)
        controller.captureText = "buy oat mi"
        controller.beginAddingSubtask(to: essay.id)
        XCTAssertNotNil(controller.subtaskDraft)
        XCTAssertEqual(controller.captureText, "buy oat mi", "the capture draft waits in its field")
        XCTAssertEqual(controller.inlineEditText, "", "and is not the row's")
    }
}
