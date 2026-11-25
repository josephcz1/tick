import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The keyboard passing between the list, the capture bar and a title being edited, in the
/// window's contents as the app builds them (``RootContent``), the keys sent to the window
/// as AppKit delivers a key press: to whatever holds the keyboard.
@MainActor
final class RootKeyboardTests: XCTestCase {
    private var window: NSWindow!
    private var host: NSView!
    private var controller: AppController!
    private let today = AppFixtures.date(2026, 9, 22)

    override func tearDown() async throws {
        window?.close()
        window = nil
        host = nil
        controller = nil
    }

    private func mount(_ titles: [String]) async throws -> [TickTask] {
        _ = NSApplication.shared
        let tasks = titles.enumerated().map { AppFixtures.task($1, dueAt: today, sortKey: SortKey.gap * Double($0)) }
        controller = AppController(store: AppFixtures.store(tasks: tasks).store)
        controller.perform(.show(.today))
        host = NSHostingView(rootView: RootContent(controller: controller).background(Color(nsColor: .windowBackgroundColor)))
        window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        await settle()
        return tasks
    }

    /// Lets SwiftUI's focus updates and AppKit's responder changes both land, the second
    /// often a turn after the first.
    private func settle() async {
        for _ in 0..<8 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
    }

    /// A key pressed in `target`, the main window unless a popover's has the keyboard.
    ///
    /// An arrow key carries the numeric-pad and function flags, as every real arrow press
    /// does; the date popover once took those for held modifiers and ignored every arrow.
    private func press(_ characters: String, code: UInt16, in target: NSWindow? = nil) async throws {
        let target = target ?? window!
        let flags: NSEvent.ModifierFlags = (123...126).contains(code) ? [.numericPad, .function] : []
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        target.sendEvent(event)
        await settle()
    }

    private var down: String { String(UnicodeScalar(NSDownArrowFunctionKey)!) }

