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

    private func mount(_ tasks: [TickTask], steps: [(UUID, String)] = [], showing destination: Destination = .today,
                       animates: Bool = false) async throws {
        _ = NSApplication.shared
        let made = AppFixtures.store(tasks: tasks)
        undo = made.undo
        for (parent, title) in steps { made.store.addStep(to: parent, title: title) }
        made.undo.removeAllActions()
        controller = AppController(store: made.store)
        controller.perform(.show(destination))
        controller.perform(.clearCaptureAndBrowse)
        controller.store.selectedTaskID = nil
        host = NSHostingView(rootView: FocusHandoffSurface(controller: controller, animates: animates))
        window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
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

    /// The Inbox: a task carried from tomorrow into Friday opens its gap among Friday's
    /// rows, Friday's header moving up with the rows that close over its place, and is
    /// dropped there with Friday's date.
    func testADragIntoAnotherDayOpensItsGapThereAndTakesThatDay() async throws {
        let tomorrow = AppFixtures.date(2026, 9, 23)
        let friday = AppFixtures.date(2026, 9, 25)
        let tasks = [AppFixtures.task("pack bags", dueAt: tomorrow, sortKey: 0),
                     AppFixtures.task("book taxi", dueAt: tomorrow, sortKey: SortKey.gap),
                     AppFixtures.task("call grandma", dueAt: friday, sortKey: 0),
                     AppFixtures.task("water the plants", dueAt: friday, sortKey: SortKey.gap)]
        try await mount(tasks, showing: .inbox)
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

    // MARK: - Only where the row lands

    /// A task due today, planned for `planned` and with an optional deadline.
    private func task(_ title: String, planned: Date? = nil, deadline: Date? = nil, sortKey: Double) -> TickTask {
        var task = AppFixtures.task(title, dueAt: deadline == nil ? AppFixtures.date(2026, 9, 22) : nil, sortKey: sortKey)
        task.plannedFor = deadline == nil ? planned ?? task.dueAt : nil
        task.deadlineAt = deadline
        return task
    }

    /// Today: a deadline, two rows carried from Friday, then three planned for today. A row
    /// planned for today carried up over the carried rows and the deadline keeps its gap at
    /// the top of today's rows, where a drop there lands it: the deadline and the carried
    /// rows never move, and let go over them it lands at the top of today's, nothing moving.
    func testARowPlannedForTodayCarriedOverTheCarriedRowsKeepsItsGapBelowThem() async throws {
        let friday = AppFixtures.date(2026, 9, 18)
        let tasks = [task("hand in the essay", deadline: AppFixtures.date(2026, 9, 22), sortKey: 0),
                     task("call the bank", planned: friday, sortKey: 1), task("renew passport", planned: friday, sortKey: 2),
                     task("pay rent", sortKey: 1), task("water the plants", sortKey: 2), task("buy milk", sortKey: 3)]
        try await mount(tasks)
        XCTAssertEqual(controller.store.todayRows().map(\.title), tasks.map(\.title))
        let (deadline, carried, planned, milk) = (tasks[0], Array(tasks[1...2]), Array(tasks[3...4]), tasks[5])

        // At rest a row every 34 pt from 40: the deadline, Friday's two, then today's three.
        var rest: [UUID: [[Int]]] = [:]
        for (index, task) in tasks.enumerated() { rest[task.id] = try band(contentY: header + row * CGFloat(index) + row / 2) }
        controller.store.selectedTaskID = milk.id
        await settle()
        let tintInset = try XCTUnwrap(try tintTop(), "a selected row is tinted") - (header + row * 5)
        controller.store.selectedTaskID = nil
        await settle()

        // With `buy milk` taken out its places are only today's: 3 at 142, the top of
        // today's rows, 4 at 176 and its own, 5 at 210. Never 0 to 2, among the deadline and
        // the carried rows, where a drop would land it at 3 anyway.
        let places: [CGFloat] = [142, 176, 210]
        let start = try point(x: Theme.separatorInset + 40, contentY: header + row * 5 + row / 2)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        var landing: Int?
        var lastTravel: CGFloat = 0
        var overCarried = false
        for travel in [20, 40, 60, 80, 100, 120, 140, 160, 180, 200, 170, 150] as [CGFloat] {
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y + travel)))
            lastTravel = travel
            await settle()
            guard controller.store.isInteracting else { continue }
            guard let tint = await liftedTint() else {
                XCTFail("travel \(travel): the drag is under way and its block is never drawn")
                continue
            }
            let liftedTop = tint - tintInset
            overCarried = overCarried || liftedTop < 142 - row
            landing = nearest(liftedTop, among: places)
            guard let place = landing else { continue }
            func clear(_ top: CGFloat) -> Bool { top + row <= liftedTop - 4 || top >= liftedTop + row + 10 }
            for (index, still) in ([deadline] + carried).enumerated() where clear(header + row * CGFloat(index)) {
                XCTAssertEqual(changed(try band(contentY: header + row * CGFloat(index) + row / 2), try XCTUnwrap(rest[still.id])), 0,
                               "travel \(travel): \(still.title) never moves")
            }
            for (index, other) in planned.enumerated() {
                let top = 142 + row * CGFloat(index) + (index >= place ? row : 0)
                guard clear(top) else { continue }
                XCTAssertEqual(changed(try band(contentY: top + row / 2), try XCTUnwrap(rest[other.id])), 0,
                               "travel \(travel): \(other.title) is drawn at \(top), with the gap at \(places[place])")
            }
        }
        XCTAssertTrue(overCarried, "the block was carried up over the carried rows")
        XCTAssertEqual(landing, 0, "and its gap stayed at the top of today's")

        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y + lastTravel)))
        await settle()
        XCTAssertFalse(controller.store.isInteracting, "the drag is over")
        XCTAssertEqual(controller.store.todayRows().map(\.id), [deadline.id] + carried.map(\.id) + [milk.id] + planned.map(\.id),
                       "it landed at the top of today's rows")
        for (index, task) in ([deadline] + carried).enumerated() {
            XCTAssertEqual(changed(try band(contentY: header + row * CGFloat(index) + row / 2), try XCTUnwrap(rest[task.id])), 0,
                           "\(task.title) is where it was")
        }
        for (index, task) in planned.enumerated() {
            XCTAssertEqual(changed(try band(contentY: 176 + row * CGFloat(index) + row / 2), try XCTUnwrap(rest[task.id])), 0,
                           "\(task.title) is where the gap had it: nothing moved as the block landed")
        }
        XCTAssertGreaterThan(inkPixels(try band(contentY: 142 + row / 2)), 50, "buy milk is drawn at the top of today's")
    }

    // MARK: - Update by update

    /// Where the first ink is in a one-point column at `x`, from content `top` down `height`.
    private func firstInk(x: CGFloat, top: CGFloat, height: CGFloat) throws -> CGFloat? {
        let column = try pixels(x: x, width: 1, contentY: top + height / 2, height: height)
        for index in 0..<(column.pixels.count / column.wide) where column.pixels[index * column.wide].contains(where: { $0 < 160 }) {
            return top + CGFloat(index) / column.scale
        }
        return nil
    }

    /// The darkest of a one-point column at `x` from content `top` down `height`, out of 255
    /// in its darkest channel: a hairline over white is about 241.
    private func darkest(x: CGFloat, top: CGFloat, height: CGFloat) throws -> Int {
        let column = try pixels(x: x, width: 1, contentY: top + height / 2, height: height)
        return stride(from: 0, to: column.pixels.count, by: column.wide).map { column.pixels[$0].min() ?? 255 }.min() ?? 255
    }

    /// `measure` after each of the next `turns` turns of the main queue. SwiftUI draws a
    /// change on a turn after the events that made it, and each reading is queued before
    /// any later update can be, so every update the list draws is read before the next one
    /// is drawn. Counted in turns, never timed: a busy machine makes the turns slower, not
    /// fewer.
    private func eachUpdate<Value>(_ turns: Int, _ measure: () throws -> Value) async throws -> [Value] {
        var readings: [Value] = []
        for _ in 0..<turns {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            readings.append(try measure())
        }
        return readings
    }

    /// Picking a block up moves no row below it: its room closes as its gap opens in its
    /// place, in one update, so the total height above them never changes and they never
    /// jump up and ease back down.
    ///
    /// A hop needs the room to close in one update and the gap to open in a later one. With
    /// animations off the list the first update leaves is drawn in full, the rows below a
    /// whole block out of place, however soon the second follows, so the window is read on
    /// every turn from the events that start the drag: a long title two rows under a block
    /// with subtasks is within 1 pt of where it was in every reading, the block drawn lifted
    /// in some. Then the same reading sees that title move up a block, in one step, on the
    /// update that carries the block's gap below it.
    func testPickingUpABlockMovesNoRowBelowIt() async throws {
        let today = AppFixtures.date(2026, 9, 22)
        let titles = ["history essay", "call mom", "a much longer title that reaches far", "pay rent"]
        let tasks = titles.enumerated().map { AppFixtures.task($1, dueAt: today, sortKey: SortKey.gap * Double($0)) }
        try await mount(tasks, steps: [(tasks[0].id, "outline"), (tasks[0].id, "draft")])
        // At rest the essay's block runs 40 to 130, call mom to 164, the long title from 164.
        let essayBlock = row + Theme.subtaskRowHeight * 2
        let longTop = header + essayBlock + row
        let probe: CGFloat = 200
        let rest = try XCTUnwrap(try firstInk(x: probe, top: header, height: 220), "the probe finds the long title")
        XCTAssertGreaterThan(rest, longTop)
        XCTAssertLessThan(rest, longTop + row)

        // Carried upward, over the header, its own place stays the nearest one.
        let start = try point(x: Theme.separatorInset + 40, contentY: header + row / 2)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        var travel: CGFloat = 0
        while !controller.store.isInteracting, travel < 100 {
            travel += 20
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y + travel)))
        }
        XCTAssertTrue(controller.store.isInteracting, "the drag started")
        let lifting = try await eachUpdate(24) { (title: try firstInk(x: probe, top: header, height: 220), lifted: try tintTop() != nil) }
        XCTAssertTrue(lifting.contains(where: \.lifted), "the block was drawn lifted")
        for (turn, reading) in lifting.enumerated() {
            XCTAssertLessThanOrEqual(abs((reading.title ?? .infinity) - rest), 1,
                                     "on turn \(turn + 1) of the drag the long title is at \(reading.title ?? -1), not \(rest)")
        }

        // Carried down until its top is nearest place 2, under the long title, which moves
        // up into the block's room.
        grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - row * 2)))
        let carrying = try await eachUpdate(24) { try firstInk(x: probe, top: header, height: 220) }
        let moved = rest - essayBlock
        XCTAssertEqual(carrying.last.flatMap { $0 } ?? 0, moved, accuracy: 1, "the long title ends a block higher")
        XCTAssertTrue(carrying.allSatisfy { abs(($0 ?? 0) - rest) <= 1 || abs(($0 ?? 0) - moved) <= 1 },
                      "in one step, as an update is drawn in full: \(carrying.map { Int($0 ?? -1) })")
        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - row * 2)))
        await settle()
        XCTAssertFalse(controller.store.isInteracting, "the drag is over")
    }

    // MARK: - With animations on

    /// `measure` about every 4 ms for `duration`, as the window draws: the frames of an
    /// animation, with the milliseconds since sampling began. The window draws between
    /// samples, so each sees whatever frame was last drawn.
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

    /// A drop the store refuses, as when the row took a deadline while it was carried and
    /// is ordered by it now: the block glides to where its row is, its own place at the
    /// top, and the rows close back, rather than gliding to the gap and the row then
    /// popping up at home.
    func testADropTheStoreRefusesGlidesToWhereItsRowIs() async throws {
        let today = AppFixtures.date(2026, 9, 22)
        let titles = ["buy milk", "call mom", "pay rent", "water the plants", "walk the dog"]
        let tasks = titles.enumerated().map { AppFixtures.task($1, dueAt: today, sortKey: SortKey.gap * Double($0)) }
        try await mount(tasks, animates: true)
        let milk = tasks[0]
        let home = header
        controller.store.selectedTaskID = milk.id
        _ = try await frames(for: .milliseconds(200)) { () }
        let tintInset = try XCTUnwrap(try tintTop(), "a selected row is tinted") - home
        controller.store.selectedTaskID = nil
        _ = try await frames(for: .milliseconds(200)) { () }

        // Carried down three rows, its gap under water the plants.
        let start = try point(x: Theme.separatorInset + 40, contentY: home + row / 2)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        for travel in stride(from: 20, through: 100, by: 20).map({ CGFloat($0) }) {
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - travel)))
            _ = try await frames(for: .milliseconds(30)) { () }
        }
        _ = try await frames(for: .milliseconds(300)) { () }
        XCTAssertTrue(controller.store.isInteracting, "the drag is under way")
        let carried = try XCTUnwrap(try tintTop()) - tintInset
        XCTAssertEqual(carried, home + 100, accuracy: 2, "carried down 100 pt")

        // A deadline today while it is carried: a deadline row is ordered by its deadline,
        // never by hand, so the store takes no drop of it, and its row stays first, at home.
        controller.store.setDeadline(milk.id, to: ResolvedDate(date: today, hasTime: false))
        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - 100)))
        let landing = try await frames(for: .milliseconds(400)) { try tintTop().map { $0 - tintInset } }
        XCTAssertFalse(controller.store.isInteracting, "the drag is over")
        XCTAssertEqual(controller.store.todayRows().first?.id, milk.id)
        XCTAssertEqual(landing.last?.value ?? 0, home, accuracy: 1, "the block came home")
        XCTAssertTrue(landing.contains { ($0.value ?? 0) < carried - 8 && ($0.value ?? 0) > home + 8 },
                      "gliding there: \(landing.map { Int($0.value ?? -1) })")
    }

    /// The landing block turns into its row with nothing popping in: the hairline under the
    /// last subtask, which the carried block has none of, comes in as it lands, so whenever
    /// it is drawn over its row the hairline is there, and stays when the row takes over.
    func testALandingBlockHasItsRowsHairlineWhenItArrives() async throws {
        let today = AppFixtures.date(2026, 9, 22)
        let titles = ["history essay", "call mom", "pay rent", "buy milk"]
        let tasks = titles.enumerated().map { AppFixtures.task($1, dueAt: today, sortKey: SortKey.gap * Double($0)) }
        try await mount(tasks, steps: [(tasks[0].id, "outline"), (tasks[0].id, "draft")], animates: true)
        let essay = tasks[0]
        let essayBlock = row + Theme.subtaskRowHeight * 2
        controller.store.selectedTaskID = essay.id
        _ = try await frames(for: .milliseconds(200)) { () }
        let tintInset = try XCTUnwrap(try tintTop(), "a selected row is tinted") - header
        // At rest, under the selected essay, its last subtask's hairline at 129 to 130.
        let probe: CGFloat = 300
        XCTAssertLessThan(try darkest(x: probe, top: header + essayBlock - 3, height: 6), 250, "the probe finds a hairline at rest")
        controller.store.selectedTaskID = nil
        _ = try await frames(for: .milliseconds(200)) { () }

        // Carried down 40 pt: its place is 1, under call mom, at 74.
        let start = try point(x: Theme.separatorInset + 40, contentY: header + row / 2)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        var travel: CGFloat = 0
        while !controller.store.isInteracting, travel < 100 {
            travel += 20
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - travel)))
            _ = try await frames(for: .milliseconds(30)) { () }
        }
        grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - 40)))
        _ = try await frames(for: .milliseconds(300)) { () }
        let landed = header + row
        let hairline = landed + essayBlock
        XCTAssertTrue(controller.store.isInteracting, "the drag is under way")

        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - 40)))
        let landing = try await frames(for: .milliseconds(400)) { () -> (top: CGFloat?, line: Int) in
            let top = try tintTop().map { $0 - tintInset }
            return (top, try darkest(x: probe, top: hairline - 3, height: 6))
        }
        XCTAssertEqual(controller.store.todayRows().map(\.id), [tasks[1].id, essay.id, tasks[2].id, tasks[3].id])
        let over = landing.filter { abs(($0.value.top ?? 0) - landed) <= 0.5 }
        XCTAssertFalse(over.isEmpty, "the block was seen over its row: \(landing.map { $0.value.top ?? -1 })")
        for frame in over {
            XCTAssertLessThan(frame.value.line, 250, "\(Int(frame.ms)) ms after the drop the block is over its row with no hairline")
        }
        XCTAssertLessThan(try darkest(x: probe, top: hairline - 3, height: 6), 250, "and the row has it")
    }

    /// A block deleted while it glides onto its row is let go: put back with Undo, its row
    /// is drawn, and when the rows above it change it moves with them, with no copy of it
    /// left over the row that takes its place.
    func testABlockDeletedWhileItLandsLeavesNothingBehind() async throws {
        let today = AppFixtures.date(2026, 9, 22)
        let titles = ["call mom", "pay rent", "water the plants", "walk the dog", "buy milk"]
        let tasks = titles.enumerated().map { AppFixtures.task($1, dueAt: today, sortKey: SortKey.gap * Double($0)) }
        try await mount(tasks, animates: true)
        let (call, pay, water, walk) = (tasks[0], tasks[1], tasks[2], tasks[3])
        let milkRest = try band(contentY: header + row * 4 + row / 2)

        // Carried down two rows, under water the plants, and let go.
        let start = try point(x: Theme.separatorInset + 40, contentY: header + row / 2)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        for travel in [20, 40, 60] as [CGFloat] {
            grabbed.mouseDragged(with: try mouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - travel)))
            _ = try await frames(for: .milliseconds(30)) { () }
        }
        _ = try await frames(for: .milliseconds(300)) { () }
        XCTAssertTrue(controller.store.isInteracting, "the drag is under way")
        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - 60)))
        XCTAssertEqual(controller.store.todayRows().map(\.id), [pay.id, water.id, call.id, walk.id, tasks[4].id])
        // Deleted before the block has glided onto its row, then put back.
        controller.store.delete(call.id)
        _ = try await frames(for: .milliseconds(400)) { () }
        controller.store.undo()
        _ = try await frames(for: .milliseconds(400)) { () }
        XCTAssertEqual(controller.store.todayRows().map(\.id), [pay.id, water.id, call.id, walk.id, tasks[4].id])
        XCTAssertGreaterThan(inkPixels(try band(contentY: header + row * 2 + row / 2)), 50, "call mom's row is drawn")

        // The rows above it go: call mom moves up with them, walk the dog into its place.
        controller.store.delete(pay.id)
        controller.store.delete(water.id)
        _ = try await frames(for: .milliseconds(500)) { () }
        XCTAssertEqual(controller.store.todayRows().map(\.id), [call.id, walk.id, tasks[4].id])
        XCTAssertGreaterThan(inkPixels(try band(contentY: header + row / 2)), 50, "call mom moved up")
        XCTAssertEqual(changed(try band(contentY: header + row * 2 + row / 2), milkRest), 0,
                       "buy milk is in call mom's old place, with nothing drawn over it")
        XCTAssertEqual(inkPixels(try band(contentY: header + row * 3 + row / 2)), 0, "nothing is drawn below the rows")
    }
}
