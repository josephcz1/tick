import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The shortcut sheet through ``AppController``, the path the key surface, the Help
/// menu and the dimmed backdrop all take.
@MainActor
final class ShortcutSheetTests: XCTestCase {
    private var undo: UndoManager?
    private let question = KeyChord(.character("?"), .shift)

    /// A controller browsing with one selected, dated task.
    private func makeController() -> (AppController, TickTask) {
        let made = AppFixtures.store(tasks: [AppFixtures.task("write the memo", dueAt: AppFixtures.date(2026, 9, 22))])
        undo = made.undo
        let controller = AppController(store: made.store)
        let task = made.store.tasks[0]
        made.store.selectedTaskID = task.id
        made.store.focus = .browsing
        return (controller, task)
    }

    func testQuestionMarkWhileBrowsingOpensAndClosesTheSheet() {
        let (controller, _) = makeController()
        XCTAssertTrue(controller.handle(question))
        XCTAssertTrue(controller.isShowingShortcuts)
        XCTAssertTrue(controller.handle(question))
        XCTAssertFalse(controller.isShowingShortcuts)
    }

    func testEscapeAndAClickOutsideCloseTheSheet() {
        let (controller, _) = makeController()
        controller.perform(.showShortcutSheet)
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        XCTAssertFalse(controller.isShowingShortcuts)

        controller.perform(.showShortcutSheet)
        // The backdrop's tap.
        controller.perform(.hideShortcutSheet)
        XCTAssertFalse(controller.isShowingShortcuts)
    }

    /// Mirrors the date popover: nothing acts on the list hidden behind the sheet.
    func testNoOtherCommandRunsWhileTheSheetIsOpen() {
        let (controller, task) = makeController()
        let store = controller.store
        controller.perform(.showShortcutSheet)
        let before = store.tasks

        for letter in ["t", "m", "w", "n", "x", "d", "a"] {
            guard let character = letter.first else { return XCTFail("bad fixture") }
            XCTAssertFalse(controller.handle(.letter(character)), letter)
        }
        for chord in [KeyChord(.space), KeyChord(.return), KeyChord(.downArrow),
                      KeyChord(.rightArrow, .command), KeyChord(.delete, .command)] {
            XCTAssertFalse(controller.handle(chord), "\(chord)")
        }
        // Menu items are refused too, so their key equivalents fall through.
        let menuActions: [AppAction] = [
            .focusCapture, .beginFilter, .undo, .deleteSelection, .schedule(.tomorrow),
            .nudge(days: 1), .clearDone, .openDatePopover, .showShortcutSheet,
        ]
        for action in menuActions {
            XCTAssertFalse(controller.canPerform(action), "\(action)")
        }
        // A stray click on a row's controls is refused as well.
        controller.requestDatePopover(for: task.id)
        controller.beginInlineEdit(for: task.id)
        controller.deleteTask(task.id)

        XCTAssertEqual(store.tasks, before)
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertNil(controller.datePopoverTaskID)
        XCTAssertEqual(controller.captureText, "")
        XCTAssertFalse(store.canUndo)
        XCTAssertTrue(controller.isShowingShortcuts)

        controller.perform(.hideShortcutSheet)
        XCTAssertTrue(controller.handle(.letter("m")), "the list works again once the sheet closes")
        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 23))
    }

    func testQuestionMarkIsTypedLiterallyInTheCaptureField() {
        let (controller, _) = makeController()
        controller.perform(.focusCapture)
        controller.captureText = "why"
        XCTAssertFalse(controller.handle(question), "the field must receive the ?")
        XCTAssertFalse(controller.isShowingShortcuts)
        XCTAssertEqual(controller.store.focus, .capturing)
    }

    func testQuestionMarkIsTypedLiterallyInAnInlineEdit() {
        let (controller, task) = makeController()
        controller.perform(.beginInlineEdit)
        XCTAssertFalse(controller.handle(question), "the title must receive the ?")
        XCTAssertFalse(controller.isShowingShortcuts)
        XCTAssertEqual(controller.store.focus, .editing(taskID: task.id))
    }

    func testTheHelpMenuOpensTheSheetFromTheCaptureFieldKeepingTheDraft() {
        let (controller, _) = makeController()
        controller.perform(.focusCapture)
        controller.captureText = "half typed"
        XCTAssertTrue(controller.canPerform(.showShortcutSheet))

        controller.perform(.showShortcutSheet)

        XCTAssertTrue(controller.isShowingShortcuts)
        XCTAssertEqual(controller.store.focus, .browsing, "the list takes the keyboard so Esc reaches the sheet")
        XCTAssertEqual(controller.captureText, "half typed")
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        XCTAssertFalse(controller.isShowingShortcuts)
        XCTAssertEqual(controller.captureText, "half typed")
    }

    func testTheHelpMenuDuringAnInlineEditCommitsTheEditFirst() {
        let (controller, task) = makeController()
        let store = controller.store
        controller.perform(.beginInlineEdit)
        controller.inlineEditText = "write the memo properly"

        controller.perform(.showShortcutSheet)

        XCTAssertTrue(controller.isShowingShortcuts)
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertEqual(store.task(id: task.id)?.title, "write the memo properly")
        // The edit's interaction is closed, so a day roll is not deferred forever.
        XCTAssertFalse(store.isInteracting)
    }

    func testTheSheetDoesNotStackOnTheDatePopover() {
        let (controller, _) = makeController()
        XCTAssertTrue(controller.handle(.letter("d")))
        XCTAssertFalse(controller.canPerform(.showShortcutSheet))
        XCTAssertFalse(controller.canPerform(.toggleShortcutSheet))
    }

    func testTheSheetCanBeReadWhileSavedTasksAreStillLoading() {
        let (controller, _) = makeController()
        controller.isPersistenceReady = false
        XCTAssertTrue(controller.canPerform(.showShortcutSheet))
        controller.perform(.showShortcutSheet)
        XCTAssertTrue(controller.isShowingShortcuts)
    }
}
