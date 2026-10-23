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
    private var steps: [TickTask] = []

    /// Today: `history essay` with two subtasks, `call mom` with none, and enough other
    /// tasks to scroll.
    override func setUp() async throws {
        _ = NSApplication.shared
        let today = AppFixtures.date(2026, 9, 22)
        essay = AppFixtures.task("history essay", dueAt: today, sortKey: 0)
        call = AppFixtures.task("call mom", dueAt: today, sortKey: SortKey.gap)
        let more = (1...24).map { AppFixtures.task("errand \($0)", dueAt: today, sortKey: SortKey.gap * Double(2 + $0)) }
        let made = AppFixtures.store(tasks: [essay, call] + more)
        undo = made.undo
        steps = ["outline", "draft"].compactMap { made.store.addStep(to: essay.id, title: $0) }
        made.undo.removeAllActions()
        controller = AppController(store: made.store)
        controller.perform(.clearCaptureAndBrowse)
        try await mount()
    }

    private func mount() async throws {
        host = NSHostingView(rootView: FocusHandoffSurface(controller: controller))
        window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        await settle()
    }

    /// Today holding `tasks` in place of the usual ones, with nothing selected, so rows can
    /// be told apart by their pixels alone.
    private func remount(_ tasks: [TickTask]) async throws {
        window?.close()
        let made = AppFixtures.store(tasks: tasks)
        undo = made.undo
        controller = AppController(store: made.store)
        controller.perform(.clearCaptureAndBrowse)
        controller.store.selectedTaskID = nil
        try await mount()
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

    /// The list's width, which the trailing edge of every row is.
    private var listWidth: CGFloat {
        get throws { try XCTUnwrap(try scrollView.documentView).bounds.width }
    }

    /// Where the `+`'s box starts, in content coordinates: one x on every task's row, in
    /// its slot after the date column. Worked out from the layout's numbers, not measured,
    /// on purpose: the box ends 22 pt in from the row's edge, clear of the scroller, so a
    /// `+` drawn anywhere else fails the pixel probes placed here.
    private var plusMinX: CGFloat {
        get throws { try listWidth - Theme.addSubtaskTrailingInset - Theme.addSubtaskButtonSize }
    }

    /// Where a task's `+` is drawn: at one x on every row, after the date column.
    private func plusPoint(on id: UUID) throws -> NSPoint {
        try point(x: try plusMinX + Theme.addSubtaskButtonSize / 2, contentY: midY(of: id))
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

    /// The brightness of every pixel in a box around `location`, as the window draws it:
    /// the `+`'s glyph and a little air above and below. No wider, so the overlay scroller
    /// a scroll shows, drawn 2 to 9 pt from the row's trailing edge, never enters it.
    private func pixels(around location: NSPoint) throws -> [Int] {
        let local = host.convert(location, from: nil)
        let halfWidth = Theme.addSubtaskButtonSize / 2 - 2
        let halfHeight = Theme.addSubtaskButtonSize / 2 + 2
        let rect = NSRect(x: local.x - halfWidth, y: local.y - halfHeight, width: halfWidth * 2, height: halfHeight * 2)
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

    /// Where a row's first letter starts, in points from the list's leading edge, looking
    /// right of the checkboxes: the first column at least half as far from the background
    /// as the darkest pixel, so a pale placeholder and black text are measured alike.
    private func inkStart(contentY y: CGFloat) throws -> CGFloat {
        let start = Theme.rowLeadingPadding + Theme.subtaskIndent + Theme.subtaskCheckboxDiameter + 2
        let left = host.convert(try point(x: start, contentY: y), from: nil)
        let rect = NSRect(x: left.x, y: left.y - 6, width: 40, height: 12)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / rect.width
        let background = bitmap.colorAt(x: 0, y: bitmap.pixelsHigh / 2)?.brightnessComponent ?? 1
        let columns = (0..<bitmap.pixelsWide).map { x in
            (0..<bitmap.pixelsHigh).map { abs((bitmap.colorAt(x: x, y: $0)?.brightnessComponent ?? background) - background) }.max() ?? 0
        }
        let darkest = columns.max() ?? 0
        let first = try XCTUnwrap(columns.firstIndex { $0 >= darkest / 2 && darkest > 0.1 }, "no text at \(y)")
        return start + CGFloat(first) / scale
    }

    /// A 20 pt band across a row between two x positions in content coordinates, as the
    /// window draws it: each pixel's red, green and blue out of 255, column by column, and
    /// pixels per point. Colour rather than brightness, since a pale yellow badge on white
    /// is as bright as the white.
    private struct Band {
        let minX: CGFloat
        let columns: [[[Int]]]
        let scale: CGFloat

        /// The span, in content coordinates, of the columns where some pixel's channel
        /// differs by more than `threshold` from the same band in `other`, or `nil`.
        func changedSpan(from other: Band, threshold: Int = 24) -> ClosedRange<CGFloat>? {
            let changed = zip(columns, other.columns).enumerated()
                .filter { _, pair in
                    zip(pair.0, pair.1).contains { zip($0, $1).contains { abs($0 - $1) > threshold } }
                }
                .map { $0.offset }
            guard let first = changed.first, let last = changed.last else { return nil }
            return (minX + CGFloat(first) / scale)...(minX + CGFloat(last + 1) / scale)
        }
    }

    private func band(from minX: CGFloat, to maxX: CGFloat, of id: UUID) throws -> Band {
        try band(from: minX, to: maxX, contentY: try midY(of: id))
    }

    private func band(from minX: CGFloat, to maxX: CGFloat, contentY y: CGFloat) throws -> Band {
        let topLeft = host.convert(try point(x: minX, contentY: y), from: nil)
        let rect = NSRect(x: topLeft.x, y: topLeft.y - 10, width: maxX - minX, height: 20)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: bitmap)
        let columns = (0..<bitmap.pixelsWide).map { x in
            (0..<bitmap.pixelsHigh).map { y in
                let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                return [color?.redComponent, color?.greenComponent, color?.blueComponent].map { Int((($0 ?? 0) * 255).rounded()) }
            }
        }
        return Band(minX: minX, columns: columns, scale: CGFloat(bitmap.pixelsWide) / rect.width)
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

    /// The `+`'s box ends clear of the overlay scroller, its whole frame, which it fills
    /// while hovered, so a pointer on its way to the scroller never lands on the `+`.
    /// Joseph: it "is a little bit too close to the scrollbar when you scroll it's unwieldy".
    func testThePlusClearsTheScroller() async throws {
        let scroller = try XCTUnwrap(try scrollView.verticalScroller, "the list has a scroller")
        let document = try XCTUnwrap(try scrollView.documentView)
        let frame = document.convert(scroller.bounds, from: scroller)
        XCTAssertGreaterThan(frame.width, 0)
        let plusMaxX = try plusMinX + Theme.addSubtaskButtonSize
        XCTAssertLessThanOrEqual(plusMaxX, frame.minX - 4, "4 pt of air at least between the +'s box and the scroller's")
        XCTAssertEqual(try listWidth - plusMaxX, 22, accuracy: 0.5, "the box ends 22 pt in from the row's edge")
    }

    func testNoPlusWhileARowIsDragged() async throws {
        let errand = try XCTUnwrap(controller.store.todayRows().first { $0.title == "errand 3" })
        let rest = try pixels(around: try plusPoint(on: errand.id))
        let start = try titlePoint(of: essay.id)
        try await hover(at: start)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        // Steps of 20 pt, as a quick drag moves: synthesised steps of 3 or 8 pt never started
        // SwiftUI's drag, though its minimum distance is 4 pt. Up, where the first row can
        // only keep its place.
        for step in 1...3 {
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y + CGFloat(step * 20))))
            await settle()
        }
        XCTAssertTrue(controller.store.isInteracting, "the drag is under way")
        // The pointer passes over another task's row while it carries the essay.
        try await move(to: try titlePoint(of: errand.id))
        XCTAssertEqual(changed(rest, try pixels(around: try plusPoint(on: errand.id))), 0, "no + while a row is carried")
        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y + 60)))
        await settle()
        XCTAssertFalse(controller.store.isInteracting, "the drag is over")
        XCTAssertEqual(controller.store.todayRows().first?.id, essay.id, "the drop changed nothing")
        var moved = try titlePoint(of: errand.id)
        moved.x += 8
        try await move(to: moved)
        XCTAssertGreaterThan(changed(rest, try pixels(around: try plusPoint(on: errand.id))), 20, "the + is back once the drag is over")
    }

    /// Where the date column ends, in content coordinates: one x on every task's row, left
    /// of the `+`'s slot and its gap.
    private var dateMaxX: CGFloat {
        get throws { try listWidth - Theme.dateColumnTrailingInset }
    }

    /// The span, in content coordinates, of a band's columns where some pixel is inked:
    /// more than `threshold` from the band's first column in some channel.
    private func inkSpan(of band: Band, threshold: Int = 40) -> ClosedRange<CGFloat>? {
        let background = band.columns.first?[band.columns[0].count / 2] ?? [255, 255, 255]
        let inked = band.columns.indices.filter { column in
            band.columns[column].contains { pixel in zip(pixel, background).contains { abs($0 - $1) > threshold } }
        }
        guard let first = inked.first, let last = inked.last else { return nil }
        return (band.minX + CGFloat(first) / band.scale)...(band.minX + CGFloat(last + 1) / band.scale)
    }

    /// Today's rows of every kind, and No date's, in the Inbox: a date alone, a three-digit
    /// carry badge, tags, subtasks, and no date with and without a tag.
    private func mountEveryKindOfRow() async throws -> (dated: TickTask, badge: TickTask, tagged: TickTask,
                                                         withSubtasks: TickTask, undated: TickTask, undatedTagged: TickTask) {
        let today = AppFixtures.date(2026, 9, 22)
        let dated = AppFixtures.task("call mom", dueAt: today, sortKey: 0)
        var badge = AppFixtures.task("renew passport", dueAt: today, sortKey: SortKey.gap)
        badge.plannedFor = AppFixtures.date(2026, 5, 25)
        let tagged = AppFixtures.task("lab report #school #chem", dueAt: today, sortKey: SortKey.gap * 2)
        let withSubtasks = AppFixtures.task("history essay", dueAt: today, sortKey: SortKey.gap * 3)
        let undated = AppFixtures.task("water the plants", sortKey: SortKey.gap * 4)
        let undatedTagged = AppFixtures.task("read Dune #reading", sortKey: SortKey.gap * 5)
        try await remount([dated, badge, tagged, withSubtasks, undated, undatedTagged])
        controller.store.addStep(to: withSubtasks.id, title: "find sources")
        controller.perform(.show(.inbox))
        controller.store.selectedTaskID = nil
        undo?.removeAllActions()
        await settle()
        XCTAssertEqual(controller.store.carriedDays(for: badge), 120, "a three-digit badge, the widest a row shows")
        for task in [dated, badge, tagged, withSubtasks, undated, undatedTagged] {
            XCTAssertTrue(try isOnScreen(task.id), "\(task.title) is on screen")
        }
        XCTAssertNil(controller.store.task(id: undated.id)?.dueAt)
        return (dated, badge, tagged, withSubtasks, undated, undatedTagged)
    }

    /// The `+` sits in its slot after the date column at one x on every kind of task's row:
    /// with a date or none, with a badge, with tags, with subtasks. Nothing else in the row
    /// changes when it shows.
    func testThePlusSitsAtOneXAfterTheDateOnEveryKindOfTaskRow() async throws {
        let rows = try await mountEveryKindOfRow()
        let kinds: [(String, UUID)] = [("dated", rows.dated.id), ("badge", rows.badge.id), ("tags", rows.tagged.id),
                                       ("subtasks", rows.withSubtasks.id), ("undated", rows.undated.id),
                                       ("undated with a tag", rows.undatedTagged.id)]
        // From the row's leading edge to its trailing edge: anything that changes.
        let width = try listWidth
        var spans: [ClosedRange<CGFloat>] = []
        for (index, (kind, id)) in kinds.enumerated() {
            let rest = try band(from: 0, to: width, of: id)
            if index == 0 {
                try await hover(at: try titlePoint(of: id))
            } else {
                try await move(to: try titlePoint(of: id))
            }
            let span = try XCTUnwrap(try band(from: 0, to: width, of: id).changedSpan(from: rest), "\(kind): the + shows")
            XCTAssertGreaterThanOrEqual(span.lowerBound, try plusMinX, "\(kind): only the +'s box changes")
            XCTAssertLessThanOrEqual(span.upperBound, try plusMinX + Theme.addSubtaskButtonSize, "\(kind)")
            spans.append(span)
        }
        let glyph = try XCTUnwrap(spans.first)
        // The dated row's date, measured at rest left of the `+`'s box, then the air from
        // its last letter to the glyph: the 6 pt gap and the glyph's few points of inset in its box.
        try await leave(at: try point(x: 200, contentY: -40))
        let date = try XCTUnwrap(inkSpan(of: try band(from: try dateMaxX - Theme.dateColumnWidth, to: try plusMinX, of: rows.dated.id)),
                                 "the dated row shows its date")
        let air = glyph.lowerBound - date.upperBound
        XCTAssertGreaterThanOrEqual(air, Theme.addSubtaskLeadingGap + 2, "the + keeps clear of the date: \(air) pt")
        XCTAssertLessThanOrEqual(air, Theme.addSubtaskLeadingGap + 8, "and sits close after it: \(air) pt")
        XCTAssertEqual((glyph.lowerBound + glyph.upperBound) / 2, try plusMinX + Theme.addSubtaskButtonSize / 2, accuracy: 0.5,
                       "the glyph is centred in its box, which ends on the row's gutter")
        for (span, kind) in zip(spans, kinds.map(\.0)).dropFirst() {
            XCTAssertEqual(span.lowerBound, spans[0].lowerBound, accuracy: 0.5, "\(kind): the + is at one x on every row")
            XCTAssertEqual(span.upperBound, spans[0].upperBound, accuracy: 0.5, "\(kind)")
        }
    }

    /// Every dated row's date ends at one x, hovered or not, a badge, tags or subtasks
    /// beside it or none, and a header's count ends there too; an undated row's empty date
    /// cell reaches that x and opens the date popover there.
    func testTheDateColumnEndsAtOneXOnEveryRowHoveredOrNot() async throws {
        let rows = try await mountEveryKindOfRow()
        let maxX = try dateMaxX
        // The date column and the `+`'s slot after it.
        let from = maxX - Theme.dateColumnWidth
        let to = try listWidth
        func dateEnd(of id: UUID, _ kind: String) throws -> CGFloat {
            // Left of the `+`'s box, so a `+` showing is not taken for the date.
            let span = try XCTUnwrap(inkSpan(of: try band(from: from, to: try plusMinX, of: id)), "\(kind) shows its date")
            return span.upperBound
        }
        let dated: [(String, UUID)] = [("dated", rows.dated.id), ("badge", rows.badge.id), ("tags", rows.tagged.id),
                                       ("subtasks", rows.withSubtasks.id)]
        for (kind, id) in dated {
            let rest = try dateEnd(of: id, kind)
            XCTAssertEqual(rest, maxX, accuracy: 1.5, "\(kind): the date ends at the column's right edge")
            try await hover(at: try titlePoint(of: id))
            XCTAssertNotNil(inkSpan(of: try band(from: try plusMinX, to: to, of: id)), "\(kind): its + shows")
            XCTAssertEqual(try dateEnd(of: id, kind), rest, accuracy: 0.25, "\(kind): hovered, the date stays where it was")
            try await leave(at: try point(x: 200, contentY: -40))
        }

        // The Inbox's first header, Today's, counts its rows at the dates' right edge.
        let count = try XCTUnwrap(inkSpan(of: try band(from: from, to: to,
                                                       contentY: Theme.sectionHeaderTopPadding + Theme.sectionHeaderContentHeight / 2)),
                                  "the header shows its count")
        XCTAssertEqual(count.upperBound, maxX, accuracy: 1.5, "a header's count ends where the dates do")

        // No date draws nothing in its column, which still reaches the same edge.
        XCTAssertNil(inkSpan(of: try band(from: from, to: to, of: rows.undated.id)), "nothing drawn for no date")
        try await click(at: try point(x: maxX - 2, contentY: try midY(of: rows.undated.id)))
        XCTAssertEqual(controller.datePopoverTaskID, rows.undated.id, "the empty date cell reaches the column's edge")
        controller.dismissDatePopover()
        await settle()
    }

    /// Nothing covers or fades a title, its tags or its notes icon while the `+` shows,
    /// selected or not: a long title truncates before the date column either way, and its
    /// tag and notes icon can still be clicked. At the window's true minimum, 420 pt with
    /// no sidebar, the most crowded row, a long title with two tags, notes and a
    /// three-digit badge, still gives its title room and nothing in it touches.
    func testNothingCoversOrFadesTheTitleWhileThePlusShows() async throws {
        let today = AppFixtures.date(2026, 9, 22)
        let short = AppFixtures.task("call mom", dueAt: today, sortKey: 0)
        let tagged = AppFixtures.task("write up the lab report with every figure redrawn and the discussion rewritten #school",
                                      dueAt: today, sortKey: SortKey.gap)
        var noted = AppFixtures.task("read the chapters on thermodynamics and answer every question at the end",
                                     dueAt: today, sortKey: SortKey.gap * 2)
        noted.notes = "pages 40 to 90"
        var crowded = AppFixtures.task("write up the chemistry lab report with every figure redrawn #school #chem",
                                       dueAt: today, sortKey: SortKey.gap * 3)
        crowded.plannedFor = AppFixtures.date(2026, 5, 25)
        crowded.notes = "figures 3 and 4"
        try await remount([short, tagged, noted, crowded])
        XCTAssertEqual(try listWidth, Theme.windowMinWidth, "the list is the window's true minimum width")
        XCTAssertEqual(controller.store.carriedDays(for: crowded), 120, "a three-digit badge")

        // From the title's start to the date column, which the title's region ends before.
        let titleEnd = try dateMaxX - Theme.dateColumnWidth
        for selected in [false, true] {
            for id in [tagged.id, noted.id, crowded.id] {
                controller.store.selectedTaskID = selected ? id : nil
                await settle()
                let rest = try band(from: Theme.separatorInset, to: titleEnd, of: id)
                XCTAssertGreaterThan(try XCTUnwrap(inkSpan(of: rest)).upperBound, titleEnd - 20, "the long title runs to the date column")
                try await hover(at: try titlePoint(of: id))
                XCTAssertNotNil(inkSpan(of: try band(from: try plusMinX, to: try listWidth, of: id)), "its + shows")
                XCTAssertNil(try band(from: Theme.separatorInset, to: titleEnd, of: id).changedSpan(from: rest, threshold: 6),
                             "selected: \(selected): the title, its tag and its notes icon are as they were")
                try await leave(at: try point(x: 200, contentY: -40))
            }
        }
        controller.store.selectedTaskID = nil
        await settle()

        // The crowded row, at rest and hovered: its two tags and its badge's figures are its
        // coloured ink, apart from one another, with the notes icon clear between the
        // second tag and the badge, and the title keeps room for a few words before them.
        for hovered in [false, true] {
            if hovered { try await hover(at: try titlePoint(of: crowded.id)) }
            let runs = try colouredRuns(of: crowded.id, from: Theme.separatorInset, to: titleEnd)
            XCTAssertEqual(runs.count, 3, "hovered: \(hovered): #school, #chem and the badge, each apart: \(runs)")
            guard runs.count == 3 else { continue }
            XCTAssertGreaterThanOrEqual(runs[1].lowerBound - runs[0].upperBound, Theme.tagSpacing + Theme.tagPaddingX * 2 - 1,
                                        "hovered: \(hovered): the tags' boxes keep their spacing: \(runs)")
            let title = try XCTUnwrap(inkSpan(of: try band(from: Theme.separatorInset, to: runs[0].lowerBound - 1, of: crowded.id)))
            XCTAssertGreaterThanOrEqual(title.upperBound - title.lowerBound, 80, "hovered: \(hovered): the title keeps room: \(title)")
            XCTAssertGreaterThanOrEqual(runs[0].lowerBound - title.upperBound, Theme.tagLeadingGap, "the title stops short of its tags")
            let notes = try XCTUnwrap(inkSpan(of: try band(from: runs[1].upperBound + 0.5, to: runs[2].lowerBound - 0.5, of: crowded.id)),
                                      "the notes icon is between the second tag and the badge")
            XCTAssertGreaterThanOrEqual(notes.lowerBound - runs[1].upperBound, Theme.tagSpacing, "the notes icon clears #chem")
            XCTAssertGreaterThanOrEqual(runs[2].lowerBound - notes.upperBound, Theme.carryTrailingGap, "and the badge")
        }
        try await leave(at: try point(x: 200, contentY: -40))

        // The tag and the notes icon end where the title's region does, before the date
        // column: still links with the `+` showing.
        let tagSpan = try XCTUnwrap(try colouredSpan(of: tagged.id), "the row has its tag")
        XCTAssertGreaterThan(tagSpan.upperBound, titleEnd - 20, "the tag is at the title's end")
        // The notes icon is the row's last ink before the date column; where it ends moves
        // with how the title truncates, so it is found, not assumed.
        let notesIcon = try XCTUnwrap(inkSpan(of: try band(from: titleEnd - 30, to: titleEnd, of: noted.id)), "the notes icon")
        let notesPoint = try point(x: notesIcon.upperBound - 4, contentY: midY(of: noted.id))
        try await hover(at: try titlePoint(of: noted.id))
        try await click(at: notesPoint)
        XCTAssertEqual(controller.notesTaskID, noted.id, "with the + showing, the notes icon opens the notes box")
        controller.closeNotes(on: noted.id)
        await settle()
        try await move(to: try titlePoint(of: tagged.id))
        try await click(at: try point(x: tagSpan.upperBound - 6, contentY: midY(of: tagged.id)))
        XCTAssertEqual(controller.store.destination, .page("school"), "and the #school opens its page")
    }

    /// The runs of a row's coloured ink between two x positions, its tags and a badge's
    /// figures, in content coordinates; runs less than 4 pt apart, a word's letters, are one.
    private func colouredRuns(of id: UUID, from minX: CGFloat, to maxX: CGFloat) throws -> [ClosedRange<CGFloat>] {
        let part = try band(from: minX, to: maxX, of: id)
        let coloured = part.columns.indices.filter { column in
            part.columns[column].contains { pixel in (pixel.max() ?? 0) - (pixel.min() ?? 0) > 60 }
        }
        var runs: [ClosedRange<CGFloat>] = []
        for column in coloured {
            let x = minX + CGFloat(column) / part.scale
            if let last = runs.last, x - last.upperBound < 4 {
                runs[runs.count - 1] = last.lowerBound...(x + 1 / part.scale)
            } else {
                runs.append(x...(x + 1 / part.scale))
            }
        }
        return runs
    }

    /// Where a row's coloured ink is, its tag, in content coordinates.
    private func colouredSpan(of id: UUID) throws -> ClosedRange<CGFloat>? {
        let all = try band(from: 0, to: try listWidth, of: id)
        let coloured = all.columns.indices.filter { column in
            all.columns[column].contains { pixel in (pixel.max() ?? 0) - (pixel.min() ?? 0) > 60 }
        }
        guard let first = coloured.first, let last = coloured.last else { return nil }
        return (CGFloat(first) / all.scale)...(CGFloat(last + 1) / all.scale)
    }

    /// Not while a title is being edited, which has the row until it ends; the other rows
    /// still offer theirs, and the edited row's comes back once it is done.
    func testNoPlusOverATitleBeingEdited() async throws {
        let callRest = try pixels(around: try plusPoint(on: call.id))
        let essayRest = try pixels(around: try plusPoint(on: essay.id))
        controller.beginInlineEdit(for: call.id)
        await settle()
        XCTAssertEqual(controller.store.focus, .editing(taskID: call.id))
        let editing = try pixels(around: try plusPoint(on: call.id))

        try await hover(at: try titlePoint(of: call.id))
        XCTAssertEqual(changed(editing, try pixels(around: try plusPoint(on: call.id))), 0, "no + over the title being edited")
        try await move(to: try titlePoint(of: essay.id))
        XCTAssertGreaterThan(changed(essayRest, try pixels(around: try plusPoint(on: essay.id))), 20, "another task's row has its +")
        try await move(to: try titlePoint(of: call.id))
        XCTAssertEqual(changed(editing, try pixels(around: try plusPoint(on: call.id))), 0, "and back over the edit, none")

        controller.perform(.cancelInlineEdit)
        await settle()
        var moved = try titlePoint(of: call.id)
        moved.x += 8
        try await move(to: moved)
        XCTAssertGreaterThan(changed(callRest, try pixels(around: try plusPoint(on: call.id))), 20, "done editing, the row has its + again")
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

    /// The empty row's `New subtask` starts exactly where the same words typed into it
    /// start, and where the subtask above it starts its title, so the caret stands before
    /// the placeholder as it stands before a first letter typed.
    func testTheAddRowsPlaceholderStartsWhereItsTextDoes() async throws {
        controller.store.addStep(to: essay.id, title: "New subtask")
        await settle()
        let sibling = try XCTUnwrap(controller.store.steps(of: essay.id).last)
        try await hover(at: try titlePoint(of: essay.id))
        try await click(at: try plusPoint(on: essay.id))
        let field = try addRowField()
        XCTAssertTrue(window.makeFirstResponder(field))
        await settle()
        let row = try XCTUnwrap(layout().frameOfAddRow(under: essay.id))
        let rowY = row.minY + row.height / 2
        let placeholder = try inkStart(contentY: rowY)
        try await type("New subtask")
        XCTAssertEqual(controller.inlineEditText, "New subtask")
        XCTAssertEqual(placeholder, try inkStart(contentY: rowY), accuracy: 0.25, "the placeholder starts where typed text does")
        XCTAssertEqual(placeholder, try inkStart(contentY: try midY(of: sibling.id)), accuracy: 0.25,
                       "and where the subtask above starts its title")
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

    // MARK: - Ticking off with the row open

    /// A task's checkbox in content coordinates, or a subtask's, at its row's middle.
    private func checkboxPoint(of id: UUID, subtask: Bool = false) throws -> NSPoint {
        let x = subtask
            ? Theme.rowLeadingPadding + Theme.subtaskIndent + Theme.subtaskCheckboxDiameter / 2
            : Theme.rowLeadingPadding + Theme.checkboxDiameter / 2
        return try point(x: x, contentY: midY(of: id))
    }

    /// Opens the add row under `id` with the `+` and types `draft` into it.
    private func openAddRow(under id: UUID, typing draft: String) async throws {
        try await hover(at: try titlePoint(of: id))
        try await click(at: try plusPoint(on: id))
        XCTAssertEqual(controller.subtaskDraft?.parentID, id, "the + opened the row")
        XCTAssertTrue(window.makeFirstResponder(try addRowField()))
        try await type(draft)
        XCTAssertEqual(controller.inlineEditText, draft)
    }

    /// The row must never stay open under a task that is ticked off. A click on the task's
    /// own checkbox moves on from the row first, as any click away does: what was typed is
    /// kept as a subtask, and then the task is ticked off, each its own undo step.
    func testTickingTheTaskOffByItsCheckboxKeepsTheDraftAndClosesTheRow() async throws {
        try await openAddRow(under: essay.id, typing: "find sources")
        try await click(at: try checkboxPoint(of: essay.id))
        XCTAssertEqual(controller.store.task(id: essay.id)?.isCompleted, true, "the task is ticked off")
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "draft", "find sources"],
                       "the draft was kept, before the tick")
        XCTAssertNil(controller.subtaskDraft, "the row closed")
        XCTAssertFalse(hasAddRowField)
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertFalse(controller.store.isInteracting)

        controller.perform(.undo)
        XCTAssertEqual(controller.store.task(id: essay.id)?.isCompleted, false, "Cmd-Z takes back the tick")
        XCTAssertEqual(controller.store.steps(of: essay.id).map(\.title), ["outline", "draft", "find sources"],
                       "and only the tick")
    }

    /// Ticking off the last open subtask ticks off its task, so the row closes; with a draft
    /// typed, the draft is kept first, and as a subtask still to do it keeps the task open.
    func testTickingTheLastOpenSubtaskClosesTheRow() async throws {
        controller.store.toggleComplete(steps[0].id)
        undo?.removeAllActions()
        await settle()

        try await openAddRow(under: essay.id, typing: "")
        try await click(at: try checkboxPoint(of: steps[1].id, subtask: true))
        XCTAssertEqual(controller.store.task(id: steps[1].id)?.isCompleted, true)
        XCTAssertEqual(controller.store.task(id: essay.id)?.isCompleted, true, "the last open subtask ticked off its task")
        XCTAssertNil(controller.subtaskDraft, "and the row closed")
        XCTAssertFalse(hasAddRowField)
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertEqual(controller.store.steps(of: essay.id).count, 2, "adding nothing")

        // Again on `call mom`, with a draft typed this time.
        guard let dial = controller.store.addStep(to: call.id, title: "dial") else { return XCTFail("no subtask") }
        await settle()
        try await openAddRow(under: call.id, typing: "leave a message")
        try await click(at: try checkboxPoint(of: dial.id, subtask: true))
        XCTAssertEqual(controller.store.steps(of: call.id).map(\.title), ["dial", "leave a message"], "the draft was kept first")
        XCTAssertEqual(controller.store.task(id: dial.id)?.isCompleted, true)
        XCTAssertEqual(controller.store.task(id: call.id)?.isCompleted, false, "so the task has a subtask left to do")
        XCTAssertNil(controller.subtaskDraft)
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
