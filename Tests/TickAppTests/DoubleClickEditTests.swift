import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// A double-click on a task's or a subtask's title edits it in place, in a real window
/// hosting the real list, the clicks delivered as mouse events to the view under the
/// pointer, the way AppKit hands them to SwiftUI's tap gestures. Nothing here goes
/// through the controller to start the edit: if the list's gestures stop reaching the
/// row, these fail.
///
/// The rows are found by the list's own arithmetic layout (``ListLayout``), the same
/// numbers a drag uses, so no screenshot or OCR is needed.
@MainActor
final class DoubleClickEditTests: XCTestCase {
    private var window: NSWindow!
    private var host: NSHostingView<FocusHandoffSurface>!
    private var controller: AppController!
    private var undo: UndoManager?

    private var essay: TickTask!
    private var steps: [TickTask] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        let today = AppFixtures.date(2026, 9, 22)
        essay = AppFixtures.task("history essay", dueAt: today, sortKey: 0)
        let made = AppFixtures.store(tasks: [essay, AppFixtures.task("call mom", dueAt: today, sortKey: SortKey.gap)])
        undo = made.undo
        steps = ["outline", "draft"].compactMap { made.store.addStep(to: essay.id, title: $0) }
        made.undo.removeAllActions()
        controller = AppController(store: made.store)
        controller.perform(.clearCaptureAndBrowse)

        host = NSHostingView(rootView: FocusHandoffSurface(controller: controller))
        window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                                 styleMask: [.titled], backing: .buffered, defer: false)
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

    /// The point over a row's title, in the window, from the list's layout.
    private func titlePoint(of id: UUID) throws -> NSPoint {
        let store = controller.store
        let blocks = store.groupedEntries().map {
            SectionBlock(group: $0.group, entries: $0.entries, isCollapsed: false, isCollapsible: false)
        }
        let frame = try XCTUnwrap(ListLayout(blocks: blocks).frame(of: id), "the row is laid out")
        let task = try XCTUnwrap(store.task(id: id))
        let titleX = store.isSubtask(task)
            ? Theme.rowLeadingPadding + Theme.subtaskIndent + Theme.subtaskCheckboxDiameter + Theme.checkboxTrailingGap
            : Theme.separatorInset
        let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first, "the list scrolls")
        let document = try XCTUnwrap(scrollView.documentView)
        let y = frame.minY + frame.height / 2
        let point = NSPoint(x: titleX + 12, y: document.isFlipped ? y : document.bounds.height - y)
        return document.convert(point, to: nil)
    }

    /// One click, or a double-click as AppKit sends it: a second press counted as 2.
    private func click(_ id: UUID, count: Int) async throws {
        let location = try titlePoint(of: id)
        let target = try XCTUnwrap(host.hitTest(host.convert(location, from: nil)), "something is under the pointer")
        for press in 1...count {
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: press, clickCount: press, pressure: 1))
            }
            target.mouseDown(with: try event(.leftMouseDown))
            target.mouseUp(with: try event(.leftMouseUp))
        }
        await settle()
    }

    /// The field the row's title became, holding the title as its text, given the
    /// keyboard and its typing replaced by `text`, then `Return`.
    ///
    /// The test process is never the active app, so its window is never key and SwiftUI
    /// hands no field the keyboard on its own; the window's `makeFirstResponder` stands in
    /// for that, as in the evidence harness. The edit itself was opened by the clicks.
    private func retype(_ title: String, to text: String) async throws {
        let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }.first { $0.stringValue == title && $0.isEditable },
                                  "the title is a field in its row")
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "the field has the keyboard")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle()
    }

    func testDoubleClickingASubtaskEditsItsTitleInPlace() async throws {
        try await click(steps[1].id, count: 2)
        XCTAssertEqual(controller.store.focus, .editing(taskID: steps[1].id))
        try await retype("draft", to: "first draft")

        XCTAssertEqual(controller.store.task(id: steps[1].id)?.title, "first draft")
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "first draft"], "it stays in its place")
        XCTAssertEqual(undo?.undoActionName, "Edit Title")
    }

    func testDoubleClickingATaskEditsItsTitleInPlace() async throws {
        try await click(essay.id, count: 2)
        XCTAssertEqual(controller.store.focus, .editing(taskID: essay.id))
        try await retype("history essay", to: "history essay draft")

        XCTAssertEqual(controller.store.task(id: essay.id)?.title, "history essay draft")
        XCTAssertEqual(controller.store.focus, .browsing)
    }
}
