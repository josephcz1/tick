import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Tick
@testable import TickCore

/// Quick Capture: `Control-Option-T` from anywhere on the Mac.
///
/// A real system-wide key press cannot be synthesised from a unit test, so this covers
/// the three parts around it: the focus half of the summon on ``AppController``, the
/// dispatch seam of ``GlobalHotKey``, and how the main window is picked.
@MainActor
final class QuickCaptureTests: XCTestCase {
    private var undo: UndoManager?

    private func makeController(tasks: [TickTask] = []) -> AppController {
        let made = AppFixtures.store(tasks: tasks)
        undo = made.undo
        return AppController(store: made.store)
    }

    // MARK: - The focus half

    func testFromBrowsingFocusesCaptureAndKeepsTheDraft() {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        controller.captureText = "call the bank tom"
        store.selectedTaskID = store.tasks.first?.id
        store.focus = .browsing

        controller.summonCapture()

        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(controller.captureText, "call the bank tom")
        XCTAssertEqual(store.selectedTaskID, store.tasks.first?.id, "the selection is not the summon's business")
        XCTAssertFalse(store.canUndo, "summoning registered an undo entry")
    }

    func testItClosesAnOpenShortcutSheetAndFocusesCapture() {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        store.focus = .browsing
        controller.perform(.showShortcutSheet)
        XCTAssertTrue(controller.isShowingShortcuts)

        controller.summonCapture()

        XCTAssertFalse(controller.isShowingShortcuts, "the sheet would otherwise refuse the focus change")
        XCTAssertEqual(store.focus, .capturing)
    }

    /// Capture wins over wherever the sheet would have handed the keyboard back.
    func testItClosesASheetOpenedFromTheFilterAndLandsInCapture() {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        store.focus = .browsing
        controller.perform(.beginFilter)
        store.filterText = "memo"
        controller.perform(.showShortcutSheet)

        controller.summonCapture()

        XCTAssertFalse(controller.isShowingShortcuts)
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertFalse(controller.isFilterActive)
    }

    /// The window comes forward even while saved tasks are loading, and a sheet left
    /// open from before would sit over it for no reason.
    func testItClosesTheShortcutSheetEvenWhileStorageIsUnavailable() {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        store.focus = .browsing
        controller.isPersistenceReady = false
        controller.perform(.showShortcutSheet)
        XCTAssertTrue(controller.isShowingShortcuts)

        controller.summonCapture()

        XCTAssertFalse(controller.isShowingShortcuts)
        XCTAssertEqual(store.focus, .browsing, "nothing else moves while storage is unavailable")
    }

    func testPressingItAgainWhileCapturingChangesNothing() {
        let controller = makeController()
        let store = controller.store
        controller.captureText = "half a thought"
        store.focus = .capturing

        controller.summonCapture()
        controller.summonCapture()

        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(controller.captureText, "half a thought")
        XCTAssertTrue(store.tasks.isEmpty, "a repeated summon added a task")
    }

    func testFromAnInlineEditCommitsTheEditAndKeepsTheCaptureDraft() throws {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        let task = try XCTUnwrap(store.tasks.first)
        controller.captureText = "buy milk"
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.beginInlineEdit)
        controller.inlineEditText = "write the memo draft"

        controller.summonCapture()

        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(store.task(id: task.id)?.title, "write the memo draft", "typed work was thrown away")
        XCTAssertEqual(controller.inlineEditText, "")
        XCTAssertEqual(controller.captureText, "buy milk")

