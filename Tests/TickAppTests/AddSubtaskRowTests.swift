import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The hover `+` and the add row, in a real window hosting the real list: the pointer is
/// moved with tracking-area events as AppKit sends them, the `+` is found by its pixels
/// and clicked with mouse events, and the row is typed into with key events, so nothing
/// here opens the row or adds a subtask through the controller.
///
/// Points come from the list's own arithmetic layout (``ListLayout``), the numbers a drag
/// uses. The test's window is never key, so AppKit sends no tracking events of its own:
/// ``hover(at:)`` sends the host's tracking area the enter and move events the window
/// server would, and SwiftUI's hover runs from them as it does for a real pointer. For the
/// same reason `window.makeFirstResponder` stands in for SwiftUI handing the row's field the
/// keyboard, after the click has opened the row.
@MainActor
final class AddSubtaskRowTests: XCTestCase {
    private var window: NSWindow!
    private var host: NSHostingView<FocusHandoffSurface>!
    private var controller: AppController!
    private var undo: UndoManager?

    private var essay: TickTask!
    private var call: TickTask!
    private var water: TickTask!
    private var steps: [TickTask] = []

    /// Today: `history essay` with two subtasks, `call mom` with none, a ticked-off
    /// `water the plants`, and enough other tasks to scroll.
    override func setUp() async throws {
        _ = NSApplication.shared
        let today = AppFixtures.date(2026, 9, 22)
        essay = AppFixtures.task("history essay", dueAt: today, sortKey: 0)
        call = AppFixtures.task("call mom", dueAt: today, sortKey: SortKey.gap)
        water = AppFixtures.task("water the plants", dueAt: today, sortKey: SortKey.gap * 2)
        let more = (1...24).map { AppFixtures.task("errand \($0)", dueAt: today, sortKey: SortKey.gap * Double(2 + $0)) }
        let made = AppFixtures.store(tasks: [essay, call, water] + more)
        undo = made.undo
        steps = ["outline", "draft"].compactMap { made.store.addStep(to: essay.id, title: $0) }
        made.store.toggleComplete(water.id)
        made.undo.removeAllActions()
        controller = AppController(store: made.store)
        controller.perform(.clearCaptureAndBrowse)
        try await mount()
    }

    private func mount() async throws {
        host = NSHostingView(rootView: FocusHandoffSurface(controller: controller))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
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

    // MARK: - Harness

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

    private var scrollView: NSScrollView {
        get throws { try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first, "the list scrolls") }
    }

    /// The list's layout as the window draws it now, the add row included.
    private func layout() -> ListLayout {
        let open = controller.subtaskDraft?.parentID
        return ListLayout(blocks: controller.store.groupedEntries().map {
            SectionBlock(group: $0.group, entries: $0.entries, isCollapsed: false, isCollapsible: false, addRowTaskID: open)
        })
    }

    /// A point in the window from content coordinates.
    private func point(x: CGFloat, contentY y: CGFloat) throws -> NSPoint {
        let document = try XCTUnwrap(try scrollView.documentView)
        return document.convert(NSPoint(x: x, y: document.isFlipped ? y : document.bounds.height - y), to: nil)
    }

    private func midY(of id: UUID) throws -> CGFloat {
        let frame = try XCTUnwrap(layout().frame(of: id), "the row is laid out")
        return frame.minY + frame.height / 2
    }

    /// Where a task's `+` is drawn: just left of the date column, on a row with no badge.
    private func plusPoint(on id: UUID) throws -> NSPoint {
        let width = try XCTUnwrap(try scrollView.documentView).bounds.width
        let x = width - Theme.rowTrailingPadding - Theme.dateColumnWidth - Theme.addSubtaskTrailingGap
            - Theme.addSubtaskButtonSize / 2
        return try point(x: x, contentY: midY(of: id))
    }

    /// A point over a row's title, where the pointer rests on its way along the list.
    private func titlePoint(of id: UUID) throws -> NSPoint {
        try point(x: Theme.separatorInset + 40, contentY: midY(of: id))
    }

