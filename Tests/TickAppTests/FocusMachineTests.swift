import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The three-state machine's transition table and its one rule: single-letter commands
/// are legal only while browsing.
final class FocusMachineTests: XCTestCase {
    private let taskID = UUID()

    // MARK: Transitions

    func testCaptureIsReachableFromEveryState() {
        for mode in modes {
            XCTAssertEqual(FocusMachine.next(mode, on: .focusCapture), .capturing, "from \(mode)")
        }
    }

    func testReturnInTheCaptureFieldKeepsFocusThere() {
        XCTAssertEqual(FocusMachine.next(.capturing, on: .captureCommitted), .capturing)
    }

    func testEscapeInTheCaptureFieldHandsTheKeyboardToTheList() {
        XCTAssertEqual(FocusMachine.next(.capturing, on: .captureDismissed), .browsing)
    }

    func testOnlyTheListCanStartAnInlineEdit() {
        XCTAssertEqual(
            FocusMachine.next(.browsing, on: .beginEditing(taskID: taskID)),
            .editing(taskID: taskID)
        )
        // The capture bar cannot jump straight into editing a row.
        XCTAssertEqual(FocusMachine.next(.capturing, on: .beginEditing(taskID: taskID)), .capturing)
    }

    func testEndingAnEditReturnsToBrowsing() {
        XCTAssertEqual(FocusMachine.next(.editing(taskID: taskID), on: .editingEnded), .browsing)
    }

    func testEndingAnEditThatWasNotHappeningIsAnIdentity() {
        XCTAssertEqual(FocusMachine.next(.capturing, on: .editingEnded), .capturing)
        XCTAssertEqual(FocusMachine.next(.browsing, on: .editingEnded), .browsing)
    }

    func testEveryTransitionLandsInOneOfTheThreeStates() {
        let events: [FocusEvent] = [
            .focusCapture, .captureCommitted, .captureDismissed,
            .beginEditing(taskID: taskID), .editingEnded, .focusList,
        ]
        for mode in modes {
            for event in events {
                let next = FocusMachine.next(mode, on: event)
                XCTAssertTrue(modes.contains(next), "\(mode) + \(event) escaped the machine")
            }
        }
    }

    // MARK: The one rule

    func testSingleLetterCommandsAreLegalOnlyWhileBrowsing() {
        for shortcut in DateShortcut.allCases {
            let action = AppAction.schedule(shortcut)
            XCTAssertTrue(FocusMachine.allows(action, in: .browsing), "\(shortcut)")
            XCTAssertFalse(FocusMachine.allows(action, in: .capturing), "\(shortcut)")
            XCTAssertFalse(FocusMachine.allows(action, in: .editing(taskID: taskID)), "\(shortcut)")
        }
        XCTAssertTrue(FocusMachine.allows(.openDatePopover, in: .browsing))
        XCTAssertFalse(FocusMachine.allows(.openDatePopover, in: .capturing))
        XCTAssertFalse(FocusMachine.allows(.openDatePopover, in: .editing(taskID: taskID)))
    }

    func testEveryRowCommandRequiresBrowsing() {
        let rowCommands: [AppAction] = [
            .toggleComplete, .beginInlineEdit, .deleteSelection,
            .moveSelection(delta: 1), .moveWithinSection(delta: -1),
            .nudge(days: 1), .nudge(days: -7), .openDatePopover,
        ] + DateShortcut.allCases.map { AppAction.schedule($0) }

        for action in rowCommands {
            XCTAssertTrue(action.requiresBrowsing, "\(action)")
            XCTAssertFalse(FocusMachine.allows(action, in: .editing(taskID: taskID)), "\(action)")
        }
    }

    func testCaptureCommandsAreLegalOnlyWhileCapturing() {
        for action in [AppAction.commitCapture(verbatim: false), .commitCapture(verbatim: true), .clearCaptureAndBrowse] {
            XCTAssertTrue(FocusMachine.allows(action, in: .capturing), "\(action)")
            XCTAssertFalse(FocusMachine.allows(action, in: .browsing), "\(action)")
            XCTAssertFalse(FocusMachine.allows(action, in: .editing(taskID: taskID)), "\(action)")
        }
    }

    func testEditCommandsAreLegalOnlyWhileEditing() {
        for action in [AppAction.commitInlineEdit, .cancelInlineEdit] {
            XCTAssertTrue(FocusMachine.allows(action, in: .editing(taskID: taskID)), "\(action)")
            XCTAssertFalse(FocusMachine.allows(action, in: .browsing), "\(action)")
            XCTAssertFalse(FocusMachine.allows(action, in: .capturing), "\(action)")
        }
    }

    func testGlobalCommandsAreLegalEverywhere() {
        for action in [AppAction.focusCapture, .beginFilter] {
            for mode in modes {
                XCTAssertTrue(FocusMachine.allows(action, in: mode), "\(action) in \(mode)")
            }
        }
    }

    /// `Cmd-Z` belongs to the field editor while a title is being edited. An enabled menu
    /// item's key equivalent is matched before the field ever sees the key, so undo has
    /// to be illegal here or typing a title and pressing `Cmd-Z` reverts the last task
    /// command - and the row it removes can be the row being edited.
    func testUndoAndRedoAreIllegalDuringAnInlineEdit() {
        for action in [AppAction.undo, .redo] {
            XCTAssertFalse(FocusMachine.allows(action, in: .editing(taskID: taskID)), "\(action)")
            XCTAssertTrue(FocusMachine.allows(action, in: .browsing), "\(action)")
            // The capture bar's half-typed case needs text the machine cannot see, so it
            // is `AppController.canPerform` that refuses there.
            XCTAssertTrue(FocusMachine.allows(action, in: .capturing), "\(action)")
        }
    }

    // MARK: Helpers

    private var modes: [FocusMode] {
        [.capturing, .browsing, .editing(taskID: taskID)]
    }
}