    /// The popover's window, once it is up.
    private func popoverWindow() async throws -> NSWindow {
        for _ in 0..<50 {
            if let popover = NSApp.windows.first(where: { $0.isVisible && $0 !== window && $0.className.contains("Popover") }) {
                return popover
            }
            await settle()
        }
        XCTFail("the popover never opened")
        throw CancellationError()
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private var captureField: NSTextField {
        get throws {
            // Today's placeholder, or the Inbox's.
            try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }
                .first { ["What needs doing?", "Add a task…"].contains($0.placeholderString) })
        }
    }

    /// A click at the middle of the capture chip, found as VoiceOver finds it: a press and a
    /// release, the release left in the queue for the SwiftUI button, as the app gets it.
    /// The window must be mounted with ``withAccessibility()`` on.
    private func clickTheCaptureChip() async throws {
        var stack: [AnyObject] = [host]
        var chip: AnyObject?
        while let element = stack.popLast(), chip == nil {
            if element.accessibilityIdentifier?() == "capture-chip" { chip = element }
            stack.append(contentsOf: (element.accessibilityChildren?() ?? nil)?.map { $0 as AnyObject } ?? [])
        }
        let frame = try XCTUnwrap(chip?.accessibilityFrame?(), "the chip is on screen")
        let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        window.postEvent(try event(.leftMouseUp), atStart: false)
        window.sendEvent(try event(.leftMouseDown))
        if let release = window.nextEvent(matching: .leftMouseUp, until: .now, inMode: .default, dequeue: true) {
            window.sendEvent(release)
        }
        await settle()
    }

    /// The window's accessibility elements built, as VoiceOver has them, which is how a test
    /// finds where its buttons are. Call before ``mount(_:)``.
    private func withAccessibility() {
        NSApplication.shared.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        addTeardownBlock { @MainActor in
            NSApplication.shared.setValue(false, forKey: "accessibilityEnhancedUserInterface")
        }
    }

    /// Types `text` into the capture bar, focusing it first.
    private func typeIntoCapture(_ text: String) async throws {
        controller.perform(.focusCapture)
        await settle()
        let editor = try XCTUnwrap(captureField.currentEditor() as? NSTextView, "the capture bar holds the keyboard")
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle()
    }

    /// The capture bar's field holds the main window's keyboard.
    private func assertTheCaptureBarHasTheKeyboard(file: StaticString = #filePath, line: UInt = #line) throws {
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "a field editor holds the keyboard", file: file, line: line)
        XCTAssertTrue(try (editor.delegate as? NSTextField) === captureField, "the capture bar's", file: file, line: line)
    }

    /// A click on the capture chip opens the date popover for the draft; `Down` and
    /// `Return` there pick Tomorrow, and the capture bar has the keyboard back, the text as
    /// typed, so the next key goes on typing and `Return` adds the task on that day.
    ///
    /// In the Inbox, where the draft has no date, so the popover starts on its first preset.
    func testTheCaptureChipPicksADayAndTheBarKeepsTyping() async throws {
        withAccessibility()
        _ = try await mount(["pay rent"])
        controller.perform(.show(.inbox))
        try await typeIntoCapture("call mom")
        try await clickTheCaptureChip()
        XCTAssertTrue(controller.isCaptureDatePopoverOpen, "a click on the chip opens the popover")
        let popover = try await popoverWindow()

        try await press(down, code: 125, in: popover)
        try await press("\r", code: 36, in: popover)
        let tomorrow = AppFixtures.date(2026, 9, 23)
        XCTAssertEqual(controller.capturePick, .day(ResolvedDate(date: tomorrow, hasTime: false)))
        XCTAssertFalse(controller.isCaptureDatePopoverOpen)
        XCTAssertEqual(try captureField.stringValue, "call mom", "the text stays as typed")

        try assertTheCaptureBarHasTheKeyboard()
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText(" soon", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await press("\r", code: 36)
        let added = try XCTUnwrap(controller.store.tasks.first { $0.title == "call mom soon" })
        XCTAssertEqual(added.dueAt, tomorrow)
        XCTAssertEqual(try captureField.stringValue, "", "and the bar is ready for the next")
    }

    /// `Esc` in the chip's popover changes nothing and leaves the keyboard with the bar.
    func testEscInTheCaptureChipsPopoverKeepsTheDraft() async throws {
        _ = try await mount(["pay rent"])
        try await typeIntoCapture("call mom")
        controller.requestCaptureDatePopover()
        let popover = try await popoverWindow()

        try await press("\u{1b}", code: 53, in: popover)
        XCTAssertFalse(controller.isCaptureDatePopoverOpen)
        XCTAssertNil(controller.capturePick)
        XCTAssertEqual(controller.store.focus, .capturing)
        try assertTheCaptureBarHasTheKeyboard()
        XCTAssertEqual(try captureField.stringValue, "call mom")
    }

    /// A row's date popover opened while the capture bar holds the keyboard takes it, so
    /// `Esc` closes it: the bar stops claiming the keyboard while any popover is open.
    /// Here, where no window is ever key, a bar claiming it at each redraw kept it from the
    /// popover, and `Esc` reached the bar, which refuses every command while one is open.
    func testARowsDatePopoverTakesTheKeyboardFromTheCaptureBar() async throws {
        let tasks = try await mount(["pay rent"])
        try await typeIntoCapture("call mom")
        controller.requestDatePopover(for: tasks[0].id)
        let popover = try await popoverWindow()

        try await press("\u{1b}", code: 53, in: popover)
        XCTAssertNil(controller.datePopoverTaskID, "Esc closes it")
        XCTAssertEqual(try captureField.stringValue, "call mom", "the draft is kept")
    }

    /// `Return` on a selected row hands the keyboard to its title. The list gave the
    /// keyboard up as the edit began, and SwiftUI carried that out after the title had
    /// taken it, taking it back off the title: every key after `Return`, `Esc` included,
    /// went nowhere until a click or a menu key moved the focus.
    func testReturnOnARowHandsTheKeyboardToItsTitle() async throws {
        let tasks = try await mount(["email Dieter #school", "call mom"])
        controller.perform(.clearCaptureAndBrowse)
        controller.store.selectedTaskID = tasks[0].id
        await settle()

        try await press("\r", code: 36)
        XCTAssertEqual(controller.store.focus, .editing(taskID: tasks[0].id))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "a field editor holds the keyboard")
        XCTAssertFalse(try (editor.delegate as? NSTextField) === captureField, "the title's field, not the capture bar's")
        XCTAssertEqual((editor.delegate as? NSTextField)?.stringValue, "email Dieter #school")

        editor.moveToEndOfDocument(nil)
        editor.insertText(" now", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await press("\r", code: 36)
        XCTAssertEqual(controller.store.task(id: tasks[0].id)?.title, "email Dieter #school now")
        XCTAssertEqual(controller.store.focus, .browsing)

        try await press(down, code: 125)
        XCTAssertEqual(controller.store.selectedTaskID, tasks[1].id, "and the list has the keyboard back after it")
    }

    /// `Esc` in the capture bar gives the keyboard back to the list, which only ever claims
    /// it: the next key moves the selection rather than typing into the bar.
    func testEscInTheCaptureBarGivesTheListTheKeyboard() async throws {
        let tasks = try await mount(["call mom", "pay rent"])
        controller.store.selectedTaskID = tasks[0].id
        controller.perform(.focusCapture)
        await settle()
        let capture = try captureField
        XCTAssertNotNil(capture.currentEditor(), "the capture bar holds the keyboard")

        try await press("\u{1b}", code: 53)
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertNil(capture.currentEditor(), "the capture bar has let the keyboard go")

        try await press(down, code: 125)
        XCTAssertEqual(controller.store.selectedTaskID, tasks[1].id, "the list takes the next key")
        XCTAssertEqual(try captureField.stringValue, "")
    }

    /// The arrows walk a row's date popover: on a row done today it opens on today's cell,
    /// `Down` goes a week on, and `Return` gives the row that day. The popover took an
    /// arrow's numeric-pad flag for a held modifier, so it ignored every arrow and `Return`
    /// chose what it had opened on.
    func testTheArrowsWalkARowsDatePopover() async throws {
        let tasks = try await mount(["call mom"])
        controller.perform(.clearCaptureAndBrowse)
        controller.store.selectedTaskID = tasks[0].id
        await settle()
        try await press("d", code: 2)
        let popover = try await popoverWindow()

        try await press(down, code: 125, in: popover)
        try await press("\r", code: 36, in: popover)
        XCTAssertEqual(controller.store.task(id: tasks[0].id)?.dueAt, AppFixtures.date(2026, 9, 29))
    }

    /// `Esc` in the date popover gives the keyboard back to the list: the next key moves
    /// the selection, and `D` opens the popover again. The keyboard stayed with the
    /// popover gone, and every key after it went nowhere until a click.
    func testEscInTheDatePopoverGivesTheListTheKeyboard() async throws {
        let tasks = try await mount(["call mom", "pay rent", "buy milk"])
        controller.perform(.clearCaptureAndBrowse)
        controller.store.selectedTaskID = tasks[0].id
        await settle()

        try await press("d", code: 2)
        XCTAssertEqual(controller.datePopoverTaskID, tasks[0].id, "D opens the popover")
        let popover = try await popoverWindow()
        try await press("\u{1b}", code: 53, in: popover)
        XCTAssertNil(controller.datePopoverTaskID, "Esc closes it")

        try await press(down, code: 125)
        XCTAssertEqual(controller.store.selectedTaskID, tasks[1].id, "the list takes the next key")
        try await press("d", code: 2)
        XCTAssertEqual(controller.datePopoverTaskID, tasks[1].id, "and D again")
    }

    /// `Esc` in the notes box gives the keyboard back to the list, as the date popover's.
    func testEscInTheNotesBoxGivesTheListTheKeyboard() async throws {
        let tasks = try await mount(["call mom", "pay rent", "buy milk"])
        controller.perform(.clearCaptureAndBrowse)
        controller.store.selectedTaskID = tasks[0].id
        await settle()

        controller.requestNotes(for: tasks[0].id)
        await settle()
        XCTAssertEqual(controller.notesTaskID, tasks[0].id, "the notes box opens")
        let popover = try await popoverWindow()
        try await press("\u{1b}", code: 53, in: popover)
        XCTAssertNil(controller.notesTaskID, "Esc closes it")

        try await press(down, code: 125)
        XCTAssertEqual(controller.store.selectedTaskID, tasks[1].id, "the list takes the next key")
    }
}
