import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The whole keyboard table from the spec, locked down one row at a time.
final class KeyRouterTests: XCTestCase {
    private let taskID = UUID()

    private func action(_ chord: KeyChord, _ mode: FocusMode, selection: Bool = true) -> AppAction? {
        KeyRouter.action(for: chord, in: mode, hasSelection: selection)
    }

    // MARK: Capture

    func testCaptureKeys() {
        XCTAssertEqual(action(KeyChord(.return), .capturing), .commitCapture(verbatim: false))
        XCTAssertEqual(action(KeyChord(.return, .option), .capturing), .commitCapture(verbatim: true))
        XCTAssertEqual(action(KeyChord(.escape), .capturing), .clearCaptureAndBrowse)
    }

    func testCommandNAndCommandFWorkInEveryState() {
        for mode in [FocusMode.capturing, .browsing, .editing(taskID: taskID)] {
            XCTAssertEqual(action(.letter("n", .command), mode), .focusCapture, "\(mode)")
            XCTAssertEqual(action(.letter("f", .command), mode), .beginFilter, "\(mode)")
        }
    }

    /// `Cmd-1` and `Cmd-2` were the Day and Tag groupings; `Cmd-1` to `Cmd-3` are the
    /// Inbox, Today and Study now, `Cmd-4` through `Cmd-9` the numbered pages, and
    /// `Control-Command-S` shows or hides the sidebar, from any focus.
    func testTheViewAndSidebarKeysWorkInEveryState() {
        for mode in [FocusMode.capturing, .browsing, .editing(taskID: taskID)] {
            XCTAssertEqual(action(.letter("1", .command), mode), .show(.inbox), "\(mode)")
            XCTAssertEqual(action(.letter("2", .command), mode), .show(.today), "\(mode)")
            XCTAssertEqual(action(.letter("3", .command), mode), .show(.study), "\(mode)")
            XCTAssertEqual(action(.letter("s", [.control, .command]), mode), .toggleSidebar, "\(mode)")
            for digit in "456789" {
                XCTAssertEqual(action(.letter(digit, .command), mode), .showPage(number: digit.wholeNumberValue!), "\(digit) in \(mode)")
            }
            XCTAssertEqual(action(.letter("n", [.command, .shift]), mode), .newPage, "\(mode)")
        }
        XCTAssertNil(action(.letter("s", .command), .browsing), "Command-S alone is not the sidebar")
        XCTAssertNil(action(.letter("1", [.command, .option]), .browsing))
        XCTAssertNil(action(.letter("0", .command), .browsing), "there is no page 0")
        // Only ASCII digits: another script's digit that reads as 4 to 9 opens no page.
        for digit: Character in ["\u{0664}", "\u{FF14}", "\u{09EB}", "\u{096F}"] {
            XCTAssertNotNil(digit.wholeNumberValue)
            XCTAssertNil(action(.letter(digit, .command), .browsing), "\(digit)")
        }
        XCTAssertNil(action(.letter("3", [.command, .shift]), .browsing))
    }

    func testUndoAndRedo() {
        XCTAssertEqual(action(.letter("z", .command), .browsing), .undo)
        XCTAssertEqual(action(.letter("z", [.command, .shift]), .browsing), .redo)
    }

    // MARK: List

    func testSelectionKeys() {
        XCTAssertEqual(action(KeyChord(.upArrow), .browsing), .moveSelection(delta: -1))
        XCTAssertEqual(action(KeyChord(.downArrow), .browsing), .moveSelection(delta: 1))
        XCTAssertEqual(action(KeyChord(.space), .browsing), .toggleComplete)
        XCTAssertEqual(action(KeyChord(.return), .browsing), .beginInlineEdit)
    }

    func testMoveWithinSectionKeys() {
        XCTAssertEqual(action(KeyChord(.upArrow, .command), .browsing), .moveWithinSection(delta: -1))
        XCTAssertEqual(action(KeyChord(.downArrow, .command), .browsing), .moveWithinSection(delta: 1))
    }

