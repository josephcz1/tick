import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The handoff from the list to the capture field, in a real window.
///
/// `docs/known-issues.md` recorded this as unfixed: typing a task while the list has
/// focus swallowed the first letter, so `zebra task tomorrow` became `ebra task`.
///
/// It survived two review passes and 334 unit tests because the defect is not in the
/// key router, which is correct, nor in the controller, which is correct. It is in the
/// handoff between SwiftUI's `@FocusState` and AppKit's first responder, and nothing
/// short of a mounted view tree with a live field editor can see it.
///
/// `NativeEvidenceTests` cannot catch it either: its surface omits `RootView`'s
/// `.focused` and `.onKeyPress` wiring and calls `makeFirstResponder` by hand, which
/// skips the exact transition under test. ``FocusHandoffSurface`` below restores that
/// wiring so the transition is exercised the way a user triggers it.
@MainActor
final class CaptureFocusHandoffTests: XCTestCase {
    // MARK: - Harness

    private var window: NSWindow!
    private var host: NSHostingView<FocusHandoffSurface>!
    private var controller: AppController!

    override func setUp() async throws {
        try await mount()
    }

    /// Mounts the real view tree in a real window, optionally seeded with rows.
    private func mount(tasks: [TickTask] = []) async throws {
        _ = NSApplication.shared
        window?.close()

        controller = AppController(store: AppFixtures.store(tasks: tasks).store)

        host = NSHostingView(rootView: FocusHandoffSurface(controller: controller))
        window = OffScreenWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        await settle()
    }

    override func tearDown() async throws {
        window?.close()
        window = nil
        host = nil
        controller = nil
    }

