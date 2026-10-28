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

    /// Where a row's title has its place, in the window: from the end of its checkbox's
    /// gap to the gap before its date column, or for a subtask, which has none, to the
    /// row's end.
    private func titlePlace(of id: UUID) throws -> ClosedRange<CGFloat> {
        let start = try titlePoint(of: id).x - 12
        let document = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first?.documentView)
        let task = try XCTUnwrap(controller.store.task(id: id))
        let end = controller.store.isSubtask(task)
            ? document.bounds.width - Theme.rowTrailingPadding
            : document.bounds.width - Theme.dateColumnTrailingInset - Theme.dateColumnWidth - Theme.carryTrailingGap
        return start...document.convert(NSPoint(x: end, y: 0), to: nil).x
    }

    /// The first and last dark pixel of a row's title, in the window, looking from just
    /// right of its checkbox to just short of its date.
    private func ink(of id: UUID) throws -> ClosedRange<CGFloat> {
        let place = try titlePlace(of: id)
        let start = place.lowerBound - 5
        let local = host.convert(NSPoint(x: start, y: try titlePoint(of: id).y), from: nil)
        let rect = NSRect(x: local.x, y: local.y - 6, width: place.upperBound + 5 - start, height: 12)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / rect.width
        let inked = (0..<bitmap.pixelsWide).filter { x in
            (0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.4 }
        }
        let first = try XCTUnwrap(inked.first, "the title is drawn")
        let last = try XCTUnwrap(inked.last)
        return start + CGFloat(first) / scale...start + CGFloat(last + 1) / scale
    }

    /// Where the caret is at the end of the text, in the window: just after its last
    /// letter, where the text's layout puts it.
    private func caretAtEnd(in editor: NSTextView) throws -> CGFloat {
        let layout = try XCTUnwrap(editor.layoutManager)
        let container = try XCTUnwrap(editor.textContainer)
        let glyphs = layout.glyphRange(for: container)
        let used = layout.boundingRect(forGlyphRange: NSRange(location: NSMaxRange(glyphs) - 1, length: 1), in: container)
        let x = used.maxX + editor.textContainerOrigin.x
        return editor.convert(NSPoint(x: x, y: used.midY), to: nil).x
    }

    /// Double-clicks a row, gives its field the keyboard and puts the caret at the end, as
    /// typing more onto a title does.
    private func editAtEnd(_ id: UUID) async throws -> NSTextView {
        try await click(id, count: 2)
        let title = try XCTUnwrap(controller.store.task(id: id)?.title)
        let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }.first { $0.stringValue == title && $0.isEditable })
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.moveToEndOfDocument(nil)
        await settle()
        return editor
    }

    /// A title being edited is drawn where it was, and a title too long for its row scrolls
    /// inside the title's own place, give or take half a caret, the caret at its end in
    /// view. The field's text scrolls in a box 4 pt wider than the row gives it at each
    /// end, which ran a long title up against the checkbox and into the gap before the
    /// badge.
    func testATitleBeingEditedStaysInTheTitlesPlace() async throws {
        for id in [essay.id, steps[1].id] {
            let drawn = try ink(of: id)
            var editor = try await editAtEnd(id)
            XCTAssertEqual(try ink(of: id).lowerBound, drawn.lowerBound, accuracy: 0.5, "a short title does not move as it is edited")
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            await settle()

            controller.store.editTitle(id, to: "read the whole of chapter four and then write up every one of the questions", reparse: false)
            await settle()
            editor = try await editAtEnd(id)
            let place = try titlePlace(of: id)
            let edited = try ink(of: id)
            let slack = Theme.caretHalfWidth + 0.25
            XCTAssertGreaterThanOrEqual(edited.lowerBound, place.lowerBound - slack, "no further left than the title starts")
            XCTAssertLessThanOrEqual(edited.upperBound, place.upperBound + slack, "no further right than the title's place ends")
            let caret = try caretAtEnd(in: editor)
            XCTAssertLessThanOrEqual(caret, place.upperBound, "the caret at the end is in view")
            XCTAssertGreaterThan(caret, edited.upperBound - 1, "after the last letter, which is whole")
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            await settle()
            XCTAssertEqual(controller.store.focus, .browsing)
        }
    }

    func testDoubleClickingATaskEditsItsTitleInPlace() async throws {
        try await click(essay.id, count: 2)
        XCTAssertEqual(controller.store.focus, .editing(taskID: essay.id))
        try await retype("history essay", to: "history essay draft")

        XCTAssertEqual(controller.store.task(id: essay.id)?.title, "history essay draft")
        XCTAssertEqual(controller.store.focus, .browsing)
    }
}
