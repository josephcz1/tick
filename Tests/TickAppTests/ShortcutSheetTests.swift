import AppKit
import Foundation
import SwiftUI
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

    /// Help ▸ Keyboard Shortcuts mid-capture, then `Esc`: the caret goes back to the
    /// capture field, so the next letter the user types is text and not a command.
    func testTheHelpMenuOpensTheSheetFromTheCaptureFieldAndEscapeHandsTheKeyboardBack() {
        let (controller, task) = makeController()
        let store = controller.store
        controller.perform(.focusCapture)
        controller.captureText = "call mom"
        XCTAssertTrue(controller.canPerform(.showShortcutSheet))

        controller.perform(.showShortcutSheet)

        XCTAssertTrue(controller.isShowingShortcuts)
        XCTAssertEqual(store.focus, .browsing, "the list takes the keyboard so Esc reaches the sheet")
        XCTAssertEqual(controller.captureText, "call mom")
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        XCTAssertFalse(controller.isShowingShortcuts)
        XCTAssertEqual(store.focus, .capturing, "closing the sheet must hand the keyboard back to capture")
        XCTAssertEqual(controller.captureText, "call mom")

        // The `t` of " tomorrow" belongs to the field, not to the selected row.
        XCTAssertFalse(controller.handle(.letter("t")), "t must fall through to the capture field")
        XCTAssertEqual(store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 22))
        XCTAssertFalse(store.canUndo)
    }

    /// `?` again and a click outside hand the keyboard back the same way `Esc` does.
    func testEveryWayOfClosingTheSheetRestoresCaptureFocus() {
        let closers: [(String, (AppController) -> Void)] = [
            ("escape", { XCTAssertTrue($0.handle(KeyChord(.escape))) }),
            ("question mark", { XCTAssertTrue($0.handle(KeyChord(.character("?"), .shift))) }),
            ("click outside", { $0.perform(.hideShortcutSheet) }),
        ]
        for (name, close) in closers {
            let (controller, _) = makeController()
            controller.perform(.focusCapture)
            controller.captureText = "half typed"
            controller.perform(.showShortcutSheet)

            close(controller)

            XCTAssertFalse(controller.isShowingShortcuts, name)
            XCTAssertEqual(controller.store.focus, .capturing, name)
            XCTAssertEqual(controller.captureText, "half typed", name)
        }
    }

    /// Opened from the filter field, it goes back to the filter field with the filter
    /// still applied, not to the capture bar.
    func testClosingTheSheetOpenedFromTheFilterReturnsToTheFilter() {
        let (controller, _) = makeController()
        let store = controller.store
        controller.perform(.beginFilter)
        store.filterText = "memo"

        controller.perform(.showShortcutSheet)
        controller.perform(.hideShortcutSheet)

        XCTAssertEqual(store.focus, .capturing)
        XCTAssertTrue(controller.isFilterActive)
        XCTAssertEqual(store.filterText, "memo")
    }

    /// Opened with `?` from the list, it leaves the list holding the keyboard.
    func testClosingTheSheetOpenedFromTheListKeepsTheListFocused() {
        let (controller, task) = makeController()
        XCTAssertTrue(controller.handle(question))
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertTrue(controller.handle(.letter("m")), "the list's keys work straight away")
        XCTAssertEqual(controller.store.task(id: task.id)?.dueAt, AppFixtures.date(2026, 9, 23))
    }

    /// A capture that opened the sheet once does not pull the keyboard back to capture
    /// the next time the sheet is opened from the list.
    func testTheRememberedFocusIsForgottenOnceTheSheetCloses() {
        let (controller, _) = makeController()
        controller.perform(.focusCapture)
        controller.perform(.showShortcutSheet)
        controller.perform(.hideShortcutSheet)
        controller.perform(.clearCaptureAndBrowse)

        XCTAssertTrue(controller.handle(question))
        XCTAssertTrue(controller.handle(KeyChord(.escape)))

        XCTAssertEqual(controller.store.focus, .browsing)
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

        // The edit is over, so there is nothing to go back to: the list keeps the keyboard.
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertFalse(store.isInteracting)
    }

    func testTheSheetDoesNotStackOnTheDatePopover() {
        let (controller, _) = makeController()
        XCTAssertTrue(controller.handle(.letter("d")))
        XCTAssertFalse(controller.canPerform(.showShortcutSheet))
        XCTAssertFalse(controller.canPerform(.toggleShortcutSheet))
    }

    // MARK: - Layout

    /// The space the overlay offers the card in a window of `size`: the window less the
    /// sheet's margin on every side.
    private func space(inWindow size: CGSize) -> CGSize {
        CGSize(width: size.width - Theme.shortcutSheetMargin * 2, height: size.height - Theme.shortcutSheetMargin * 2)
    }

    private func cardSize(in space: CGSize) -> CGSize {
        NSHostingController(rootView: ShortcutSheetCard()).sizeThatFits(in: space)
    }

    /// At the 420 x 640 minimum the list is taller than the window, so the card must stop
    /// at the margins and scroll inside, not spill to within a few points of the edges.
    func testAtTheMinimumWindowTheCardKeepsItsMarginsAndScrolls() {
        let minimum = CGSize(width: Theme.windowMinWidth, height: Theme.windowMinHeight)
        let available = space(inWindow: minimum)
        let natural = cardSize(in: CGSize(width: available.width, height: 10_000))
        XCTAssertGreaterThan(natural.height, available.height, "precondition: the list is taller than the minimum window")

        let card = cardSize(in: available)

        XCTAssertEqual(card.height, available.height, accuracy: 0.5, "the card must fill the space and scroll")
        XCTAssertLessThanOrEqual(card.width, available.width)
    }

    /// In a window with room to spare the card is exactly as tall as its content.
    func testInATallWindowTheCardHugsItsContent() {
        let available = space(inWindow: CGSize(width: Theme.windowMinWidth, height: 1_000))
        let natural = cardSize(in: CGSize(width: available.width, height: 10_000))

        let card = cardSize(in: available)

        XCTAssertLessThan(card.height, available.height)
        XCTAssertEqual(card.height, natural.height, accuracy: 0.5)
        XCTAssertEqual(card.width, Theme.shortcutSheetMaxWidth, accuracy: 0.5)
    }

    func testTheSheetCanBeReadWhileSavedTasksAreStillLoading() {
        let (controller, _) = makeController()
        controller.isPersistenceReady = false
        XCTAssertTrue(controller.canPerform(.showShortcutSheet))
        controller.perform(.showShortcutSheet)
        XCTAssertTrue(controller.isShowingShortcuts)
    }
}
