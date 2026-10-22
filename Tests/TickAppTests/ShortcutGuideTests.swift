import Carbon.HIToolbox
import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The shortcut sheet is a promise about the keyboard. These tests hold it to that
/// promise in both directions: every chord it lists does what it says, and every command
/// the keyboard can reach is listed.
final class ShortcutGuideTests: XCTestCase {
    private let taskID = UUID()

    // MARK: The table matches the router

    func testEveryListedChordResolvesToItsActionInEveryListedContext() {
        for entry in ShortcutGuide.entries {
            XCTAssertFalse(entry.bindings.isEmpty, entry.description)
            for binding in entry.bindings where !binding.isSystemWide {
                XCTAssertFalse(binding.contexts.isEmpty, entry.description)
                for context in binding.contexts {
                    let mode = context.focusMode(editing: taskID)
                    XCTAssertEqual(
                        KeyRouter.action(for: binding.chord, in: mode, hasSelection: !binding.withoutSelection),
                        binding.action,
                        "\(entry.description): \(binding.chord.capLabel) in \(mode)"
                    )
                }
            }
        }
    }

    /// Quick Capture is not routed by ``KeyRouter``, so it is held to the chord
    /// ``GlobalHotKey`` actually registers.
    func testTheSystemWideRowIsTheRegisteredQuickCaptureChord() throws {
        let systemWide = ShortcutGuide.entries.flatMap(\.bindings).filter(\.isSystemWide)
        let binding = try XCTUnwrap(systemWide.first)
        XCTAssertEqual(systemWide.count, 1)
        XCTAssertEqual(binding.chord.capLabel, "⌃⌥T")
        XCTAssertTrue(binding.contexts.isEmpty)
        XCTAssertEqual(AppFlavor.standard.quickCaptureCombo.keyCode, UInt32(kVK_ANSI_T))
        XCTAssertEqual(AppFlavor.standard.quickCaptureCombo.modifiers, UInt32(controlKey | optionKey))
    }

    /// Brute force over the keys the router distinguishes: whatever the keyboard can
    /// reach must be on the sheet, except typing a letter into capture, which is not a
    /// shortcut, and closing the sheet, which the sheet's own header names.
    func testEveryCommandTheKeyboardCanReachIsListed() {
        let listed = Set(ShortcutGuide.entries.flatMap(\.bindings).map(\.action))
        for action in reachableActions(showingShortcuts: false) {
            if case .typeIntoCapture = action { continue }
            XCTAssertTrue(listed.contains(action), "\(action) works but is not on the sheet")
        }
        XCTAssertEqual(reachableActions(showingShortcuts: true), [.hideShortcutSheet, .toggleShortcutSheet])
    }

    func testTheGroupsAreTheFiveInOrderAndNoneIsEmpty() {
        XCTAssertEqual(ShortcutGroup.allCases.map(\.title), ["Adding", "Moving around", "Dates", "Editing", "Study"])
        for group in ShortcutGroup.allCases {
            XCTAssertFalse(ShortcutGuide.entries(in: group).isEmpty, group.title)
        }
    }

    func testEntriesAreUniqueAndNoChordIsListedTwiceInOneContext() {
        let ids = ShortcutGuide.entries.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count)

        var seen: Set<String> = []
        for binding in ShortcutGuide.entries.flatMap(\.bindings) {
            for context in binding.contexts {
                let key = "\(binding.chord)|\(context)|\(binding.withoutSelection)"
                XCTAssertTrue(seen.insert(key).inserted, "\(binding.chord.capLabel) listed twice in \(context)")
            }
        }
    }

    func testTheDateLettersMatchTheDateMenu() {
        let dates = ShortcutGuide.entries(in: .dates).flatMap(\.bindings)
        for shortcut in DateShortcut.allCases {
            let binding = dates.first { $0.action == .schedule(shortcut) }
            XCTAssertEqual(binding?.chord.capLabel, String(shortcut.key).uppercased(), "\(shortcut)")
        }
    }

    // MARK: Key cap text

    func testKeyCapLabelsUseAppleModifierGlyphsInAppleOrder() {
        XCTAssertEqual(KeyChord.letter("n", .command).capLabel, "⌘N")
        XCTAssertEqual(KeyChord.letter("t").capLabel, "T")
        XCTAssertEqual(KeyChord(.return, .option).capLabel, "⌥↩")
        XCTAssertEqual(KeyChord(.rightArrow, [.command, .shift]).capLabel, "⇧⌘→")
        XCTAssertEqual(KeyChord.letter("z", [.command, .shift]).capLabel, "⇧⌘Z")
        XCTAssertEqual(KeyChord(.delete, .command).capLabel, "⌘⌫")
        XCTAssertEqual(KeyChord(.escape).capLabel, "Esc")
        XCTAssertEqual(KeyChord(.space).capLabel, "Space")
        XCTAssertEqual(KeyChord(.return, [.control, .option, .shift, .command]).capLabel, "⌃⌥⇧⌘↩")
        // The character already implies Shift.
        XCTAssertEqual(KeyChord(.character("?"), .shift).capLabel, "?")
    }

    // MARK: Helpers

    private func reachableActions(showingShortcuts: Bool) -> Set<AppAction> {
        let keys: [KeyChord.Key] = [
            .upArrow, .downArrow, .leftArrow, .rightArrow, .space, .return, .escape, .delete, .tab,
        ] + "abcdefghijklmnopqrstuvwxyz?/.,;'[]-=`1234567890".map { KeyChord.Key.character($0) }
        let flags: [KeyModifiers] = [.command, .shift, .option, .control]
        let modifierSets: [KeyModifiers] = (0..<16).map { bits in
            flags.enumerated().reduce(into: KeyModifiers()) { set, flag in
                if bits & (1 << flag.offset) != 0 { set.insert(flag.element) }
            }
        }
        var reached: Set<AppAction> = []
        for key in keys {
            for modifiers in modifierSets {
                for context in ShortcutContext.allCases {
                    let chord = KeyChord(key, modifiers)
                    let mode = context.focusMode(editing: taskID)
                    if let action = KeyRouter.action(
                        for: chord, in: mode, hasSelection: true, showingShortcuts: showingShortcuts
                    ) {
                        reached.insert(action)
                    }
                }
            }
        }
        return reached
    }
}
