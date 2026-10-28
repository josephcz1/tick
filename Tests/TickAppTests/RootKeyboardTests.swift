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
    private func press(_ characters: String, code: UInt16, in target: NSWindow? = nil) async throws {
        let target = target ?? window!
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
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
            try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "What needs doing?" })
        }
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