    /// Lets SwiftUI's focus updates and AppKit's responder changes both land.
    ///
    /// The bug is a race between the two, so a single run-loop turn is not enough:
    /// the responder is taken back on a later turn than the one that granted it.
    private func settle() async {
        for _ in 0..<8 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private var captureField: NSTextField {
        get throws {
            try XCTUnwrap(
                descendants(host)
                    .compactMap { $0 as? NSTextField }
                    .first { $0.placeholderString == "What needs doing?" },
                "The capture field must be mounted"
            )
        }
    }

    /// Types `text` the way a user does: the first key goes to the list, which is what
    /// triggers the handoff, and the rest go to whatever now owns the keyboard.
    private func typeFromList(_ text: String) async throws {
        controller.perform(.clearCaptureAndBrowse)
        await settle()
        XCTAssertEqual(controller.store.focus, .browsing, "Precondition: the list has focus")

        let first = try XCTUnwrap(text.first)
        XCTAssertTrue(
            controller.handle(KeyChord(.character(first))),
            "The list must consume the first letter and hand off to the capture field"
        )
        await settle()

        let editor = try XCTUnwrap(
            captureField.currentEditor() as? NSTextView,
            "After the handoff the capture field must own the keyboard. Without a field "
                + "editor there is nothing for the remaining keystrokes to reach."
        )
        editor.insertText(String(text.dropFirst()), replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
    }

    // MARK: - The regression

    /// The bug, spelled out end to end.
    func testTypingFromTheListKeepsTheFirstLetter() async throws {
        try await typeFromList("zebra task tomorrow")

        XCTAssertEqual(
            controller.captureText,
            "zebra task tomorrow",
            "The letter that triggered the handoff must survive it"
        )
    }

    /// The seeded letter has to reach the field itself, not just the controller.
    ///
    /// This is the assertion that localises the defect: `captureText` was always
    /// correct, and the field was always empty, so the next keystroke overwrote it.
    func testTheSeededLetterReachesTheFieldEditor() async throws {
        controller.perform(.clearCaptureAndBrowse)
        await settle()

        XCTAssertTrue(controller.handle(KeyChord(.character("z"))))
        await settle()

        XCTAssertEqual(controller.captureText, "z", "The controller receives the letter")
        XCTAssertEqual(try captureField.stringValue, "z", "and so must the field")
    }

    /// The field must genuinely hold the keyboard, not merely display the text.
    func testTheCaptureFieldOwnsTheKeyboardAfterHandoff() async throws {
        controller.perform(.clearCaptureAndBrowse)
        await settle()

        XCTAssertTrue(controller.handle(KeyChord(.character("z"))))
        await settle()

        let field = try captureField
        let editor = try XCTUnwrap(field.currentEditor(), "The field must have a live field editor")
        XCTAssertTrue(
            window.firstResponder === editor,
            "SwiftUI's focus update must not take the responder back off the field"
        )
    }

    /// Commits through the real field, so the parser sees what the user actually typed.
    func testTypingFromTheListCommitsTheWholeSentence() async throws {
        try await typeFromList("zebra task tomorrow")

        try captureField.currentEditor()?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle()

        XCTAssertEqual(controller.store.tasks.count, 1)
        let task = try XCTUnwrap(controller.store.tasks.first)
        XCTAssertEqual(task.title, "zebra task")
        XCTAssertEqual(task.dueAt, AppFixtures.date(2026, 9, 23), "tomorrow, parsed from the full sentence")
    }

    // MARK: - The shortcut sheet hands the keyboard back

    /// Types `text` one key at a time, delivering each key where AppKit would: to the
    /// capture field's editor while it is the first responder, otherwise to the window's
    /// key surface, which is what `RootView.onKeyPress` hands to the controller.
    private func typeWhereTheKeyboardIs(_ text: String) throws {
        for character in text {
            if let editor = try captureField.currentEditor() as? NSTextView, window.firstResponder === editor {
                editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            } else {
                controller.handle(KeyChord(character == " " ? .space : .character(character)))
            }
        }
    }

    /// Type in capture, open Help ▸ Keyboard Shortcuts, `Esc`, keep typing. Before the
    /// fix the list kept the keyboard after `Esc`, so the space completed the selected
    /// row and the `t` of "tomorrow" rescheduled it.
    func testClosingTheShortcutSheetLetsTheUserKeepTypingTheCapture() async throws {
        let task = TickTask(
            title: "renew passport",
            dueAt: AppFixtures.date(2026, 9, 24),
            plannedFor: AppFixtures.date(2026, 9, 24),
            createdAt: AppFixtures.now,
            updatedAt: AppFixtures.now
        )
        try await mount(tasks: [task])
        controller.store.selectedTaskID = task.id
        controller.perform(.focusCapture)
        await settle()
        try typeWhereTheKeyboardIs("call mom")
        await settle()
        XCTAssertEqual(controller.captureText, "call mom", "precondition: typed into capture")

        controller.perform(.showShortcutSheet)
        await settle()
        XCTAssertTrue(controller.isShowingShortcuts)
        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        await settle()

        XCTAssertTrue(
            try window.firstResponder === captureField.currentEditor(),
            "closing the sheet must put the caret back in the capture field"
        )
        try typeWhereTheKeyboardIs(" tomorrow")
        await settle()

        XCTAssertEqual(controller.captureText, "call mom tomorrow")
        XCTAssertEqual(try captureField.stringValue, "call mom tomorrow")
        XCTAssertEqual(controller.store.task(id: task.id), task, "a typed letter acted on the selected row")
    }

    // MARK: - The notes box

    /// The notes box is a popover with a window of its own, so its text view is never the
    /// main window's first responder and the capture field never has to wait for it to
    /// take the keyboard: opened from the row's note icon while the capture field holds
    /// a draft, the box keeps the keyboard however many updates run, and the draft stays.
    /// This is why the capture field no longer defers taking the keyboard back from
    /// another text view; that deferral was for the page notes and the checklist, both
    /// gone, which lived in the main window.
    func testTheNotesBoxKeepsTheKeyboardWhenOpenedWhileCaptureHoldsADraft() async throws {
        var task = AppFixtures.task("email Dieter", dueAt: AppFixtures.date(2026, 9, 22))
        task.notes = "dieter@stanford.edu"
        try await mount(tasks: [task])
        controller.perform(.focusCapture)
        await settle()
        try typeWhereTheKeyboardIs("call mom")
        await settle()
        XCTAssertTrue(try window.firstResponder === captureField.currentEditor(), "precondition: capture has the keyboard")

        controller.requestNotes(for: task.id)
        await settle()
        let box = try XCTUnwrap(NSApp.windows.first { candidate in
            candidate !== window && candidate.isVisible && descendants(candidate.contentView ?? NSView()).contains { $0 is NotesNSTextView }
        }, "the notes box opened")
        for _ in 0..<3 { await settle() }
        XCTAssertTrue(box.firstResponder is NotesNSTextView, "the box keeps the keyboard")
        XCTAssertEqual(controller.store.focus, .browsing, "the capture field gave the keyboard up")
        XCTAssertEqual(controller.captureText, "call mom", "the draft is kept")

        controller.closeNotes()
        await settle()
    }

    // MARK: - A long line

    /// A line too long for the field keeps its end and its caret in view as the field
    /// changes width under it. A fast burst of keys changes the capture chip over and
    /// over, each change taking width from the field; AppKit cut the text being typed
    /// back to the field's width at every change and only let it out again at the next
    /// key, so after the last key the end of the line was gone behind the chip.
    ///
    /// AppKit cuts the text back that way only in the key window, which a test's window
    /// never is, so the test does what it does: the text is cut to the field's width,
    /// and then the field changes width.
    func testALongLineKeepsItsEndInViewAsTheFieldNarrows() async throws {
        controller.perform(.focusCapture)
        await settle()
        let field = try captureField
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "the capture bar holds the keyboard")
        editor.insertText("a1b2c3d4e5f6g7h8i9j0 k1l2m3n4o5p6q7r8s9t0 u1v2w3x4y5z6a7b8c9d0 e1f2g3h4i5j6k7l8m9n0",
                          replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()

        let clip = try XCTUnwrap(editor.superview)
        editor.frame = NSRect(origin: clip.convert(field.bounds.origin, from: field),
                              size: NSSize(width: field.bounds.width, height: editor.frame.height))
        field.setFrameSize(NSSize(width: field.frame.width - 12, height: field.frame.height))

        let layout = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        let glyphs = layout.glyphRange(for: container)
        let last = layout.boundingRect(forGlyphRange: NSRange(location: NSMaxRange(glyphs) - 1, length: 1), in: container)
        let caret = editor.convert(NSPoint(x: last.maxX + editor.textContainerOrigin.x, y: last.midY), to: nil).x
        let shown = field.convert(field.bounds, to: nil)
        XCTAssertGreaterThan(editor.frame.width, shown.width + 100, "the text being typed spans the whole line")
        XCTAssertLessThanOrEqual(caret, shown.maxX + 2, "the caret after the last letter is at the field's end: \(caret) in \(shown)")
        XCTAssertGreaterThan(caret, shown.maxX - 40, "the line is scrolled to it")
    }

    // MARK: - What the fix must not break

    /// Date shortcuts must still act on the row rather than starting a capture.
    func testDateShortcutsStillRescheduleInsteadOfCapturing() async throws {
        let task = TickTask(
            title: "renew passport",
            dueAt: AppFixtures.date(2026, 9, 24),
            plannedFor: AppFixtures.date(2026, 9, 24),
            createdAt: AppFixtures.now,
            updatedAt: AppFixtures.now
        )
        try await mount(tasks: [task])
        controller.perform(.clearCaptureAndBrowse)
        controller.store.selectedTaskID = task.id
        await settle()

        for letter in ["t", "m", "w", "n", "x", "d"] {
            // A date key can take the row out of the list on screen, and the selection with
            // it: each key starts from the row selected.
            controller.store.selectedTaskID = task.id
            XCTAssertTrue(controller.handle(KeyChord(.character(Character(letter)))))
            await settle()
            XCTAssertEqual(
                controller.captureText,
                "",
                "\(letter) is a date shortcut and must never start a capture"
            )
            controller.dismissDatePopover()
        }
    }

    /// Typing with the field already focused was never broken and must stay working.
    func testTypingWithTheFieldAlreadyFocusedIsUnaffected() async throws {
        controller.perform(.focusCapture)
        await settle()

        let editor = try XCTUnwrap(captureField.currentEditor() as? NSTextView)
        editor.insertText("alpha task tomorrow", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()

        XCTAssertEqual(controller.captureText, "alpha task tomorrow")
    }

    /// The row menu draws its keys as real menu shortcuts, bare letters included. AppKit
    /// offers every key press to the window's key equivalents before the text field sees
    /// it, so if those shortcuts were live while the menu is closed, typing `t` in the
    /// capture field would reschedule a row instead. Each key goes through that real
    /// dispatch here, with rows (and their menus) on screen and the field focused.
    func testRowMenuShortcutsNeverClaimKeysWhileTheMenuIsClosed() async throws {
        let task = TickTask(
            title: "renew passport",
            dueAt: AppFixtures.date(2026, 9, 24),
            plannedFor: AppFixtures.date(2026, 9, 24),
            createdAt: AppFixtures.now,
            updatedAt: AppFixtures.now
        )
        try await mount(tasks: [task])
        controller.store.selectedTaskID = task.id
        controller.perform(.focusCapture)
        await settle()
        let before = controller.store.tasks

        let keys = controller.rowMenu(for: task).flatMap { $0 }.compactMap(\.key)
        XCTAssertFalse(keys.isEmpty)
        for key in keys {
            let shortcut = key.menuShortcut
            var flags: NSEvent.ModifierFlags = []
            if shortcut.modifiers.contains(.command) { flags.insert(.command) }
            let characters = String(shortcut.key.character)
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: 0
            ))
            XCTAssertFalse(window.performKeyEquivalent(with: event), "\(key.capLabel) was claimed by a closed menu")
            await settle()
        }

        XCTAssertEqual(controller.store.tasks, before, "a closed row menu changed a task")
        XCTAssertEqual(controller.store.focus, .capturing)
    }
}

/// `RootView`'s focus wiring, without its global app lifecycle or frame autosave.
///
/// The `.focusable`, `.focused` and `.onKeyPress` modifiers are copied deliberately:
/// they are the second owner of first-responder state, and removing them from the
/// harness is what let this bug hide.
struct FocusHandoffSurface: View {
    let controller: AppController
    /// The window's width: a test can make it narrower or wider, as a resize does.
    var width: CGFloat = 420
    /// Off by default, so every frame a test reads is the end of its change; on, the
    /// window animates as the app's does, for a test that judges the frames in between.
    var animates = false
    /// The system's Reduce Motion, as the window would read it with the setting on.
    var reducesMotion = false
    @FocusState private var listHasKeyboard: Bool

