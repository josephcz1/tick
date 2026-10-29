import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// A ticked-off row in a real window hosting the real list, judged frame by frame as the
/// window draws it: the row fades out, its checkbox filled, while the rows below close up
/// over its place in the same motion, and with Reduce Motion on it is gone at once.
///
/// The window animates as the app's does. Each frame is the window as it was last drawn,
/// read about every 4 ms, so an animation shows as readings between where it starts and
/// where it ends, and a change drawn at once shows none.
@MainActor
final class TickAwayTests: XCTestCase {
    private var window: NSWindow!
    private var host: NSHostingView<FocusHandoffSurface>!
    private var controller: AppController!
    private var undo: UndoManager?

    private let header = Theme.sectionHeaderHeight
    private let row = Theme.rowHeight
    private let today = AppFixtures.date(2026, 9, 22)

    override func tearDown() async throws {
        window?.close()
        window = nil
        host = nil
        controller = nil
    }

    /// Today with `titles` in order, drawn as the app draws it.
    private func mount(_ titles: [String], reducesMotion: Bool = false) async throws -> [TickTask] {
        _ = NSApplication.shared
        let tasks = titles.enumerated().map { AppFixtures.task($1, dueAt: today, sortKey: SortKey.gap * Double($0)) }
        let made = AppFixtures.store(tasks: tasks)
        undo = made.undo
        controller = AppController(store: made.store)
        controller.perform(.show(.today))
        controller.perform(.clearCaptureAndBrowse)
        controller.store.selectedTaskID = nil
        host = NSHostingView(rootView: FocusHandoffSurface(controller: controller, animates: true, reducesMotion: reducesMotion))
        window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        _ = try await frames(for: .milliseconds(300)) { () }
        return tasks
    }

    // MARK: - Harness

    private var document: NSView {
        get throws {
            let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first, "the list scrolls")
            return try XCTUnwrap(scrollView.documentView)
        }
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    /// A point in the window from content coordinates.
    private func point(x: CGFloat, contentY y: CGFloat) throws -> NSPoint {
        let document = try document
        return document.convert(NSPoint(x: x, y: document.isFlipped ? y : document.bounds.height - y), to: nil)
    }

    private func mouse(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }

    /// A real click on the checkbox of the task row at `index` in Today, as a person
    /// clicks it.
    private func clickCheckbox(ofRow index: Int) throws {
        let location = try point(x: Theme.rowLeadingPadding + Theme.checkboxDiameter / 2,
                                 contentY: header + row * (CGFloat(index) + 0.5))
        let target = try XCTUnwrap(host.hitTest(host.convert(location, from: nil)), "something is under the pointer")
        target.mouseDown(with: try mouse(.leftMouseDown, at: location))
        target.mouseUp(with: try mouse(.leftMouseUp, at: location))
    }