        // The commit is the one undoable command, exactly as Return would have made it.
        store.focus = .browsing
        controller.perform(.undo)
        XCTAssertEqual(store.task(id: task.id)?.title, "write the memo")
    }

    func testFromAnInlineEditItClosesTheInteractionSoTheDayRollIsNotStranded() throws {
        let controller = makeController(tasks: [AppFixtures.task("write the memo")])
        let store = controller.store
        store.selectedTaskID = try XCTUnwrap(store.tasks.first).id
        store.focus = .browsing
        controller.perform(.beginInlineEdit)
        XCTAssertTrue(store.isInteracting)

        controller.summonCapture()

        XCTAssertFalse(store.isInteracting)
    }

    func testDismissesAnOpenDatePopoverWithoutApplyingIt() throws {
        let due = AppFixtures.date(2026, 9, 23)
        let controller = makeController(tasks: [AppFixtures.task("dentist", dueAt: due)])
        let store = controller.store
        let task = try XCTUnwrap(store.tasks.first)
        store.selectedTaskID = task.id
        store.focus = .browsing
        controller.perform(.openDatePopover)
        XCTAssertEqual(controller.datePopoverTaskID, task.id)
        XCTAssertTrue(controller.isMeasuringDatePopoverOpen, "precondition: the popover has not appeared yet")

        controller.summonCapture()

        XCTAssertNil(controller.datePopoverTaskID)
        XCTAssertFalse(controller.isMeasuringDatePopoverOpen, "the popover.open signpost was left open")
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, due)
    }

    func testClosesTheFilterSoTheCaretLandsInCaptureNotInTheFilter() {
        let controller = makeController()
        let store = controller.store
        controller.captureText = "draft"
        store.focus = .browsing
        controller.perform(.beginFilter)
        store.filterText = "memo"

        controller.summonCapture()

        XCTAssertFalse(controller.isFilterActive)
        XCTAssertEqual(store.filterText, "")
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(controller.captureText, "draft")
    }

    func testDoesNothingWhileStorageIsUnavailable() {
        let controller = makeController()
        let store = controller.store
        store.focus = .browsing
        controller.isPersistenceReady = false

        controller.summonCapture()

        XCTAssertEqual(store.focus, .browsing)
    }

    // MARK: - The hot key

    func testTheShortcutIsControlOptionT() {
        XCTAssertEqual(AppFlavor.standard.quickCaptureCombo.keyCode, UInt32(kVK_ANSI_T))
        XCTAssertEqual(AppFlavor.standard.quickCaptureCombo.modifiers, UInt32(controlKey | optionKey))
    }

    func testAPressReachesTheActionOnlyWhileRegistered() {
        // A chord nobody uses, so the test never collides with a running Tick or with
        // anything else on the machine. The real combo is checked above by value.
        let combo = GlobalHotKey.Combo(
            keyCode: UInt32(kVK_F19),
            modifiers: UInt32(cmdKey | optionKey | controlKey | shiftKey)
        )
        var presses = 0
        let hotKey = GlobalHotKey(combo) { presses += 1 }

        GlobalHotKey.fire(id: hotKey.hotKeyID)
        XCTAssertEqual(presses, 0, "an unregistered hot key fired")

        XCTAssertTrue(hotKey.register())
        XCTAssertTrue(hotKey.isRegistered)
        XCTAssertTrue(hotKey.register(), "registering twice is not idempotent")

        GlobalHotKey.fire(id: hotKey.hotKeyID)
        XCTAssertEqual(presses, 1)

        hotKey.unregister()
        XCTAssertFalse(hotKey.isRegistered)
        hotKey.unregister()

        GlobalHotKey.fire(id: hotKey.hotKeyID)
        XCTAssertEqual(presses, 1, "a press after unregister still fired")
    }

    func testTwoHotKeysNeverShareAnID() {
        let first = GlobalHotKey(AppFlavor.standard.quickCaptureCombo) {}
        let second = GlobalHotKey(AppFlavor.standard.quickCaptureCombo) {}
        XCTAssertNotEqual(first.hotKeyID, second.hotKeyID)
    }

    // MARK: - The window half

    func testPicksTheMainWindowOnlyWhileItIsOnScreenOrInTheDock() {
        _ = NSApplication.shared
        let other = window(identifier: "com.apple.SwiftUI.settings")
        let main = window(identifier: "\(AppEnvironment.mainWindowID)-AppWindow-1")

        XCTAssertNil(AppEnvironment.mainWindow(in: [other, main]), "a closed main window was picked")

        main.orderFrontRegardless()
        other.orderFrontRegardless()
        XCTAssertTrue(AppEnvironment.mainWindow(in: [other, main]) === main)

        main.close()
        other.close()
    }

    private func window(identifier: String) -> NSWindow {
        let window = OffScreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(identifier)
        return window
    }
}