    private var store: TaskStore { controller.store }

    var body: some View {
        VStack(spacing: 0) {
            CaptureBar(controller: controller)
            TaskListView(
                store: store,
                selection: Binding(get: { store.selectedTaskID }, set: { store.selectedTaskID = $0 }),
                focus: Binding(get: { store.focus }, set: { controller.setFocus($0) }),
                editor: InlineEditor(controller: controller),
                datePopover: RowPopoverPresenter(
                    targetID: controller.datePopoverTaskID,
                    open: { controller.requestDatePopover(for: $0) },
                    close: { controller.dismissDatePopover(on: $0) },
                    content: { AnyView(DatePopover(controller: controller)) }
                ),
                notesPopover: RowPopoverPresenter(
                    targetID: controller.notesTaskID,
                    open: { controller.requestNotes(for: $0) },
                    close: { controller.closeNotes(on: $0) },
                    content: { AnyView(NotesPopover(controller: controller)) }
                ),
                onSelectTag: { controller.openPage($0) },
                rowMenu: controller.rowMenuPresenter,
                onTickOff: { controller.tickOff($0) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .shortcutSheet(controller)
        .frame(width: width, height: 640)
        .focusable()
        .focusEffectDisabled()
        .focused($listHasKeyboard)
        .onKeyPress(phases: .down) { press in
            controller.handle(KeyChord(press)) ? .handled : .ignored
        }
        .onChange(of: store.focus, initial: true) { _, mode in
            if mode == .browsing { listHasKeyboard = true }
        }
        .transaction { if !animates { $0.disablesAnimations = true } }
        .environment(\._accessibilityReduceMotion, reducesMotion)
    }
}