    func testDeleteKey() {
        XCTAssertEqual(action(KeyChord(.delete, .command), .browsing), .deleteSelection)
        // Bare Delete must not destroy anything.
        XCTAssertNil(action(KeyChord(.delete), .browsing))
        // With no task selected, as in the Study view, which lists none, it is the picked
        // session's.
        XCTAssertEqual(KeyRouter.action(for: KeyChord(.delete, .command), in: .browsing, hasSelection: false), .deleteStudySession)
        XCTAssertNil(KeyRouter.action(for: KeyChord(.delete, .command), in: .capturing, hasSelection: false))
        XCTAssertNil(KeyRouter.action(for: KeyChord(.delete), in: .browsing, hasSelection: false))
    }

    func testNudgeKeys() {
        XCTAssertEqual(action(KeyChord(.leftArrow, .command), .browsing), .nudge(days: -1))
        XCTAssertEqual(action(KeyChord(.rightArrow, .command), .browsing), .nudge(days: 1))
        XCTAssertEqual(action(KeyChord(.leftArrow, [.command, .shift]), .browsing), .nudge(days: -7))
        XCTAssertEqual(action(KeyChord(.rightArrow, [.command, .shift]), .browsing), .nudge(days: 7))
    }

    func testDateLetters() {
        XCTAssertEqual(action(.letter("t"), .browsing), .schedule(.today))
        XCTAssertEqual(action(.letter("m"), .browsing), .schedule(.tomorrow))
        XCTAssertEqual(action(.letter("w"), .browsing), .schedule(.thisWeekend))
        XCTAssertEqual(action(.letter("n"), .browsing), .schedule(.nextWeek))
        XCTAssertEqual(action(.letter("x"), .browsing), .schedule(.clear))
        XCTAssertEqual(action(.letter("d"), .browsing), .openDatePopover)
    }

    func testDateLettersAlsoFireWhenShiftIsHeld() {
        // Shift is not a command modifier: Shift-T is still the letter T.
        XCTAssertEqual(action(.letter("T", .shift), .browsing), .schedule(.today))
        XCTAssertEqual(action(.letter("D", .shift), .browsing), .openDatePopover)
    }

    func testAnyOtherLetterStartsACapture() {
        XCTAssertEqual(action(.letter("a"), .browsing), .typeIntoCapture("a"))
        XCTAssertEqual(action(.letter("b"), .browsing), .typeIntoCapture("b"))
        // The five date letters and D are commands, never captured text.
        for letter in ["t", "m", "w", "n", "x", "d"] {
            guard let character = letter.first else { return XCTFail("bad fixture") }
            XCTAssertNotEqual(action(.letter(character), .browsing), .typeIntoCapture(character))
        }
    }

    func testRowCommandsDeclineWithoutASelection() {
        for chord in [KeyChord.letter("t"), .letter("d")] {
            XCTAssertNil(action(chord, .browsing, selection: false), "\(chord)")
        }
        // `Cmd-Delete` turns to the Study view's picked session, which only the controller
        // can tell is there, and goes through when it is not (`SessionEditorTests`).
        XCTAssertEqual(action(KeyChord(.delete, .command), .browsing, selection: false), .deleteStudySession)
        // `Return` and `Space` turn to the Study view's clock in the same way, its Start or
        // Stop, and go through elsewhere (`StudyCardTests`).
        XCTAssertEqual(action(KeyChord(.return), .browsing, selection: false), .toggleStudy)
        XCTAssertEqual(action(KeyChord(.space), .browsing, selection: false), .toggleStudy)
        // Moving the selection still works: it picks the first row.
        XCTAssertEqual(action(KeyChord(.downArrow), .browsing, selection: false), .moveSelection(delta: 1))
    }

    // MARK: The rule that matters

    func testEverySingleLetterIsInertDuringAnInlineEdit() {
        for letter in ["t", "m", "w", "n", "x", "d"] {
            guard let character = letter.first else { return XCTFail("bad fixture") }
            XCTAssertNil(
                action(.letter(character), .editing(taskID: taskID)),
                "\(letter) must be inserted as text, not run as a command"
            )
            XCTAssertNil(
                action(.letter(Character(letter.uppercased()), .shift), .editing(taskID: taskID)),
                "\(letter.uppercased()) must be inserted as text, not run as a command"
            )
        }
    }