    /// A box of the window, `width` by `height` points from `x` and centred on `y` in
    /// content coordinates, as the window draws it: each pixel's red, green and blue out of
    /// 255, and how many pixels make a row of it.
    private func pixels(x: CGFloat, width: CGFloat, contentY y: CGFloat, height: CGFloat) throws -> (pixels: [[Int]], wide: Int, scale: CGFloat) {
        let topLeft = host.convert(try point(x: x, contentY: y), from: nil)
        let rect = NSRect(x: topLeft.x, y: topLeft.y - height / 2, width: width, height: height)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: bitmap)
        // Drawn into sRGB bytes at once: asking each pixel for its colour takes seconds.
        let image = try XCTUnwrap(bitmap.cgImage)
        let (wide, high) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: wide * high * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: wide, height: high, bitsPerComponent: 8,
                                                  bytesPerRow: wide * 4, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: high))
        }
        let pixels = stride(from: 0, to: bytes.count, by: 4).map { [Int(bytes[$0]), Int(bytes[$0 + 1]), Int(bytes[$0 + 2])] }
        return (pixels, wide, CGFloat(high) / height)
    }

    /// How dark the title of the task row at `index` is drawn: its darkest pixel's darkest
    /// channel, about 0 for a title in full, rising as it fades, 255 over white once gone.
    private func titleInk(ofRow index: Int) throws -> Int {
        let band = try pixels(x: Theme.separatorInset, width: 120, contentY: header + row * (CGFloat(index) + 0.5),
                              height: row - 12)
        return band.pixels.map { $0.min() ?? 255 }.min() ?? 255
    }

    /// How many pixels of the checkbox of the task row at `index` are drawn in the accent:
    /// bluer than they are red by a margin no grey ring has. None for an open checkbox.
    private func accentInCheckbox(ofRow index: Int) throws -> Int {
        let box = try pixels(x: Theme.rowLeadingPadding, width: Theme.checkboxDiameter,
                             contentY: header + row * (CGFloat(index) + 0.5), height: Theme.checkboxDiameter)
        return box.pixels.filter { $0[2] - $0[0] > 40 }.count
    }

    /// Where the selection tint's top is, in content coordinates, looking down a column
    /// left of the checkboxes.
    private func tintTop() throws -> CGFloat? {
        let height: CGFloat = 400
        let column = try pixels(x: 8, width: 1, contentY: height / 2, height: height)
        for index in 0..<(column.pixels.count / column.wide) {
            let pixel = column.pixels[index * column.wide]
            // The accent at 9 % over white: bluer than it is red. Text and shadows are grey.
            if pixel[2] - pixel[0] > 8 { return CGFloat(index) / column.scale }
        }
        return nil
    }

    /// `measure` about every 4 ms for `duration`, as the window draws: the frames of an
    /// animation, with the milliseconds since sampling began.
    private func frames<Value>(for duration: Duration, _ measure: () throws -> Value) async throws -> [(ms: Double, value: Value)] {
        let clock = ContinuousClock()
        let start = clock.now
        var frames: [(ms: Double, value: Value)] = []
        while clock.now - start < duration {
            let elapsed = (clock.now - start).components
            frames.append((Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15, try measure()))
            try await _Concurrency.Task.sleep(for: .milliseconds(4))
        }
        return frames
    }

    // MARK: - Rows coming back

    /// Undoing ticks puts their rows back above the selected row, and the list keeps it in
    /// view: at the end of a list scrolled to its end, it was pushed out of sight, where
    /// `Space` would tick off a row nobody could see.
    func testRowsComingBackAboveTheSelectionKeepItInView() async throws {
        let tasks = try await mount((1...30).map { "task \($0)" })
        let selected = tasks[29]
        controller.store.selectedTaskID = selected.id
        _ = try await frames(for: .milliseconds(400)) { () }
        let clip = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first).contentView
        func selectedRowIsInView() -> Bool {
            let top = header + row * CGFloat(controller.store.orderedTaskIDs().firstIndex(of: selected.id) ?? 0)
            return top >= clip.bounds.minY && top + row <= clip.bounds.maxY
        }
        XCTAssertTrue(selectedRowIsInView(), "precondition: the list scrolled to the selected last row")

        for task in tasks[26...28] {
            controller.tickOff(task.id)
            _ = try await frames(for: .milliseconds(500)) { () }
        }
        XCTAssertEqual(controller.store.selectedTaskID, selected.id)
        for _ in 0..<3 {
            XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
            _ = try await frames(for: .milliseconds(500)) { () }
        }
        XCTAssertEqual(controller.store.orderedTaskIDs(), tasks.map(\.id), "all three back")
        XCTAssertEqual(controller.store.selectedTaskID, selected.id)
        XCTAssertTrue(selectedRowIsInView(), "the selected row is still in view: \(clip.bounds)")
    }

    /// Only a selection that was in view is kept there: rows coming back, as the other Mac
    /// undoes its ticks, do not pull the list back to a selection scrolled away from.
    func testRowsComingBackLeaveTheListWhereItWasScrolledTo() async throws {
        let tasks = try await mount((1...30).map { "task \($0)" })
        controller.store.selectedTaskID = tasks[0].id
        for task in tasks[20...22] {
            controller.tickOff(task.id)
            _ = try await frames(for: .milliseconds(500)) { () }
        }
        let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first)
        let clip = scrollView.contentView
        let end = try XCTUnwrap(scrollView.documentView).bounds.height - clip.bounds.height
        clip.scroll(to: NSPoint(x: 0, y: end))
        scrollView.reflectScrolledClipView(clip)
        _ = try await frames(for: .milliseconds(200)) { () }
        XCTAssertGreaterThan(clip.bounds.minY, header + row, "precondition: scrolled away from the selected first row")
        let scrolledTo = clip.bounds.minY

        for _ in 0..<3 {
            XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
            _ = try await frames(for: .milliseconds(500)) { () }
        }
        XCTAssertEqual(controller.store.orderedTaskIDs(), tasks.map(\.id), "all three back")
        XCTAssertEqual(clip.bounds.minY, scrolledTo, accuracy: 0.5, "the list stays where it was scrolled to")
    }

    // MARK: - The fade

    /// The last row, ticked off by its checkbox, fades out where it is, its checkbox filled
    /// with the accent while it goes, and then the list has nothing there.
    func testATickedRowFadesOutWithItsCheckboxFilled() async throws {
        let tasks = try await mount(["call mom", "pay rent", "buy milk"])
        let rest = try titleInk(ofRow: 2)
        XCTAssertLessThan(rest, 90, "the probe finds buy milk's title")
        XCTAssertEqual(try accentInCheckbox(ofRow: 2), 0, "an open checkbox is a grey ring")

        try clickCheckbox(ofRow: 2)
        XCTAssertNotNil(controller.store.task(id: tasks[2].id)?.completedAt, "the click ticked it off")
        let fading = try await frames(for: .milliseconds(500)) {
            (ink: try titleInk(ofRow: 2), accent: try accentInCheckbox(ofRow: 2))
        }
        let readings = fading.map { "\(Int($0.ms)) ms: \($0.value.ink)" }.joined(separator: ", ")
        let between = fading.filter { $0.value.ink > rest + 40 && $0.value.ink < 215 }
        XCTAssertGreaterThanOrEqual(between.count, 3, "the title faded through several frames: \(readings)")
        XCTAssertTrue(fading.contains { $0.value.ink > rest + 40 && $0.value.ink < 215 && $0.value.accent > 4 },
                      "its checkbox was filled while it faded: \(fading.map { $0.value.accent })")
        XCTAssertGreaterThan(fading.last?.value.ink ?? 0, 235, "and then it was gone: \(readings)")
        if let first = between.first, let last = between.last {
            XCTAssertLessThan(last.ms - first.ms, 400, "in about a quarter of a second: \(readings)")
        }
        XCTAssertEqual(controller.store.orderedTaskIDs(), [tasks[0].id, tasks[1].id])
    }

    /// Only a row ticked off fades with its checkbox filled: a row deleted with
    /// `Cmd-Delete`, or one a search leaves out, fades with its circle as it was.
    func testOnlyATickedRowFadesWithItsCheckboxFilled() async throws {
        let tasks = try await mount(["call mom", "pay rent", "buy milk"])
        let rest = try titleInk(ofRow: 2)

        controller.store.selectedTaskID = tasks[2].id
        _ = try await frames(for: .milliseconds(200)) { () }
        XCTAssertTrue(controller.handle(KeyChord(.delete, .command)))
        XCTAssertNil(controller.store.task(id: tasks[2].id), "Cmd-Delete deleted it")
        let deleting = try await frames(for: .milliseconds(450)) {
            (ink: try titleInk(ofRow: 2), accent: try accentInCheckbox(ofRow: 2))
        }
        XCTAssertTrue(deleting.contains { $0.value.ink > rest + 40 && $0.value.ink < 215 },
                      "the deleted row faded: \(deleting.map { $0.value.ink })")
        XCTAssertTrue(deleting.allSatisfy { $0.value.accent <= 4 },
                      "with its circle empty: \(deleting.map { $0.value.accent })")

        controller.store.selectedTaskID = nil
        _ = try await frames(for: .milliseconds(200)) { () }
        controller.store.filterText = "rent"
        let filtering = try await frames(for: .milliseconds(450)) { try accentInCheckbox(ofRow: 0) }
        XCTAssertEqual(controller.store.orderedTaskIDs(), [tasks[1].id], "the search leaves call mom out")
        XCTAssertTrue(filtering.allSatisfy { $0.value <= 4 }, "its circle stays empty: \(filtering.map(\.value))")
    }

    /// The ticked-off row fades out whole, hairline and all, where it was, before the rows
    /// below move up over its place: nothing slides over it while it can still be seen.
    func testATickedRowFadesWholeBeforeTheRowsBelowCloseUp() async throws {
        let tasks = try await mount(["call mom", "pay rent", "water the plants", "buy milk"])
        controller.store.selectedTaskID = tasks[3].id
        _ = try await frames(for: .milliseconds(200)) { () }
        let home = try XCTUnwrap(try tintTop(), "a selected row is tinted")
        let rest = try titleInk(ofRow: 1)
        // The hairline under pay rent, right of every title.
        func hairline() throws -> Int {
            let column = try pixels(x: 300, width: 1, contentY: header + row * 2 - 2, height: 5)
            return column.pixels.map { $0.min() ?? 255 }.min() ?? 255
        }
        XCTAssertLessThan(try hairline(), 250, "the probe finds pay rent's hairline")

        try clickCheckbox(ofRow: 1)
        let going = try await frames(for: .milliseconds(600)) {
            (ink: try titleInk(ofRow: 1), line: try hairline(), top: try tintTop())
        }
        let readings = going.map { "\(Int($0.ms)) ms: ink \($0.value.ink), line \($0.value.line), top \(Int($0.value.top ?? -1))" }
            .joined(separator: "; ")
        // Until the rows below first move, the band holds pay rent alone.
        let firstMove = try XCTUnwrap(going.firstIndex { ($0.value.top ?? home) < home - 1 }, "the rows below moved up: \(readings)")
        let beforeMoving = going[..<firstMove]
        let fading = beforeMoving.filter { $0.value.ink > rest + 40 && $0.value.ink < 215 }
        XCTAssertGreaterThanOrEqual(fading.count, 3, "pay rent faded through several frames before anything moved: \(readings)")
        // Read where the move is first seen, not the frame before it: a frame late on a busy
        // machine, the fade and the close still share one clock.
        XCTAssertGreaterThan(going[firstMove].value.ink, 235, "the rows below moved only once it had all but gone: \(readings)")
        XCTAssertTrue(beforeMoving.filter { $0.value.ink < 160 }.allSatisfy { $0.value.line < 252 },
                      "its hairline stays, fading with it, while its title can be read: \(readings)")
        XCTAssertEqual(going.last?.value.top ?? 0, home - row, accuracy: 1, "and buy milk ended a row up: \(readings)")
    }

    /// A row ticked off in the middle of the list: the rows below it move up into its place
    /// in the same motion, through the frames between, rather than jumping.
    func testTheRowsBelowATickedRowCloseUpOverItsPlace() async throws {
        let tasks = try await mount(["call mom", "pay rent", "water the plants", "buy milk"])
        controller.store.selectedTaskID = tasks[3].id
        _ = try await frames(for: .milliseconds(200)) { () }
        let home = try XCTUnwrap(try tintTop(), "a selected row is tinted")

        // The header's count, right of everything else in the header.
        func count() throws -> [[Int]] {
            try pixels(x: 420 - Theme.dateColumnTrailingInset - 24, width: 24, contentY: header / 2 + 4, height: header - 8).pixels
        }
        let four = try count()

        try clickCheckbox(ofRow: 1)
        XCTAssertNotNil(controller.store.task(id: tasks[1].id)?.completedAt)
        XCTAssertEqual(controller.store.selectedTaskID, tasks[3].id, "another row's tick leaves the selection be")
        let closing = try await frames(for: .milliseconds(500)) { (top: try tintTop(), count: try count()) }
        let tops = closing.map { Int(($0.value.top ?? -1).rounded()) }
        XCTAssertEqual(closing.last?.value.top ?? 0, home - row, accuracy: 1, "buy milk moved up a row: \(tops)")
        let moving = closing.filter { ($0.value.top ?? 0) < home - 2 && ($0.value.top ?? 0) > home - row + 2 }
        XCTAssertGreaterThanOrEqual(moving.count, 3, "through the frames between: \(tops)")
        // The count goes from 4 to 3 at once, never the two drawn over each other.
        let three = try XCTUnwrap(closing.last?.value.count)
        func differs(_ one: [[Int]], _ other: [[Int]]) -> Int {
            zip(one, other).filter { pair in zip(pair.0, pair.1).contains { abs($0 - $1) > 8 } }.count
        }
        XCTAssertGreaterThan(differs(four, three), 10, "the probe finds the count")
        for frame in closing {
            XCTAssertTrue(differs(frame.value.count, four) == 0 || differs(frame.value.count, three) == 0,
                          "\(Int(frame.ms)) ms after the tick the count is neither 4 nor 3")
        }

        // Cmd-Z puts it back where it was, the rows below moving down to make room again.
        XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
        let opening = try await frames(for: .milliseconds(500)) { try tintTop() }
        XCTAssertEqual(opening.last?.value ?? 0, home, accuracy: 1, "back in its place")
        XCTAssertEqual(controller.store.orderedTaskIDs(), tasks.map(\.id))
        XCTAssertLessThan(try titleInk(ofRow: 1), 90, "pay rent is drawn in full again")
    }

    /// A subtask ticked off fades out under its task, and the rows below close up by a
    /// subtask row's height.
    func testATickedSubtaskFadesOutAndTheRowsBelowCloseUp() async throws {
        let tasks = try await mount(["history essay", "pay rent"])
        let steps = ["outline", "draft"].compactMap { controller.store.addStep(to: tasks[0].id, title: $0) }
        controller.store.selectedTaskID = tasks[1].id
        _ = try await frames(for: .milliseconds(300)) { () }
        let home = try XCTUnwrap(try tintTop(), "a selected row is tinted")

        let location = try point(x: Theme.rowLeadingPadding + Theme.subtaskIndent + Theme.subtaskCheckboxDiameter / 2,
                                 contentY: header + row + Theme.subtaskRowHeight / 2)
        let target = try XCTUnwrap(host.hitTest(host.convert(location, from: nil)))
        target.mouseDown(with: try mouse(.leftMouseDown, at: location))
        target.mouseUp(with: try mouse(.leftMouseUp, at: location))
        XCTAssertNotNil(controller.store.task(id: steps[0].id)?.completedAt, "the click ticked off the outline")
        let closing = try await frames(for: .milliseconds(500)) { try tintTop() }
        let tops = closing.map { Int(($0.value ?? -1).rounded()) }
        XCTAssertEqual(closing.last?.value ?? 0, home - Theme.subtaskRowHeight, accuracy: 1, "up a subtask row: \(tops)")
        XCTAssertGreaterThanOrEqual(closing.filter { ($0.value ?? 0) < home - 2 && ($0.value ?? 0) > home - Theme.subtaskRowHeight + 2 }.count,
                                    2, "through the frames between: \(tops)")
        XCTAssertEqual(controller.store.orderedTaskIDs(), [tasks[0].id, steps[1].id, tasks[1].id])
    }

    /// `Space` after `Space` in the window's contents as the app builds them, drawn by the
    /// window's own renderer with nothing reading the window in between, and a tick from
    /// elsewhere while a row fades: each row goes, and the selection walks down the rows
    /// that take their places.
    func testTheWindowsOwnRendererRunsOneFadeAfterAnother() async throws {
        _ = NSApplication.shared
        let titles = ["call mom", "pay rent", "water the plants", "buy milk"]
        let tasks = titles.enumerated().map { AppFixtures.task($1, dueAt: today, sortKey: SortKey.gap * Double($0)) }
        let made = AppFixtures.store(tasks: tasks)
        undo = made.undo
        controller = AppController(store: made.store)
        controller.perform(.show(.today))
        controller.perform(.clearCaptureAndBrowse)
        // The window's contents as the app builds them, animating as the app's do.
        let host = NSHostingView(rootView: RootContent(controller: controller).background(Color(nsColor: .windowBackgroundColor)))
        window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        func drawThirtyFrames() async throws {
            let frames = RenderedFrames()
            let presented = expectation(description: "the window draws 30 frames")
            frames.done = { presented.fulfill() }
            let link = try OffScreen.displayLink(target: frames, selector: #selector(RenderedFrames.tick(_:)))
            link.add(to: .main, forMode: .common)
            await fulfillment(of: [presented], timeout: 5)
            link.invalidate()
        }
        try await drawThirtyFrames()

        // Ticked off with Space, one after the other, each fading as the next goes.
        controller.store.selectedTaskID = tasks[0].id
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        try await drawThirtyFrames()
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        controller.tickOff(tasks[3].id)
        try await drawThirtyFrames()
        XCTAssertEqual(controller.store.orderedTaskIDs(), [tasks[2].id])
        XCTAssertEqual(controller.store.selectedTaskID, tasks[2].id)
    }

    // MARK: - The selection while rows fade

    /// Whether the selection tint is drawn across the middle of the band of the task row at
    /// `index`, read left of the checkboxes. The tint is shorter than a row, so it never
    /// covers the middles of two bands at once.
    private func isTinted(band index: Int) throws -> Bool {
        let probe = try pixels(x: 8, width: 1, contentY: header + row * (CGFloat(index) + 0.5), height: 2)
        return probe.pixels.contains { $0[2] - $0[0] > 8 }
    }

    /// Which of the first `count` bands are tinted, top to bottom.
    private func tintedBands(_ count: Int) throws -> [Int] {
        try (0..<count).filter { try isTinted(band: $0) }
    }

    /// `Space` on the selected row moves the tint to the row below at once, where that row
    /// still is, while the ticked row fades without it; it does not wait for the rows to
    /// close up, nor fade in after them.
    func testSpaceMovesTheSelectionToTheRowBelowAtOnce() async throws {
        let tasks = try await mount(["call mom", "pay rent", "water the plants", "buy milk"])
        controller.store.selectedTaskID = tasks[1].id
        _ = try await frames(for: .milliseconds(200)) { () }
        XCTAssertEqual(try tintedBands(4), [1], "pay rent is selected")

        XCTAssertTrue(controller.handle(KeyChord(.space)))
        XCTAssertEqual(controller.store.selectedTaskID, tasks[2].id)
        let going = try await frames(for: .milliseconds(150)) { try tintedBands(4) }
        let readings = going.map { "\(Int($0.ms)) ms: \($0.value)" }.joined(separator: "; ")
        // The first reading is taken as `Space` returns, before the window draws anything.
        let early = going.dropFirst().filter { $0.ms < 60 }
        XCTAssertFalse(early.isEmpty, readings)
        XCTAssertTrue(early.allSatisfy { $0.value == [2] },
                      "only water the plants is tinted, from the first frame, before anything moves: \(readings)")
    }

    /// `Space` three times in quick succession ticks off three rows in turn, each taking
    /// the selection to the row below at once: no frame shows two rows tinted, and the
    /// list ends with the two rows left at the top, the first selected.
    func testSpaceThreeTimesQuicklyTicksOffThreeRowsInTurn() async throws {
        let tasks = try await mount(["call mom", "pay rent", "water the plants", "buy milk", "post the letter"])
        let rest = try titleInk(ofRow: 4)
        controller.store.selectedTaskID = tasks[0].id
        _ = try await frames(for: .milliseconds(200)) { () }

        var going: [(ms: Double, value: [Int])] = []
        for _ in 0..<3 {
            XCTAssertTrue(controller.handle(KeyChord(.space)))
            going += try await frames(for: .milliseconds(70)) { try tintedBands(5) }
        }
        going += try await frames(for: .milliseconds(700)) { try tintedBands(5) }
        let readings = going.map { "\($0.value)" }.joined(separator: " ")
        XCTAssertEqual(tasks.prefix(3).map { controller.store.task(id: $0.id)?.isCompleted }, [true, true, true])
        XCTAssertEqual(controller.store.selectedTaskID, tasks[3].id)
        XCTAssertTrue(going.allSatisfy { $0.value.count <= 1 }, "never two rows tinted: \(readings)")
        XCTAssertEqual(going.last?.value, [0], "buy milk, selected, ended at the top: \(readings)")
        XCTAssertLessThan(try titleInk(ofRow: 0), rest + 20, "buy milk drawn in full")
        XCTAssertLessThan(try titleInk(ofRow: 1), rest + 20, "post the letter drawn in full")
        XCTAssertGreaterThan(try titleInk(ofRow: 2), 235, "and nothing below them")
    }

    /// `Cmd-Z` while the ticked row is still fading brings it back where it was, drawn in
    /// full, with every row at its place and the selection on one row throughout.
    func testUndoWhileTheRowFadesPutsItBackWhole() async throws {
        let tasks = try await mount(["call mom", "pay rent", "water the plants", "buy milk"])
        let rest = try titleInk(ofRow: 0)
        controller.store.selectedTaskID = tasks[1].id
        _ = try await frames(for: .milliseconds(200)) { () }

        XCTAssertTrue(controller.handle(KeyChord(.space)))
        var going = try await frames(for: .milliseconds(100)) { try tintedBands(4) }
        XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
        XCTAssertNil(controller.store.task(id: tasks[1].id)?.completedAt, "the undo reopened it")
        let back = try await frames(for: .milliseconds(800)) {
            (bands: try tintedBands(4), ink: try titleInk(ofRow: 1), accent: try accentInCheckbox(ofRow: 1))
        }
        going += back.map { ($0.ms, $0.value.bands) }
        let readings = going.map { "\($0.value)" }.joined(separator: " ")
        // Its circle is empty again at once: drawn in full with a filled checkbox, an open row
        // would read as ticked off.
        let drawn = back.filter { $0.value.ink < rest + 40 }
        XCTAssertFalse(drawn.isEmpty, "pay rent came back: \(back.map(\.value.ink))")
        XCTAssertTrue(drawn.allSatisfy { $0.value.accent <= 4 },
                      "with its circle empty: \(back.map { "\($0.value.ink)/\($0.value.accent)" })")
        XCTAssertTrue(going.allSatisfy { $0.value.count <= 1 }, "never two rows tinted: \(readings)")
        XCTAssertEqual(controller.store.orderedTaskIDs(), tasks.map(\.id))
        for index in 0..<4 {
            XCTAssertLessThan(try titleInk(ofRow: index), rest + 20, "\(tasks[index].title) drawn in full at its place")
        }
        let selected = try XCTUnwrap(controller.store.selectedTaskID.flatMap { id in tasks.firstIndex { $0.id == id } })
        XCTAssertEqual(going.last?.value, [selected], "the tint on the selected row: \(readings)")
    }

    /// While a ticked row fades and the rows below close up, the other Mac's changes wait:
    /// a row arriving then would be drawn where the rows are going, over a row that has not
    /// moved up yet. Once the rows are still, they are let through. Nothing else about the
    /// window counts as an interaction meanwhile.
    func testTheOtherMacsChangesWaitWhileATickedRowFadesAndTheRowsCloseUp() async throws {
        let tasks = try await mount(["call mom", "pay rent", "water the plants"])
        XCTAssertFalse(controller.store.isInteracting)
        try clickCheckbox(ofRow: 1)
        XCTAssertNotNil(controller.store.task(id: tasks[1].id)?.completedAt)
        let going = try await frames(for: .milliseconds(700)) { controller.store.isHoldingIncoming }
        let readings = going.map { "\(Int($0.ms)) ms: \($0.value)" }.joined(separator: "; ")
        XCTAssertTrue(going.filter { $0.ms > 20 && $0.ms < 380 }.allSatisfy(\.value), "held while the rows move: \(readings)")
        XCTAssertEqual(going.last?.value, false, "and let through once they are still: \(readings)")
        XCTAssertFalse(controller.store.isInteracting)
    }

    /// The hold starts with the tick itself, not once the window has drawn it: a batch from
    /// the other Mac arriving before the next redraw waits too.
    func testTheOtherMacsChangesWaitFromTheMomentOfTheTick() async throws {
        let tasks = try await mount(["call mom", "pay rent"])
        XCTAssertFalse(controller.store.isHoldingIncoming)
        controller.store.toggleComplete(tasks[1].id)
        XCTAssertTrue(controller.store.isHoldingIncoming, "held as the tick returns")
        undo?.undo()
        XCTAssertTrue(controller.store.isHoldingIncoming, "and as its undo returns")
        let going = try await frames(for: .milliseconds(700)) { controller.store.isHoldingIncoming }
        XCTAssertEqual(going.last?.value, false, "let through once the rows are still")
    }

    /// The hold lasts as long as the fade and the close, from their own constants, so
    /// retiming either keeps the other Mac's changes waiting until the rows are still.
    func testTheHoldLastsAsLongAsTheFadeAndTheClose() {
        let close = Duration.seconds(Theme.tickCloseDelay + Theme.tickCloseDuration)
        XCTAssertGreaterThan(Theme.tickMotionDuration, close)
        XCTAssertGreaterThan(Theme.tickMotionDuration, .seconds(Theme.tickAwayDuration))
        XCTAssertLessThan(Theme.tickMotionDuration, close + .milliseconds(100), "and not much longer")
    }

    /// With Reduce Motion on nothing moves, so nothing waits.
    func testWithReduceMotionTheOtherMacsChangesNeverWait() async throws {
        let tasks = try await mount(["call mom", "pay rent"], reducesMotion: true)
        try clickCheckbox(ofRow: 1)
        XCTAssertNotNil(controller.store.task(id: tasks[1].id)?.completedAt)
        let going = try await frames(for: .milliseconds(200)) { controller.store.isHoldingIncoming }
        XCTAssertTrue(going.allSatisfy { !$0.value }, "never held: \(going.map(\.value))")
    }

    // MARK: - No date

    /// A row with no date draws nothing in its date column, no dash, and the column still
    /// opens the date popover where it would be.
    func testARowWithNoDateDrawsNothingInItsDateColumnWhichStillOpensThePopover() async throws {
        let tasks = try await mount(["call mom", "pay rent"])
        controller.store.reschedule(tasks[1].id, to: nil, hasTime: false)
        controller.perform(.show(.inbox))
        _ = try await frames(for: .milliseconds(300)) { () }
        // The Inbox: Today's header and call mom, then No date's header and pay rent.
        let undatedY = header + row + header + row / 2
        let columnX = 420 - Theme.dateColumnTrailingInset - Theme.dateColumnWidth
        let column = try pixels(x: columnX, width: Theme.dateColumnWidth, contentY: undatedY, height: row - 8)
        let darkest = column.pixels.map { $0.min() ?? 255 }.min() ?? 255
        XCTAssertGreaterThan(darkest, 245, "nothing drawn in pay rent's date column")
        let datedY = header + row / 2
        let dated = try pixels(x: columnX, width: Theme.dateColumnWidth, contentY: datedY, height: row - 8)
        XCTAssertLessThan(dated.pixels.map { $0.min() ?? 255 }.min() ?? 255, 200, "while call mom's says Today")
        // Right-aligned: its last inked column is within a couple of points of the edge.
        let inked = dated.pixels.indices.filter { (dated.pixels[$0].min() ?? 255) < 200 }.map { $0 % dated.wide }
        let lastInk = CGFloat(inked.max() ?? 0) / dated.scale
        XCTAssertGreaterThan(lastInk, Theme.dateColumnWidth - 3, "Today ends at the column's right edge")

        // Near the row's top edge: the column is the row's full height, empty or not.
        let location = try point(x: 420 - Theme.dateColumnTrailingInset - 8, contentY: undatedY - row / 2 + 3)
        let target = try XCTUnwrap(host.hitTest(host.convert(location, from: nil)), "the empty column is under the pointer")
        target.mouseDown(with: try mouse(.leftMouseDown, at: location))
        target.mouseUp(with: try mouse(.leftMouseUp, at: location))
        XCTAssertEqual(controller.datePopoverTaskID, tasks[1].id, "a click there opens pay rent's date popover")
        controller.dismissDatePopover()
    }

    // MARK: - Reduce Motion

    /// With Reduce Motion on, the ticked row is gone at once and the rows below are in its
    /// place at once: no frame shows it half faded or them half moved.
    func testWithReduceMotionATickedRowGoesAtOnce() async throws {
        let tasks = try await mount(["call mom", "pay rent", "water the plants", "buy milk"], reducesMotion: true)
        controller.store.selectedTaskID = tasks[3].id
        _ = try await frames(for: .milliseconds(200)) { () }
        let home = try XCTUnwrap(try tintTop(), "a selected row is tinted")
        let rest = try titleInk(ofRow: 3)

        try clickCheckbox(ofRow: 1)
        XCTAssertNotNil(controller.store.task(id: tasks[1].id)?.completedAt)
        let closing = try await frames(for: .milliseconds(400)) { try tintTop() }
        let tops = closing.map { Int(($0.value ?? -1).rounded()) }
        XCTAssertEqual(closing.last?.value ?? 0, home - row, accuracy: 1, "buy milk moved up a row: \(tops)")
        XCTAssertTrue(closing.allSatisfy { abs(($0.value ?? 0) - home) <= 1 || abs(($0.value ?? 0) - (home - row)) <= 1 },
                      "in one step: \(tops)")

        // The last row, now at place 2, goes without fading.
        try clickCheckbox(ofRow: 2)
        XCTAssertNotNil(controller.store.task(id: tasks[3].id)?.completedAt)
        let going = try await frames(for: .milliseconds(400)) { try titleInk(ofRow: 2) }
        let readings = going.map { "\(Int($0.ms)) ms: \($0.value)" }.joined(separator: ", ")
        XCTAssertFalse(going.contains { $0.value > rest + 40 && $0.value < 215 }, "never half faded: \(readings)")
        XCTAssertGreaterThan(going.last?.value ?? 0, 235, "and gone: \(readings)")
    }
}

