import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// A drag in a real window hosting the real list, judged by its pixels: the rows part to
/// open a gap the dragged block's height where it would land, the block is carried above
/// them, and nothing is ever drawn across the words being carried.
///
/// The drag is real mouse events on a task's title, in steps of 20 pt, since SwiftUI's
/// drag never started from synthesised steps of 3 or 8 pt. SwiftUI starts measuring a drag
/// from whichever of those events it recognises it on, which varies from run to run, so
/// the lifted block is found by its pixels, the top of its selection tint, rather than
/// assumed from the pointer. Where it should land and where each row should then be drawn
/// are written out by hand from the fixed row heights, not asked of ``ListLayout``, and a
/// row is found where it should be by comparing a band of the window there with the same
/// row's band at rest. The test surface draws without animation, so every frame is the
/// end of its change and nothing waits.
@MainActor
final class DragGapTests: XCTestCase {
    private var window: NSWindow!
    private var host: NSHostingView<FocusHandoffSurface>!
    private var controller: AppController!
    private var undo: UndoManager?

    private let header = Theme.sectionHeaderHeight
    private let row = Theme.rowHeight

    override func tearDown() async throws {
        window?.close()
        window = nil
        host = nil
        controller = nil
    }

    private func mount(_ tasks: [TickTask], steps: [(UUID, String)] = [], showing destination: Destination = .today) async throws {
        _ = NSApplication.shared
        let made = AppFixtures.store(tasks: tasks)
        undo = made.undo
        for (parent, title) in steps { made.store.addStep(to: parent, title: title) }
        made.undo.removeAllActions()
        controller = AppController(store: made.store)
        controller.perform(.show(destination))
        controller.perform(.clearCaptureAndBrowse)
        controller.store.selectedTaskID = nil
        host = NSHostingView(rootView: FocusHandoffSurface(controller: controller))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        await settle()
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

    private var document: NSView {
        get throws {
            let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first, "the list scrolls")
            return try XCTUnwrap(scrollView.documentView)
        }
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

    /// A box of the window, `width` by `height` points from `x` and centred on `y` in
    /// content coordinates, as the window draws it: each pixel's red, green and blue out of
    /// 255, row by row from the top, how many pixels make a row, and pixels per point.
    private func pixels(x: CGFloat = 0, width: CGFloat? = nil, contentY y: CGFloat,
                        height: CGFloat) throws -> (pixels: [[Int]], wide: Int, scale: CGFloat) {
        let width = try width ?? document.bounds.width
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

    /// A band across the whole list, `height` points tall and centred on `y`.
    private func band(contentY y: CGFloat, height: CGFloat = 20) throws -> [[Int]] {
        try pixels(contentY: y, height: height).pixels
    }

    /// How many pixels of two bands differ by more than a hair in some channel.
    private func changed(_ one: [[Int]], _ other: [[Int]]) -> Int {
        zip(one, other).filter { pair in zip(pair.0, pair.1).contains { abs($0 - $1) > 8 } }.count
    }

    /// The accent, which a drop line was drawn in.
    private var accent: [Int] {
        let color = NSColor.controlAccentColor.usingColorSpace(.sRGB)
        return [color?.redComponent, color?.greenComponent, color?.blueComponent].map { Int((($0 ?? 0) * 255).rounded()) }
    }

    /// How many pixels in a band are the accent, or near it.
    private func accentPixels(_ band: [[Int]]) -> Int {
        let accent = accent
        return band.filter { pixel in zip(pixel, accent).allSatisfy { abs($0 - $1) < 48 } }.count
    }

    /// How many pixels in a band are ink: text, a checkbox or a line, far from the list's
    /// white. A lifted block's shadow darkens the white by a few levels only.
    private func inkPixels(_ band: [[Int]]) -> Int {
        band.filter { $0.contains { $0 < 200 } }.count
    }

    /// Where the topmost selection tint is in the list, in content coordinates, looking
    /// down a column left of the checkboxes: the selected row's, which while a drag is
    /// under way is the lifted block's, since the drag selects it and hides its row.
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

    /// The top of the lifted block's tint, once SwiftUI has drawn the drag: a gesture's
    /// change is now and then drawn a pass after the events that made it, so the window is
    /// settled again until it shows, a bounded number of times.
    private func liftedTint() async -> CGFloat? {
        for _ in 0..<10 {
            if let tint = try? tintTop() { return tint }
            await settle()
        }
        return nil
    }

    /// The place among `tops` nearest `y`, or `nil` when `y` is within 3 pt of the middle
    /// between two, where a pixel's rounding could tip it either way.
    private func nearest(_ y: CGFloat, among tops: [CGFloat]) -> Int? {
        let ranked = tops.indices.sorted { abs(tops[$0] - y) < abs(tops[$1] - y) }
        guard let first = ranked.first else { return nil }
        if ranked.count > 1, abs(tops[ranked[1]] - y) - abs(tops[first] - y) < 6 { return nil }
        return first
    }

    // MARK: - The gap

    /// Today: a task with two subtasks (a 90 pt block), then one-row tasks. `call mom` is
    /// carried down and back up; at each step every row the lifted block leaves in view is
    /// where the gap puts it, the gap shows as empty list between the rows and the block,
    /// and no pixel of the list is the accent a drop line was drawn in, across the carried
    /// title or anywhere else. Let go, it lands where its gap was.
    func testTheRowsPartToShowWhereTheBlockLandsAndNothingCrossesItsTitle() async throws {
        let today = AppFixtures.date(2026, 9, 22)
        let titles = ["history essay", "call mom", "pay rent", "water the plants", "walk the dog", "buy milk", "read ch 4"]
        let tasks = titles.enumerated().map { AppFixtures.task($1, dueAt: today, sortKey: SortKey.gap * Double($0)) }
        try await mount(tasks, steps: [(tasks[0].id, "outline"), (tasks[0].id, "draft")])
        let call = tasks[1]
        let others = Array(tasks.dropFirst(2))

        // At rest: the essay's block runs 40 to 130, then a row every 34 pt from 130.
        let essayBlock = row + Theme.subtaskRowHeight * 2
        let firstTop = header + essayBlock
        var rest: [UUID: [[Int]]] = [:]
        for (index, task) in tasks.dropFirst().enumerated() {
            rest[task.id] = try band(contentY: firstTop + row * CGFloat(index) + row / 2)
        }
        let essayRest = try band(contentY: header + row / 2)
        XCTAssertGreaterThan(inkPixels(try XCTUnwrap(rest[call.id])), 50, "the probe is on a row")
        // How far below a selected row's top its tint starts.
        controller.store.selectedTaskID = call.id
        await settle()
        let tintInset = try XCTUnwrap(try tintTop(), "a selected row is tinted") - firstTop
        XCTAssertLessThan(abs(tintInset), 4)
        controller.store.selectedTaskID = nil
        await settle()

        // With `call mom` taken out, place `p` among the five rows after the essay has its
        // gap from 130 + 34p, its own place being 0; the nearest to the lifted block's top
        // wins, and the rows from the place down sit a row lower than closed up.
        let places = (0...others.count).map { firstTop + row * CGFloat($0) }
        let start = try point(x: Theme.separatorInset + 40, contentY: firstTop + row / 2)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        var visited: Set<Int> = []
        var landing: Int?
        var lastTravel: CGFloat = 0
        for travel in [20, 40, 60, 80, 100, 120, 140, 110, 70, 30, 10, 50, 90] as [CGFloat] {
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - travel)))
            lastTravel = travel
            await settle()
            guard controller.store.isInteracting else { continue }
            guard let tint = await liftedTint() else {
                XCTFail("travel \(travel): the drag is under way and its block is never drawn")
                continue
            }
            let liftedTop = tint - tintInset
            landing = nearest(liftedTop, among: places)
            guard let place = landing else { continue }
            visited.insert(place)
            let gapTop = places[place]

            XCTAssertEqual(changed(try band(contentY: header + row / 2), essayRest), 0, "travel \(travel): the essay stays")
            for (index, other) in others.enumerated() {
                let top = firstTop + row * CGFloat(index) + (index >= place ? row : 0)
                // Rows the lifted block or its shadow reaches are not judged.
                guard top + row <= liftedTop - 4 || top >= liftedTop + row + 10 else { continue }
                XCTAssertEqual(changed(try band(contentY: top + row / 2), try XCTUnwrap(rest[other.id])), 0,
                               "travel \(travel): \(other.title) is drawn at \(top), with the gap at \(gapTop)")
            }

            // The stretch of the gap the block does not cover is empty list.
            let (openTop, openBottom) = liftedTop > gapTop ? (gapTop + 1, liftedTop - 2) : (liftedTop + row + 2, gapTop + row - 1)
            if openBottom - openTop >= 4 {
                let strip = try band(contentY: (openTop + openBottom) / 2, height: openBottom - openTop)
                XCTAssertEqual(inkPixels(strip), 0, "travel \(travel): the gap at \(gapTop) shows as empty list")
            }

            let carried = try band(contentY: liftedTop + row / 2, height: row - 4)
            XCTAssertGreaterThan(inkPixels(carried), 50, "travel \(travel): the carried title is drawn")
            XCTAssertEqual(accentPixels(carried), 0, "travel \(travel): nothing is drawn across the carried title")
            let list = try band(contentY: header + (essayBlock + row * 6) / 2, height: essayBlock + row * 6)
            XCTAssertEqual(accentPixels(list), 0, "travel \(travel): no drop line anywhere")
        }
        XCTAssertGreaterThanOrEqual(visited.count, 3, "the block passed over several places: \(visited.sorted())")
        // Let go clear of a midpoint, so where it lands is not a pixel's rounding.
        for nudge in [7, 14] as [CGFloat] where landing == nil {
            lastTravel += nudge
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - lastTravel)))
            await settle()
            let tint = await liftedTint()
            landing = nearest(try XCTUnwrap(tint) - tintInset, among: places)
        }
        let place = try XCTUnwrap(landing, "the last step was clear of a midpoint")

        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - lastTravel)))
        await settle()
        XCTAssertFalse(controller.store.isInteracting, "the drag is over")
        var order = others
        order.insert(call, at: place)
        XCTAssertEqual(controller.store.todayRows().map(\.title), ["history essay"] + order.map(\.title), "it landed at place \(place)")
        for (index, task) in order.enumerated() where task.id != call.id {
            XCTAssertEqual(changed(try band(contentY: firstTop + row * CGFloat(index) + row / 2), try XCTUnwrap(rest[task.id])), 0,
                           "\(task.title) is where the gap had it: nothing moved as the block landed")
        }
        let landed = try band(contentY: firstTop + row * CGFloat(place) + row / 2)
        XCTAssertGreaterThan(inkPixels(landed), 50)
        XCTAssertEqual(accentPixels(landed), 0)

        // The block that glided onto its row is gone once it has: moved on with the
        // keyboard, `call mom` gives its place to the row after it, with nothing left drawn
        // over that row.
        let next = order[place + 1]
        controller.perform(.moveWithinSection(delta: 1))
        await settle()
        XCTAssertEqual(controller.store.todayRows().map(\.id).dropFirst(place + 1).first, next.id)
        XCTAssertEqual(changed(try band(contentY: firstTop + row * CGFloat(place) + row / 2), try XCTUnwrap(rest[next.id])), 0,
                       "no landed copy of the block lingers over the list")
    }

    /// Scheduled: a task carried from tomorrow into Friday opens its gap among Friday's
    /// rows, Friday's header moving up with the rows that close over its place, and is
    /// dropped there with Friday's date.
    func testADragIntoAnotherDayOpensItsGapThereAndTakesThatDay() async throws {
        let tomorrow = AppFixtures.date(2026, 9, 23)
        let friday = AppFixtures.date(2026, 9, 25)
        let tasks = [AppFixtures.task("pack bags", dueAt: tomorrow, sortKey: 0),
                     AppFixtures.task("book taxi", dueAt: tomorrow, sortKey: SortKey.gap),
                     AppFixtures.task("call grandma", dueAt: friday, sortKey: 0),
                     AppFixtures.task("water the plants", dueAt: friday, sortKey: SortKey.gap)]
        try await mount(tasks, showing: .scheduled)
        let (pack, book, grandma, water) = (tasks[0], tasks[1], tasks[2], tasks[3])
        XCTAssertEqual(controller.store.groupedEntries().map(\.entries.count), [2, 2], "two days, two tasks each")

        // At rest: tomorrow's header, its rows from 40 to 108, Friday's header 108 to 148,
        // its rows 148 to 216.
        // Friday's header by its title: its count changes with what is dropped into it.
        func headerBand(_ y: CGFloat) throws -> [[Int]] { try pixels(width: 200, contentY: y, height: 20).pixels }
        let fridayHeaderRest = try headerBand(header * 1.5 + row * 2)
        let bookRest = try band(contentY: header + row * 1.5)
        let grandmaRest = try band(contentY: header * 2 + row * 2.5)
        let waterRest = try band(contentY: header * 2 + row * 3.5)
        controller.store.selectedTaskID = pack.id
        await settle()
        let tintInset = try XCTUnwrap(try tintTop()) - header
        controller.store.selectedTaskID = nil
        await settle()

        // With `pack bags` taken out: `book taxi` 40 to 74, Friday's header 74 to 114, its
        // rows 114 to 182. The places are tomorrow's 0 at 40 and 1 at 74, and Friday's 0
        // at 114, 1 at 148 and 2 at 182. With the gap at each, what is drawn where:
        // Friday's header's top, call grandma's and water the plants'.
        let places: [(group: Int, index: Int, top: CGFloat)] = [(0, 0, 40), (0, 1, 74), (1, 0, 114), (1, 1, 148), (1, 2, 182)]
        let drawn: [(CGFloat, CGFloat, CGFloat)] = [(108, 148, 182), (108, 148, 182), (74, 148, 182), (74, 114, 182), (74, 114, 148)]

        let start = try point(x: Theme.separatorInset + 40, contentY: header + row / 2)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        var landing: Int?
        var visited: Set<Int> = []
        var lastTravel: CGFloat = 0
        for travel in stride(from: 20, through: 200, by: 20).map({ CGFloat($0) }) {
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - travel)))
            lastTravel = travel
            await settle()
            guard controller.store.isInteracting else { continue }
            guard let tint = await liftedTint() else {
                XCTFail("travel \(travel): the drag is under way and its block is never drawn")
                continue
            }
            let liftedTop = tint - tintInset
            landing = nearest(liftedTop, among: places.map(\.top))
            guard let place = landing else { continue }
            visited.insert(place)
            let (headerTop, grandmaTop, waterTop) = drawn[place]
            func clear(_ top: CGFloat, _ height: CGFloat) -> Bool {
                top + height <= liftedTop - 4 || top >= liftedTop + row + 10
            }
            if place > 0, clear(header, row) {
                XCTAssertEqual(changed(try band(contentY: header + row / 2), bookRest), 0,
                               "travel \(travel): book taxi closed up over the place left")
            }
            if clear(headerTop, header) {
                XCTAssertEqual(changed(try headerBand(headerTop + header / 2), fridayHeaderRest), 0,
                               "travel \(travel): Friday's header is at \(headerTop)")
            }
            if clear(grandmaTop, row) {
                XCTAssertEqual(changed(try band(contentY: grandmaTop + row / 2), grandmaRest), 0,
                               "travel \(travel): call grandma is at \(grandmaTop)")
            }
            if clear(waterTop, row) {
                XCTAssertEqual(changed(try band(contentY: waterTop + row / 2), waterRest), 0,
                               "travel \(travel): water the plants is at \(waterTop)")
            }
            if places[place].group == 1, places[place].index == 1 { break }
        }
        XCTAssertTrue(visited.contains(2), "the block passed under Friday's header: \(visited.sorted())")
        let place = try XCTUnwrap(landing)
        XCTAssertEqual(places[place].group, 1, "let go over Friday")

        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - lastTravel)))
        await settle()
        XCTAssertFalse(controller.store.isInteracting, "the drag is over")
        XCTAssertEqual(controller.store.task(id: pack.id)?.plannedFor, friday, "dropped into Friday, it is Friday's")
        var fridayOrder = [grandma.title, water.title]
        fridayOrder.insert(pack.title, at: places[place].index)
        XCTAssertEqual(controller.store.groupedEntries().last?.entries.map(\.task.title), fridayOrder)
        XCTAssertEqual(controller.store.groupedEntries().first?.entries.map(\.task.id), [book.id])
        let (headerTop, grandmaTop, waterTop) = drawn[place]
        XCTAssertEqual(changed(try headerBand(headerTop + header / 2), fridayHeaderRest), 0, "and lands with nothing moving")
        XCTAssertEqual(changed(try band(contentY: grandmaTop + row / 2), grandmaRest), 0)
        XCTAssertEqual(changed(try band(contentY: waterTop + row / 2), waterRest), 0)
    }

    // MARK: - What a drag holds back

    /// Grabs `taskID`'s row and carries it down until its block is drawn lifted, returning
    /// the view the gesture runs on, where the mouse went down, and how far it travelled.
    private func lift(_ taskID: UUID, rowTop: CGFloat) async throws -> (grabbed: NSView, start: NSPoint, travel: CGFloat) {
        let start = try point(x: Theme.separatorInset + 40, contentY: rowTop + row / 2)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        var travel: CGFloat = 0
        while !controller.store.isInteracting, travel < 100 {
            travel += 20
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - travel)))
            await settle()
        }
        XCTAssertTrue(controller.store.isInteracting, "the drag is under way")
        let drawn = await liftedTint()
        XCTAssertNotNil(drawn, "the block is drawn lifted")
        return (grabbed, start, travel)
    }

    /// A day boundary that passes mid-drag waits, so the rows the drag parted cannot move
    /// under it, and runs as soon as the block is dropped, after the drop has landed.
    func testADayRollWaitsForTheDragAndRunsWhenTheBlockIsDropped() async throws {
        let yesterday = AppFixtures.date(2026, 9, 21, 9, 30)
        let today = AppFixtures.date(2026, 9, 22)
        var carried = AppFixtures.task("ship the deck", dueAt: yesterday, hasTime: true, sortKey: 0)
        carried.plannedFor = yesterday
        let tasks = [carried] + ["call mom", "pay rent", "water the plants"].enumerated().map {
            AppFixtures.task($1, dueAt: today, sortKey: SortKey.gap * Double($0 + 1))
        }
        try await mount(tasks)
        controller.store.lastSeenAt = AppFixtures.date(2026, 9, 21, 23, 0)
        XCTAssertEqual(controller.store.todayRows().map(\.id), tasks.map(\.id))

        let (grabbed, start, travel) = try await lift(tasks[1].id, rowTop: header + row)
        let parted = try band(contentY: header + row * 3, height: row * 4)
        controller.store.rollDayForwardIfNeeded()
        await settle()
        XCTAssertTrue(controller.store.hasPendingRoll, "the roll waits for the drag")
        XCTAssertEqual(controller.store.task(id: carried.id)?.dueAt, yesterday)
        XCTAssertEqual(changed(try band(contentY: header + row * 3, height: row * 4), parted), 0,
                       "nothing moves under the block while it is carried")

        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - travel)))
        await settle()
        XCTAssertFalse(controller.store.isInteracting, "the drag is over")
        XCTAssertFalse(controller.store.hasPendingRoll, "and the roll ran")
        XCTAssertEqual(controller.store.task(id: carried.id)?.dueAt, today, "carried to today")
        XCTAssertEqual(Set(controller.store.todayRows().map(\.id)), Set(tasks.map(\.id)), "every row is still there")
    }

    /// Edge autoscroll can carry the dragged row out of what the `LazyVStack` has drawn,
    /// which takes away the view its gesture runs on, so the gesture never ends. The row,
    /// taking no room while its block is lifted, still goes when it is scrolled away, and
    /// its going ends the drag: the interaction closes, so a day roll is not held back for
    /// the rest of the session, and the list is live again.
    func testADragWhoseRowIsScrolledAwayStillEnds() async throws {
        let today = AppFixtures.date(2026, 9, 22)
        let tasks = (0..<80).map { AppFixtures.task("errand \($0)", dueAt: today, sortKey: SortKey.gap * Double($0)) }
        try await mount(tasks)
        _ = try await lift(tasks[0].id, rowTop: header)

        // As autoscroll moves it: the clip view, straight to the far end.
        let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first)
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: try document.bounds.height - clip.bounds.height))
        scrollView.reflectScrolledClipView(clip)
        await settle()
        XCTAssertFalse(controller.store.isInteracting, "the drag ended when its row went")

        controller.store.lastSeenAt = AppFixtures.date(2026, 9, 21, 23, 0)
        controller.store.rollDayForwardIfNeeded()
        XCTAssertFalse(controller.store.hasPendingRoll, "nothing holds a day roll back")
        XCTAssertEqual(controller.store.todayRows().count, tasks.count, "every row is still there")
    }
}