    /// The study timer took `Shift-Cmd-T` and no single letter: every letter, bare or with
    /// Shift, in every focus, still means what it meant before. `T` is still Today's date
    /// key in the list, and typed text everywhere else.
    func testTheTimerChangedNoSingleLetter() {
        func before(_ letter: Character, in mode: FocusMode) -> AppAction? {
            guard mode == .browsing else { return nil }
            if let shortcut = DateShortcut.forKey(letter) { return .schedule(shortcut) }
            return letter == "d" ? .openDatePopover : .typeIntoCapture(letter)
        }
        for mode in [FocusMode.capturing, .browsing, .editing(taskID: taskID)] {
            for letter in "abcdefghijklmnopqrstuvwxyz" {
                let capital = Character(letter.uppercased())
                for chord in [KeyChord.letter(letter), .letter(capital), .letter(letter, .shift), .letter(capital, .shift)] {
                    XCTAssertEqual(action(chord, mode), before(letter, in: mode), "\(chord) in \(mode)")
                }
            }
        }
    }

    func testEverySingleLetterIsInertWhileCapturing() {
        for letter in ["t", "m", "w", "n", "x", "d"] {
            guard let character = letter.first else { return XCTFail("bad fixture") }
            XCTAssertNil(action(.letter(character), .capturing), "\(letter)")
        }
    }

    func testSpaceAndArrowsAreInertDuringAnInlineEdit() {
        for chord in [KeyChord(.space), KeyChord(.upArrow), KeyChord(.downArrow), KeyChord(.leftArrow), KeyChord(.rightArrow)] {
            XCTAssertNil(action(chord, .editing(taskID: taskID)), "\(chord)")
        }
    }

    // MARK: The shortcut sheet

    func testQuestionMarkTogglesTheShortcutSheetOnlyWhileBrowsing() {
        let question = KeyChord(.character("?"), .shift)
        XCTAssertEqual(action(question, .browsing), .toggleShortcutSheet)
        XCTAssertEqual(action(question, .browsing, selection: false), .toggleShortcutSheet)
        // Layouts that type `?` without Shift still mean the same character.
        XCTAssertEqual(action(KeyChord(.character("?")), .browsing), .toggleShortcutSheet)
        // In a text field `?` is punctuation, not a command.
        XCTAssertNil(action(question, .capturing))
        XCTAssertNil(action(question, .editing(taskID: taskID)))
        XCTAssertNil(action(KeyChord(.character("?"), [.shift, .command]), .browsing))
        // Plain `/` is not `?`, and not a capture letter either.
        XCTAssertNil(action(KeyChord(.character("/")), .browsing))
    }

    func testWhileTheSheetIsOpenOnlyEscAndQuestionMarkMeanAnything() {
        func sheet(_ chord: KeyChord) -> AppAction? {
            KeyRouter.action(for: chord, in: .browsing, hasSelection: true, showingShortcuts: true)
        }
        XCTAssertEqual(sheet(KeyChord(.escape)), .hideShortcutSheet)
        XCTAssertEqual(sheet(KeyChord(.character("?"), .shift)), .toggleShortcutSheet)
        let inert: [KeyChord] = [
            .letter("t"), .letter("m"), .letter("w"), .letter("n"), .letter("x"), .letter("d"), .letter("a"),
            KeyChord(.space), KeyChord(.return), KeyChord(.upArrow), KeyChord(.downArrow),
            KeyChord(.upArrow, .command), KeyChord(.leftArrow, .command), KeyChord(.delete, .command),
            .letter("z", .command), .letter("n", .command), .letter("f", .command), KeyChord(.escape, .option),
        ]
        for chord in inert {
            XCTAssertNil(sheet(chord), "\(chord) reached the list behind the sheet")
        }
    }

    func testOnlyTwoKeysDoAnythingDuringAnInlineEdit() {
        XCTAssertEqual(action(KeyChord(.return), .editing(taskID: taskID)), .commitInlineEdit)
        XCTAssertEqual(action(KeyChord(.escape), .editing(taskID: taskID)), .cancelInlineEdit)
        // Option-Return inserts a newline in the field rather than committing.
        XCTAssertNil(action(KeyChord(.return, .option), .editing(taskID: taskID)))
    }
}