    private func mouse(_ type: NSEvent.EventType, at location: NSPoint, clickCount: Int = 1) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: clickCount, pressure: type == .mouseMoved ? 0 : 1))
    }

    /// The host's own tracking area, which SwiftUI's hover runs from.
    private var trackingArea: NSTrackingArea {
        get throws { try XCTUnwrap(host.trackingAreas.first { $0.owner === host }, "SwiftUI tracks the pointer") }
    }

    private func crossing(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
        let area = try trackingArea
        return try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil))
    }

    /// The pointer coming into the window and resting at `location`.
    private func hover(at location: NSPoint) async throws {
        host.mouseEntered(with: try crossing(.mouseEntered, at: location))
        host.mouseMoved(with: try mouse(.mouseMoved, at: location))
        await settle()
    }

    /// The pointer moving within the window.
    private func move(to location: NSPoint) async throws {
        host.mouseMoved(with: try mouse(.mouseMoved, at: location))
        await settle()
    }

    /// The pointer leaving the window.
    private func leave(at location: NSPoint) async throws {
        host.mouseExited(with: try crossing(.mouseExited, at: location))
        await settle()
    }

    private func click(at location: NSPoint) async throws {
        let target = try XCTUnwrap(host.hitTest(host.convert(location, from: nil)), "something is under the pointer")
        target.mouseDown(with: try mouse(.leftMouseDown, at: location))
        target.mouseUp(with: try mouse(.leftMouseUp, at: location))
        await settle()
    }

    /// The brightness of every pixel in a box around `location`, as the window draws it.
    private func pixels(around location: NSPoint) throws -> [Int] {
        let local = host.convert(location, from: nil)
        let half = Theme.addSubtaskButtonSize / 2 + 2
        let rect = NSRect(x: local.x - half, y: local.y - half, width: half * 2, height: half * 2)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: bitmap)
        var values: [Int] = []
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                values.append(Int(((bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? 0) * 255).rounded()))
            }
        }
        return values
    }

    /// Where the first dark pixel of a row's title is, in points from the list's leading
    /// edge, looking right of the checkboxes.
    private func leftmostInk(contentY y: CGFloat) throws -> CGFloat {
        let start = Theme.rowLeadingPadding + Theme.subtaskIndent + Theme.subtaskCheckboxDiameter + 2
        let left = host.convert(try point(x: start, contentY: y), from: nil)
        let rect = NSRect(x: left.x, y: left.y - 6, width: 80, height: 12)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / rect.width
        // The row's background, from the box's first column, which is left of any text.
        let background = bitmap.colorAt(x: 0, y: bitmap.pixelsHigh / 2)?.brightnessComponent ?? 1
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh where abs((bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? background) - background) > 0.4 {
                return start + CGFloat(x) / scale
            }
        }
        XCTFail("no text at \(y)")
        return 0
    }

    /// How many pixels differ visibly between two looks of the same box.
    private func changed(_ before: [Int], _ after: [Int]) -> Int {
        zip(before, after).filter { abs($0 - $1) > 24 }.count
    }

    /// A key as the keyboard sends it, to whatever holds the keyboard.
    private func press(_ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        window.sendEvent(event)
    }

    private func type(_ text: String) async throws {
        for character in text {
            try press(character == " " ? 49 : 0, String(character))
        }
        await settle()
    }

    private func pressReturn() async throws {
        try press(36, "\r")
        await settle()
    }

    private func pressEscape() async throws {
        try press(53, "\u{1b}")
        await settle()
    }

    /// The add row's field, by its placeholder.
    private func addRowField() throws -> NSTextField {
        try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "New subtask" },
                      "the add row is open")
    }

    private var hasAddRowField: Bool {
        descendants(host).contains { ($0 as? NSTextField)?.placeholderString == "New subtask" }
    }

    /// The add row's field in content coordinates.
    private func contentFrame(of field: NSTextField) throws -> NSRect {
        let document = try XCTUnwrap(try scrollView.documentView)
        var frame = field.convert(field.bounds, to: document)
        if !document.isFlipped { frame.origin.y = document.bounds.height - frame.maxY }
        return frame
    }

    // MARK: - The `+`

    func testThePlusShowsOnlyOnTheHoveredTaskRowNeverOnASubtask() async throws {
        let rows: [UUID] = [essay.id, call.id, steps[0].id, steps[1].id]
        // A task's `+` place, and the same place on the subtask rows, at rest.
        var rest: [UUID: [Int]] = [:]
        for id in rows {
            XCTAssertTrue(try isOnScreen(id))
            rest[id] = try pixels(around: try plusPoint(on: id))
        }

        try await hover(at: try titlePoint(of: essay.id))
        XCTAssertGreaterThan(changed(try XCTUnwrap(rest[essay.id]), try pixels(around: try plusPoint(on: essay.id))), 20,
                             "the hovered task shows its +")
        for id in rows where id != essay.id {
            XCTAssertEqual(changed(try XCTUnwrap(rest[id]), try pixels(around: try plusPoint(on: id))), 0, "only the hovered row shows a +")
        }

        try await move(to: try titlePoint(of: call.id))
        XCTAssertGreaterThan(changed(try XCTUnwrap(rest[call.id]), try pixels(around: try plusPoint(on: call.id))), 20,
                             "a task with no subtasks shows its + too")
        XCTAssertEqual(changed(try XCTUnwrap(rest[essay.id]), try pixels(around: try plusPoint(on: essay.id))), 0,
                       "the row the pointer left shows none")

        for id in [steps[0].id, steps[1].id] {
            try await move(to: try titlePoint(of: id))
            for other in rows {
                XCTAssertEqual(changed(try XCTUnwrap(rest[other]), try pixels(around: try plusPoint(on: other))), 0,
                               "no + anywhere with the pointer over a subtask")
            }
        }

        // A click where a task's `+` would be, on a subtask's row, opens nothing.
        try await click(at: try plusPoint(on: steps[0].id))
        XCTAssertNil(controller.subtaskDraft)
    }

    /// A ticked-off task is reopened before it takes more to do, so it shows no `+`.
    func testNoPlusOnATickedOffTask() async throws {
        // Ticked off, it sank below the open rows: scroll down to it.
        let ticked = try XCTUnwrap(layout().frame(of: water.id))
        let clip = try scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: ticked.minY - 300))
        try scrollView.reflectScrolledClipView(clip)
        await settle()
        let errand = try XCTUnwrap(controller.store.todayRows().last { !$0.isCompleted })
        XCTAssertTrue(try isOnScreen(water.id))
        XCTAssertTrue(try isOnScreen(errand.id))
        let restTicked = try pixels(around: try plusPoint(on: water.id))
        let restOpen = try pixels(around: try plusPoint(on: errand.id))

        try await hover(at: try titlePoint(of: water.id))
        XCTAssertEqual(changed(restTicked, try pixels(around: try plusPoint(on: water.id))), 0, "no + on a ticked-off task")
        try await move(to: try titlePoint(of: errand.id))
        XCTAssertGreaterThan(changed(restOpen, try pixels(around: try plusPoint(on: errand.id))), 20, "while the open one above has one")
        try await click(at: try plusPoint(on: water.id))
        XCTAssertNil(controller.subtaskDraft)
    }

    func testThePlusGoesWhenThePointerLeavesTheWindowOrTheListScrolls() async throws {
        let rest = try pixels(around: try plusPoint(on: essay.id))
        try await hover(at: try titlePoint(of: essay.id))
        XCTAssertGreaterThan(changed(rest, try pixels(around: try plusPoint(on: essay.id))), 20)
        try await leave(at: try point(x: 200, contentY: -40))
        XCTAssertEqual(changed(rest, try pixels(around: try plusPoint(on: essay.id))), 0, "the pointer left the window")

        try await hover(at: try titlePoint(of: essay.id))
        XCTAssertGreaterThan(changed(rest, try pixels(around: try plusPoint(on: essay.id))), 20)
        let clip = try scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: Theme.rowHeight))
        try scrollView.reflectScrolledClipView(clip)
        await settle()
        clip.scroll(to: .zero)
        try scrollView.reflectScrolledClipView(clip)
        await settle()
        XCTAssertEqual(changed(rest, try pixels(around: try plusPoint(on: essay.id))), 0,
                       "a scroll moves the rows under a still pointer, so the + goes until it moves")
        // A real pointer that moves lands somewhere new.
        var moved = try titlePoint(of: essay.id)
        moved.x += 8
        try await move(to: moved)
        XCTAssertGreaterThan(changed(rest, try pixels(around: try plusPoint(on: essay.id))), 20, "and comes back when it does")
    }

    func testNoPlusWhileARowIsDragged() async throws {
        let errand = try XCTUnwrap(controller.store.todayRows().first { $0.title == "errand 3" })
        let rest = try pixels(around: try plusPoint(on: errand.id))
        let start = try titlePoint(of: essay.id)
        try await hover(at: start)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        // Steps of 20 pt, as a quick drag moves: synthesised steps of 3 or 8 pt never started
        // SwiftUI's drag, though its minimum distance is 4 pt.
        for step in 1...3 {
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - CGFloat(step * 20))))
            await settle()
        }
        XCTAssertTrue(controller.store.isInteracting, "the drag is under way")
        // The pointer passes over another task's row while it carries the essay.
        try await move(to: try titlePoint(of: errand.id))
        XCTAssertEqual(changed(rest, try pixels(around: try plusPoint(on: errand.id))), 0, "no + while a row is carried")
        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - 60)))
        await settle()
        XCTAssertFalse(controller.store.isInteracting, "the drag is over")
        XCTAssertEqual(controller.store.todayRows().first?.id, essay.id, "the drop changed nothing")
        var moved = try titlePoint(of: errand.id)
        moved.x += 8
        try await move(to: moved)
        XCTAssertGreaterThan(changed(rest, try pixels(around: try plusPoint(on: errand.id))), 20, "the + is back once the drag is over")
    }

    // MARK: - The add row

    /// The click on the `+` opens the row under the task's last subtask, where a subtask
    /// row's title would be; typing and `Return` add subtasks one after another in the same
    /// field, and `Esc` closes it.
    func testClickingThePlusOpensTheRowAndTypingAddsSubtasksOneAfterAnother() async throws {
        try await hover(at: try titlePoint(of: essay.id))
        try await click(at: try plusPoint(on: essay.id))
        let draft = try XCTUnwrap(controller.subtaskDraft, "the click on the + opened the row")
        XCTAssertEqual(draft.parentID, essay.id)
        XCTAssertEqual(controller.store.focus, .editing(taskID: draft.rowID))
        XCTAssertEqual(controller.store.selectedTaskID, essay.id)

        let field = try addRowField()
        let row = try XCTUnwrap(layout().frameOfAddRow(under: essay.id))
        let draftRowFrame = try XCTUnwrap(layout().frame(of: steps[1].id))
        XCTAssertEqual(row.minY, draftRowFrame.minY + draftRowFrame.height, "under the last subtask")
        XCTAssertEqual(row.height, Theme.subtaskRowHeight)
        let frame = try contentFrame(of: field)
        XCTAssertTrue(frame.minY >= row.minY && frame.maxY <= row.minY + row.height, "the field is inside the row: \(frame) in \(row)")

        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor())
        try await type("draft")
        XCTAssertEqual(controller.inlineEditText, "draft")
        // The same word in the add row and in the subtask above it starts at the same x.
        let typed = try leftmostInk(contentY: row.minY + row.height / 2)
        let sibling = try leftmostInk(contentY: try midY(of: steps[1].id))
        XCTAssertEqual(typed, sibling, accuracy: 0.5, "the add row's text lines up with its siblings'")
        try await type(" notes")
        try await pressReturn()
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "draft", "draft notes"])
        XCTAssertEqual(controller.subtaskDraft, draft, "the row stays open")
        XCTAssertTrue(try addRowField() === field, "the same field")
        XCTAssertTrue(window.firstResponder === editor, "and it keeps the keyboard")
        XCTAssertEqual(try contentFrame(of: field).minY, frame.minY + Theme.subtaskRowHeight, accuracy: 0.5,
                       "a row further down, under the subtask just added")
        XCTAssertEqual(field.stringValue, "", "empty")

        // Single letters are typed, never commands.
        try await type("edit it")
        try await pressReturn()
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "draft", "draft notes", "edit it"])
        XCTAssertEqual(controller.store.task(id: essay.id)?.dueAt, essay.dueAt, "no letter rescheduled the task")

        try await type("x")
        try await pressEscape()
        XCTAssertNil(controller.subtaskDraft, "Esc closes the row")
        XCTAssertFalse(hasAddRowField)
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "draft", "draft notes", "edit it"],
                       "and adds nothing")
        XCTAssertEqual(controller.store.focus, .browsing)
    }

    func testReturnOnTheEmptyRowClosesIt() async throws {
        try await hover(at: try titlePoint(of: call.id))
        try await click(at: try plusPoint(on: call.id))
        let field = try addRowField()
        let row = try XCTUnwrap(layout().frameOfAddRow(under: call.id))
        let callRow = try XCTUnwrap(layout().frame(of: call.id))
        XCTAssertEqual(row.minY, callRow.minY + Theme.rowHeight, "directly under a task with no subtasks")
        XCTAssertTrue(window.makeFirstResponder(field))
        try await pressReturn()
        XCTAssertNil(controller.subtaskDraft)
        XCTAssertFalse(hasAddRowField)
        XCTAssertTrue(controller.store.steps(of: call.id).isEmpty)
        XCTAssertEqual(controller.store.focus, .browsing)
    }

    // MARK: - Revealing a subtask

    /// A subtask whose block is far out of view, outside what the `LazyVStack` has drawn,
    /// is scrolled into view when it is selected, as the day boundary, `Cmd-I` and the
    /// arrows select one.
    func testSelectingASubtaskFarOutOfViewScrollsItIntoView() async throws {
        let last = try XCTUnwrap(controller.store.todayRows().last { !$0.isCompleted })
        let far = try XCTUnwrap(["call the library", "return the books", "pay the fine"]
            .compactMap { controller.store.addStep(to: last.id, title: $0) }.last)
        await settle()
        XCTAssertEqual(try scrollView.contentView.bounds.minY, 0, "the list starts at the top")
        XCTAssertFalse(try isOnScreen(far.id), "the subtask starts out of view")

        controller.store.selectedTaskID = far.id
        await settle()
        XCTAssertTrue(try isOnScreen(far.id), "the selected subtask was scrolled into view")
    }

    private func isOnScreen(_ id: UUID) throws -> Bool {
        let frame = try XCTUnwrap(layout().frame(of: id))
        let visible = try scrollView.contentView.bounds
        return frame.minY >= visible.minY && frame.minY + frame.height <= visible.maxY
    }
}