/// Counts the frames a window's display link fires, and says when there have been 30.
@MainActor
private final class RenderedFrames: NSObject {
    var count = 0
    var done: (() -> Void)?

    @objc func tick(_ sender: CADisplayLink) {
        count += 1
        if count == 30 { done?() }
    }
}

/// Compiles only while ``TickAway``'s body is `nonisolated`. SwiftUI asks a transition for
/// its body on its render thread while an animation runs, where a main-actor body traps on
/// Swift 6's isolation check: the evidence run's two windows crashed on the first tick.
/// A test window here never draws on that thread, so the guard is the compiler's.
nonisolated private func tickAwayBodyOffTheMainActor(_ transition: TickAway, _ content: TickAway.Content) -> some View {
    transition.body(content: content, phase: .didDisappear)
}

/// Compiles only while the list's modifiers that can run under an animation have
/// `nonisolated` bodies, for the reason ``tickAwayBodyOffTheMainActor(_:_:)`` gives: the
/// landing glide is animatable, and the rows that wait sit beside rows that fade away.
nonisolated private func modifierBodiesOffTheMainActor(
    _ glide: LandingGlide, _ glideContent: LandingGlide.Content,
    _ wait: WaitsForTheFade, _ waitContent: WaitsForTheFade.Content
) {
    _ = glide.body(content: glideContent)
    _ = wait.body(content: waitContent)
}
