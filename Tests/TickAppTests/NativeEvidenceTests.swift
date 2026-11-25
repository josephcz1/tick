import AppKit
@preconcurrency import ScreenCaptureKit
import SwiftUI
import Vision
import XCTest
@testable import Tick
@testable import TickCore

/// Opt-in native rendering and field-editor check. Run with TICK_UI_EVIDENCE_DIR
/// pointing at a writable evidence directory. This never opens the user's database.
///
/// Every window here is an ``OffScreenWindow``, off every screen, and every capture comes
/// from ScreenCaptureKit, which captures a window there, so a run shows nothing to the person
/// at the Mac and takes nothing from them. Off the screens, AppKit draws a popover's arrow at
/// the popover's edge, though the popover itself opens where it does on a screen.
///
/// The tests of a real menu or the menu bar, which only a screen shows and whose menus take
/// the pointer and the keyboard while open, skip unless TICK_UI_EVIDENCE_ON_SCREEN is also
/// set. With it set, every test here runs on the screen as the app does, arrows and all: a run
/// may only set it when the person at the Mac has agreed to see windows and menus appear.
@MainActor
final class NativeEvidenceTests: XCTestCase {
    override func setUp() async throws {
        if ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_ON_SCREEN"] != nil {
            try OffScreen.showOnScreen(in: self)
        }
    }

    func testCaptureRenderAndPersist() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let database = try TaskDatabase.open(at: output.appendingPathComponent("tasks.sqlite"))
        XCTAssertTrue(try database.loadAll().isEmpty, "Use a fresh evidence directory")
        let queue = WriteQueue(database: database)
        let store = TaskStore(clock: AppFixtures.clock, database: database, writeQueue: queue)
        try await store.load()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        // The capture field on its own line, with no hint under it, light and dark.
        let empty = output.appendingPathComponent("00-capture-empty-light.png")
        try snapshot(host, to: empty)
        for hint in ["Return adds", "verbatim"] {
            XCTAssertFalse(try recognizedText(empty).contains(hint), "no hint line: \(hint)")
        }
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("00-capture-empty-dark.png"))
        window.appearance = NSAppearance(named: .aqua)
        host.rootView = EvidenceSurface(controller: controller)
        await settle(host)

        XCTAssertEqual(store.destination, .inbox, "Tick opens on the Inbox")
        func capture(_ text: String, verbatim: Bool = false) async throws {
            controller.perform(.focusCapture)
            await settle(host)
            let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }
                .first { $0.placeholderString == "Add a task…" })
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(controller.captureText, text)
            await settle(host)
            if text == "ship the deck friday 3pm" && !verbatim {
                XCTAssertEqual(controller.capturePreview.resolved?.date, AppFixtures.date(2026, 9, 25, 15))
                let preview = output.appendingPathComponent("01-capture-preview.png")
                try snapshot(host, to: preview)
                let previewText = try recognizedText(preview)
                XCTAssertTrue(previewText.contains("Fri"), "the chip names the day, inside the field: \(previewText)")
                XCTAssertFalse(previewText.contains("verbatim"), previewText)
                window.appearance = NSAppearance(named: .darkAqua)
                host.rootView = EvidenceSurface(controller: controller, dark: true)
                await settle(host)
                try snapshot(host, to: output.appendingPathComponent("01-capture-preview-dark.png"))
                window.appearance = NSAppearance(named: .aqua)
                host.rootView = EvidenceSurface(controller: controller)
                await settle(host)
            }
            // Fetched afresh: the dark frame above re-rendered the window, and a held field
            // editor can go stale across that.
            try XCTUnwrap(field.currentEditor() as? NSTextView).doCommand(by: verbatim
                ? #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
                : #selector(NSResponder.insertNewline(_:)))
            await settle(host)
            XCTAssertEqual(controller.captureText, "")
        }

        try await capture("ship the deck friday 3pm")
        try await capture("read chapter 5")
        try await capture("buy 2 tickets")
        try await capture("pay invoice 5")
        try await capture("review at noon")
        try await capture("water the plants tonight")
        try await capture("taxes oct 15")
        try await capture("call mom tomorrow at 6")
        try await capture("ship the deck friday 3pm", verbatim: true)
        XCTAssertEqual(store.tasks.count, 9)
        // No date phrase, or no parsing at all, typed into the Inbox means no date: No date's, not Today's.
        for title in ["read chapter 5", "buy 2 tickets", "pay invoice 5", "ship the deck friday 3pm"] {
            let task = try XCTUnwrap(store.tasks.first { $0.title == title })
            XCTAssertNil(task.dueAt)
            XCTAssertNil(task.deadlineAt)
            XCTAssertNil(store.todayGroup(of: task), "\(title) is not Today's")
        }
        let deck = try XCTUnwrap(store.tasks.first { $0.title == "ship the deck" })
        XCTAssertEqual(deck.dueAt, AppFixtures.date(2026, 9, 25, 15))
        let review = try XCTUnwrap(store.tasks.first { $0.title == "review" })
        let plants = try XCTUnwrap(store.tasks.first { $0.title == "water the plants" })
        controller.perform(.clearCaptureAndBrowse)
        store.selectedTaskID = plants.id
        XCTAssertTrue(controller.handle(KeyChord(.upArrow, .command)))
        // Today's two timed captures: noon, then tonight, which moved up past noon.
        XCTAssertEqual(store.tasks(in: .today).map(\.id).suffix(2), [plants.id, review.id])
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        // Ticked off, the row leaves the list, and the row below takes its place.
        XCTAssertEqual(store.tasks(in: .today).map(\.id).last, review.id)
        XCTAssertFalse(store.orderedTaskIDs().contains(plants.id))
        XCTAssertNotNil(store.task(id: plants.id)?.completedAt)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("02-ticked-off-light.png"))
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("03-ticked-off-dark.png"))

        store.selectedTaskID = deck.id
        XCTAssertTrue(controller.handle(KeyChord(.character("m"))))
        XCTAssertEqual(store.task(id: deck.id)?.plannedFor, AppFixtures.date(2026, 9, 23))
        XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
        XCTAssertEqual(store.task(id: deck.id), deck)
        controller.perform(.beginFilter)
        store.filterText = "deck"
        await settle(host)
        // The search finds both decks, the verbatim one under No date and Friday's under its day.
        XCTAssertEqual(store.orderedTaskIDs().count, 2)
        try snapshot(host, to: output.appendingPathComponent("04-filter.png"))
        controller.perform(.clearFilter)

        store.clock = FixedClock(now: AppFixtures.date(2026, 9, 26, 10), calendar: AppFixtures.calendar)
        store.rollDayForwardIfNeeded()
        let carried = try XCTUnwrap(store.task(id: deck.id))
        XCTAssertEqual(store.carriedDays(for: carried), 1)
        XCTAssertFalse(carried.dueHasTime)
        XCTAssertEqual(carried.plannedFor, deck.plannedFor)
        window.appearance = NSAppearance(named: .aqua)
        host.rootView = EvidenceSurface(controller: controller)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("05-carry-forward.png"))
        let frames = DisplayFrames()
        let displayed = expectation(description: "Native renderer presents 30 frames")
        frames.done = { displayed.fulfill() }
        let link = try OffScreen.displayLink(target: frames, selector: #selector(DisplayFrames.tick(_:)))
        link.add(to: .main, forMode: .common)
        await fulfillment(of: [displayed], timeout: 5)
        link.invalidate()
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("06-carry-after-frames.png"))
        try await store.flush()
        try await queue.shutdown()
        let reopened = try TaskDatabase.open(at: output.appendingPathComponent("tasks.sqlite"))
        let rows = try reopened.loadAll()
        XCTAssertEqual(Set(rows.map(\.id)), Set(store.tasks.map(\.id)))
        XCTAssertEqual(rows.first { $0.id == deck.id }, carried)
        XCTAssertNotNil(rows.first { $0.id == plants.id }?.completedAt)
        let report = rows.sorted { $0.title < $1.title }.map { row in
            ["title": row.title, "due_at": row.dueAt.map { String($0.timeIntervalSince1970) } ?? "null",
             "due_has_time": String(row.dueHasTime),
             "planned_for": row.plannedFor.map { String($0.timeIntervalSince1970) } ?? "null",
             "completed": String(row.completedAt != nil),
             "carried_days": String(store.carriedDays(for: row))]
        }
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("persisted-tasks.json"))
        let rendered = try recognizedText(output.appendingPathComponent("06-carry-after-frames.png"))
        try rendered.write(to: output.appendingPathComponent("rendered-text.txt"), atomically: true, encoding: .utf8)
        XCTAssertTrue(rendered.contains("ship the deck"), "OCR must see the row under test")
        XCTAssertTrue(rendered.contains("call mom"), "Both moved rows must remain visible")
        XCTAssertEqual(rendered.components(separatedBy: "\n").filter { $0 == "Today" }.count, 3,
                       "The three carried rows must render Today; the undated captures are the Inbox's")
        XCTAssertFalse(rendered.contains("Sep 25"), "The mounted deck row must show Today after carry-forward")
        XCTAssertFalse(rendered.contains("Sep 23"), "The mounted call row must show Today after carry-forward")
        // A fresh mount provides a visual comparison against the already-mounted list.
        let fresh = NSHostingView(rootView: EvidenceSurface(controller: controller))
        window.contentView = fresh
        await settle(fresh)
        try snapshot(fresh, to: output.appendingPathComponent("07-carry-fresh-mount.png"))
        let remounted = try recognizedText(output.appendingPathComponent("07-carry-fresh-mount.png"))
        XCTAssertTrue(remounted.contains("ship the deck"))
        XCTAssertFalse(remounted.contains("Sep 25"))
        XCTAssertFalse(remounted.contains("Sep 23"))
    }

    /// Exercises the native capture field in the Inbox, where Tick opens, and in Today, and
    /// the actual SwiftUI row context menu, with an isolated database and screenshots before
    /// and after the destructive action.
    func testCaptureByListAndContextMenuDelete() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        // A real menu shows only on a screen, and takes the pointer and keyboard while open.
        try OffScreen.showOnScreen(in: self)
        let output = URL(fileURLWithPath: path).appendingPathComponent("capture-and-delete")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let databaseURL = output.appendingPathComponent("tasks.sqlite")
        let database = try TaskDatabase.open(at: databaseURL)
        XCTAssertTrue(try database.loadAll().isEmpty, "Use a fresh evidence directory")
        let queue = WriteQueue(database: database)
        let store = TaskStore(clock: AppFixtures.clock, database: database, writeQueue: queue)
        try await store.load()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: FocusHandoffSurface(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        controller.perform(.focusCapture)
        await settle(host)
        XCTAssertEqual(store.destination, .inbox, "Tick opens on the Inbox")
        let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }
            .first { $0.placeholderString == "Add a task…" })
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("read chapter 5", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(host)
        let preview = output.appendingPathComponent("01-undated-preview.png")
        try await screenshot(window, to: preview)
        XCTAssertTrue(try recognizedText(preview).contains("No date"), "The undated capture's chip says No date before Return")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle(host)
        let first = try XCTUnwrap(store.tasks.first)
        XCTAssertEqual(first.title, "read chapter 5")
        XCTAssertNil(first.dueAt, "no date words in the Inbox, no date")
        XCTAssertNil(first.plannedFor)
        XCTAssertEqual(store.group(of: first), .noDate)
        XCTAssertEqual(store.selectedTaskID, first.id, "selected where it landed, on screen")
        // A minute later, as a person types the next one.
        store.clock = AppFixtures.clock.advanced(by: 60)
        let nextEditor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        nextEditor.insertText("call mom tomorrow at 6", replacementRange: NSRange(location: NSNotFound, length: 0))
        nextEditor.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
        await settle(host)
        let verbatim = try XCTUnwrap(store.tasks.first { $0.id != first.id })
        XCTAssertEqual(verbatim.title, "call mom tomorrow at 6")
        XCTAssertNil(verbatim.dueAt, "verbatim reads no date")
        XCTAssertEqual(store.orderedTaskIDs(), [first.id, verbatim.id], "under No date, in the order they were added")
        try await screenshot(window, to: output.appendingPathComponent("02-captured-inbox.png"))
        try await store.flush()
        XCTAssertEqual(try database.loadAll().count, 2)

        // T takes one to Today, at the top of the Inbox.
        controller.perform(.clearCaptureAndBrowse)
        store.selectedTaskID = verbatim.id
        XCTAssertTrue(controller.handle(KeyChord(.character("t"))))
        await settle(host)
        XCTAssertEqual(store.task(id: verbatim.id)?.dueAt, AppFixtures.date(2026, 9, 22))
        XCTAssertEqual(store.orderedTaskIDs(), [verbatim.id, first.id], "T took it to the Inbox's Today")
        try await screenshot(window, to: output.appendingPathComponent("03-explicit-today.png"))

        // Typed into Today, words with no date land on today. A minute later again, so it is
        // placed after the row T sent there whatever their ids.
        store.clock = AppFixtures.clock.advanced(by: 120)
        XCTAssertTrue(controller.handle(.letter("2", .command)))
        await settle(host)
        XCTAssertEqual(store.destination, .today)
        controller.perform(.focusCapture)
        await settle(host)
        XCTAssertEqual(field.placeholderString, "What needs doing?")
        let todayEditor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        todayEditor.insertText("water the plants", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(host)
        let todayPreview = output.appendingPathComponent("04-today-preview.png")
        try await screenshot(window, to: todayPreview)
        XCTAssertTrue(try recognizedText(todayPreview).contains("Today"), "The chip says Today before Return")
        todayEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle(host)
        let plants = try XCTUnwrap(store.tasks.first { $0.title == "water the plants" })
        XCTAssertEqual(plants.dueAt, AppFixtures.date(2026, 9, 22))
        XCTAssertFalse(plants.dueHasTime)
        XCTAssertEqual(store.orderedTaskIDs(), [verbatim.id, plants.id], "on today, below the row T sent there")
        XCTAssertEqual(store.selectedTaskID, plants.id)
        try await screenshot(window, to: output.appendingPathComponent("05-captured-today.png"))
        XCTAssertTrue(controller.handle(.letter("1", .command)))
        await settle(host)
        XCTAssertEqual(store.destination, .inbox)

        controller.perform(.focusCapture)
        await settle(host)
        let draftEditor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        draftEditor.insertText("half typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(host)
        // Locate the visible row by OCR instead of assuming a fixed section height.
        let before = output.appendingPathComponent("06-before-delete.png")
        try snapshot(host, to: before)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(url: before).perform([request])
        let row = try XCTUnwrap(request.results?.first { $0.topCandidates(1).first?.string == first.title })
        let point = NSPoint(x: row.boundingBox.midX * host.bounds.width,
                            y: (host.isFlipped ? 1 - row.boundingBox.midY : row.boundingBox.midY) * host.bounds.height)
        let location = host.convert(point, to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: location,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let hit = try XCTUnwrap(host.hitTest(point))
        let menuDriver = ContextMenuEvidenceDriver(window: window,
            screenshot: output.appendingPathComponent("07-delete-context-menu.png"))
        NotificationCenter.default.addObserver(menuDriver,
            selector: #selector(ContextMenuEvidenceDriver.menuOpened(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { NotificationCenter.default.removeObserver(menuDriver) }
        hit.rightMouseDown(with: event)
        await settle(host)
        XCTAssertTrue(menuDriver.didSelectDelete, "The real row menu must offer and invoke Delete")
        if let error = menuDriver.error { throw error }
        XCTAssertNil(store.task(id: first.id))
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertEqual(controller.captureText, "half typed")
        XCTAssertEqual(field.stringValue, "half typed")
        try await store.flush()
        let reopened = try TaskDatabase.open(at: databaseURL)
        XCTAssertNil(try reopened.loadAll().first { $0.id == first.id }, "Delete must remove the SQLite row")
        try await screenshot(window, to: output.appendingPathComponent("08-deleted-draft-preserved.png"))
        XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
        await settle(host)
        XCTAssertEqual(store.task(id: first.id), first, "One undo restores the complete row")
        try await store.flush()
        XCTAssertEqual(try reopened.loadAll().first { $0.id == first.id }, first)
        try await screenshot(window, to: output.appendingPathComponent("09-undo-restored.png"))
        store.selectedTaskID = first.id
        XCTAssertTrue(controller.handle(KeyChord(.delete, .command)))
        try await store.flush()
        XCTAssertNil(try reopened.loadAll().first { $0.id == first.id })
        try await queue.shutdown()
        let report = """
        Return in the Inbox: read chapter 5 → no date, under No date, selected.
        Option-Return in the Inbox: call mom tomorrow at 6 → literal title, no date, under No date.
        T: moved the verbatim capture to the Inbox's Today.
        Return in Today: water the plants → today, all-day, selected.
        Native row context menu Delete: removed read chapter 5 from the UI and reopened SQLite database.
        Capture draft after Delete: half typed; focus returned to browsing.
        One Cmd-Z: restored the complete task in the UI and SQLite.
        Cmd-Delete: removed the restored task from SQLite again.
        """
        try report.write(to: output.appendingPathComponent("behavior.txt"), atomically: true, encoding: .utf8)
    }

    /// Clicks real checkboxes in a Today list and records a ticked-off row mid-fade, its
    /// checkbox filled, and the list after it, closed up over its place, light and dark;
    /// then one Cmd-Z puts the row back where it was.
    func testATickedRowFadesAway() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("ticked-rows-fade")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        let pay = AppFixtures.task("pay invoice", dueAt: today, sortKey: 0)
        let read = AppFixtures.task("read chapter 5", dueAt: today, sortKey: 1)
        let buy = AppFixtures.task("buy 2 tickets", dueAt: today, sortKey: 2)
        let water = AppFixtures.task("water the plants", dueAt: today, sortKey: 3)
        let call = AppFixtures.task("call mom", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 0)
        let made = AppFixtures.store(tasks: [pay, read, buy, water, call])
        let store = made.store
        let controller = AppController(store: store)
        store.addStep(to: water.id, title: "fill the can")
        store.addStep(to: water.id, title: "the ferns first")
        made.undo.removeAllActions()
        store.focus = .browsing
        _ = NSApplication.shared
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, animates: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        /// How dark `rect` of `bitmap` is drawn: its darkest pixel's darkest channel in light
        /// mode, its brightest pixel's brightest in dark, so a title in full reads far from
        /// the background and a faded one nearer it.
        func ink(_ bitmap: NSBitmapImageRep, in rect: NSRect, dark: Bool) throws -> Int {
            let image = try XCTUnwrap(bitmap.cgImage)
            let scale = CGFloat(image.width) / host.bounds.width
            let box = CGRect(x: rect.minX * scale, y: (host.bounds.height - rect.maxY) * scale,
                             width: rect.width * scale, height: rect.height * scale).integral
            let crop = try XCTUnwrap(image.cropping(to: box))
            var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                                                      bitsPerComponent: 8, bytesPerRow: crop.width * 4, space: space,
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            }
            let channels = stride(from: 0, to: bytes.count, by: 4).map { [Int(bytes[$0]), Int(bytes[$0 + 1]), Int(bytes[$0 + 2])] }
            return dark ? channels.map { $0.max() ?? 0 }.max() ?? 0 : channels.map { $0.min() ?? 255 }.min() ?? 255
        }

        /// Ticks `title` off by a real click on its checkbox, found by OCR, and records the
        /// frame nearest half faded and the list once it has settled.
        func tickAway(_ title: String, name: String, dark: Bool) async throws {
            let before = output.appendingPathComponent("\(name)-0-before.png")
            try snapshot(host, to: before)
            let box = try XCTUnwrap(try textBox(title, in: before), "\(title) must be visible")
            let flipped = host.isFlipped
            let midY = (flipped ? 1 - box.midY : box.midY) * host.bounds.height
            // The title's band in host coordinates, bottom-up, as `cacheDisplay` draws them.
            let band = NSRect(x: box.minX * host.bounds.width, y: box.minY * host.bounds.height,
                              width: box.width * host.bounds.width, height: box.height * host.bounds.height)
            let point = NSPoint(x: Theme.rowLeadingPadding + Theme.checkboxDiameter / 2, y: midY)
            let location = host.convert(point, to: nil)
            let hit = try XCTUnwrap(host.hitTest(point))
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            let rest = try ink(try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)).drawn(host), in: band, dark: dark)
            hit.mouseDown(with: try event(.leftMouseDown))
            hit.mouseUp(with: try event(.leftMouseUp))
            let background = dark ? 30 : 255
            var frames: [(ink: Int, bitmap: NSBitmapImageRep)] = []
            let clock = ContinuousClock()
            let start = clock.now
            while clock.now - start < .milliseconds(450) {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)).drawn(host)
                frames.append((try ink(bitmap, in: band, dark: dark), bitmap))
                try await _Concurrency.Task.sleep(for: .milliseconds(4))
            }
            let half = (rest + background) / 2
            let between = frames.filter { abs($0.ink - rest) > 40 && abs($0.ink - background) > 25 }
            let middle = try XCTUnwrap(between.min { abs($0.ink - half) < abs($1.ink - half) },
                                       "a frame showed the row half faded: \(frames.map(\.ink))")
            let png = try XCTUnwrap(middle.bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("\(name)-1-mid-fade.png"))
            await settle(host)
            let after = output.appendingPathComponent("\(name)-2-after.png")
            try snapshot(host, to: after)
            XCTAssertFalse(try recognizedText(after).contains(title), "\(title) has gone")
        }

        XCTAssertEqual(store.orderedTaskIDs().count, 6, "four rows and two subtasks")
        try await tickAway("read chapter 5", name: "01-light", dark: false)
        XCTAssertNotNil(store.task(id: read.id)?.completedAt)
        XCTAssertEqual(store.todayRows().map(\.title), ["pay invoice", "buy 2 tickets", "water the plants"])

        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true, animates: true)
        await settle(host)
        try await tickAway("buy 2 tickets", name: "02-dark", dark: true)
        XCTAssertEqual(store.todayRows().map(\.title), ["pay invoice", "water the plants"])

        // Cmd-Z puts the last one back where it was; the first stays ticked off.
        XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
        try await _Concurrency.Task.sleep(for: .milliseconds(400))
        await settle(host)
        XCTAssertEqual(store.todayRows().map(\.title), ["pay invoice", "buy 2 tickets", "water the plants"])
        try snapshot(host, to: output.appendingPathComponent("03-dark-undone.png"))
        XCTAssertNotNil(store.task(id: read.id)?.completedAt, "and stays on record")

        // The window as the screen shows it, frame after frame: a tick by a real click,
        // light, the row fading whole before the rows below close up.
        window.appearance = NSAppearance(named: .aqua)
        host.rootView = EvidenceSurface(controller: controller, animates: true)
        await settle(host)
        let probe = output.appendingPathComponent("probe.png")
        try snapshot(host, to: probe)
        let payBox = try XCTUnwrap(try textBox("pay invoice", in: probe))
        try? FileManager.default.removeItem(at: probe)
        let payPoint = NSPoint(x: Theme.rowLeadingPadding + Theme.checkboxDiameter / 2,
                               y: (host.isFlipped ? 1 - payBox.midY : payBox.midY) * host.bounds.height)
        let payHit = try XCTUnwrap(host.hitTest(payPoint))
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: host.convert(payPoint, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let down = try click(.leftMouseDown), up = try click(.leftMouseUp)
        try await recordFrames(of: window, for: .milliseconds(600), to: output.appendingPathComponent("04-light-window-frames")) {
            payHit.mouseDown(with: down)
            payHit.mouseUp(with: up)
        }
        XCTAssertEqual(store.todayRows().map(\.title), ["buy 2 tickets", "water the plants"])

        // A search leaving rows out: they fade with their circles empty, never ticked.
        controller.perform(.beginFilter)
        try await recordFrames(of: window, for: .milliseconds(500), to: output.appendingPathComponent("05-search-window-frames")) {
            store.filterText = "water"
        }
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("05-search-after.png"))
        XCTAssertEqual(store.orderedTaskIDs().count, 3, "the plants and their two subtasks")
    }

    /// The window as the screen shows it while rows fade: `Space` three times in quick
    /// succession, `Cmd-Z` while a ticked row is still fading, and a row the other Mac adds
    /// arriving mid-fade. The selection moves at once each time and only one row is ever
    /// tinted; the frames are for judging by eye.
    func testQuickKeysAnUndoAndTheOtherMacsAddWhileARowFades() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("fade-keys-and-sync")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = output.appendingPathComponent("Tick Sync", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "Use a fresh evidence directory")

        func syncingMac(_ name: String) async throws -> (environment: AppEnvironment, scheduler: SyncAppWiringTests.ManualScheduler, watcher: SyncAppWiringTests.ManualWatcher) {
            let scheduler = SyncAppWiringTests.ManualScheduler()
            let watcher = SyncAppWiringTests.ManualWatcher()
            let databaseURL = output.appendingPathComponent("\(name)/tasks.sqlite")
            try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let configuration = try XCTUnwrap(AppSyncConfiguration.make(
                root: root, databaseURL: databaseURL, hardware: "evidence-\(name)", name: name, today: AppFixtures.now,
                makeWatcher: { _ in watcher }, scheduler: scheduler, quitTimer: SyncAppWiringTests.ManualScheduler()))
            let environment = AppEnvironment(openDatabase: { try TaskDatabase.open(at: databaseURL) }, session: nil, sync: configuration)
            environment.store.clock = AppFixtures.clock
            environment.store.lastSeenAt = AppFixtures.now
            environment.undoManager.groupsByEvent = false
            await environment.load()
            await environment.syncStarted()
            await environment.syncRunner?.idle()
            return (environment, scheduler, watcher)
        }
        let a = try await syncingMac("mac-a")
        let b = try await syncingMac("mac-b")
        let today = AppFixtures.date(2026, 9, 22)
        let titles = ["call mom", "pay rent", "water the plants", "buy milk", "post the letter", "book the dentist"]
        for (index, title) in titles.enumerated() {
            a.environment.store.clock = AppFixtures.clock.advanced(by: Double(index) * 60)
            a.environment.store.add(title: title, dueAt: today)
        }
        func deliver(from sender: (environment: AppEnvironment, scheduler: SyncAppWiringTests.ManualScheduler, watcher: SyncAppWiringTests.ManualWatcher),
                     to receiver: (environment: AppEnvironment, scheduler: SyncAppWiringTests.ManualScheduler, watcher: SyncAppWiringTests.ManualWatcher)) async {
            sender.scheduler.runPending()
            await sender.environment.syncRunner?.idle()
            receiver.watcher.fire()
            await receiver.environment.syncRunner?.idle()
        }
        await deliver(from: a, to: b)
        let store = b.environment.store
        let controller = b.environment.controller
        XCTAssertEqual(store.todayRows().map(\.title), titles, "window B has all six")

        _ = NSApplication.shared
        let host = NSHostingView(rootView: WindowContents(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        controller.perform(.show(.today))
        controller.perform(.clearCaptureAndBrowse)
        await settle(host)
        try await waitForFrames(host)
        func id(_ title: String) throws -> UUID { try XCTUnwrap(store.tasks.first { $0.title == title }?.id) }
        func space() throws { XCTAssertTrue(controller.handle(KeyChord(.space))) }

        // Space, Space, Space: three rows go in turn, the selection a row ahead of each.
        store.selectedTaskID = try id("call mom")
        await settle(host)
        try await recordFrames(of: window, for: .milliseconds(900), to: output.appendingPathComponent("01-space-space-space"),
                               steps: [(.zero, space), (.milliseconds(70), space), (.milliseconds(140), space)])
        XCTAssertEqual(store.todayRows().map(\.title), ["buy milk", "post the letter", "book the dentist"])
        XCTAssertEqual(store.selectedTaskID, try id("buy milk"))
        try await screenshot(window, to: output.appendingPathComponent("01-after.png"))

        // Cmd-Z while the ticked row is still fading: it comes back where it was.
        let undo: () async throws -> Void = { XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command))) }
        try await recordFrames(of: window, for: .milliseconds(900), to: output.appendingPathComponent("02-undo-mid-fade"),
                               steps: [(.zero, space), (.milliseconds(100), undo)])
        XCTAssertEqual(store.todayRows().map(\.title), ["buy milk", "post the letter", "book the dentist"])
        try await screenshot(window, to: output.appendingPathComponent("02-after.png"))

        // The other Mac adds a row for today while this one's tick is fading.
        a.environment.store.clock = AppFixtures.clock.advanced(by: 3_600)
        a.environment.store.add(title: "from the other Mac", dueAt: today)
        a.scheduler.runPending()
        await a.environment.syncRunner?.idle()
        let arrive: () async throws -> Void = {
            b.watcher.fire()
            await b.environment.syncRunner?.idle()
        }
        store.selectedTaskID = try id("buy milk")
        try await recordFrames(of: window, for: .milliseconds(900), to: output.appendingPathComponent("03-other-mac-adds-mid-fade"),
                               steps: [(.zero, space), (.milliseconds(100), arrive)])
        XCTAssertEqual(store.todayRows().map(\.title), ["post the letter", "book the dentist", "from the other Mac"])
        XCTAssertEqual(store.selectedTaskID, try id("post the letter"))
        try await screenshot(window, to: output.appendingPathComponent("03-after.png"))
    }

    /// One window as the screen shows it, from ScreenCaptureKit: the real pixels, window
    /// background and all, where a view snapshot draws only the view.
    ///
    /// A popover's or a sheet's window comes as the window it belongs to, with the popover or
    /// sheet drawn in, as the window server draws them together and as `screencapture -l`
    /// captured them. ScreenCaptureKit captures a window off every screen as well as on one,
    /// where `screencapture -l` returns no image, so the evidence runs with every test window
    /// off the screen.
    private func screenshot(_ window: NSWindow, to url: URL) async throws {
        var owner = window
        while let next = owner.sheetParent ?? owner.parent { owner = next }
        let image = try await image(of: owner)
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
    }

    /// `window` alone, from ScreenCaptureKit, at the screen's scale.
    private func image(of window: NSWindow, seconds: Int = 10) async throws -> CGImage {
        let content = try await withScreenDeadline {
            try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        }
        let target = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let configuration = SCStreamConfiguration()
        configuration.width = Int(target.frame.width * 2)
        configuration.height = Int(target.frame.height * 2)
        // No `showsCursor = false`: with it, ScreenCaptureKit never answers for a window off
        // every screen, where the pointer can never be over it to be drawn anyway.
        return try await withScreenDeadline(seconds: seconds) {
            try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration)
        }
    }

    /// Window-only frames from ScreenCaptureKit, so the capture never includes anything else
    /// on screen and still sees the render server's in-flight animation. The capture is set
    /// up before `action` runs, so the first frame after it lands on the animation's start.
    private func recordFrames(of window: NSWindow, for duration: Duration, to directory: URL,
                              during action: () throws -> Void) async throws {
        try await withoutActuallyEscaping(action) { action in
            try await recordFrames(of: window, for: duration, to: directory, steps: [(.zero, { try action() })])
        }
    }

    /// Frames as ``recordFrames(of:for:to:during:)`` takes them, running each step once the
    /// recording has gone on for its time: keys pressed in quick succession, or a change
    /// arriving while an animation runs.
    private func recordFrames(of window: NSWindow, for duration: Duration, to directory: URL,
                              steps: [(after: Duration, action: () async throws -> Void)]) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let content = try await withScreenDeadline {
            try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        }
        let target = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(target.frame.width * 2)
        configuration.height = Int(target.frame.height * 2)
        // No `showsCursor = false`: with it, ScreenCaptureKit never answers for a window off
        // every screen, where the pointer can never be over it to be drawn anyway.
        let capture = {
            try await withScreenDeadline {
                try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            }
        }
        var images = [try await capture()]
        let clock = ContinuousClock()
        let start = clock.now
        var pending = steps
        while let next = pending.first, next.after == .zero {
            try await next.action()
            pending.removeFirst()
        }
        while clock.now < start + duration {
            images.append(try await capture())
            while let next = pending.first, clock.now - start >= next.after {
                try await next.action()
                pending.removeFirst()
            }
        }
        XCTAssertTrue(pending.isEmpty, "every step ran within the recording")
        for (index, image) in images.enumerated() {
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent(String(format: "%03d.png", index)))
        }
    }

    /// Renders rows carrying `#tags`, clicks a real `#pset` label found by OCR, and checks
    /// it opens the pset page. Records light, dark and page frames, with a long row.
    func testTagLabelsRenderAndClickingOneOpensItsPage() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("tags")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        let tomorrow = AppFixtures.date(2026, 9, 23)
        let rows = [
            AppFixtures.task("math pset #pset", dueAt: today, sortKey: 1000),
            AppFixtures.task("email Dieter about the lab position #email", dueAt: today, sortKey: 2000),
            AppFixtures.task("a very long title that has to truncate before its chips do #email #urgent", dueAt: today, sortKey: 3000),
            AppFixtures.task("read chapter 3 #reading", dueAt: today, sortKey: 4000),
            AppFixtures.task("stats pset #pset", dueAt: tomorrow, sortKey: 1500),
            AppFixtures.task("email the TA #email", dueAt: tomorrow, sortKey: 2000),
            // Enough distinct tags to show all seven palette colours in one frame.
            AppFixtures.task("sign up #club #gym #lab", dueAt: tomorrow, sortKey: 3000),
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        let light = output.appendingPathComponent("01-tags-light.png")
        try snapshot(host, to: light)
        let lightText = try recognizedText(light)
        XCTAssertTrue(lightText.contains("math pset"), lightText)
        // Vision reads the title and its tag label as one line, so a title that still
        // carried its tag would read "math pset #pset #pset".
        XCTAssertFalse(lightText.contains("#pset #pset"), "the title is shown without its tag: \(lightText)")
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("02-tags-dark.png"))
        window.appearance = NSAppearance(named: .aqua)
        host.rootView = EvidenceSurface(controller: controller)
        await settle(host)

        // Find the first `#pset` label on screen and click it like a mouse would.
        let chip = try XCTUnwrap(try textBox("#pset", in: light), "a #pset label is on screen: \(lightText)")
        let point = NSPoint(x: chip.midX * host.bounds.width,
                            y: (host.isFlipped ? 1 - chip.midY : chip.midY) * host.bounds.height)
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: host.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        // Synthesised clicks only reach SwiftUI gestures in the key window.
        window.makeKey()
        let target = try XCTUnwrap(host.hitTest(point))
        target.mouseDown(with: try click(.leftMouseDown))
        target.mouseUp(with: try click(.leftMouseUp))
        try await _Concurrency.Task.sleep(for: .milliseconds(400))
        await settle(host)

        XCTAssertEqual(store.destination, .page("pset"))
        XCTAssertEqual(store.orderedTaskIDs(), [rows[0].id, rows[4].id], "the tag's tasks, whatever their day")
        let page = output.appendingPathComponent("03-page.png")
        try snapshot(host, to: page)
        let pageText = try recognizedText(page)
        XCTAssertTrue(pageText.contains("math pset"), pageText)
        XCTAssertTrue(pageText.contains("stats pset"), pageText)
        XCTAssertFalse(pageText.contains("email Dieter"), pageText)
        XCTAssertFalse(pageText.contains("#pset"), "a page's rows leave its own tag out: \(pageText)")

        XCTAssertTrue(controller.handle(.letter("2", .command)))
        await settle(host)
        XCTAssertEqual(store.orderedTaskIDs().count, 4, "Today's four rows")
        try snapshot(host, to: output.appendingPathComponent("04-today-again.png"))
    }

    /// The Today view with rows carried from earlier days and rows planned for today, and
    /// two ticked off that it does not show, at the minimum window size with the sidebar
    /// shown and hidden, light and dark; then a real click on the Inbox in the sidebar.
    func testTodayViewWithTheSidebarShownAndHidden() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("today-sidebar")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        func carried(_ title: String, from day: Int, sortKey: Double) -> TickTask {
            var task = AppFixtures.task(title, dueAt: today, sortKey: sortKey)
            task.plannedFor = AppFixtures.date(2026, 9, day)
            return task
        }
        var ticked = AppFixtures.task("water the plants", dueAt: today, sortKey: 5000)
        ticked.completedAt = AppFixtures.date(2026, 9, 22, 9)
        var yesterday = AppFixtures.task("return library books", dueAt: AppFixtures.date(2026, 9, 21), sortKey: 1000)
        yesterday.completedAt = AppFixtures.date(2026, 9, 21, 18)
        let rows = [
            carried("renew passport #japan-trip", from: 15, sortKey: 1000),
            carried("call mom", from: 21, sortKey: 2000),
            AppFixtures.task("email TA about regrade #school", dueAt: today, sortKey: 1000),
            AppFixtures.task("math pset 5 #school", dueAt: today, sortKey: 2000),
            AppFixtures.task("read Dune #reading", dueAt: today, sortKey: 3000),
            AppFixtures.task("laundry", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 1000),
            AppFixtures.task("book flights #japan-trip", sortKey: 1000),
            ticked,
            yesterday,
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        store.focus = .browsing
        store.selectedTaskID = rows[2].id
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let shownWidth = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: shownWidth, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func frames(_ name: String, sidebar: Bool) async throws -> String {
            let width = Theme.windowMinWidth(sidebar: sidebar)
            window.setContentSize(NSSize(width: width, height: Theme.windowMinHeight))
            let light = output.appendingPathComponent("\(name)-light.png")
            host.rootView = EvidenceSurface(controller: controller, sidebar: sidebar)
            await settle(host)
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: sidebar)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, sidebar: sidebar)
            await settle(host)
            return try recognizedText(light)
        }

        let shown = try await frames("01-today-sidebar", sidebar: true)
        for text in ["Today", "Inbox", "Study", "Pages", "japan trip", "reading", "school", "New Page", "renew passport",
                     "math pset 5"] {
            XCTAssertTrue(shown.contains(text), "\(text) is on screen: \(shown)")
        }
        XCTAssertFalse(shown.contains("laundry"), "tomorrow is not Today's: \(shown)")
        XCTAssertFalse(shown.contains("book flights"), "an undated page task is not Today's: \(shown)")
        XCTAssertEqual(store.orderedTaskIDs(), [rows[0].id, rows[1].id, rows[2].id, rows[3].id, rows[4].id],
                       "carried by the day planned for, then planned by hand, and nothing ticked off")
        for text in ["water the plants", "return library books", "DONE"] {
            XCTAssertFalse(shown.contains(text), "\(text) is not on screen: \(shown)")
        }

        XCTAssertFalse(shown.contains("Scheduled"), "there is no Scheduled: \(shown)")

        let hidden = try await frames("02-today-no-sidebar", sidebar: false)
        XCTAssertFalse(hidden.contains("Inbox"), hidden)
        XCTAssertTrue(hidden.contains("renew passport"), hidden)

        // A real click on the Inbox in the sidebar.
        window.setContentSize(NSSize(width: shownWidth, height: Theme.windowMinHeight))
        host.rootView = EvidenceSurface(controller: controller, sidebar: true)
        await settle(host)
        let probe = output.appendingPathComponent("probe.png")
        try snapshot(host, to: probe)
        defer { try? FileManager.default.removeItem(at: probe) }
        let found = try XCTUnwrap(try textBox("Inbox", in: probe), "the Inbox is on screen")
        let point = NSPoint(x: found.midX * host.bounds.width, y: (host.isFlipped ? 1 - found.midY : found.midY) * host.bounds.height)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: host.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        window.makeKey()
        let target = try XCTUnwrap(host.hitTest(host.convert(point, to: host.superview)))
        target.mouseDown(with: try event(.leftMouseDown))
        target.mouseUp(with: try event(.leftMouseUp))
        try await _Concurrency.Task.sleep(for: .milliseconds(400))
        await settle(host)
        XCTAssertEqual(store.destination, .inbox)
        let inbox = try await frames("03-inbox", sidebar: true)
        XCTAssertTrue(inbox.contains("laundry"), inbox)
        XCTAssertTrue(inbox.contains("book flights"), "an undated task with a tag is under No date: \(inbox)")
        XCTAssertTrue(inbox.contains("math pset 5"), "today's rows head the Inbox: \(inbox)")
    }

    /// A search from the Study view, its matches grouped as the Inbox groups them: Today, a day, a month and No date,
    /// a task with a matching subtask shown with it under it, and a ticked-off match left
    /// out, light and dark.
    func testSearchResultsAreGroupedAsTheInboxGroupsThem() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("search")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let essay = AppFixtures.task("history essay #school", dueAt: AppFixtures.date(2026, 9, 25), sortKey: 1000)
        var step = AppFixtures.task("draft the essay intro")
        step.parentID = essay.id
        var old = AppFixtures.task("old essay", dueAt: AppFixtures.date(2026, 9, 1), sortKey: 1000)
        old.completedAt = AppFixtures.date(2026, 9, 1)
        let rows = [
            AppFixtures.task("essay outline", dueAt: AppFixtures.date(2026, 9, 22), sortKey: 1000),
            essay, step,
            AppFixtures.task("essays by Montaigne #reading", sortKey: 1000),
            AppFixtures.task("college essay", dueAt: AppFixtures.date(2026, 11, 2), sortKey: 1000),
            AppFixtures.task("essay ideas", sortKey: 1000),
            old,
            AppFixtures.task("call mom", dueAt: AppFixtures.date(2026, 9, 22), sortKey: 2000),
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        let controller = AppController(store: store)
        controller.perform(.show(.study))
        controller.perform(.beginFilter)
        store.filterText = "essay"
        controller.focusSearchResults()
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        let light = output.appendingPathComponent("01-search-light.png")
        try snapshot(host, to: light)
        let text = try recognizedText(light)
        for expected in ["TODAY", "FRI 25", "NOVEMBER", "NO DATE", "essay outline", "essay ideas", "history essay",
                         "essays by Montaigne", "college essay"] {
            XCTAssertTrue(text.contains(expected), "\(expected) is on screen: \(text)")
        }
        XCTAssertFalse(text.contains("call mom"), text)
        XCTAssertFalse(text.contains("old essay"), "a ticked-off match is not shown: \(text)")
        XCTAssertFalse(text.contains("DONE"), "and there is no Done: \(text)")
        XCTAssertTrue(text.contains("draft the essay intro"), "a subtask shows under its task: \(text)")
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("02-search-dark.png"))
    }

    /// The Inbox with every kind of group: Today, Tomorrow, a later day of the week, a month,
    /// another month, and No date, tagged and untagged rows, a subtask under its task, a
    /// deadline-only row under its deadline's day, and a ticked-off row left out; light and
    /// dark, at the minimum window size with the sidebar shown, which lists the Inbox, Today
    /// and Study in that order.
    func testTheInboxShowsEveryKindOfGroup() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("inbox")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var ticked = AppFixtures.task("pick up the dry cleaning", dueAt: AppFixtures.date(2026, 9, 25), sortKey: 9000)
        ticked.completedAt = AppFixtures.date(2026, 9, 22, 9)
        var lab = AppFixtures.task("lab report #school")
        lab.deadlineAt = AppFixtures.date(2026, 9, 24)
        let rows = [
            AppFixtures.task("email TA about regrade #school", dueAt: AppFixtures.date(2026, 9, 22), sortKey: 1000),
            AppFixtures.task("laundry", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 1000),
            AppFixtures.task("math pset 6 #school", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 2000),
            lab,
            AppFixtures.task("dentist", dueAt: AppFixtures.date(2026, 9, 25, 15), hasTime: true, sortKey: 1000),
            ticked,
            AppFixtures.task("rent", dueAt: AppFixtures.date(2026, 10, 1), sortKey: 1000),
            AppFixtures.task("taxes", dueAt: AppFixtures.date(2026, 10, 15), sortKey: 1000),
            AppFixtures.task("book flights home #japan-trip", dueAt: AppFixtures.date(2026, 12, 12), sortKey: 1000),
            AppFixtures.task("call the bank", sortKey: 1000),
            AppFixtures.task("read Dune #reading", sortKey: 2000),
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        store.addStep(to: rows[2].id, title: "problems 1 to 4")
        store.destination = .inbox
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, height: 820, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: 820),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        let light = output.appendingPathComponent("01-inbox-light.png")
        try snapshot(host, to: light)
        let text = try recognizedText(light)
        for expected in ["TODAY", "TOMORROW", "THU 24", "FRI 25", "OCTOBER", "DECEMBER", "NO DATE", "email TA about regrade",
                         "laundry", "math pset 6", "problems 1 to 4", "lab report", "due Thu", "dentist", "rent", "taxes",
                         "book flights home", "call the bank", "read Dune", "#school", "#reading", "Add a task"] {
            XCTAssertTrue(text.contains(expected), "\(expected) is on screen: \(text)")
        }
        XCTAssertFalse(text.contains("dry cleaning"), "a ticked-off task is not shown: \(text)")
        XCTAssertFalse(text.contains("Scheduled"), "there is no Scheduled: \(text)")
        // The sidebar's order, top to bottom: the Inbox, Today, Study.
        let inboxRow = try XCTUnwrap(try textBox("Inbox", in: light))
        let todayRow = try XCTUnwrap(try textBox("Today", in: light))
        let studyRow = try XCTUnwrap(try textBox("Study", in: light))
        XCTAssertGreaterThan(inboxRow.midY, todayRow.midY, "the Inbox is above Today")
        XCTAssertGreaterThan(todayRow.midY, studyRow.midY, "Today is above Study")
        XCTAssertEqual(store.groupedTasks().map(\.group).count, 7, "Today, two days of the week, Friday, two months and No date")
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true, height: 820, sidebar: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("02-inbox-dark.png"))

        // Today: only what is due today.
        window.appearance = NSAppearance(named: .aqua)
        controller.perform(.show(.today))
        host.rootView = EvidenceSurface(controller: controller, height: 820, sidebar: true)
        await settle(host)
        let today = output.appendingPathComponent("03-today-light.png")
        try snapshot(host, to: today)
        let todayText = try recognizedText(today)
        XCTAssertTrue(todayText.contains("email TA about regrade"), todayText)
        for later in ["laundry", "lab report", "call the bank"] {
            XCTAssertFalse(todayText.contains(later), "\(later) is not Today's: \(todayText)")
        }
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true, height: 820, sidebar: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("04-today-dark.png"))
    }

    /// The same tasks in Today and the Inbox, light and dark, with the sidebar counting
    /// Today's and the Inbox's open rows: an undated task is under the Inbox's No date and
    /// not Today's, tagged or not, a deadline days away under its day and not yet in Today,
    /// and a carried row keeps its badge. Then the Inbox empty, as it says so, and `Cmd-1`
    /// to `Cmd-3` moving between the Inbox, Today and Study.
    func testTodayAndTheInboxWithTheSameTasks() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("today-and-inbox")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        var carried = AppFixtures.task("renew passport", dueAt: today, sortKey: 1000)
        carried.plannedFor = AppFixtures.date(2026, 9, 19)
        var essay = AppFixtures.task("history essay #school", sortKey: 1000)
        essay.deadlineAt = AppFixtures.date(2026, 9, 24)
        var inboxDone = AppFixtures.task("look up the bus times", sortKey: 3000)
        inboxDone.completedAt = AppFixtures.date(2026, 9, 22, 9)
        let rows = [
            carried,
            AppFixtures.task("email TA about regrade", dueAt: today, sortKey: 2000),
            essay,
            AppFixtures.task("call the bank", sortKey: 1000),
            AppFixtures.task("buy a birthday card", sortKey: 2000),
            inboxDone,
            AppFixtures.task("read Dune #reading", sortKey: 1000),
            AppFixtures.task("laundry", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 1000),
            AppFixtures.task("dentist", dueAt: AppFixtures.date(2026, 9, 25, 15), hasTime: true, sortKey: 1000),
            AppFixtures.task("taxes", dueAt: AppFixtures.date(2026, 10, 15), sortKey: 1000),
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        store.focus = .browsing
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        // Tall enough for every group of the Inbox at once.
        let height: CGFloat = 860
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, height: height, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: height),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func frames(_ name: String) async throws -> String {
            let light = output.appendingPathComponent("\(name)-light.png")
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, height: height, sidebar: true)
            await settle(host)
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, height: height, sidebar: true)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, height: height, sidebar: true)
            await settle(host)
            return try recognizedText(light)
        }

        XCTAssertTrue(controller.handle(.letter("2", .command)))
        XCTAssertEqual(store.destination, .today)
        let todayText = try await frames("01-today")
        for text in ["Today", "Inbox", "Study", "renew passport", "email TA about regrade"] {
            XCTAssertTrue(todayText.contains(text), "\(text) is on screen: \(todayText)")
        }
        for text in ["call the bank", "read Dune", "laundry", "history essay", "Scheduled"] {
            XCTAssertFalse(todayText.contains(text), "\(text) is not Today's: \(todayText)")
        }
        XCTAssertEqual(store.openTodayCount, 2, "a deadline two days away is not Today's yet")
        XCTAssertEqual(store.openInboxCount, 9)
        XCTAssertEqual(store.carriedDays(for: carried), 3, "the carry badge is unchanged")

        XCTAssertTrue(controller.handle(.letter("1", .command)))
        XCTAssertEqual(store.destination, .inbox)
        let inboxText = try await frames("02-inbox")
        for text in ["TODAY", "renew passport", "TOMORROW", "laundry", "THU 24", "history essay", "FRI 25", "dentist",
                     "OCTOBER", "taxes", "NO DATE", "call the bank", "buy a birthday card", "read Dune"] {
            XCTAssertTrue(inboxText.contains(text), "\(text) is on screen: \(inboxText)")
        }
        XCTAssertFalse(inboxText.contains("bus times"), "a ticked-off task is not shown: \(inboxText)")

        XCTAssertTrue(controller.handle(.letter("3", .command)))
        XCTAssertEqual(store.destination, .study)

        // The Inbox emptied, saying so.
        XCTAssertTrue(controller.handle(.letter("1", .command)))
        for task in store.tasks { store.delete(task.id) }
        let emptyText = try await frames("04-inbox-empty")
        XCTAssertTrue(emptyText.contains("Nothing in the Inbox"), emptyText)
    }

    /// A page with open and dated tasks under a header of its dot and name, and two
    /// ticked off that it does not show; a
    /// real click on a row; New Page's field with a name and with a refused one; the
    /// numbers `Command` shows; Rename's field; and Delete Page's question, light and dark.
    func testAPageNewPageRenameAndDeletePage() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("pages")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        var ticked = AppFixtures.task("email TA about regrade #school", dueAt: today, sortKey: 4000)
        ticked.completedAt = AppFixtures.date(2026, 9, 22, 9)
        var lastWeek = AppFixtures.task("math pset 4 #school", dueAt: AppFixtures.date(2026, 9, 15), sortKey: 500)
        lastWeek.completedAt = AppFixtures.date(2026, 9, 15, 20)
        let rows = [
            AppFixtures.task("math pset 5 #school", dueAt: today, sortKey: 1000),
            AppFixtures.task("history essay #school", dueAt: AppFixtures.date(2026, 9, 25), sortKey: 2000),
            AppFixtures.task("pick a lab partner #school", sortKey: 3000),
            AppFixtures.task("read the syllabus #school #reading", sortKey: 3500),
            ticked,
            lastWeek,
            AppFixtures.task("read Dune #reading", sortKey: 1000),
            AppFixtures.task("call mom", dueAt: today, sortKey: 1000),
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        store.createPage(tag: "school", title: "School")
        let controller = AppController(store: store)
        controller.perform(.show(.page("school")))
        store.focus = .browsing
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        window.makeKey()
        defer { window.close() }
        await settle(host)

        func frames(_ name: String) async throws -> String {
            let light = output.appendingPathComponent("\(name)-light.png")
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: true)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
            return try recognizedText(light)
        }
        func click(_ point: NSPoint) throws {
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: host.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            let target = try XCTUnwrap(host.hitTest(host.convert(point, to: host.superview)))
            target.mouseDown(with: try event(.leftMouseDown))
            target.mouseUp(with: try event(.leftMouseUp))
        }
        func point(of text: String) throws -> NSPoint {
            let probe = output.appendingPathComponent("probe.png")
            defer { try? FileManager.default.removeItem(at: probe) }
            try snapshot(host, to: probe)
            let box = try XCTUnwrap(try textBox(text, in: probe), "\(text) is on screen")
            return NSPoint(x: box.midX * host.bounds.width, y: (host.isFlipped ? 1 - box.midY : box.midY) * host.bounds.height)
        }

        let page = try await frames("01-page")
        for text in ["School", "math pset 5", "history essay", "pick a lab partner", "read the syllabus", "Fri"] {
            XCTAssertTrue(page.contains(text), "\(text) is on screen: \(page)")
        }
        for text in ["email TA about regrade", "math pset 4", "DONE"] {
            XCTAssertFalse(page.contains(text), "\(text) is not on screen: \(page)")
        }
        XCTAssertFalse(page.contains("4 open"), "the header names the page and counts nothing: \(page)")
        XCTAssertFalse(page.contains("call mom"), page)
        XCTAssertFalse(page.contains("#school"), "a page's rows leave its own tag out: \(page)")
        XCTAssertTrue(page.contains("#reading"), "and keep their other tags: \(page)")

        // A real click on a row selects it, and the list has the keyboard.
        try click(try point(of: "pick a lab partner"))
        // A row waits out the double-click interval before a single click selects it.
        try await _Concurrency.Task.sleep(for: .milliseconds(600))
        await settle(host)
        XCTAssertEqual(store.selectedTaskID, rows[2].id)
        XCTAssertTrue(controller.handle(KeyChord(.downArrow)))
        XCTAssertEqual(store.selectedTaskID, rows[3].id)

        // New Page's field, holding a name, then refusing one.
        XCTAssertTrue(controller.handle(.letter("n", [.command, .shift])))
        controller.pageNameDraft = "Japan Trip"
        await settle(host)
        let naming = try await frames("02-new-page")
        XCTAssertTrue(naming.contains("Japan Trip"), naming)
        controller.pageNameDraft = "!!!"
        controller.commitPageName()
        let refused = try await frames("03-new-page-refused")
        XCTAssertTrue(refused.contains("needs a letter"), refused)
        controller.pageNameDraft = "Japan Trip"
        controller.commitPageName()
        await settle(host)
        XCTAssertEqual(store.destination, .page("japan-trip"))
        let empty = try await frames("04-new-page-empty")
        XCTAssertTrue(empty.contains("Nothing here yet"), empty)
        XCTAssertTrue(empty.contains("Add to Japan Trip"), "the capture field says where a task goes: \(empty)")

        // The numbers `Command` shows: the pages with a record, in sidebar order.
        XCTAssertEqual(controller.numberedPages, ["japan-trip", "school"])
        // Nothing runs the app's event loop under XCTest, so no `flagsChanged` reaches the
        // sidebar's monitor; it sets exactly this.
        controller.isCommandHeld = true
        let numbers = try await frames("05-command-held")
        // Vision reads the ⌘ glyph as a letter or not at all; the frame is the receipt.
        XCTAssertNotNil(numbers.range(of: #"\S4\b"#, options: .regularExpression), numbers)
        controller.isCommandHeld = false
        await settle(host)

        // Rename's field, in place of the page's sidebar row, then the new name in the header.
        controller.perform(.show(.page("school")))
        controller.perform(.renamePage)
        controller.pageNameDraft = "Classes"
        await settle(host)
        let renaming = try await frames("06-rename")
        XCTAssertTrue(renaming.contains("Classes"), renaming)
        controller.commitPageName()
        await settle(host)
        XCTAssertEqual(store.page("school")?.title, "Classes")
        XCTAssertEqual(store.destination, .page("school"), "the page keeps its tag")
        let renamed = try await frames("07-renamed")
        XCTAssertTrue(renamed.contains("Classes"), renamed)
        XCTAssertFalse(renamed.contains("School"), "the old name is gone from the header and the sidebar: \(renamed)")

        // Delete Page asks, naming what goes.
        controller.perform(.deletePage)
        try await _Concurrency.Task.sleep(for: .milliseconds(800))
        await settle(host)
        let sheet = try XCTUnwrap(window.attachedSheet, "the question is a sheet on the window")
        let question = output.appendingPathComponent("08-delete-page-light.png")
        try await screenshot(sheet, to: question)
        let asked = try recognizedText(question)
        for text in ["Delete", "Classes", "5 tasks will be deleted", "1 task is also in another page", "undo"] {
            XCTAssertTrue(asked.contains(text), "\(text) is in the question: \(asked)")
        }
        controller.cancelDeletePage()
        try await _Concurrency.Task.sleep(for: .milliseconds(800))
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: true)
        await settle(host)
        controller.perform(.deletePage)
        try await _Concurrency.Task.sleep(for: .milliseconds(800))
        await settle(host)
        try await screenshot(try XCTUnwrap(window.attachedSheet), to: output.appendingPathComponent("09-delete-page-dark.png"))
        controller.confirmDeletePage()
        try await _Concurrency.Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(Set(store.tasks.map(\.title)), ["read the syllabus #reading", "read Dune #reading", "call mom"])
    }

    /// A page's header with its study this week and its timer button: idle, running after
    /// a real click on the button, and stopped after another; a page with no study this week, which shows only the button; and a
    /// long name at the narrowest window, which gives way before the time and the button
    /// do. Light and dark, with the sidebar.
    func testAPageHeaderTimesItsClass() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("page-study")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        let rows = [
            AppFixtures.task("read chapter 5 #history", dueAt: today, sortKey: 1000),
            AppFixtures.task("essay outline #history", dueAt: AppFixtures.date(2026, 9, 25), sortKey: 2000),
            AppFixtures.task("flashcards for the quiz #history", sortKey: 3000),
            AppFixtures.task("book flights #japan-trip", sortKey: 1000),
            AppFixtures.task("call mom", dueAt: today, sortKey: 1000),
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        store.createPage(tag: "history", title: "World History")
        store.createPage(tag: "japan-trip", title: "Japan Trip")
        store.createPage(tag: "intro", title: "Introduction to Comparative Political Systems")
        // 3h 20m this week: Monday's two hours, and this morning's hour and twenty minutes;
        // last week's time and another page's are not History's.
        for (tag, start, minutes) in [
            ("history", AppFixtures.date(2026, 9, 21, 19), 120.0),
            ("history", AppFixtures.date(2026, 9, 22, 7, 30), 80.0),
            ("history", AppFixtures.date(2026, 9, 15, 19), 90.0),
            ("intro", AppFixtures.date(2026, 9, 21, 14), 45.0),
        ] {
            store.upsertSession(StudySession(pageTag: tag, startedAt: start, endedAt: start + minutes * 60,
                                             createdAt: start, updatedAt: start, timedHere: true))
        }
        let controller = AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: TickScheduler(), activity: RecordingActivity(), notifications: NotificationCenter()))
        controller.studyTicker.start()
        controller.perform(.show(.page("history")))
        controller.perform(.clearCaptureAndBrowse)
        func advance(_ interval: TimeInterval) {
            store.clock = FixedClock(now: store.now.addingTimeInterval(interval), calendar: AppFixtures.calendar)
            controller.studyTicker.tick()
        }
        _ = NSApplication.shared
        var width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func surface(dark: Bool) -> EvidenceSurface {
            EvidenceSurface(controller: controller, dark: dark, width: width, sidebar: true)
        }
        func frames(_ name: String) async throws -> String {
            window.setContentSize(NSSize(width: width, height: Theme.windowMinHeight))
            let light = output.appendingPathComponent("\(name)-light.png")
            host.rootView = surface(dark: false)
            await settle(host)
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = surface(dark: true)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = surface(dark: false)
            await settle(host)
            return try recognizedText(light)
        }
        /// Where `text` shows largest, in the host's own coordinates: the header's name rather
        /// than the sidebar's row or the capture field's placeholder.
        func box(of text: String) throws -> NSRect {
            let probe = output.appendingPathComponent("probe.png")
            defer { try? FileManager.default.removeItem(at: probe) }
            try snapshot(host, to: probe)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(url: probe).perform([request])
            let boxes = (request.results ?? []).compactMap { observation -> CGRect? in
                guard let candidate = observation.topCandidates(1).first,
                      let range = candidate.string.range(of: text) else { return nil }
                return try? candidate.boundingBox(for: range)?.boundingBox
            }
            let found = try XCTUnwrap(boxes.max { $0.height < $1.height }, "\(text) is on screen")
            let minY = host.isFlipped ? (1 - found.maxY) * host.bounds.height : found.minY * host.bounds.height
            return NSRect(x: found.minX * host.bounds.width, y: minY,
                          width: found.width * host.bounds.width, height: found.height * host.bounds.height)
        }
        /// A real click on the timer button just after `text`.
        ///
        /// The click is put on the app's queue and taken off it, as the event loop does,
        /// before it is sent.
        func clickButton(after text: String) async throws {
            let found = try box(of: text)
            let point = NSPoint(x: found.maxX + Theme.pageStudyButtonGap + Theme.pageTimerHeight / 2, y: found.midY)
            let flags: NSEvent.ModifierFlags = []
            let target = try XCTUnwrap(host.hitTest(host.convert(point, to: host.superview)))
            // Both on the queue before the press, so a control that tracks the mouse finds its
            // release there rather than waiting for one forever.
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: host.convert(point, to: nil),
                    modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)), atStart: false)
            }
            let down = try XCTUnwrap(NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast, inMode: .default, dequeue: true))
            target.mouseDown(with: down)
            if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                target.mouseUp(with: up)
            }
            await settle(host)
        }

        /// What the window shows now, read without building its view again, so only what
        /// redrew by itself, with the beat, has moved.
        func live() async throws -> String {
            await settle(host)
            let probe = output.appendingPathComponent("probe-live.png")
            defer { try? FileManager.default.removeItem(at: probe) }
            try snapshot(host, to: probe)
            return try recognizedText(probe)
        }

        /// Whether OCR read `text`, where the hour's unit, drawn small beside a large digit
        /// as `StudyFigure` draws it, is now and then read as an `n`.
        func reads(_ read: String, _ text: String) -> Bool {
            read.contains(text) || read.contains(text.replacingOccurrences(of: "h ", with: "n "))
        }

        let idle = try await frames("01-idle")
        for text in ["World History", "3h 20m this week", "read chapter 5", "Japan Trip"] {
            XCTAssertTrue(reads(idle, text), "\(text) is on screen: \(idle)")
        }
        XCTAssertEqual(store.studyTimer, .idle)

        try await clickButton(after: "this week")
        guard case .running(let session) = store.studyTimer else { return XCTFail("the play button started the timer") }
        XCTAssertEqual(session.pageTag, "history")
        advance(42)
        let moved = try await live()
        XCTAssertTrue(moved.contains("0:42"), "the clock moves with the beat alone: \(moved)")
        let running = try await frames("02-running")
        XCTAssertTrue(running.contains("0:42"), "the running clock: \(running)")
        XCTAssertTrue(reads(running, "3h 20m this week"), running)
        advance(12 * 60)
        let grown = try await live()
        XCTAssertTrue(grown.contains("12:42") && reads(grown, "3h 32m this week"), "and the week's total: \(grown)")
        let later = try await frames("03-running-twelve-minutes-on")
        XCTAssertTrue(later.contains("12:42"), later)
        XCTAssertTrue(reads(later, "3h 32m this week"), "the week's total grows with the session: \(later)")

        try await clickButton(after: "this week")
        XCTAssertEqual(store.studyTimer, .idle, "the button stops its page's session")
        XCTAssertEqual(store.sessions[session.id]?.endedAt, store.now)
        let stopped = try await frames("04-stopped")
        XCTAssertTrue(reads(stopped, "3h 32m this week"), stopped)
        XCTAssertFalse(stopped.contains("12:42"), "no clock once stopped: \(stopped)")

        controller.perform(.show(.page("japan-trip")))
        let noTime = try await frames("05-no-study-this-week")
        XCTAssertFalse(noTime.contains("this week"), "a page with no study shows only its button: \(noTime)")
        try await clickButton(after: "Japan Trip")
        XCTAssertEqual(store.runningSession?.pageTag, "japan-trip", "the button sits right after the name")
        advance(42)
        let started = try await frames("06-no-study-started")
        XCTAssertTrue(started.contains("0:42"), started)
        XCTAssertTrue(started.contains("this week"), "its first study shows: \(started)")
        controller.perform(.stopTimer)

        controller.perform(.show(.page("intro")))
        width = Theme.windowMinWidth(sidebar: true)
        let narrow = try await frames("07-long-name-narrowest")
        XCTAssertTrue(narrow.contains("45m this week"), "the time stays whole as the name gives way: \(narrow)")
        width = 900
        let wide = try await frames("08-long-name-wide")
        XCTAssertTrue(wide.contains("Introduction to Comparative Political Systems"), wide)
    }

    /// The Study view over a month of varied study, with a session running, One Clock
    /// slice 4: the main view, the clock, the week's lines and today's sessions, at the
    /// narrowest window and a wide one, with Details closed and open; a hovered block's and
    /// a hovered day's callouts on the lines; a block clicked to pick its session and list
    /// its day; last week, an empty week, the period picker's month and all time, the
    /// sidebar's Study row from Today, sessions from both Macs sharing an hour, and a Study
    /// view with no study at all. Light and dark.
    func testTheStudyView() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("study-view")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let (store, undo) = StudyFixtures.store()
        _ = undo
        let controller = AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: TickScheduler(), activity: RecordingActivity(), notifications: NotificationCenter()))
        controller.studyTicker.start()
        controller.perform(.show(.study))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertFalse(controller.isStudyDetailsOpen, "Details start closed")
        _ = NSApplication.shared
        var width = Theme.windowMinWidth(sidebar: true)
        var height = Theme.windowMinHeight
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: height),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func surface(dark: Bool) -> EvidenceSurface {
            EvidenceSurface(controller: controller, dark: dark, height: height, width: width, sidebar: true)
        }
        func frames(_ name: String) async throws -> String {
            window.setContentSize(NSSize(width: width, height: height))
            let light = output.appendingPathComponent("\(name)-light.png")
            host.rootView = surface(dark: false)
            await settle(host)
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = surface(dark: true)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = surface(dark: false)
            await settle(host)
            return try recognizedText(light)
        }

        let main = try await frames("01-narrowest-main")
        // Today's sessions start at the fold here, under the clock's class title and the
        // week, and a scroll away: the wide frames below read them.
        for text in ["Study", "THIS WEEK", "Mon 21", "Sun 27", "World History", "Spanish"] {
            XCTAssertTrue(main.contains(text), "\(text) is on screen: \(main)")
        }
        XCTAssertFalse(main.contains("This month") || main.contains("CLASSES"), "the stats wait in Details: \(main)")
        width = 1_180
        height = 900
        let wide = try await frames("02-wide-main")
        for text in ["THIS WEEK", "TODAY", "now", "2:20", "Add Time", "DETAILS"] {
            XCTAssertTrue(wide.contains(text), "\(text) is on screen: \(wide)")
        }
        XCTAssertFalse(wide.contains("This month") || wide.contains("CLASSES"), "the stats wait in Details: \(wide)")
        XCTAssertFalse(wide.contains("5:10"), "Monday's start shows only in its callout: \(wide)")

        controller.toggleStudyDetails()
        height = 1_900
        let details = try await frames("03-wide-details-open")
        for text in ["This week", "This month", "All time", "Month", "Organic Chemistry", "Yesterday"] {
            XCTAssertTrue(details.lowercased().contains(text.lowercased()), "\(text) is in Details: \(details)")
        }
        width = Theme.windowMinWidth(sidebar: true)
        height = 1_900
        _ = try await frames("04-narrowest-details-open")
        controller.toggleStudyDetails()
        width = 1_180
        height = 900

        // Where the lines are: from Thursday's label, which OCR finds, and their layout.
        let mainWidth = width - Theme.sidebarWidth - Theme.sidebarRuleWidth
        let week = store.studyWeek(containing: store.now)
        let layout = StudyLaneLayout(width: mainWidth, rows: StudyLaneLayout.rows(of: week))
        window.setContentSize(NSSize(width: width, height: height))
        host.rootView = surface(dark: false)
        await settle(host)
        let origin = try laneOrigin(in: host, layout: layout, output: output)
        func point(_ rect: CGRect) -> NSPoint {
            let y = origin.y + rect.midY
            return NSPoint(x: origin.x + rect.midX, y: host.isFlipped ? y : host.bounds.height - y)
        }
        let blocks = week.placedBlocks
        let area = try XCTUnwrap(host.trackingAreas.first { $0.owner === host }, "SwiftUI tracks the pointer")
        func mouse(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .mouseMoved ? 0 : 1))
        }
        func hover(at hostPoint: NSPoint) async throws {
            let location = host.convert(hostPoint, to: nil)
            host.mouseEntered(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: location,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
                userData: nil)))
            host.mouseMoved(with: try mouse(.mouseMoved, at: NSPoint(x: location.x + 1, y: location.y)))
            host.mouseMoved(with: try mouse(.mouseMoved, at: location))
            await settle(host)
        }
        func unhover() async throws {
            host.mouseExited(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: .zero,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
                userData: nil)))
            await settle(host)
        }
        func click(at hostPoint: NSPoint) async throws {
            let location = host.convert(hostPoint, to: nil)
            let target = try XCTUnwrap(host.hitTest(host.convert(hostPoint, to: host.superview)))
            target.mouseDown(with: try mouse(.leftMouseDown, at: location))
            target.mouseUp(with: try mouse(.leftMouseUp, at: location))
            await settle(host)
        }

        // Monday's History, whose times are nowhere else on screen.
        let afternoon = try XCTUnwrap(blocks.first { $0.day == 0 && $0.session.pageTag == "history" })
        try await hover(at: point(layout.frame(of: afternoon.block, day: 0)))
        let hovered = try await frames("05-wide-hover-a-block")
        // Read without spaces: the recognizer now and then reads `5:10` as `5: 10`.
        let callout = hovered.replacingOccurrences(of: " ", with: "")
        XCTAssertTrue(callout.contains("5:10") && callout.contains("1h20m"), "the callout names its times and length: \(hovered)")
        try await unhover()

        // Wednesday's line at 8 AM, where nothing was timed: the day and its total.
        let lane = layout.lane(2)
        try await hover(at: point(CGRect(x: layout.x(hour: 8), y: lane.midY, width: 0, height: 0)))
        let day = try await frames("06-wide-hover-a-day")
        XCTAssertTrue(day.contains("Yesterday") && day.contains("3h 5m"), "the day's name and total: \(day)")
        try await unhover()

        // Tuesday night's session, whole on Tuesday's line past midnight.
        let late = try XCTUnwrap(blocks.first { $0.day == 1 && $0.session.startedAt == AppFixtures.date(2026, 9, 22, 23, 30) })
        try await click(at: point(layout.frame(of: late.block, day: 1)))
        XCTAssertEqual(controller.selectedSessionID, late.session.id, "the click picked the session")
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 22), "and listed Tuesday")
        let picked = try await frames("07-wide-click-picks-the-session")
        XCTAssertTrue(picked.contains("TUESDAY") && picked.contains("11:30") && picked.contains("12:40"), picked)

        controller.stepStudyWeek(by: -1)
        let lastWeek = try await frames("08-wide-last-week")
        XCTAssertTrue(lastWeek.contains("LAST WEEK"), lastWeek)
        controller.stepStudyWeek(by: -6)
        let empty = try await frames("09-wide-empty-week")
        XCTAssertTrue(empty.contains("Nothing timed that day"), empty)
        controller.showThisStudyWeek()

        width = Theme.windowMinWidth(sidebar: true)
        height = 1_900
        controller.toggleStudyDetails()
        controller.studyRange = .month
        let month = try await frames("10-narrowest-this-month")
        let largest = try XCTUnwrap(store.studyTimeByClass(in: .month(containing: store.now)).first)
        XCTAssertTrue(month.contains(StudyClass.of(largest.pageTag, pages: store.takenPageTags, in: store).name), month)
        controller.studyRange = .allTime
        let allTime = try await frames("11-narrowest-all-time")
        XCTAssertTrue(allTime.contains("econ"), "a class whose page is gone keeps its tag as stored: \(allTime)")
        controller.studyRange = .week
        controller.toggleStudyDetails()

        height = Theme.windowMinHeight
        controller.perform(.show(.today))
        let sidebar = try await frames("12-sidebar-study-row-from-today")
        XCTAssertTrue(sidebar.contains("Study"), sidebar)

        // Sessions from both Macs that share an hour: three at once on Wednesday evening,
        // and the session running here beside the other Mac's on Thursday, each a row of
        // its line.
        let overlaps = StudyFixtures.addOverlaps(to: store)
        controller.perform(.show(.study))
        controller.perform(.clearCaptureAndBrowse)
        width = 1_180
        height = 900
        let shared = store.studyWeek(containing: store.now)
        XCTAssertEqual(shared.hours, week.hours, "the overlaps fit the axis measured above")
        let inside = try XCTUnwrap(shared.placedBlocks.first { $0.session.id == overlaps[0].id })
        XCTAssertEqual(inside.block.rows, 3)
        window.setContentSize(NSSize(width: width, height: height))
        host.rootView = surface(dark: false)
        await settle(host)
        // Wednesday's line grows for its three rows, below the lines measured above.
        let sharedLayout = StudyLaneLayout(width: mainWidth, rows: StudyLaneLayout.rows(of: shared))
        XCTAssertGreaterThan(sharedLayout.lane(2).height, layout.lane(2).height)
        try await hover(at: point(sharedLayout.frame(of: inside.block, day: inside.day)))
        let overlapping = try await frames("13-wide-overlapping-sessions")
        XCTAssertTrue(overlapping.contains("6:20") && overlapping.contains("40m"),
                      "the session inside another is hovered by its own row: \(overlapping)")
        try await unhover()
        controller.toggleStudyDetails()
        height = 1_900
        _ = try await frames("14-wide-overlapping-sessions-details")
        controller.toggleStudyDetails()

        // A Study view with no study at all, as on the first day, Details open.
        let (fresh, freshUndo) = AppFixtures.store()
        _ = freshUndo
        let first = AppController(store: fresh, studyTicker: StudyTicker(
            store: fresh, scheduler: TickScheduler(), activity: RecordingActivity(), notifications: NotificationCenter()))
        first.perform(.show(.study))
        first.perform(.clearCaptureAndBrowse)
        first.toggleStudyDetails()
        width = Theme.windowMinWidth(sidebar: true)
        height = 1_000
        window.setContentSize(NSSize(width: width, height: height))
        host.rootView = EvidenceSurface(controller: first, height: height, width: width, sidebar: true)
        await settle(host)
        let light = output.appendingPathComponent("15-no-study-yet-light.png")
        try snapshot(host, to: light)
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: first, dark: true, height: height, width: width, sidebar: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("15-no-study-yet-dark.png"))
        window.appearance = NSAppearance(named: .aqua)
        let nothing = try recognizedText(light)
        XCTAssertTrue(nothing.contains("No study this week") && nothing.contains("Nothing timed today"), nothing)
    }

    /// Where the week's lines sit in `host`, as an offset to add to a ``StudyLaneLayout``
    /// point: found from Thursday's label, which OCR reads, drawn from the lines' leading
    /// inset at the middle of its line.
    private func laneOrigin(in host: NSView, layout: StudyLaneLayout, output: URL) throws -> NSPoint {
        let probe = output.appendingPathComponent("probe.png")
        try snapshot(host, to: probe)
        defer { try? FileManager.default.removeItem(at: probe) }
        let thursday = try XCTUnwrap(try textBox("Thu 24", in: probe), "Thursday's label")
        let lane = layout.lane(3)
        // Vision's boxes are normalised and bottom-up; the host is flipped or not.
        let labelMidY = host.isFlipped ? (1 - thursday.midY) * host.bounds.height : thursday.midY * host.bounds.height
        return NSPoint(x: thursday.minX * host.bounds.width - StudyLaneLayout.leadingInset, y: labelMidY - lane.midY)
    }

    /// The clock, One Clock slice 3: idle as a stopwatch and as a timer, the class picker
    /// open and filtered, a running stopwatch and a running timer, and a very long class
    /// name in the button, the picker and the running line, at the narrowest window with
    /// the sidebar and wide, light and dark. The window says it is key, as Tick's is when
    /// used. The picker is a popover, a window of its own, so its frames lay it over the
    /// main window where it opens.
    func testTheClock() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("clock")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let (store, undo) = StudyFixtures.store(running: false)
        _ = undo
        let start = store.now
        func at(_ seconds: TimeInterval) {
            store.clock = FixedClock(now: start.addingTimeInterval(seconds), calendar: AppFixtures.calendar)
        }
        let controller = AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: TickScheduler(), activity: RecordingActivity(), notifications: NotificationCenter()))
        store.studySetup = StudySetup(pageTag: "chem", mode: .stopwatch, length: 45 * 60)
        controller.perform(.show(.study))
        _ = NSApplication.shared
        var width = Theme.windowMinWidth(sidebar: true)
        let height = Theme.windowMinHeight
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: height),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.drawsAsKey = true
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func show(dark: Bool) async {
            window.setContentSize(NSSize(width: width, height: height))
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.rootView = EvidenceSurface(controller: controller, dark: dark, height: height, width: width, sidebar: true)
            await settle(host)
        }
        func frames(_ name: String) async throws -> String {
            await show(dark: true)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            await show(dark: false)
            let light = output.appendingPathComponent("\(name)-light.png")
            try snapshot(host, to: light)
            return try recognizedText(light)
        }
        /// The popover's window, once it has opened: the one attached to the window, since one
        /// closed a moment ago is still fading out, no longer attached.
        func pickerWindow() async throws -> NSWindow {
            for _ in 0..<40 {
                await settle(host)
                for candidate in NSApp.windows where candidate.isVisible && candidate.parent === window {
                    let fields = descendants(candidate.contentView ?? NSView()).compactMap { $0 as? NSTextField }
                    if fields.contains(where: { $0.placeholderString == "Find a class" }) { return candidate }
                }
                try await _Concurrency.Task.sleep(for: .milliseconds(25))
            }
            XCTFail("the class picker never opened")
            throw CancellationError()
        }
        /// The main window with the picker laid over it where it opened, as on screen.
        func pickerFrames(_ name: String, typing query: String? = nil) async throws -> String {
            var text = ""
            for dark in [true, false] {
                controller.closeClassPicker()
                await show(dark: dark)
                let base = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: base)
                controller.perform(.openClassPicker)
                if let query { controller.typeInClassPicker(query) }
                _ = try await pickerWindow()
                try await _Concurrency.Task.sleep(for: .milliseconds(300))
                await settle(host)
                // Looked for again once it has settled: SwiftUI may have put up the popover
                // again in a new window as the appearance changed under it.
                let popover = try await pickerWindow()
                let file = output.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                try await composite(base, of: host, with: popover, to: file)
                if !dark { text = try recognizedText(file) }
            }
            return text
        }

        let idle = try await frames("01-idle-stopwatch")
        for text in ["Organic Chemistry", "Stopwatch", "Timer", "0:00:00", "Start", "Return starts"] {
            XCTAssertTrue(idle.contains(text), "\(text) is on the clock: \(idle)")
        }
        XCTAssertFalse(idle.contains("What needs doing?"), "no capture bar: \(idle)")

        controller.pickStudyMode(.timer)
        let timer = try await frames("02-idle-timer")
        XCTAssertTrue(timer.contains("0:45:00") && timer.contains("45 min"), timer)

        let open = try await pickerFrames("03-picker-open")
        for text in ["Find a class", "World History", "Calculus", "Spanish", "No class"] {
            XCTAssertTrue(open.contains(text), "\(text) is in the picker: \(open)")
        }
        let filtered = try await pickerFrames("04-picker-filtered", typing: "is")
        XCTAssertTrue(filtered.contains("World History"), filtered)
        XCTAssertEqual(controller.classPickerMatches.map(\.name), ["World History", "Spanish", "Organic Chemistry"],
                       "any part of a name: hIStory, SpanISh, ChemIStry")
        controller.closeClassPicker()

        controller.pickStudyClass("history")
        controller.pickStudyMode(.stopwatch)
        controller.perform(.toggleStudy)
        at(754)
        let stopwatch = try await frames("05-running-stopwatch")
        XCTAssertTrue(stopwatch.contains("0:12:34") && stopwatch.contains("Stop"), stopwatch)
        XCTAssertTrue(stopwatch.contains("World History") && stopwatch.contains("Stopwatch"), "the setup as text: \(stopwatch)")
        controller.perform(.stopTimer)

        store.studySetup = StudySetup(pageTag: "chem", mode: .timer, length: 45 * 60)
        at(20 * 60)
        controller.perform(.toggleStudy)
        at(20 * 60 + 1_041)
        let running = try await frames("06-running-timer")
        XCTAssertTrue(running.contains("0:27:39") && running.contains("45 min timer"), running)
        at(3 * 3_600)
        controller.studyTicker.tick()
        XCTAssertEqual(controller.studyCardPhase, .done)
        let done = try await frames("07-done")
        XCTAssertTrue(done.contains("Done") && done.contains("0:00:00"), done)

        let long = "Introduction to the History of Mathematics and Its Many Applications in Science"
        XCTAssertNotNil(store.createPage(tag: "maths-history", title: long))
        controller.pickStudyClass("maths-history")
        let longIdle = try await frames("08-long-name")
        XCTAssertTrue(longIdle.contains("Introduction") && !longIdle.contains("Science"), "the name gives way: \(longIdle)")
        _ = try await pickerFrames("09-long-name-picker")
        controller.closeClassPicker()
        controller.perform(.toggleStudy)
        at(3 * 3_600 + 125)
        _ = try await frames("10-long-name-running")
        controller.perform(.stopTimer)

        width = 1_180
        controller.pickStudyClass("chem")
        controller.pickStudyMode(.timer)
        _ = try await frames("11-wide-idle-timer")
        controller.perform(.toggleStudy)
        at(3 * 3_600 + 600)
        _ = try await frames("12-wide-running-timer")
        controller.perform(.stopTimer)
    }

    /// `base`, `host` as its window drew it before the popover opened, with the popover laid
    /// over it where it is on screen, written to `url`. The window server draws a popover
    /// into its parent window's capture, so the popover's own pixels are cut from that.
    private func composite(_ base: NSBitmapImageRep, of host: NSView, with popover: NSWindow, to url: URL) async throws {
        let window = try XCTUnwrap(host.window)
        // Where the popover is drawn in the window's capture is where the window server has
        // it, which off every screen is not always where AppKit's `frame` says: the guard's
        // move of a popover beside its anchor can leave AppKit a frame some 80 pt from the one
        // the server composites. So the crop and the place it is laid over come from the
        // server's own frames for the two windows, read with the capture, not from AppKit's.
        var settled = popover.frame
        for _ in 0..<20 {
            await settle(host)
            try await _Concurrency.Task.sleep(for: .milliseconds(30))
            if popover.frame == settled { break }
            settled = popover.frame
        }
        let content = try await withScreenDeadline {
            try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        }
        let parent = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        // The popover the server shows: this process's window over the parent that is the
        // popover's size. The `NSWindow` found for it can be one SwiftUI has already let go,
        // which the server keeps as a window of a point or two.
        let pid = ProcessInfo.processInfo.processIdentifier
        // The server's frame runs up to 3 pt larger than AppKit's, and the popovers already
        // closed are kept at their full size but no longer shown, so only one shown counts.
        let child = try XCTUnwrap(content.windows.filter { candidate in
            candidate.windowID != parent.windowID && candidate.owningApplication?.processID == pid
                && candidate.isOnScreen && candidate.frame.intersects(parent.frame)
                && abs(candidate.frame.width - popover.frame.width) <= 4 && abs(candidate.frame.height - popover.frame.height) <= 4
        }.max { $0.windowID < $1.windowID }, "the popover is on the server")
        // A capture of a window just as its popover comes up now and then never answers,
        // while asking again a moment later does; the display asleep answers none of them.
        var captured: CGImage?
        for attempt in 1...4 {
            do {
                captured = try await image(of: window, seconds: 3)
                break
            } catch let skip as XCTSkip where attempt < 4 {
                _ = skip
                await settle(host)
            }
        }
        let image = try XCTUnwrap(captured)
        // The server's frames are top-down from the screen's top-left, as the image is.
        let scale = CGFloat(image.width) / parent.frame.width
        let offset = CGPoint(x: child.frame.minX - parent.frame.minX, y: child.frame.minY - parent.frame.minY)
        let crop = CGRect(x: offset.x * scale, y: offset.y * scale,
                          width: child.frame.width * scale, height: child.frame.height * scale)
        let piece = try XCTUnwrap(image.cropping(to: crop.integral))
        // The host's top-left in the window, top-down: below the title bar.
        let hostInWindow = host.convert(host.bounds, to: nil)
        let hostTop = window.frame.height - hostInWindow.maxY
        let rep = try XCTUnwrap(base.copy() as? NSBitmapImageRep)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let origin = NSPoint(x: offset.x - hostInWindow.minX,
                             y: host.bounds.height - (offset.y - hostTop) - child.frame.height)
        NSImage(cgImage: piece, size: child.frame.size).draw(in: NSRect(origin: origin, size: child.frame.size))
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    /// Fixing the record, slice 5: a day's sessions with one picked by a real click and its
    /// real right-click menu; the session editor on an ended session, refusing an overlap
    /// with the running one, on the running session, adding time and adding time past
    /// midnight, then Return in the sheet adding it; a block's right-click menu in the week
    /// graphic; a session no Mac is timing, marked in the list, and its editor before and
    /// after Set End; the list after `Cmd-Delete`; and a session whose times conflict, in the
    /// list and in its editor. Light and dark.
    func testFixingTheRecord() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        // A real menu shows only on a screen, and takes the pointer and keyboard while open.
        try OffScreen.showOnScreen(in: self)
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("fixing-the-record")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let (store, undo) = StudyFixtures.store()
        _ = undo
        // The editor's times, like the list's words, follow the store's locale, the fixtures'
        // pinned `en_US_POSIX` here and the Mac's own 12 or 24 hour setting in the app; a
        // time in the editor is still looked for either way, `2:20` or `14:20`, as the menu
        // bar's and the system's own words may follow the Mac's.
        let calendar = AppFixtures.calendar
        func either(_ twelve: String, _ twentyFour: String, in text: String) -> Bool {
            text.contains(twelve) || text.contains(twentyFour)
        }
        let controller = AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: TickScheduler(), activity: RecordingActivity(), notifications: NotificationCenter()))
        controller.studyTicker.start()
        controller.perform(.show(.study))
        controller.perform(.clearCaptureAndBrowse)
        _ = NSApplication.shared
        var width = Theme.windowMinWidth(sidebar: true)
        let height: CGFloat = 900
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, height: height, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: height),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func surface(dark: Bool) -> EvidenceSurface {
            EvidenceSurface(controller: controller, dark: dark, height: height, width: width, sidebar: true)
        }
        func show(dark: Bool) async {
            window.setContentSize(NSSize(width: width, height: height))
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.rootView = surface(dark: dark)
            await settle(host)
        }
        func frames(_ name: String) async throws -> String {
            let light = output.appendingPathComponent("\(name)-light.png")
            await show(dark: false)
            try snapshot(host, to: light)
            await show(dark: true)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            await show(dark: false)
            return try recognizedText(light)
        }
        func point(of text: String) throws -> NSPoint {
            let probe = output.appendingPathComponent("probe.png")
            defer { try? FileManager.default.removeItem(at: probe) }
            try snapshot(host, to: probe)
            let box = try XCTUnwrap(try textBox(text, in: probe), "\(text) is on screen")
            return NSPoint(x: box.midX * host.bounds.width, y: (host.isFlipped ? 1 - box.midY : box.midY) * host.bounds.height)
        }
        func mouse(_ type: NSEvent.EventType, at hostPoint: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: host.convert(hostPoint, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .mouseMoved ? 0 : 1))
        }
        func click(at hostPoint: NSPoint) async throws {
            let target = try XCTUnwrap(host.hitTest(host.convert(hostPoint, to: host.superview)))
            target.mouseDown(with: try mouse(.leftMouseDown, at: hostPoint))
            target.mouseUp(with: try mouse(.leftMouseUp, at: hostPoint))
            await settle(host)
        }
        /// The real right-click menu at `hostPoint`, captured light and dark, then closed.
        func rightClickMenu(_ name: String, at hostPoint: @escaping () throws -> NSPoint,
                            before: () async throws -> Void = {}) async throws -> String {
            for dark in [false, true] {
                await show(dark: dark)
                try await before()
                let file = output.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                let peek = MenuPeek(window: window, screenshot: file)
                NotificationCenter.default.addObserver(peek, selector: #selector(MenuPeek.menuOpened(_:)),
                                                       name: NSMenu.didBeginTrackingNotification, object: nil)
                let at = try hostPoint()
                let target = try XCTUnwrap(host.hitTest(host.convert(at, to: host.superview)))
                target.rightMouseDown(with: try mouse(.rightMouseDown, at: at))
                NotificationCenter.default.removeObserver(peek)
                if let error = peek.error { throw error }
                await settle(host)
            }
            await show(dark: false)
            return try recognizedText(output.appendingPathComponent("\(name)-light.png"))
        }
        /// The session editor, opened by `open` over the window in each appearance, captured
        /// as the sheet it is, then cancelled unless `keepOpen`.
        func sheetFrames(_ name: String, keepOpen: Bool = false, open: () throws -> Void) async throws -> String {
            for dark in [false, true] {
                await show(dark: dark)
                try open()
                try await _Concurrency.Task.sleep(for: .milliseconds(800))
                await settle(host)
                let sheet = try XCTUnwrap(window.attachedSheet, "\(name): the editor is a sheet on the window")
                sheet.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                await settle(sheet.contentView ?? host)
                try await screenshot(sheet, to: output.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                if dark && keepOpen { break }
                controller.cancelSessionDraft()
                try await _Concurrency.Task.sleep(for: .milliseconds(800))
                await settle(host)
            }
            if !keepOpen {
                XCTAssertNil(window.attachedSheet, "\(name): Cancel closed the sheet")
                await show(dark: false)
            }
            return try recognizedText(output.appendingPathComponent("\(name)-light.png"))
        }

        // A real click on Thursday's 2:20 PM History picks it.
        let afternoon = try XCTUnwrap(store.sessions.values.first { $0.startedAt == AppFixtures.date(2026, 9, 24, 14, 20) })
        let twoTwenty = StudyText.time(afternoon.startedAt, calendar: calendar)
        try await click(at: point(of: "2:20"))
        XCTAssertEqual(controller.selectedSessionID, afternoon.id, "the click picked the session")
        let picked = try await frames("01-day-list-picked")
        for text in ["World History", "2:20", "1h 5m", "Add Time", "40:00"] {
            XCTAssertTrue(picked.contains(text), "\(text) is on screen: \(picked)")
        }

        let rowMenu = try await rightClickMenu("02-row-right-click-menu", at: { try point(of: "2:20") })
        XCTAssertTrue(rowMenu.contains("Edit Session") && rowMenu.contains("Delete Session"), rowMenu)

        let editor = try await sheetFrames("03-edit-session") {
            controller.perform(.editStudySession)
        }
        for text in ["Edit Session", "Class", "World History", "Today", "Time", "1h 5m", "Save", "Delete Session"] {
            XCTAssertTrue(editor.contains(text), "\(text) is in the editor: \(editor)")
        }
        XCTAssertTrue(either("2:20", "14:20", in: editor) && either("3:25", "15:25", in: editor), "its start and end: \(editor)")
        _ = twoTwenty

        let refused = try await sheetFrames("04-edit-session-refuses-an-overlap") {
            controller.perform(.editStudySession)
            controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 24, 21, 10), calendar: calendar)
        }
        XCTAssertTrue(refused.contains("Overlaps the session"), refused)
        XCTAssertTrue(refused.contains("9:00"), refused)

        let running = try XCTUnwrap(store.runningSession)
        let runningEditor = try await sheetFrames("05-edit-the-running-session") {
            controller.perform(.editStudySession, onSession: running.id, on: running.startedAt)
        }
        XCTAssertTrue(runningEditor.contains("Running") && runningEditor.contains("Stop ends it"), runningEditor)

        let adding = try await sheetFrames("06-add-time") {
            controller.perform(.addStudyTime)
        }
        XCTAssertTrue(adding.contains("Add Time") && either("8:00", "20:00", in: adding) && either("9:00", "21:00", in: adding) && adding.contains("1h"), adding)

        controller.showStudyDay(AppFixtures.date(2026, 9, 23))
        let pastMidnight = try await sheetFrames("07-add-time-past-midnight", keepOpen: true) {
            controller.perform(.addStudyTime)
            controller.sessionDraft?.setStartTime(AppFixtures.date(2026, 9, 23, 23, 15), calendar: calendar)
            controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 23, 0, 20), calendar: calendar)
            controller.sessionDraft?.pageTag = "spanish"
        }
        XCTAssertTrue(pastMidnight.contains("ends the next day"), pastMidnight)
        // The real sheet opened with the keyboard in its Start field, and Return there is
        // its Add.
        let sheet = try XCTUnwrap(window.attachedSheet)
        let typing = try XCTUnwrap(sheet.firstResponder as? NSTextView, "a time field holds the keyboard")
        let field = try XCTUnwrap(typing.delegate as? NSTextField)
        XCTAssertEqual(field.stringValue, StudyText.time(AppFixtures.date(2026, 9, 23, 23, 15), calendar: calendar), "the Start field")
        let returnKey = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        XCTAssertTrue(sheet.performKeyEquivalent(with: returnKey), "Return is the sheet's Add")
        try await _Concurrency.Task.sleep(for: .milliseconds(800))
        await settle(host)
        XCTAssertNil(controller.sessionDraft, "added, and the sheet closed")
        XCTAssertNil(window.attachedSheet)
        let added = try XCTUnwrap(store.sessions.values.first { $0.startedAt == AppFixtures.date(2026, 9, 23, 23, 15) })
        XCTAssertEqual(added.endedAt, AppFixtures.date(2026, 9, 24, 0, 20))
        XCTAssertEqual(controller.selectedSessionID, added.id)
        let afterAdd = try await frames("08-wednesday-after-add-time")
        XCTAssertTrue(afterAdd.contains("11:15") && afterAdd.contains("1h 5m"), afterAdd)

        // A block's right-click menu on the week's lines, for the block under the pointer.
        controller.showThisStudyWeek()
        width = 1_180
        await show(dark: false)
        let mainWidth = width - Theme.sidebarWidth - Theme.sidebarRuleWidth
        let week = store.studyWeek(containing: store.now)
        let layout = StudyLaneLayout(width: mainWidth, rows: StudyLaneLayout.rows(of: week))
        let origin = try laneOrigin(in: host, layout: layout, output: output)
        let block = try XCTUnwrap(week.placedBlocks.first { $0.session.id == afternoon.id })
        let frame = layout.frame(of: block.block, day: block.day)
        let blockPoint = NSPoint(x: origin.x + frame.midX, y: host.isFlipped ? origin.y + frame.midY : host.bounds.height - origin.y - frame.midY)
        let area = try XCTUnwrap(host.trackingAreas.first { $0.owner === host }, "SwiftUI tracks the pointer")
        func hover() async throws {
            let location = host.convert(blockPoint, to: nil)
            host.mouseEntered(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: location,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
                userData: nil)))
            host.mouseMoved(with: try mouse(.mouseMoved, at: NSPoint(x: blockPoint.x + 1, y: blockPoint.y)))
            host.mouseMoved(with: try mouse(.mouseMoved, at: blockPoint))
            await settle(host)
        }
        let blockMenu = try await rightClickMenu("09-week-block-right-click-menu", at: { blockPoint }, before: hover)
        XCTAssertTrue(blockMenu.contains("Edit Session") && blockMenu.contains("Delete Session"), blockMenu)
        width = Theme.windowMinWidth(sidebar: true)

        // A session no Mac is timing: marked in the list, and its editor says so.
        let start = AppFixtures.date(2026, 9, 24, 19, 0)
        let orphan = StudySession(pageTag: "calc", startedAt: start, createdAt: start, updatedAt: start)
        store.upsertSession(orphan)
        controller.showThisStudyWeek()
        _ = try await frames("10-a-session-no-mac-is-timing")
        let lost = try await sheetFrames("11-its-editor") {
            controller.perform(.editStudySession, onSession: orphan.id, on: start)
        }
        XCTAssertTrue(lost.contains("Not running on any Mac") && lost.contains("Set End"), lost)
        let ending = try await sheetFrames("12-its-editor-after-set-end") {
            controller.perform(.editStudySession, onSession: orphan.id, on: start)
            controller.sessionDraft?.giveAnEnd(in: store)
        }
        XCTAssertTrue(either("7:00", "19:00", in: ending) && either("9:00", "21:00", in: ending) && ending.contains("2h"), ending)

        // Cmd-Delete on the picked session, which leaves the list without it.
        controller.selectStudySession(afternoon.id, on: afternoon.startedAt)
        XCTAssertTrue(controller.handle(KeyChord(.delete, .command)))
        XCTAssertNil(store.sessions[afternoon.id])
        let deleted = try await frames("13-after-cmd-delete")
        XCTAssertFalse(deleted.contains("2:20"), deleted)

        // A session whose end is not after its start, as two Macs' edits merged field by
        // field could once leave: listed by its start with a quiet mark and `times
        // conflict` for its length, counting nothing, and its editor says so.
        let conflictStart = AppFixtures.date(2026, 9, 24, 10, 40)
        let conflicted = StudySession(pageTag: "chem", startedAt: conflictStart,
                                      endedAt: AppFixtures.date(2026, 9, 24, 10, 20), createdAt: conflictStart, updatedAt: conflictStart)
        store.upsertSession(conflicted)
        controller.showThisStudyWeek()
        let conflict = try await frames("14-a-session-whose-times-conflict")
        XCTAssertTrue(conflict.contains("times conflict") && conflict.contains("10:40"), conflict)
        let conflictEditor = try await sheetFrames("15-its-editor-says-the-times-conflict") {
            controller.perform(.editStudySession, onSession: conflicted.id, on: conflictStart)
        }
        XCTAssertTrue(conflictEditor.contains("times conflict") && conflictEditor.contains("Delete Session"), conflictEditor)
    }

    /// Resident memory at 5,000 tasks, now that a page keeps its whole history in memory.
    ///
    /// Three cases, each to be run in a process of its own so one cannot inherit another's
    /// heap: the window over no tasks, what SwiftUI and AppKit cost by themselves; 5,000
    /// tasks whose 4,000 ticked off carry no tag, so the seven-day rule hides all but the
    /// last week of them, as before pages; and the same 5,000 with every ticked-off task
    /// tagged, so all are held, the worst case pages allow. Each writes its footprint to
    /// `memory-<case>.txt`.
    ///
    /// Writing 5,000 rows leaves the process's heap grown, so each case is run twice: the
    /// first run writes its database and skips, and the second, a fresh process, opens it
    /// as the app does at launch and measures.
    func testResidentMemoryWithNoTasks() async throws {
        try await measureResidentMemory(case: "empty", tasks: 0, tagHistory: false)
    }

    func testResidentMemoryAtFiveThousandTasksWithUntaggedHistory() async throws {
        try await measureResidentMemory(case: "untagged-history", tasks: 5_000, tagHistory: false)
    }

    func testResidentMemoryAtFiveThousandTasksWithEveryTaskInMemory() async throws {
        try await measureResidentMemory(case: "tagged-history", tasks: 5_000, tagHistory: true)
    }

    private func measureResidentMemory(case name: String, tasks count: Int, tagHistory: Bool) async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("memory-\(name)")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let databaseURL = output.appendingPathComponent("tasks.sqlite")
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            try seedMemoryDatabase(at: databaseURL, tasks: count, tagHistory: tagHistory)
            throw XCTSkip("Wrote the \(name) database; run this test again to measure")
        }
        _ = NSApplication.shared
        let baseline = try physicalFootprint()

        let megabytes = { (bytes: UInt64) in String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        var phases: [String] = []
        var window: NSWindow?
        var mostViews = 0
        func mark(_ phase: String) throws -> UInt64 {
            let now = try physicalFootprint()
            let views = window?.contentView.map { descendants($0).count } ?? 0
            mostViews = max(mostViews, views)
            phases.append("\(phase): \(megabytes(now)), \(views) views")
            return now
        }
        let database = try TaskDatabase.open(at: databaseURL, now: AppFixtures.now)
        let store = TaskStore(clock: AppFixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        let controller = AppController(store: store)
        _ = try mark("loaded")

        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let shown = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        shown.isReleasedWhenClosed = false
        shown.contentView = host
        shown.orderFrontRegardless()
        window = shown
        defer { shown.close() }
        await settle(host)
        XCTAssertEqual(store.destination, .inbox, "Tick opens on the Inbox")
        var peak = try mark("the Inbox drawn at launch")
        let page: Destination = count > 0 ? .page("page3") : .inbox
        for destination in [Destination.today, page, .inbox, .today, page, .inbox] {
            controller.perform(.show(destination))
            await settle(host)
            peak = max(peak, try mark("\(destination) drawn"))
        }
        controller.perform(.beginFilter)
        store.filterText = "item"
        await settle(host)
        peak = max(peak, try mark("a search matching every task drawn"))
        controller.perform(.clearFilter)
        await settle(host)

        // Run after the 5,000-task cases in one process, the empty case starts above the
        // peak it then draws, so the difference is clamped: unsigned, it overflowed and
        // killed the whole run.
        let report = """
        Case: \(name). Tasks on disk: \(count). Tasks in memory: \(store.tasks.count).
        Physical footprint (task_vm_info.phys_footprint, what Activity Monitor shows as Memory) of the test process.
        Before anything, with AppKit up: \(megabytes(baseline)).
        Peak with the Inbox, Today, a page and a search drawn: \(megabytes(peak)).
        Above the baseline: \(megabytes(peak > baseline ? peak - baseline : 0)).
        By phase: \(phases.joined(separator: "; ")).
        """
        try report.write(to: output.appendingPathComponent("memory-\(name).txt"), atomically: true, encoding: .utf8)
        if tagHistory { XCTAssertEqual(store.tasks.count, count, "a page's history is never hidden") }
        // The footprint is recorded in `docs/performance-contract.md`, not asserted: it is
        // the test process's, and SwiftUI's share of it is not Tick's to bound. What is
        // Tick's is that the list draws only what is on screen.
        XCTAssertLessThan(mostViews, 500, "the list draws only the rows on screen: \(report)")
    }

    /// A year and a half of use: 1,000 open tasks across twenty pages, the Inbox (one in six,
    /// undated with no tag) and the coming weeks, and the rest ticked off over 540 days,
    /// tagged when `tagHistory` says so.
    private func seedMemoryDatabase(at url: URL, tasks count: Int, tagHistory: Bool) throws {
        let today = AppFixtures.date(2026, 9, 22)
        let calendar = AppFixtures.calendar
        let words = ["read", "email", "draft", "call", "review", "book", "renew", "fix", "plan", "ship"]
        var seeds: [TickTask] = []
        for index in 0..<count {
            let open = index < 1_000
            let inInbox = open && index % 6 == 0
            let tag = (open && !inInbox) || (!open && tagHistory) ? " #page\(index % 20)" : ""
            let title = "\(words[index % words.count]) the item number \(index) for the week\(tag)"
            let day = calendar.date(byAdding: .day, value: open ? index % 40 - 5 : -(index % 540) - 1, to: today) ?? today
            var task = AppFixtures.task(title, dueAt: open && index % 3 == 0 ? nil : day, sortKey: Double(index) * SortKey.gap)
            if !open { task.completedAt = day }
            if index % 10 == 0 { task.notes = "https://example.com/reference/\(index) and a sentence or two about what it needs" }
            seeds.append(task)
        }
        let database = try TaskDatabase.open(at: url, now: AppFixtures.now)
        try database.apply(seeds.map { .upsert($0, .created) })
        try database.close()
    }

    private func physicalFootprint() throws -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        XCTAssertEqual(result, KERN_SUCCESS)
        return info.phys_footprint
    }

    /// One row per age from 1 to 8 days put off, so the badge's yellow-to-red ramp can be
    /// judged in one frame, in light and dark, with one row selected.
    func testCarryBadgesWarmFromYellowToRed() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("carry-badges")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        let rows = (1...8).map { days in
            var task = AppFixtures.task(days == 1 ? "put off 1 day" : "put off \(days) days", dueAt: today, sortKey: Double(days) * 1000)
            task.plannedFor = AppFixtures.calendar.date(byAdding: .day, value: -days, to: today)
            return task
        }
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        store.selectedTaskID = rows[0].id
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        XCTAssertEqual(rows.map { store.carriedDays(for: $0) }, Array(1...8))
        let light = output.appendingPathComponent("01-light.png")
        try snapshot(host, to: light)
        let lightText = try recognizedText(light)
        XCTAssertFalse(lightText.contains("↻"), "the badge is just the number: \(lightText)")
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("02-dark.png"))
    }

    /// Subtask rows under their tasks, in Today and on a page, the ticked-off ones gone: a
    /// selected subtask, a subtask being edited in place, a task dragged with its subtasks,
    /// and the notes box holding only the task's notes; light and dark.
    func testSubtaskRowsInTodayAndAPage() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("subtasks")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        let essay = AppFixtures.task("history essay #school", dueAt: today, sortKey: 1000)
        let pset = AppFixtures.task("math pset #school", dueAt: today, sortKey: 5000)
        let rows = [essay, pset, AppFixtures.task("call mom", dueAt: today, sortKey: 3000),
                    AppFixtures.task("water the plants", dueAt: today, sortKey: 4000)]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        for title in ["outline", "find sources", "draft", "edit"] { store.addStep(to: essay.id, title: title) }
        for step in store.steps(of: essay.id).prefix(2) { store.toggleStep(step.id) }
        for title in ["problems 1 to 4", "problems 5 to 8"] { store.addStep(to: pset.id, title: title) }
        if let first = store.steps(of: pset.id).first { store.toggleStep(first.id) }
        store.editNotes(essay.id, to: "Due to Dr. Lee. Rubric at example.edu/hist101")
        let draft = try XCTUnwrap(store.steps(of: essay.id).first { $0.title == "draft" })
        store.focus = .browsing
        store.selectedTaskID = draft.id
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func frames(_ name: String) async throws -> String {
            let light = output.appendingPathComponent("\(name)-light.png")
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: true)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
            return try recognizedText(light)
        }

        let todayText = try await frames("01-today")
        for text in ["history essay", "draft", "edit", "math pset", "problems 5 to 8", "call mom", "water the plants"] {
            XCTAssertTrue(todayText.contains(text), "\(text) is on screen: \(todayText)")
        }
        for text in ["outline", "find sources", "problems 1 to 4"] {
            XCTAssertFalse(todayText.contains(text), "\(text) was ticked off: \(todayText)")
        }
        XCTAssertNil(todayText.range(of: #"[0-9][/1l|][0-9]"#, options: .regularExpression), "no step count: \(todayText)")
        XCTAssertFalse(todayText.contains("\u{203A}"), "no next step: \(todayText)")

        controller.perform(.show(.page("school")))
        XCTAssertEqual(store.selectedTaskID, draft.id, "the subtask is on the page too, so it stays selected")
        let pageText = try await frames("02-page")
        for text in ["history essay", "draft", "math pset", "problems 5 to 8"] {
            XCTAssertTrue(pageText.contains(text), "\(text) is on the page: \(pageText)")
        }
        XCTAssertFalse(pageText.contains("outline"), pageText)

        // A subtask edited in place, as Return or a double-click opens it.
        controller.beginInlineEdit(for: draft.id)
        XCTAssertEqual(store.focus, .editing(taskID: draft.id))
        await settle(host)
        let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }.first { $0.stringValue == "draft" },
                                  "the subtask's title is a field in its row")
        XCTAssertTrue(field.isEditable)
        // The test's window is never key, so the field is handed the keyboard here, as a
        // key window does; its text comes up selected, which is what the frame shows.
        XCTAssertTrue(window.makeFirstResponder(field))
        _ = try await frames("03-subtask-editing")
        controller.perform(.cancelInlineEdit)
        await settle(host)

        // A drag of a task carries its subtasks: the whole block lifts and moves, and lands
        // with them under it. Real mouse events on the task's title, from the list's own
        // layout of its rows.
        controller.perform(.show(.today))
        await settle(host)
        let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first {
            $0.convert($0.bounds, to: nil).minX >= Theme.sidebarWidth
        }, "the list scrolls")
        let document = try XCTUnwrap(scrollView.documentView)
        let blocks = store.groupedEntries().map {
            SectionBlock(group: $0.group, entries: $0.entries, isCollapsed: false, isCollapsible: false)
        }
        let essayRow = try XCTUnwrap(ListLayout(blocks: blocks).frame(of: essay.id))
        func windowPoint(contentY: CGFloat) -> NSPoint {
            let x = Theme.separatorInset + 20
            return document.convert(NSPoint(x: x, y: document.isFlipped ? contentY : document.bounds.height - contentY), to: nil)
        }
        let start = windowPoint(contentY: essayRow.minY + essayRow.height / 2)
        let grabbed = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)))
        func mouse(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        // Where the lifted block is: the top of the selection tint in a column left of the
        // checkboxes, since the drag selects the block it carries and hides its row. SwiftUI
        // starts measuring a drag from whichever event it recognises it on, so where the
        // block is drawn is read off the window rather than assumed from the pointer.
        func tintTop() throws -> CGFloat? {
            let height: CGFloat = 300
            let middle = host.convert(windowPoint(contentY: height / 2), from: nil)
            let rect = NSRect(x: middle.x - Theme.separatorInset - 20 + 8, y: middle.y - height / 2, width: 1, height: height)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: bitmap)
            for y in 0..<bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: 0, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.blueComponent - color.redComponent > 8 / 255 { return CGFloat(y) * height / CGFloat(bitmap.pixelsHigh) }
            }
            return nil
        }
        store.selectedTaskID = essay.id
        await settle(host)
        let tintInset = try XCTUnwrap(try tintTop(), "a selected row is tinted") - essayRow.minY
        store.selectedTaskID = draft.id
        await settle(host)

        // The window as the screen shows it, light and dark, mid-drag. A dark frame is the
        // same window drawn dark: the drag, held by the list's state, carries on through it.
        func dragFrames(_ name: String) async throws {
            try await _Concurrency.Task.sleep(for: .milliseconds(200))
            try await screenshot(window, to: output.appendingPathComponent("\(name)-light.png"))
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: true)
            await settle(host)
            try await _Concurrency.Task.sleep(for: .milliseconds(200))
            try await screenshot(window, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
        }

        // With the essay's block taken out its places are 0 at the header, its own, 1 under
        // `call mom` and 2 under `water the plants`, the nearest to the block's top
        // winning, and the rows part to open a gap the block's height at each. Carried down
        // to 2, back up to 1 and to its own place, where nothing has moved, and down to 2
        // again to be dropped.
        let places = [essayRow.minY, essayRow.minY + Theme.rowHeight, essayRow.minY + Theme.rowHeight * 2]
        func place() throws -> Int? {
            guard store.isInteracting, let tint = try tintTop() else { return nil }
            let top = tint - tintInset
            return places.indices.min { abs(places[$0] - top) < abs(places[$1] - top) }
        }
        var travel: CGFloat = 0
        func carry(to wanted: Int, by step: CGFloat) async throws {
            for _ in 0..<16 {
                travel += step
                grabbed.mouseDragged(with: try mouse(.leftMouseDragged,
                                                     at: windowPoint(contentY: essayRow.minY + essayRow.height / 2 + travel)))
                await settle(host)
                if try place() == wanted { return }
            }
            XCTFail("the block never reached place \(wanted)")
        }
        grabbed.mouseDown(with: try mouse(.leftMouseDown, at: start))
        try await carry(to: 2, by: 20)
        try await dragFrames("06a-drag-gap-under-water")
        try await carry(to: 1, by: -8)
        try await dragFrames("06b-drag-gap-under-call")
        try await carry(to: 0, by: -8)
        try await dragFrames("06c-drag-lifted-over-its-own-place")
        try await carry(to: 2, by: 8)
        grabbed.mouseUp(with: try mouse(.leftMouseUp, at: windowPoint(contentY: essayRow.minY + essayRow.height / 2 + travel)))
        await settle(host)
        XCTAssertFalse(store.isInteracting, "the drag is over")
        XCTAssertEqual(store.todayRows().map(\.title).prefix(3), ["call mom", "water the plants", "history essay #school"],
                       "the essay was dropped where its gap was, below water the plants")
        XCTAssertEqual(store.groupedEntries().first?.entries.dropFirst(2).first?.steps.map(\.title),
                       ["draft", "edit"], "its open subtasks came with it, in order")
        _ = try await frames("07-after-drag")

        // The notes box holds the task's notes and nothing else. Its window is the one attached
        // to the window, since one closed a moment ago may still be fading out.
        func notesBox() async throws -> NSWindow {
            await settle(host)
            try await _Concurrency.Task.sleep(for: .milliseconds(400))
            for candidate in NSApp.windows where candidate.isVisible && candidate.parent === window {
                if descendants(candidate.contentView ?? NSView()).contains(where: { $0 is NotesNSTextView }) { return candidate }
            }
            XCTFail("the notes box never appeared")
            throw CancellationError()
        }
        controller.perform(.show(.today))
        store.selectedTaskID = draft.id
        XCTAssertTrue(controller.handle(KeyChord.letter("i", .command)), "Cmd-I on a subtask opens its task's notes")
        XCTAssertEqual(controller.notesTaskID, essay.id)
        let box = try await notesBox()
        let opened = try XCTUnwrap(controller.lastNotesOpenDuration, "the notes box's open is measured")
        XCTAssertLessThan(opened, .milliseconds(60), "the notes box opens within the 60 ms popover budget")
        try "notes box opened in \(opened)\n".write(to: output.appendingPathComponent("notes-open.txt"),
                                                  atomically: true, encoding: .utf8)
        let boxShot = output.appendingPathComponent("04-notes-box-light.png")
        try await screenshot(box, to: boxShot)
        let boxText = try recognizedText(boxShot)
        XCTAssertTrue(boxText.contains("Dr. Lee"), boxText)
        for gone in ["Add a step", "outline", "find sources"] {
            XCTAssertFalse(boxText.contains(gone), "the box has no checklist: \(boxText)")
        }
        XCTAssertFalse(descendants(box.contentView ?? NSView()).contains { $0 is NSTextField && ($0 as? NSTextField)?.isEditable == true },
                       "the notes are the box's only field")
        controller.closeNotes()
        await settle(host)

        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: true)
        await settle(host)
        controller.requestNotes(for: essay.id)
        let darkBox = try await notesBox()
        try await screenshot(darkBox, to: output.appendingPathComponent("05-notes-box-dark.png"))
        controller.closeNotes()
        await settle(host)
    }

    /// Dragging in Today among a deadline and carried rows: a row planned for today carried
    /// up toward the carried rows and over them keeps its gap at the top of today's rows,
    /// where a drop there lands it, and lands there; a carried row moves among its own day's
    /// rows, and dropped among today's joins them rescheduled. Window captures, light and
    /// dark, mid-drag and after each drop, and the frames of the first drop's glide.
    func testDraggingInTodayAmongCarriedRows() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("drag-today-carried")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        func task(_ title: String, planned: Date? = nil, deadline: Date? = nil, sortKey: Double) -> TickTask {
            var task = AppFixtures.task(title, dueAt: deadline == nil ? today : nil, sortKey: sortKey)
            task.plannedFor = deadline == nil ? planned ?? today : nil
            task.deadlineAt = deadline
            return task
        }
        let friday = AppFixtures.date(2026, 9, 18)
        let rows = [task("hand in the essay", deadline: today, sortKey: 0),
                    task("call the bank", planned: friday, sortKey: 1), task("renew passport", planned: friday, sortKey: 2),
                    task("book the dentist", planned: AppFixtures.date(2026, 9, 21), sortKey: 1),
                    task("pay rent", sortKey: 1), task("water the plants", sortKey: 2), task("buy milk", sortKey: 3)]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        store.addStep(to: rows[1].id, title: "find the account number")
        store.addStep(to: rows[1].id, title: "ask about the fee")
        store.focus = .browsing
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, animates: true, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)
        XCTAssertEqual(store.todayRows().map(\.title), rows.map(\.title))

        // The window as the screen shows it, light and dark. A dark frame is the same window
        // drawn dark: a drag, held by the list's state, carries on through it.
        func frames(_ name: String) async throws {
            try await _Concurrency.Task.sleep(for: .milliseconds(300))
            try await screenshot(window, to: output.appendingPathComponent("\(name)-light.png"))
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, animates: true, sidebar: true)
            await settle(host)
            try await _Concurrency.Task.sleep(for: .milliseconds(300))
            try await screenshot(window, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, animates: true, sidebar: true)
            await settle(host)
        }
        try await frames("01-rest")

        let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first {
            $0.convert($0.bounds, to: nil).minX >= Theme.sidebarWidth
        }, "the list scrolls")
        let document = try XCTUnwrap(scrollView.documentView)
        func layout() -> ListLayout {
            ListLayout(blocks: store.groupedEntries().map {
                SectionBlock(group: $0.group, entries: $0.entries, isCollapsed: false, isCollapsible: false)
            })
        }
        func windowPoint(contentY: CGFloat) -> NSPoint {
            let x = Theme.separatorInset + 20
            return document.convert(NSPoint(x: x, y: document.isFlipped ? contentY : document.bounds.height - contentY), to: nil)
        }
        func mouse(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        /// Grabs `title`'s row and carries it by `travel` points, a step at a time.
        func grab(_ title: String) throws -> (view: NSView, rowY: CGFloat) {
            let id = try XCTUnwrap(store.tasks.first { $0.title == title }?.id)
            let frame = try XCTUnwrap(layout().frame(of: id))
            let rowY = frame.minY + frame.height / 2
            let view = try XCTUnwrap(host.hitTest(host.convert(windowPoint(contentY: rowY), from: nil)))
            view.mouseDown(with: try mouse(.leftMouseDown, at: windowPoint(contentY: rowY)))
            return (view, rowY)
        }
        func carry(_ grabbed: (view: NSView, rowY: CGFloat), to travel: CGFloat) async throws {
            let steps = Int((abs(travel) / 10).rounded(.up))
            for step in 1...max(1, steps) {
                let point = windowPoint(contentY: grabbed.rowY + travel * CGFloat(step) / CGFloat(max(1, steps)))
                grabbed.view.mouseDragged(with: try mouse(.leftMouseDragged, at: point))
                await settle(host)
            }
        }

        // Buy milk, carried up toward the carried rows, then over them and over the
        // deadline: its gap stays at the top of today's rows the whole way.
        let milk = try grab("buy milk")
        try await carry(milk, to: -Theme.rowHeight * 2)
        XCTAssertTrue(store.isInteracting, "the drag is under way")
        try await frames("02-planned-row-toward-the-carried-rows")
        try await carry(milk, to: -Theme.rowHeight * 4)
        try await frames("03-planned-row-over-the-carried-rows")
        try await carry(milk, to: -Theme.rowHeight * 7)
        try await frames("04-planned-row-over-the-deadline")
        try await carry(milk, to: -Theme.rowHeight * 5)
        try await recordFrames(of: window, for: .milliseconds(500), to: output.appendingPathComponent("05-drop-glide")) {
            milk.view.mouseUp(with: try mouse(.leftMouseUp, at: windowPoint(contentY: milk.rowY - Theme.rowHeight * 5)))
        }
        XCTAssertFalse(store.isInteracting, "the drag is over")
        XCTAssertEqual(store.todayRows().map(\.title),
                       ["hand in the essay", "call the bank", "renew passport", "book the dentist", "buy milk", "pay rent",
                        "water the plants"], "it landed at the top of today's rows")
        try await frames("06-after-the-drop")

        // Renew passport, carried up among Friday's rows, above call the bank and its subtasks.
        let passport = try grab("renew passport")
        try await carry(passport, to: -(Theme.rowHeight + Theme.subtaskRowHeight * 2))
        try await frames("07-carried-row-among-its-days-rows")
        // And down past Monday's row, where it joins today's.
        try await carry(passport, to: Theme.rowHeight * 2)
        try await frames("08-carried-row-joining-todays-rows")
        passport.view.mouseUp(with: try mouse(.leftMouseUp, at: windowPoint(contentY: passport.rowY + Theme.rowHeight * 2)))
        await settle(host)
        XCTAssertFalse(store.isInteracting, "the drag is over")
        let moved = try XCTUnwrap(store.tasks.first { $0.title == "renew passport" })
        XCTAssertEqual(store.todayGroup(of: moved), .planned, "rescheduled to today")
        XCTAssertEqual(store.todayRows().map(\.title),
                       ["hand in the essay", "call the bank", "book the dentist", "buy milk", "renew passport", "pay rent",
                        "water the plants"])
        try await frames("09-after-joining-todays-rows")
    }

    /// The hover `+` on a task with subtasks and on one with a carry badge and none, the
    /// add row it opens with a draft typed into it, the row again after two subtasks were
    /// added one after another, and a task whose ticked-off subtask has gone and whose open
    /// one stays; light and dark. The pointer moves by tracking-area events, the `+` is clicked with
    /// mouse events and the row typed into with key events.
    func testAddingSubtasksFromTheHoverPlus() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("adding-subtasks")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        let essay = AppFixtures.task("history essay #school", dueAt: today, sortKey: 1000)
        var call = AppFixtures.task("call mom", dueAt: today, sortKey: 2000)
        call.plannedFor = AppFixtures.date(2026, 9, 21)
        let pset = AppFixtures.task("math pset #school", dueAt: today, sortKey: 3000)
        // Long enough to truncate before its badge and date, and put off long enough for a
        // two-digit badge.
        var report = AppFixtures.task("write up the chemistry lab report with every figure redrawn #school",
                                      dueAt: today, sortKey: 3500)
        report.plannedFor = AppFixtures.date(2026, 9, 10)
        let rows = [essay, call, pset, report, AppFixtures.task("water the plants", dueAt: today, sortKey: 4000)]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        for title in ["outline", "find sources"] { store.addStep(to: essay.id, title: title) }
        if let first = store.steps(of: essay.id).first { store.toggleStep(first.id) }
        for title in ["problems 1 to 4", "problems 5 to 8"] { store.addStep(to: pset.id, title: title) }
        if let first = store.steps(of: pset.id).first { store.toggleStep(first.id) }
        store.focus = .browsing
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.drawsAsKey = true
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func frames(_ name: String) async throws -> String {
            let light = output.appendingPathComponent("\(name)-light.png")
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: true)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
            return try recognizedText(light)
        }

        // Points from the list's own layout, the add row included.
        let scrollView = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first {
            $0.convert($0.bounds, to: nil).minX >= Theme.sidebarWidth
        }, "the list scrolls")
        let document = try XCTUnwrap(scrollView.documentView)
        func layout() -> ListLayout {
            ListLayout(blocks: store.groupedEntries().map {
                SectionBlock(group: $0.group, entries: $0.entries, isCollapsed: false, isCollapsible: false,
                             addRowTaskID: controller.subtaskDraft?.parentID)
            })
        }
        func windowPoint(x: CGFloat, of id: UUID) throws -> NSPoint {
            let frame = try XCTUnwrap(layout().frame(of: id))
            let y = frame.minY + frame.height / 2
            return document.convert(NSPoint(x: x, y: document.isFlipped ? y : document.bounds.height - y), to: nil)
        }
        func title(of id: UUID) throws -> NSPoint { try windowPoint(x: Theme.separatorInset + 40, of: id) }
        // One x on every task's row, whatever its badge.
        func plus(of id: UUID) throws -> NSPoint {
            try windowPoint(x: document.bounds.width - Theme.addSubtaskTrailingInset - Theme.addSubtaskButtonSize / 2, of: id)
        }
        let area = try XCTUnwrap(host.trackingAreas.first { $0.owner === host }, "SwiftUI tracks the pointer")
        func hover(at location: NSPoint, entering: Bool = false) async throws {
            if entering {
                host.mouseEntered(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: location,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
                    userData: nil)))
            }
            host.mouseMoved(with: try mouse(.mouseMoved, at: location))
            await settle(host)
        }
        func mouse(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .mouseMoved ? 0 : 1))
        }
        func press(_ keyCode: UInt16, _ characters: String) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
        }
        func type(_ text: String) async throws {
            for character in text { try press(character == " " ? 49 : 0, String(character)) }
            await settle(host)
        }

        try await hover(at: try title(of: essay.id), entering: true)
        _ = try await frames("01-hover-task-with-subtasks")
        // `call mom` was put off a day: its `+` is where the essay's is, after the date.
        try await hover(at: try title(of: call.id))
        _ = try await frames("02-hover-task-with-a-badge-and-no-subtasks")
        // The report's title truncates before its badge and date, untouched by the `+`.
        try await hover(at: try title(of: report.id))
        _ = try await frames("02b-hover-a-long-title")

        try await hover(at: try title(of: essay.id))
        let plusPoint = try plus(of: essay.id)
        let target = try XCTUnwrap(host.hitTest(host.convert(plusPoint, from: nil)))
        target.mouseDown(with: try mouse(.leftMouseDown, at: plusPoint))
        target.mouseUp(with: try mouse(.leftMouseUp, at: plusPoint))
        await settle(host)
        XCTAssertEqual(controller.subtaskDraft?.parentID, essay.id, "the click on the + opened the add row")
        // A single tap on the row waits out the double-click interval before it selects,
        // and selecting moves on from the row: the click on the `+` must not be one.
        try await _Concurrency.Task.sleep(for: .milliseconds(700))
        await settle(host)
        XCTAssertEqual(controller.subtaskDraft?.parentID, essay.id, "the row is still open once a double-click could no longer come")
        let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "New subtask" })
        // The test's window is never key, so the field is handed the keyboard here, as the
        // row's own focus claim does in a key window.
        XCTAssertTrue(window.makeFirstResponder(field))
        let emptyText = try await frames("03-add-row-open")
        XCTAssertTrue(emptyText.contains("New subtask"), "the empty row says what it is for: \(emptyText)")

        try await type("draft the intro")
        let typedText = try await frames("04-add-row-with-a-draft")
        XCTAssertTrue(typedText.contains("draft the intro"), typedText)

        try press(36, "\r")
        await settle(host)
        try await type("edit")
        try press(36, "\r")
        await settle(host)
        XCTAssertEqual(store.steps(of: essay.id).map(\.title), ["outline", "find sources", "draft the intro", "edit"])
        XCTAssertNotNil(controller.subtaskDraft, "the row is open again under them")
        let addedText = try await frames("05-after-adding-two")
        for text in ["draft the intro", "edit", "New subtask"] {
            XCTAssertTrue(addedText.contains(text), "\(text) is on screen: \(addedText)")
        }

        try press(53, "\u{1b}")
        await settle(host)
        XCTAssertNil(controller.subtaskDraft)
        // Away from the list, so nothing is hovered, for the pset's block.
        host.mouseExited(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
            userData: nil)))
        await settle(host)
        let tickedText = try await frames("06-ticked-subtask-gone")
        XCTAssertTrue(tickedText.contains("problems 5 to 8"), tickedText)
        XCTAssertFalse(tickedText.contains("problems 1 to 4"), tickedText)
    }

    /// The hover `+` in its slot after the date column on every kind of task's row in the
    /// Inbox: a date alone, a carry badge, tags, subtasks, a deadline's countdown, a long
    /// title with notes, and no date with and without a tag; then a selected row, and the
    /// pointer on the `+` itself, which tints its box; then the true minimum width, 420 pt
    /// with the sidebar hidden, where a long title with two tags, notes and a three-digit
    /// badge is at its most crowded, at rest and hovered; light and dark.
    func testTheHoverPlusOnEveryKindOfRow() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("hover-plus")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        let dated = AppFixtures.task("call mom", dueAt: today, sortKey: 1000)
        var carried = AppFixtures.task("renew passport", dueAt: today, sortKey: 2000)
        carried.plannedFor = AppFixtures.date(2026, 9, 10)
        let tagged = AppFixtures.task("lab report #school #chem", dueAt: today, sortKey: 3000)
        let essay = AppFixtures.task("history essay", dueAt: today, sortKey: 4000)
        var long = AppFixtures.task("read the chapters on thermodynamics and answer every question at the end #school",
                                    dueAt: today, sortKey: 5000)
        long.notes = "pages 40 to 90"
        // The most a row carries: a long title, two tags, notes and a three-digit badge.
        var crowded = AppFixtures.task("write up the chemistry lab report with every figure redrawn #school #chem",
                                       dueAt: today, sortKey: 5500)
        crowded.plannedFor = AppFixtures.date(2026, 5, 25)
        crowded.notes = "figures 3 and 4"
        var deadline = AppFixtures.task("physics problem set", sortKey: 6000)
        deadline.deadlineAt = AppFixtures.date(2026, 9, 24)
        let undated = AppFixtures.task("water the plants", sortKey: 7000)
        let undatedTagged = AppFixtures.task("read Dune #reading", sortKey: 8000)
        let (store, undo) = AppFixtures.store(tasks: [dated, carried, tagged, essay, long, crowded, deadline, undated, undatedTagged])
        _ = undo
        for title in ["outline", "find sources"] { store.addStep(to: essay.id, title: title) }
        store.destination = .inbox
        store.selectedTaskID = nil
        store.focus = .browsing
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let height: CGFloat = 760
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, height: height, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: Theme.windowMinWidth(sidebar: true), height: height),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        var sidebar = true
        func frames(_ name: String) async throws -> String {
            let light = output.appendingPathComponent("\(name)-light.png")
            host.rootView = EvidenceSurface(controller: controller, height: height, sidebar: sidebar)
            await settle(host)
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, height: height, sidebar: sidebar)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, height: height, sidebar: sidebar)
            await settle(host)
            return try recognizedText(light)
        }

        // Found again whenever asked, since hiding the sidebar can build the list anew.
        func listScrollView() throws -> NSScrollView {
            try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first {
                $0.convert($0.bounds, to: nil).minX >= (sidebar ? Theme.sidebarWidth : 0)
            }, "the list scrolls")
        }
        func windowPoint(x: CGFloat, of id: UUID) throws -> NSPoint {
            let scrollView = try listScrollView()
            let document = try XCTUnwrap(scrollView.documentView)
            let layout = ListLayout(blocks: store.groupedEntries().map {
                SectionBlock(group: $0.group, entries: $0.entries, isCollapsed: false, isCollapsible: false, addRowTaskID: nil)
            })
            let frame = try XCTUnwrap(layout.frame(of: id))
            XCTAssertLessThanOrEqual(frame.minY + frame.height, scrollView.contentView.bounds.maxY, "the row is on screen")
            let y = frame.minY + frame.height / 2
            return document.convert(NSPoint(x: x, y: document.isFlipped ? y : document.bounds.height - y), to: nil)
        }
        func title(of id: UUID) throws -> NSPoint { try windowPoint(x: Theme.separatorInset + 40, of: id) }
        func plus(of id: UUID) throws -> NSPoint {
            let width = try XCTUnwrap(try listScrollView().documentView).bounds.width
            return try windowPoint(x: width - Theme.addSubtaskTrailingInset - Theme.addSubtaskButtonSize / 2, of: id)
        }
        let area = try XCTUnwrap(host.trackingAreas.first { $0.owner === host }, "SwiftUI tracks the pointer")
        func mouse(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 0))
        }
        func hover(at location: NSPoint, entering: Bool = false) async throws {
            if entering {
                host.mouseEntered(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: location,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
                    userData: nil)))
            }
            host.mouseMoved(with: try mouse(.mouseMoved, at: location))
            await settle(host)
        }

        // At rest, every row's date column ends at one x and no `+` shows.
        _ = try await frames("00-at-rest")
        let kinds: [(String, TickTask)] = [
            ("01-dated", dated), ("02-carry-badge", carried), ("03-tags", tagged), ("04-with-subtasks", essay),
            ("05-long-title-with-notes", long), ("06-deadline-countdown", deadline), ("07-undated", undated),
            ("08-undated-with-a-tag", undatedTagged),
        ]
        for (index, (name, task)) in kinds.enumerated() {
            try await hover(at: try title(of: task.id), entering: index == 0)
            let text = try await frames(name)
            let words = String(Tags.strippingTags(from: task.title).prefix(12))
            XCTAssertTrue(text.contains(words), "\(name): \(words) is on screen: \(text)")
        }

        // A selected row hovered, and the pointer on its `+`, which tints the box behind it.
        store.selectedTaskID = tagged.id
        try await hover(at: try title(of: tagged.id))
        _ = try await frames("09-selected-and-hovered")
        try await hover(at: try plus(of: tagged.id))
        _ = try await frames("10-pointer-on-the-plus")
        store.selectedTaskID = nil
        try await hover(at: try plus(of: undated.id))
        _ = try await frames("11-pointer-on-an-undated-rows-plus")

        // The true minimum width: 420 pt with the sidebar hidden.
        host.mouseExited(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
            userData: nil)))
        sidebar = false
        window.setContentSize(NSSize(width: Theme.windowMinWidth, height: height))
        host.rootView = EvidenceSurface(controller: controller, height: height, sidebar: false)
        await settle(host)
        let narrowText = try await frames("12-minimum-width-at-rest")
        XCTAssertTrue(narrowText.contains("write up"), "the crowded title keeps its words: \(narrowText)")
        try await hover(at: try title(of: crowded.id), entering: true)
        _ = try await frames("13-minimum-width-crowded-row-hovered")
        try await hover(at: try title(of: tagged.id))
        _ = try await frames("14-minimum-width-tags-hovered")
    }

    /// Opens the real notes box on a row, types a link and an email into it the way the
    /// keyboard does, and checks both became links without ever opening one. Then closes
    /// it and records the row's note icon in light and dark.
    func testNotesBoxDetectsLinksAndTheRowShowsItsIcon() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("notes")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        let rows = [
            AppFixtures.task("email Dieter", dueAt: today, sortKey: 1000),
            AppFixtures.task("math pset", dueAt: today, sortKey: 2000),
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        /// The notes box's own window, once its opening animation has finished: the one
        /// attached to the window, since one closed a moment ago may still be fading out.
        func notesBox() async throws -> (window: NSWindow, text: NotesNSTextView) {
            await settle(host)
            try await _Concurrency.Task.sleep(for: .milliseconds(400))
            for candidate in NSApp.windows where candidate.isVisible && candidate.parent === window {
                let views = descendants(candidate.contentView ?? NSView())
                if let text = views.compactMap({ $0 as? NotesNSTextView }).first { return (candidate, text) }
            }
            XCTFail("the notes box never appeared")
            throw CancellationError()
        }

        controller.requestNotes(for: rows[0].id)
        let (popoverWindow, textView) = try await notesBox()
        XCTAssertTrue(popoverWindow.firstResponder === textView, "the box takes the keyboard when it opens")
        try await screenshot(popoverWindow, to: output.appendingPathComponent("01-empty.png"))

        for line in ["re: lab position", "dieter@stanford.edu", "https://docs.google.com/document/d/abc"] {
            textView.insertText(line, replacementRange: NSRange(location: NSNotFound, length: 0))
            textView.insertNewline(nil)
        }
        await settle(host)
        XCTAssertEqual(controller.notesDraft, "re: lab position\ndieter@stanford.edu\nhttps://docs.google.com/document/d/abc\n")

        func link(in view: NotesNSTextView, at needle: String) -> String? {
            let range = (view.string as NSString).range(of: needle)
            guard range.location != NSNotFound else { return nil }
            let value = view.textStorage?.attribute(.link, at: range.location + 1, effectiveRange: nil)
            return (value as? URL)?.absoluteString ?? value as? String
        }
        XCTAssertNil(link(in: textView, at: "lab position"), "plain words stay plain")
        XCTAssertEqual(link(in: textView, at: "dieter@"), "mailto:dieter@stanford.edu")
        XCTAssertEqual(link(in: textView, at: "docs.google"), "https://docs.google.com/document/d/abc")
        try await screenshot(popoverWindow, to: output.appendingPathComponent("02-typed.png"))

        // A real click on the link, with the opener swapped so no browser starts.
        var opened: [URL] = []
        let realOpener = NotesNSTextView.openLink
        NotesNSTextView.openLink = { opened.append($0) }
        defer { NotesNSTextView.openLink = realOpener }
        let layout = try XCTUnwrap(textView.layoutManager)
        let container = try XCTUnwrap(textView.textContainer)
        let linkRange = (textView.string as NSString).range(of: "docs.google.com")
        let glyphs = layout.glyphRange(forCharacterRange: linkRange, actualCharacterRange: nil)
        let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let point = textView.convert(NSPoint(x: box.midX + textView.textContainerOrigin.x,
                                             y: box.midY + textView.textContainerOrigin.y), to: nil)
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popoverWindow.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        // Straight to the text view: a test process is never the active app, and a window
        // of an inactive app spends its first click on activating. The text view tracks
        // the press until the release, which it reads from the queue.
        NSApp.postEvent(try click(.leftMouseUp), atStart: false)
        textView.mouseDown(with: try click(.leftMouseDown))
        await settle(host)
        XCTAssertEqual(opened.map(\.absoluteString), ["https://docs.google.com/document/d/abc"])

        controller.closeNotes()
        await settle(host)
        XCTAssertEqual(store.task(id: rows[0].id)?.notes,
                       "re: lab position\ndieter@stanford.edu\nhttps://docs.google.com/document/d/abc")
        try snapshot(host, to: output.appendingPathComponent("03-row-icon-light.png"))
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("04-row-icon-dark.png"))

        // Reopening shows what was saved, in the box's font, links already marked up.
        window.appearance = NSAppearance(named: .aqua)
        host.rootView = EvidenceSurface(controller: controller)
        controller.requestNotes(for: rows[0].id)
        let (reopenedWindow, reopened) = try await notesBox()
        XCTAssertEqual(reopened.string, "re: lab position\ndieter@stanford.edu\nhttps://docs.google.com/document/d/abc")
        XCTAssertEqual(link(in: reopened, at: "docs.google"), "https://docs.google.com/document/d/abc")
        XCTAssertEqual((reopened.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize,
                       Theme.notesFontSize)
        try await screenshot(reopenedWindow, to: output.appendingPathComponent("05-reopened.png"))
        controller.closeNotes()
        await settle(host)
    }

    /// Renders the keyboard shortcut sheet over a populated list, in light and dark, opened
    /// by the real `?` key path and closed by `Esc`: at the 420 x 640 minimum window,
    /// where it scrolls inside its margins (top and scrolled-to-bottom frames), and in an
    /// 800 pt tall window, where the card hugs the whole list.
    func testShortcutSheetRender() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path).appendingPathComponent("shortcut-sheet")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let made = AppFixtures.store(tasks: [
            AppFixtures.task("ship the deck", dueAt: AppFixtures.date(2026, 9, 22, 15), hasTime: true),
            AppFixtures.task("call mom", dueAt: AppFixtures.date(2026, 9, 23), sortKey: 1),
            AppFixtures.task("renew passport", dueAt: AppFixtures.date(2026, 10, 1), sortKey: 2),
            AppFixtures.task("read chapter 5", sortKey: 3),
        ])
        let store = made.store
        let controller = AppController(store: store)
        store.selectedTaskID = store.tasks.first?.id
        store.focus = .browsing
        _ = NSApplication.shared
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        XCTAssertTrue(controller.handle(KeyChord(.character("?"), .shift)))
        await settle(host)

        // At the minimum window the list is taller than the space, so the card stops at
        // its margins and scrolls. The top and the scrolled-to-bottom frames together
        // must show every entry.
        for (dark, prefix) in [(false, "01-sheet-light"), (true, "02-sheet-dark")] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.rootView = EvidenceSurface(controller: controller, dark: dark)
            await settle(host)
            let scroller = try XCTUnwrap(sheetScrollView(in: host), "at 420 x 640 the sheet must scroll")
            scroll(scroller, toBottom: false)
            await settle(host)
            let top = output.appendingPathComponent("\(prefix)-top.png")
            try snapshot(host, to: top)
            scroll(scroller, toBottom: true)
            await settle(host)
            let bottom = output.appendingPathComponent("\(prefix)-scrolled.png")
            try snapshot(host, to: bottom)
            try assertEveryShortcutIsShown(in: [top, bottom])
            XCTAssertTrue(try recognizedText(top).contains("Esc to close"), "the header stays put")
            XCTAssertTrue(try recognizedText(bottom).contains("Esc to close"), "the header stays put")
        }

        // A taller window shows the whole list in a card that hugs it, with no scroller.
        let tall: CGFloat = 920
        window.setContentSize(NSSize(width: Theme.windowMinWidth, height: tall))
        for (dark, name) in [(false, "03-tall-light.png"), (true, "04-tall-dark.png")] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.rootView = EvidenceSurface(controller: controller, dark: dark, height: tall)
            await settle(host)
            XCTAssertNil(sheetScrollView(in: host), "a card that fits must not scroll")
            let url = output.appendingPathComponent(name)
            try snapshot(host, to: url)
            try assertEveryShortcutIsShown(in: [url])
        }

        XCTAssertTrue(controller.handle(KeyChord(.escape)))
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("05-closed-dark.png"))
        XCTAssertFalse(try recognizedText(output.appendingPathComponent("05-closed-dark.png"))
            .contains("Keyboard Shortcuts"))
    }

    /// The bug as it was reported, on the rendered app and a real database: `read the reachbot
    /// papers` missed its deadline, was given a later day in the popover, and looked unchanged
    /// because it stayed at the top of Today reading `was due Mon` in red. A day past the
    /// deadline now takes the deadline along, as one undo step, and a day on or before it, or
    /// No date, does what it always did.
    func testALaterDayTakesAMissedDeadlineAlongAndTheRowLeavesToday() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("later-day")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        // Wednesday 4 November 2026, two days after the missed deadline.
        let now = AppFixtures.date(2026, 11, 4, 10)
        func row(_ title: String, due: Date? = nil, deadline: Date? = nil, timed: Bool = false, sortKey: Double) -> TickTask {
            var task = AppFixtures.task(title, dueAt: due, sortKey: sortKey)
            task.deadlineAt = deadline
            task.deadlineHasTime = timed
            return task
        }
        let reachbot = row("read the reachbot papers", deadline: AppFixtures.date(2026, 11, 2), sortKey: 1000)
        let expenses = row("file the expenses", deadline: AppFixtures.date(2026, 11, 3, 17), timed: true, sortKey: 2000)
        let abstract = row("draft the abstract", due: AppFixtures.date(2026, 11, 4), deadline: AppFixtures.date(2026, 11, 20), sortKey: 3000)
        let forms = row("sign the forms", deadline: AppFixtures.date(2026, 11, 1), sortKey: 4000)
        let milk = row("buy milk", due: AppFixtures.date(2026, 11, 4), sortKey: 5000)

        let databaseURL = output.appendingPathComponent("tasks.sqlite")
        let database = try TaskDatabase.open(at: databaseURL)
        XCTAssertTrue(try database.loadAll().isEmpty, "Use a fresh evidence directory")
        try database.apply([reachbot, expenses, abstract, forms, milk].map { .upsert($0, .created) })
        let store = TaskStore(clock: FixedClock(now: now, calendar: AppFixtures.calendar), database: database,
                              writeQueue: WriteQueue(database: database))
        try await store.load()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        store.focus = .browsing
        store.destination = .today
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func frame(_ name: String) async throws -> String {
            await settle(host)
            let file = output.appendingPathComponent("\(name).png")
            try snapshot(host, to: file)
            return try recognizedText(file)
        }
        func popover(on task: TickTask) async -> (NSHostingView<AnyView>, NSWindow) {
            controller.requestDatePopover(for: task.id)
            let popoverHost = NSHostingView(rootView: AnyView(DatePopover(controller: controller)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, .light)))
            let popoverWindow = OffScreenWindow(contentRect: NSRect(origin: .zero, size: popoverHost.fittingSize),
                                                styleMask: [.titled], backing: .buffered, defer: false)
            popoverWindow.contentView = popoverHost
            popoverWindow.appearance = NSAppearance(named: .aqua)
            popoverWindow.orderFrontRegardless()
            await settle(popoverHost)
            return (popoverHost, popoverWindow)
        }
        /// Types `words` into the popover's field, records the line under it, and presses `Return`.
        func type(_ words: String, on task: TickTask, name: String) async throws -> String {
            let (popoverHost, popoverWindow) = await popover(on: task)
            defer { popoverWindow.close() }
            let field = try XCTUnwrap(descendants(popoverHost).compactMap { $0 as? NSTextField }
                .first { $0.placeholderString == "or type a date" })
            XCTAssertTrue(popoverWindow.makeFirstResponder(field))
            await settle(popoverHost)
            try XCTUnwrap(field.currentEditor() as? NSTextView)
                .insertText(words, replacementRange: NSRange(location: NSNotFound, length: 0))
            await settle(popoverHost)
            let file = output.appendingPathComponent("\(name).png")
            try snapshot(popoverHost, to: file)
            let line = try recognizedText(file)
            try XCTUnwrap(field.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
            await settle(popoverHost)
            return line
        }
        /// What the database file itself holds, read through a connection of its own.
        func persisted() async throws -> [String: [String: String]] {
            try await store.flush()
            let formatter = ISO8601DateFormatter()
            return try Dictionary(uniqueKeysWithValues: TaskDatabase.open(at: databaseURL).loadAll().map { task in
                (task.title, ["day": task.dueAt.map(formatter.string(from:)) ?? "none",
                              "deadline": task.deadlineAt.map(formatter.string(from:)) ?? "none",
                              "deadline_has_time": String(task.deadlineHasTime)])
            })
        }
        var report: [String: [String: [String: String]]] = [:]
        report["01-before"] = try await persisted()

        // Before: missed, at the top of Today, in red.
        let before = try await frame("01-today-before")
        XCTAssertTrue(before.contains("papers") && before.contains("was due Mon"), before)

        // The popover's grid: a real click on Thursday the 12th.
        let (gridHost, gridWindow) = await popover(on: reachbot)
        try snapshot(gridHost, to: output.appendingPathComponent("02-popover-open.png"))
        try await clickText("12", in: gridHost, window: gridWindow, scratch: output)
        gridWindow.close()
        XCTAssertEqual(store.task(id: reachbot.id)?.dueAt, AppFixtures.date(2026, 11, 12), "the click gave the day")
        XCTAssertEqual(store.task(id: reachbot.id)?.deadline,
                       ResolvedDate(date: AppFixtures.date(2026, 11, 12), hasTime: false), "and moved the deadline")
        XCTAssertNil(controller.datePopoverTaskID, "choosing closes the popover")

        // After: it has left Today, and waits under November in the Inbox, not in red.
        let after = try await frame("03-today-after")
        XCTAssertFalse(after.contains("papers"), after)
        XCTAssertFalse(after.contains("was due Mon"), after)
        XCTAssertTrue(after.contains("was due Tue"), "the other missed row stays: \(after)")
        report["03-after-grid"] = try await persisted()
        XCTAssertEqual(report["03-after-grid"]?["read the reachbot papers"]?["deadline"], "2026-11-12T08:00:00Z", "on disk")
        controller.perform(.show(.inbox))
        let inbox = try await frame("04-inbox-after")
        XCTAssertTrue(inbox.contains("papers") && inbox.contains("NOVEMBER") && inbox.contains("Nov 12"), inbox)
        XCTAssertFalse(inbox.contains("was due Mon"), inbox)
        controller.perform(.show(.today))

        // One Cmd-Z brings back both the day and the deadline, on disk too.
        XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
        XCTAssertEqual(store.task(id: reachbot.id), reachbot)
        let undone = try await frame("05-today-undone")
        XCTAssertTrue(undone.contains("was due Mon"), undone)
        report["05-after-undo"] = try await persisted()
        XCTAssertEqual(report["05-after-undo"]?["read the reachbot papers"]?["day"], "none")

        // A typed day: the line under the field says the deadline moves, and Return does it.
        let typed = try await type("nov 12", on: reachbot, name: "06-popover-typed-later-day")
        XCTAssertTrue(typed.contains("due Nov 12"), typed)
        XCTAssertEqual(store.task(id: reachbot.id)?.deadlineAt, AppFixtures.date(2026, 11, 12))

        // A timed deadline keeps its time of day on the day it moves to.
        let timedLine = try await type("friday", on: expenses, name: "07-popover-typed-timed-deadline")
        XCTAssertTrue(timedLine.contains("due Fri at 5"), timedLine)
        XCTAssertEqual(store.task(id: expenses.id)?.deadline,
                       ResolvedDate(date: AppFixtures.date(2026, 11, 6, 17), hasTime: true))

        // A day before the deadline leaves it, and the line says only the day.
        let earlierLine = try await type("friday", on: abstract, name: "08-popover-typed-day-before-deadline")
        XCTAssertTrue(earlierLine.contains("Do Fri"), earlierLine)
        XCTAssertFalse(earlierLine.contains("Do Fri · due"), earlierLine)
        XCTAssertEqual(store.task(id: abstract.id)?.dueAt, AppFixtures.date(2026, 11, 6))
        XCTAssertEqual(store.task(id: abstract.id)?.deadlineAt, AppFixtures.date(2026, 11, 20), "the deadline stays")

        // No date is unchanged: both go.
        let (noDateHost, noDateWindow) = await popover(on: forms)
        try await clickText("No date", in: noDateHost, window: noDateWindow, scratch: output)
        noDateWindow.close()
        XCTAssertEqual(store.task(id: forms.id)?.isUndated, true)
        XCTAssertNil(store.task(id: forms.id)?.deadlineAt)

        let final = try await frame("09-today-final")
        XCTAssertFalse(final.contains("was due"), final)
        report["09-final"] = try await persisted()
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("persisted-state.json"))
    }

    /// Today with a due-today row, a timed one, a missed row and a carried row together, and
    /// the Inbox with a countdown row under its deadline's day; the date popover on an
    /// undated task, one with a day, one with a deadline and one with both, light and dark,
    /// then driven with real `Tab`, arrow, `Return` and `Esc` key presses and its field; the
    /// Inbox with a deadline's day and month.
    func testDeadlineRowsTheDatePopoverAndTheInbox() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("deadlines")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let today = AppFixtures.date(2026, 9, 22)
        func deadline(_ title: String, _ date: Date, timed: Bool = false, due: Date? = nil, sortKey: Double = 0) -> TickTask {
            var task = AppFixtures.task(title, dueAt: due, sortKey: sortKey)
            task.deadlineAt = date
            task.deadlineHasTime = timed
            return task
        }
        var carried = AppFixtures.task("call the landlord", dueAt: today, sortKey: 1000)
        carried.plannedFor = AppFixtures.date(2026, 9, 19)
        let rows = [
            deadline("history essay #school", AppFixtures.date(2026, 9, 25)),
            deadline("lab report #school", today),
            deadline("submit the form", AppFixtures.date(2026, 9, 22, 17), timed: true),
            deadline("pay the parking ticket", AppFixtures.date(2026, 9, 19)),
            carried,
            AppFixtures.task("buy milk", dueAt: today, sortKey: 2000),
            deadline("grant application", AppFixtures.date(2026, 9, 28)),
            deadline("renew the lease", AppFixtures.date(2026, 11, 2)),
            AppFixtures.task("dentist", dueAt: AppFixtures.date(2026, 9, 28), sortKey: 1000),
            AppFixtures.task("call mom", sortKey: 1000),
            deadline("draft the slides", AppFixtures.date(2026, 10, 5), due: AppFixtures.date(2026, 9, 24), sortKey: 2000),
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        store.focus = .browsing
        store.destination = .today
        let controller = AppController(store: store)
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func frames(_ name: String) async throws -> String {
            let light = output.appendingPathComponent("\(name)-light.png")
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: true)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
            return try recognizedText(light)
        }

        let todayText = try await frames("01-today")
        XCTAssertEqual(store.todayRows().map(\.title).prefix(4),
                       ["pay the parking ticket", "lab report #school", "submit the form", "call the landlord"],
                       "the block: missed, then by deadline, then the carried row")
        for text in ["was due Sat", "due today", "due 5", "call the landlord", "buy milk"] {
            XCTAssertTrue(todayText.contains(text), "\(text) is on screen: \(todayText)")
        }
        XCTAssertFalse(todayText.contains("history essay"), "three days out is under its day in the Inbox")
        XCTAssertFalse(todayText.contains("grant application"), "six days out is under its day in the Inbox")

        // The essay waits under Friday in the Inbox, its countdown in the badge's place.
        controller.perform(.show(.inbox))
        let aheadText = try await frames("01-inbox-ahead")
        for text in ["TODAY", "FRI 25", "history essay", "due Fri"] {
            XCTAssertTrue(aheadText.contains(text), "\(text) is on screen: \(aheadText)")
        }
        controller.perform(.show(.today))

        // The popover on an undated task, one with a day, one with a deadline and one with
        // both: the sentence on top says what each has.
        let essay = rows[0]
        let milk = rows[5]
        let callMom = rows[9]
        let slides = rows[10]
        func popoverFrame(_ name: String, on task: TickTask, dark: Bool = false) async throws -> (NSHostingView<AnyView>, NSWindow, String) {
            controller.dismissDatePopover()
            controller.requestDatePopover(for: task.id)
            XCTAssertEqual(controller.datePopoverTaskID, task.id)
            let popoverHost = NSHostingView(rootView: AnyView(DatePopover(controller: controller)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)))
            let popoverWindow = OffScreenWindow(contentRect: NSRect(origin: .zero, size: popoverHost.fittingSize),
                                                styleMask: [.titled], backing: .buffered, defer: false)
            popoverWindow.isReleasedWhenClosed = false
            popoverWindow.contentView = popoverHost
            popoverWindow.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            popoverWindow.orderFrontRegardless()
            await settle(popoverHost)
            await settle(host)
            XCTAssertEqual(controller.datePopoverTaskID, task.id, "still open on \(task.title) when drawn")
            let file = output.appendingPathComponent("\(name).png")
            try snapshot(popoverHost, to: file)
            return (popoverHost, popoverWindow, try recognizedText(file))
        }
        let sentences: [(String, TickTask, String)] = [
            ("02-popover-undated", callMom, "No date"),
            ("03-popover-day", milk, "Do today"),
            ("04-popover-deadline", essay, "Due Fri"),
            ("05-popover-both", slides, "Do Thu"),
        ]
        for (name, task, sentence) in sentences {
            for dark in [false, true] {
                let (_, frameWindow, text) = try await popoverFrame("\(name)-\(dark ? "dark" : "light")", on: task, dark: dark)
                frameWindow.close()
                XCTAssertTrue(text.contains(sentence), "\(name): \(text)")
                for word in ["Today", "Tomorrow", "This Weekend", "Next Week", "No date"] {
                    XCTAssertTrue(text.contains(word), "\(name) shows \(word): \(text)")
                }
                if task.id == callMom.id { XCTAssertFalse(text.contains("Due"), "no Do | Due switch: \(text)") }
            }
        }
        controller.dismissDatePopover()
        XCTAssertEqual(DateColumn.sentence(day: slides.dueAt.map { ResolvedDate(date: $0, hasTime: false) },
                                           deadline: slides.deadline, now: store.now, calendar: store.calendar),
                       "Do Thu · due Oct 5")

        // The field reads the words as capture does: `by mon` sets the deadline and leaves
        // the day, `fri` sets the day and leaves the deadline.
        func typeIntoField(_ host: NSHostingView<AnyView>, _ window: NSWindow, _ text: String) async throws -> NSTextField {
            let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }
                .first { $0.placeholderString == "or type a date" })
            XCTAssertTrue(window.makeFirstResponder(field))
            await settle(host)
            try XCTUnwrap(field.currentEditor() as? NSTextView)
                .insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            await settle(host)
            return field
        }
        var (fieldHost, fieldWindow, _) = try await popoverFrame("06-popover-typed", on: slides)
        var field = try await typeIntoField(fieldHost, fieldWindow, "by mon")
        try snapshot(fieldHost, to: output.appendingPathComponent("06-popover-typed-by-mon.png"))
        XCTAssertTrue(try recognizedText(output.appendingPathComponent("06-popover-typed-by-mon.png")).contains("Due Mon"))
        try XCTUnwrap(field.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle(fieldHost)
        fieldWindow.close()
        XCTAssertEqual(store.task(id: slides.id)?.deadlineAt, AppFixtures.date(2026, 9, 28), "by mon is a deadline")
        XCTAssertEqual(store.task(id: slides.id)?.dueAt, slides.dueAt, "and leaves the day")
        XCTAssertNil(controller.datePopoverTaskID)

        (fieldHost, fieldWindow, _) = try await popoverFrame("07-popover-typed", on: slides)
        field = try await typeIntoField(fieldHost, fieldWindow, "fri")
        try XCTUnwrap(field.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle(fieldHost)
        fieldWindow.close()
        XCTAssertEqual(store.task(id: slides.id)?.dueAt, AppFixtures.date(2026, 9, 25), "fri is the day")
        XCTAssertEqual(store.task(id: slides.id)?.deadlineAt, AppFixtures.date(2026, 9, 28), "and leaves the deadline")

        // Real key presses: `Tab` from the field jumps to the grid on the day to do it,
        // `Right` moves a day and `Return` chooses it. The keys must reach the popover, not
        // the field it left.
        func press(_ window: NSWindow, _ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
            window.sendEvent(event)
        }
        let right = String(UnicodeScalar(NSRightArrowFunctionKey).map(Character.init) ?? " ")
        let (keysHost, keysWindow, _) = try await popoverFrame("08-popover-keys", on: milk)
        defer { keysWindow.close() }
        let keysField = try await typeIntoField(keysHost, keysWindow, "x")
        try XCTUnwrap(keysField.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertTab(_:)))
        await settle(keysHost)
        XCTAssertFalse(keysWindow.firstResponder === keysField.currentEditor(), "Tab left the field")
        try press(keysWindow, 124, right)
        await settle(keysHost)
        try snapshot(keysHost, to: output.appendingPathComponent("08-popover-keys-on-the-23rd.png"))
        try press(keysWindow, 36, "\r")
        await settle(keysHost)
        XCTAssertEqual(store.task(id: milk.id)?.dueAt, AppFixtures.date(2026, 9, 23),
                       "Tab to the grid on today, Right a day, Return: the 23rd")
        XCTAssertNil(controller.datePopoverTaskID)

        // `Shift-Tab` from the field goes back to the presets, and `Return` chooses Today.
        let (backHost, backWindow, _) = try await popoverFrame("09-popover-shift-tab", on: milk)
        defer { backWindow.close() }
        let backField = try await typeIntoField(backHost, backWindow, "x")
        try XCTUnwrap(backField.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        await settle(backHost)
        try press(backWindow, 36, "\r")
        await settle(backHost)
        XCTAssertEqual(store.task(id: milk.id)?.dueAt, AppFixtures.date(2026, 9, 22), "Shift-Tab, Return: Today")

        // A real `Tab` from the grid jumps to No date, and `Return` takes away the day and
        // the deadline as one undo step.
        let (noDateHost, noDateWindow, _) = try await popoverFrame("10-popover-no-date", on: slides)
        defer { noDateWindow.close() }
        try press(noDateWindow, 48, "\t")
        await settle(noDateHost)
        try snapshot(noDateHost, to: output.appendingPathComponent("10-popover-no-date-focused.png"))
        try press(noDateWindow, 36, "\r")
        await settle(noDateHost)
        XCTAssertEqual(store.task(id: slides.id)?.isUndated, true, "No date takes away both")
        store.undo()
        XCTAssertEqual(store.task(id: slides.id)?.dueAt, AppFixtures.date(2026, 9, 25), "one undo step brings back the day")
        XCTAssertEqual(store.task(id: slides.id)?.deadlineAt, AppFixtures.date(2026, 9, 28), "and the deadline")

        // `Esc` from the grid closes the popover and chooses nothing.
        let (escHost, escWindow, _) = try await popoverFrame("11-popover-esc", on: essay)
        defer { escWindow.close() }
        let escField = try await typeIntoField(escHost, escWindow, "x")
        try XCTUnwrap(escField.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.moveDown(_:)))
        await settle(escHost)
        try press(escWindow, 53, "\u{1b}")
        await settle(escHost)
        XCTAssertNil(controller.datePopoverTaskID, "Esc from the grid closes the popover")
        XCTAssertEqual(store.task(id: essay.id)?.deadlineAt, essay.deadlineAt)
        XCTAssertNil(store.task(id: essay.id)?.dueAt)

        // The Inbox: the grant under Monday beside the dentist, and the lease in November; the
        // essay, now missed, under Today.
        controller.perform(.show(.inbox))
        let inboxText = try await frames("12-inbox")
        for text in ["MON 28", "grant application", "dentist", "NOVEMBER", "renew the lease", "due Nov 2"] {
            XCTAssertTrue(inboxText.contains(text), "\(text) is on screen: \(inboxText)")
        }
    }

    /// On a Saturday, the row menu, capture chip and date popover must name next Saturday
    /// by its date, not by today's weekday, while scheduling still lands a week out.
    func testSaturdayWeekOutPresetIsNamedByDate() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        // A real menu shows only on a screen, and takes the pointer and keyboard while open.
        try OffScreen.showOnScreen(in: self)
        let output = URL(fileURLWithPath: path).appendingPathComponent("saturday-week-out")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let database = try TaskDatabase.open(at: output.appendingPathComponent("tasks.sqlite"))
        XCTAssertTrue(try database.loadAll().isEmpty, "Use a fresh evidence directory")
        let saturday = AppFixtures.date(2026, 9, 26, 10)
        let nextSaturday = AppFixtures.date(2026, 10, 3)
        let task = AppFixtures.task("water the plants", dueAt: AppFixtures.date(2026, 9, 26))
        try database.apply([.upsert(task, .created)])
        let queue = WriteQueue(database: database)
        let clock = FixedClock(now: saturday, calendar: AppFixtures.calendar)
        let store = TaskStore(clock: clock, database: database, writeQueue: queue)
        try await store.load()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let controller = AppController(store: store)
        let weekOut = InputDateFormatting.day(nextSaturday, now: saturday, calendar: AppFixtures.calendar)
        XCTAssertFalse(weekOut.contains("Sat"), weekOut)
        XCTAssertEqual(controller.resolvedDate(for: .thisWeekend), nextSaturday)

        _ = NSApplication.shared
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        // The real row context menu, peeked at and closed without choosing anything.
        let list = output.appendingPathComponent("01-list.png")
        try snapshot(host, to: list)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(url: list).perform([request])
        let row = try XCTUnwrap(request.results?.first { $0.topCandidates(1).first?.string == task.title })
        let point = NSPoint(x: row.boundingBox.midX * host.bounds.width,
                            y: (host.isFlipped ? 1 - row.boundingBox.midY : row.boundingBox.midY) * host.bounds.height)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: host.convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let menuShot = output.appendingPathComponent("02-row-menu.png")
        let peek = MenuPeek(window: window, screenshot: menuShot)
        NotificationCenter.default.addObserver(peek, selector: #selector(MenuPeek.menuOpened(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { NotificationCenter.default.removeObserver(peek) }
        try XCTUnwrap(host.hitTest(point)).rightMouseDown(with: event)
        await settle(host)
        if let error = peek.error { throw error }
        let menuText = try recognizedText(menuShot)
        let weekendItem = menuText.split(separator: "\n").first { $0.hasPrefix("This Weekend") }
        // OCR sometimes reads a full stop after the last word of a menu item.
        let item = weekendItem.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
        XCTAssertEqual(item, "This Weekend \(weekOut)", "row menu: \(menuText)")
        XCTAssertEqual(store.task(id: task.id)?.dueAt, task.dueAt, "peeking at the menu changes nothing")

        // The capture chip.
        controller.perform(.focusCapture)
        await settle(host)
        let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }
            .first { $0.placeholderString == "Add a task…" })
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("stretch this weekend", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(host)
        XCTAssertEqual(controller.capturePreview.resolved?.date, nextSaturday)
        let chip = output.appendingPathComponent("03-capture-chip.png")
        try snapshot(host, to: chip)
        let chipText = try recognizedText(chip)
        XCTAssertTrue(chipText.contains(weekOut), "chip: \(chipText)")
        editor.selectAll(nil)
        editor.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
        controller.perform(.clearCaptureAndBrowse)
        await settle(host)

        // The date popover's presets, rendered on their own.
        controller.requestDatePopover(for: task.id)
        let popoverHost = NSHostingView(rootView: DatePopover(controller: controller)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .light))
        let popoverWindow = OffScreenWindow(contentRect: NSRect(origin: .zero, size: popoverHost.fittingSize),
                                            styleMask: [.titled], backing: .buffered, defer: false)
        popoverWindow.isReleasedWhenClosed = false
        popoverWindow.contentView = popoverHost
        popoverWindow.appearance = NSAppearance(named: .aqua)
        popoverWindow.orderFrontRegardless()
        await settle(popoverHost)
        let popover = output.appendingPathComponent("04-date-popover.png")
        try snapshot(popoverHost, to: popover)
        popoverWindow.close()
        let popoverText = try recognizedText(popover)
        XCTAssertTrue(popoverText.contains(weekOut), "popover: \(popoverText)")
        controller.dismissDatePopover()
        await settle(host)

        // Scheduling is unchanged: This Weekend still lands next Saturday, and the list's
        // date column names it the same way.
        controller.perform(.schedule(.thisWeekend), onRow: task.id)
        controller.perform(.show(.inbox))
        await settle(host)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, nextSaturday)
        try await store.flush()
        XCTAssertEqual(try database.loadAll().first { $0.id == task.id }?.dueAt, nextSaturday)
        let inboxShot = output.appendingPathComponent("05-inbox.png")
        try snapshot(host, to: inboxShot)
        let listText = try recognizedText(inboxShot)
        XCTAssertTrue(listText.contains(weekOut), "list: \(listText)")
        try await queue.shutdown()
        try """
        Now: Saturday 26 Sep 2026, 10:00.
        This Weekend resolves to \(nextSaturday) and is labelled "\(weekOut)".
        Row menu OCR:
        \(menuText)
        Capture chip OCR:
        \(chipText)
        Date popover OCR:
        \(popoverText)
        List after This Weekend OCR:
        \(listText)
        """.write(to: output.appendingPathComponent("behavior.txt"), atomically: true, encoding: .utf8)
    }

    /// A page made from a tag is called the tag as the tasks write it, never capitalised for
    /// it, in the sidebar, the page header and the capture field's placeholder: `#hw` is "hw",
    /// and `#SBP` on the newest of two tasks makes the page "SBP". The capture chip names the
    /// page as the field writes the tag, and a name given with Rename wins over both.
    func testAPageIsCalledItsTagAsTheTasksWriteIt() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("page-names-as-typed")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        func task(_ title: String, made day: Int, sortKey: Double) -> TickTask {
            var task = AppFixtures.task(title, sortKey: sortKey)
            task.createdAt = AppFixtures.date(2026, 9, day)
            return task
        }
        let (store, undo) = AppFixtures.store(tasks: [
            task("stats pset #hw", made: 18, sortKey: 1000),
            task("budget sheet #sbp", made: 19, sortKey: 2000),
            task("funding call #SBP", made: 20, sortKey: 3000),
            task("visa forms #Japan-Trip", made: 20, sortKey: 4000),
        ])
        _ = undo
        let controller = AppController(store: store)
        controller.perform(.show(.page("sbp")))
        _ = NSApplication.shared
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller, sidebar: true))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: width, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func frames(_ name: String) async throws -> String {
            let light = output.appendingPathComponent("\(name)-light.png")
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true, sidebar: true)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller, sidebar: true)
            await settle(host)
            return try recognizedText(light)
        }
        // Each line OCR reads, without the colour dot or icon it reads in front of a name.
        func lines(_ text: String) -> Set<String> {
            Set(text.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) })
        }
        var report: [String] = []

        XCTAssertEqual(store.sidebarPages().map(\.displayName), ["hw", "Japan Trip", "SBP"])
        let page = try await frames("01-page-sbp")
        report.append("01-page-sbp: sidebar \(store.sidebarPages().map(\.displayName))\nOCR:\n\(page)")
        for text in ["hw", "Japan Trip", "SBP", "Add to SBP", "budget sheet", "funding call"] {
            XCTAssertTrue(lines(page).contains(text), "\(text) is on screen: \(page)")
        }
        for text in ["Hw", "Sbp"] {
            XCTAssertFalse(lines(page).contains(text), "never capitalised for it: \(text) is not on screen: \(page)")
        }

        // Typed into the Inbox with the tag written a new way, the chip names the page that
        // way, since the new task will be the newest to write it.
        controller.perform(.show(.inbox))
        await settle(host)
        controller.perform(.focusCapture)
        await settle(host)
        let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }
            .first { $0.placeholderString == "Add a task…" })
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("pitch deck #Sbp", replacementRange: NSRange(location: NSNotFound, length: 0))
        await settle(host)
        let chip = controller.captureChipText(for: controller.capturePreview)
        XCTAssertEqual(chip, "Sbp")
        let typing = try await frames("02-inbox-typing-Sbp")
        report.append("02-inbox-typing-Sbp: chip \(chip)\nOCR:\n\(typing)")
        XCTAssertTrue(lines(typing).contains("SBP"), "the page keeps its name until the task is added: \(typing)")
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        controller.perform(.clearCaptureAndBrowse)
        await settle(host)
        let added = try await frames("03-inbox-after-adding")
        report.append("03-inbox-after-adding: sidebar \(store.sidebarPages().map(\.displayName))\nOCR:\n\(added)")
        XCTAssertEqual(store.pageName("sbp"), "Sbp", "the newest task's way wins")
        XCTAssertTrue(lines(added).contains("Sbp"), "written a new way, the page is renamed: \(added)")

        // A name of its own wins over how any task writes the tag.
        store.renamePage("hw", to: "Homework")
        controller.perform(.show(.page("hw")))
        await settle(host)
        let renamed = try await frames("04-page-renamed")
        report.append("04-page-renamed: sidebar \(store.sidebarPages().map(\.displayName))\nOCR:\n\(renamed)")
        XCTAssertTrue(renamed.contains("Homework"), renamed)
        XCTAssertTrue(renamed.contains("Add to Homework"), renamed)
        XCTAssertFalse(lines(renamed).contains("hw"), "the tag's spelling gives way to the page's name: \(renamed)")
        try report.joined(separator: "\n\n").write(to: output.appendingPathComponent("behavior.txt"), atomically: true, encoding: .utf8)
    }

    /// The capture chip at the 420 pt minimum window inside a page with a long name and
    /// with a long title typed: the chip stops at its share of the line, the page name ends
    /// in `…` while the deadline stays whole, and the field keeps the larger part to type
    /// in; then the same name alone in Today, light and dark.
    func testTheCaptureChipWithALongPageNameAtTheMinimumWidth() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("capture-chip-long-name")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let name = "Introduction to Organic Chemistry Lab"
        let (store, undo) = AppFixtures.store(tasks: [AppFixtures.task("pre-lab quiz #chem")])
        _ = undo
        store.renamePage("chem", to: name)
        let controller = AppController(store: store)
        controller.perform(.show(.page("chem")))
        _ = NSApplication.shared
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: Theme.windowMinWidth, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        var report: [String] = []
        func frames(_ frame: String, typing text: String, placeholder: String, expect: [String]) async throws {
            controller.perform(.focusCapture)
            await settle(host)
            let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }
                .first { $0.placeholderString == placeholder })
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(controller.captureText, text)
            await settle(host)
            // The field keeps the larger part of the line, whatever the chip says.
            let line = Theme.windowMinWidth - 2 * Theme.capturePaddingX - 16
            XCTAssertGreaterThan(field.frame.width, line / 2, "\(frame): the field keeps room to type")
            let light = output.appendingPathComponent("\(frame)-light.png")
            try snapshot(host, to: light)
            window.appearance = NSAppearance(named: .darkAqua)
            host.rootView = EvidenceSurface(controller: controller, dark: true)
            await settle(host)
            try snapshot(host, to: output.appendingPathComponent("\(frame)-dark.png"))
            window.appearance = NSAppearance(named: .aqua)
            host.rootView = EvidenceSurface(controller: controller)
            await settle(host)
            let seen = try recognizedText(light)
            for word in expect { XCTAssertTrue(seen.contains(word), "\(frame): \(word) is on screen: \(seen)") }
            // A long line scrolled out of the field is clipped at its leading edge.
            XCTAssertTrue(field.clipsToBounds, frame)
            report.append("\(frame): field \(field.convert(field.bounds, to: host)) in a \(Int(line)) pt line; chip \(controller.captureChipText(for: controller.capturePreview))\nOCR:\n\(seen)")
            try XCTUnwrap(field.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            controller.perform(.clearCaptureAndBrowse)
            await settle(host)
        }

        try await frames("01-page-deadline", typing: "write up the titration results and the error analysis by friday 3pm",
                         placeholder: "Add to \(name)…", expect: ["due Fri", "3:00"])
        try await frames("02-page-undated", typing: "bring goggles and the lab notebook to every session",
                         placeholder: "Add to \(name)…", expect: ["Introduction"])
        controller.perform(.show(.inbox))
        await settle(host)
        try await frames("03-inbox-tag", typing: "read the safety sheet for the first lab #chem",
                         placeholder: "Add a task…", expect: ["Introduction"])
        // Typed into Today it lands on today, and the chip says so, as a day it names would.
        controller.perform(.show(.today))
        await settle(host)
        try await frames("04-today-tag", typing: "read the safety sheet for the first lab #chem",
                         placeholder: "What needs doing?", expect: ["Today"])
        XCTAssertEqual(store.tasks.count, 1, "nothing was added")
        try report.joined(separator: "\n\n").write(to: output.appendingPathComponent("behavior.txt"), atomically: true, encoding: .utf8)
    }

    /// A date picked from the capture chip: a real click on the chip opens the date popover
    /// over the window, real arrow presses (with the numeric-pad and function flags every
    /// arrow carries) walk its grid, and `Return` picks the day. The text stays as typed,
    /// the chip says the picked day, and `Return` in the bar adds the task on it, the typed
    /// date words still out of the title. `Option-Return` keeps the words and the pick, and
    /// No date picked in Today lands undated. Light and dark.
    func testTheCaptureChipPicksADateForTheDraft() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("capture-chip-date-pick")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        // The chip is found as VoiceOver finds it, so its frame is where it is drawn.
        NSApplication.shared.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        addTeardownBlock { @MainActor in
            NSApplication.shared.setValue(false, forKey: "accessibilityEnhancedUserInterface")
        }
        let (store, undo) = AppFixtures.store(tasks: [AppFixtures.task("pay rent", dueAt: AppFixtures.date(2026, 9, 22))])
        _ = undo
        let controller = AppController(store: store)
        controller.perform(.show(.inbox))
        let host = NSHostingView(rootView: EvidenceSurface(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: Theme.windowMinWidth, height: Theme.windowMinHeight),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        var report: [String] = []
        func show(dark: Bool) async {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.rootView = EvidenceSurface(controller: controller, dark: dark)
            await settle(host)
        }
        func captureField() throws -> NSTextField {
            try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }
                .first { ["What needs doing?", "Add a task…"].contains($0.placeholderString) })
        }
        func type(_ text: String) async throws {
            controller.perform(.focusCapture)
            await settle(host)
            let field = try captureField()
            // Typed on in the field that already has the keyboard, as a person goes on typing.
            if field.currentEditor() == nil { XCTAssertTrue(window.makeFirstResponder(field)) }
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            await settle(host)
        }
        /// Light, and dark as well unless `dark` is false: each swap of the root view under
        /// a field still editing rebuilds it, which AppKit takes only so many times before
        /// its field editor's teardown recurses without end, something only a test does.
        func frames(_ name: String, dark: Bool = true) async throws -> String {
            if dark {
                await show(dark: true)
                try snapshot(host, to: output.appendingPathComponent("\(name)-dark.png"))
                await show(dark: false)
            }
            let light = output.appendingPathComponent("\(name)-light.png")
            try snapshot(host, to: light)
            return try recognizedText(light)
        }
        func clickTheChip() async throws {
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
            await settle(host)
        }
        func popoverWindow() async throws -> NSWindow {
            for _ in 0..<40 {
                await settle(host)
                for candidate in NSApp.windows where candidate.isVisible && candidate.parent === window {
                    let fields = descendants(candidate.contentView ?? NSView()).compactMap { $0 as? NSTextField }
                    if fields.contains(where: { $0.placeholderString == "or type a date" }) { return candidate }
                }
                try await _Concurrency.Task.sleep(for: .milliseconds(25))
            }
            XCTFail("the chip's date popover never opened")
            throw CancellationError()
        }
        func bases() async throws -> (dark: NSBitmapImageRep, light: NSBitmapImageRep) {
            func one(_ dark: Bool) async throws -> NSBitmapImageRep {
                await show(dark: dark)
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                return rep
            }
            let dark = try await one(true)
            let light = try await one(false)
            return (dark, light)
        }
        /// The window as it was with the popover laid over it where it opened, as on screen.
        func popoverFrame(_ name: String, base: NSBitmapImageRep) async throws -> String {
            try await _Concurrency.Task.sleep(for: .milliseconds(300))
            await settle(host)
            let popover = try await popoverWindow()
            let file = output.appendingPathComponent("\(name).png")
            // The popover opens below the chip, at the window's trailing edge, and runs past
            // it, as it does on screen: a canvas around both, each drawn as AppKit draws it.
            let frame = try XCTUnwrap(popover.contentView?.superview ?? popover.contentView)
            let piece = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: piece)
            let hostFrame = window.convertToScreen(host.convert(host.bounds, to: nil))
            let union = hostFrame.union(popover.frame)
            let scale = CGFloat(base.pixelsWide) / host.bounds.width
            let canvas = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(union.width * scale),
                pixelsHigh: Int(union.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            canvas.size = union.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
            NSColor(white: 0.5, alpha: 1).setFill()
            NSRect(origin: .zero, size: union.size).fill()
            base.draw(in: hostFrame.offsetBy(dx: -union.minX, dy: -union.minY))
            piece.draw(in: popover.frame.offsetBy(dx: -union.minX, dy: -union.minY))
            NSGraphicsContext.restoreGraphicsState()
            try XCTUnwrap(canvas.representation(using: .png, properties: [:])).write(to: file)
            return try recognizedText(file)
        }
        func press(_ window: NSWindow, _ code: UInt16, _ characters: String) async throws {
            let flags: NSEvent.ModifierFlags = (123...126).contains(code) ? [.numericPad, .function] : []
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            window.sendEvent(event)
            await settle(host)
        }
        let down = String(UnicodeScalar(NSDownArrowFunctionKey).map(Character.init) ?? " ")
        let right = String(UnicodeScalar(NSRightArrowFunctionKey).map(Character.init) ?? " ")

        // 1. Typed with a date word: the chip names Friday.
        try await type("call mom friday")
        let typed = try await frames("01-typed-chip-friday")
        XCTAssertTrue(typed.contains("Fri"), "the chip names the typed day: \(typed)")
        report.append("01 chip: \(controller.captureChipText(for: controller.capturePreview))")

        // 2. A real click on the chip opens the date popover over the window.
        let base = try await bases()
        try await clickTheChip()
        XCTAssertTrue(controller.isCaptureDatePopoverOpen, "a click on the chip opens its popover")
        XCTAssertEqual(controller.datePopoverDay?.date, AppFixtures.date(2026, 9, 25), "the grid opens on the typed Friday")
        let open = try await popoverFrame("02-chip-popover-open-light", base: base.light)
        for word in ["Today", "Tomorrow", "No date"] {
            XCTAssertTrue(open.contains(word), "\(word) is in the popover: \(open)")
        }
        report.append("02 popover OCR:\n\(open)")

        // 3. Real arrows walk the grid, open on Friday: Down a week, Right a day.
        var popover = try await popoverWindow()
        try await press(popover, 125, down)
        try await press(popover, 124, right)
        let walked = try await popoverFrame("03-chip-popover-arrows-on-oct-3-light", base: base.light)
        report.append("03 after Down, Right OCR:\n\(walked)")
        popover = try await popoverWindow()
        try await press(popover, 36, "\r")
        try await _Concurrency.Task.sleep(for: .milliseconds(400))
        await settle(host)
        let saturday = AppFixtures.date(2026, 10, 3)
        XCTAssertEqual(controller.capturePick, .day(ResolvedDate(date: saturday, hasTime: false)),
                       "Down, Right, Return: Saturday 3 October")
        XCTAssertFalse(controller.isCaptureDatePopoverOpen)
        XCTAssertEqual(try captureField().stringValue, "call mom friday", "the text stays as typed")
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "the bar has the keyboard back")
        XCTAssertTrue(editor.delegate as? NSTextField === (try captureField()))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: "call mom friday".count, length: 0), "the caret at the end")

        // 4. The chip says the picked day, the text as typed.
        let pickedText = try await frames("04-picked-chip-oct-3", dark: false)
        report.append("04 chip: \(controller.captureChipText(for: controller.capturePreview))\nOCR:\n\(pickedText)")
        XCTAssertTrue(pickedText.contains("call mom friday"), pickedText)

        // 5. Return adds it on the picked day; the typed date word still comes out of the title.
        try XCTUnwrap(try captureField().currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle(host)
        let added = try XCTUnwrap(store.tasks.first { $0.title == "call mom" })
        XCTAssertEqual(added.dueAt, saturday)
        XCTAssertNil(controller.capturePick, "the next draft starts with no pick")
        _ = try await frames("05-added-on-oct-3", dark: false)
        report.append("05 added: \(added.title) due \(String(describing: added.dueAt))")

        // 6. Option-Return keeps the words and the pick: the grid opens on tomorrow, Down a week.
        try await type("read ch 5 tomorrow")
        try await clickTheChip()
        popover = try await popoverWindow()
        try await press(popover, 125, down)
        try await press(popover, 36, "\r")
        await settle(host)
        XCTAssertEqual(controller.capturePick, .day(ResolvedDate(date: AppFixtures.date(2026, 9, 30), hasTime: false)))
        try XCTUnwrap(try captureField().currentEditor() as? NSTextView)
            .doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
        await settle(host)
        let verbatim = try XCTUnwrap(store.tasks.first { $0.title == "read ch 5 tomorrow" }, "the words kept verbatim")
        XCTAssertEqual(verbatim.dueAt, AppFixtures.date(2026, 9, 30), "and the pick still holds")
        report.append("06 verbatim: \(verbatim.title) due \(String(describing: verbatim.dueAt))")

        // 7. No date picked in Today lands undated.
        controller.perform(.show(.today))
        await settle(host)
        try await type("water the plants")
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "Today")
        let todayBase = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: todayBase)
        try await clickTheChip()
        let todayOpen = try await popoverFrame("07-today-chip-popover-light", base: todayBase)
        report.append("07 Today popover OCR:\n\(todayOpen)")
        controller.clearPopoverDates()
        await settle(host)
        XCTAssertEqual(controller.capturePick, .noDate)
        let noDate = try await frames("08-today-picked-no-date", dark: false)
        // Undated in Today lands in the Inbox, and the chip says so.
        XCTAssertTrue(noDate.contains("Inbox"), "the chip says Inbox: \(noDate)")
        try XCTUnwrap(try captureField().currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle(host)
        let plants = try XCTUnwrap(store.tasks.first { $0.title == "water the plants" })
        XCTAssertNil(plants.dueAt, "No date picked in Today is undated")
        _ = try await frames("09-today-added-undated", dark: false)
        report.append("08 Today + No date: \(plants.title) due \(String(describing: plants.dueAt))")

        // 10. The chip's popover in dark, on a draft with a deadline typed.
        try await type("essay by friday")
        await show(dark: true)
        let darkBase = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: darkBase)
        try await clickTheChip()
        XCTAssertEqual(controller.datePopoverDeadline?.date, AppFixtures.date(2026, 9, 25), "the draft's deadline")
        let darkOpen = try await popoverFrame("10-chip-popover-deadline-dark", base: darkBase)
        report.append("10 dark popover on 'essay by friday' OCR:\n\(darkOpen)")
        XCTAssertTrue(darkOpen.contains("Due Fri") || darkOpen.contains("due Fri"), "the sentence names the deadline: \(darkOpen)")
        controller.dismissDatePopover()
        try report.joined(separator: "\n\n").write(to: output.appendingPathComponent("behavior.txt"), atomically: true, encoding: .utf8)
    }

    /// The card's scroll view. The list's own scroll view spans the window, so it is the
    /// one no wider than the card.
    private func sheetScrollView(in host: NSView) -> NSScrollView? {
        descendants(host)
            .compactMap { $0 as? NSScrollView }
            .first { $0.frame.width <= Theme.shortcutSheetMaxWidth }
    }

    private func scroll(_ scrollView: NSScrollView, toBottom: Bool) {
        let documentHeight = scrollView.documentView?.frame.height ?? 0
        let visibleHeight = scrollView.contentView.bounds.height
        let y = toBottom ? max(documentHeight - visibleHeight, 0) : 0
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func assertEveryShortcutIsShown(in images: [URL], file: StaticString = #filePath, line: UInt = #line) throws {
        let text = try images.map { try recognizedText($0) }.joined(separator: "\n")
        for entry in ShortcutGuide.entries {
            XCTAssertTrue(text.contains(entry.description), "\(entry.description) must render untruncated", file: file, line: line)
        }
        for group in ShortcutGroup.allCases {
            XCTAssertTrue(text.contains(group.title.uppercased()), "\(group.title) heading must render", file: file, line: line)
        }
    }

    /// Done means check 8: two windows rendering the production window contents over two
    /// syncing environments stay in step. A task typed into window A's capture field
    /// appears in window B once the folder change A's publish causes reaches B, and a tick
    /// in B shows in A. Light and dark screenshots of both.
    func testTwoWindowsStayInStep() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let root = output.appendingPathComponent("Tick Sync", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "Use a fresh evidence directory")

        func syncingMac(_ name: String) async throws -> (environment: AppEnvironment, scheduler: SyncAppWiringTests.ManualScheduler, watcher: SyncAppWiringTests.ManualWatcher) {
            let scheduler = SyncAppWiringTests.ManualScheduler()
            let watcher = SyncAppWiringTests.ManualWatcher()
            let databaseURL = output.appendingPathComponent("\(name)/tasks.sqlite")
            try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let configuration = try XCTUnwrap(AppSyncConfiguration.make(
                root: root, databaseURL: databaseURL, hardware: "evidence-\(name)", name: name, today: AppFixtures.now,
                makeWatcher: { _ in watcher }, scheduler: scheduler, quitTimer: SyncAppWiringTests.ManualScheduler()))
            let environment = AppEnvironment(openDatabase: { try TaskDatabase.open(at: databaseURL) }, session: nil, sync: configuration)
            environment.store.clock = AppFixtures.clock
            environment.store.lastSeenAt = AppFixtures.now
            environment.undoManager.groupsByEvent = false
            await environment.load()
            await environment.syncStarted()
            XCTAssertNotNil(environment.syncRunner, "\(name) syncs")
            await environment.syncRunner?.idle()
            return (environment, scheduler, watcher)
        }
        let a = try await syncingMac("mac-a")
        let b = try await syncingMac("mac-b")

        _ = NSApplication.shared
        func window(for controller: AppController, x: CGFloat) -> (NSWindow, NSHostingView<WindowContents>) {
            let host = NSHostingView(rootView: WindowContents(controller: controller))
            let window = OffScreenWindow(contentRect: NSRect(x: x, y: 0, width: 420, height: 640),
                                         styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.appearance = NSAppearance(named: .aqua)
            window.orderFrontRegardless()
            return (window, host)
        }
        let (windowA, hostA) = window(for: a.environment.controller, x: 0)
        let (windowB, hostB) = window(for: b.environment.controller, x: 440)
        defer {
            windowA.close()
            windowB.close()
        }
        await settle(hostA)
        await settle(hostB)

        // Window A: type into the real capture field and press Return.
        a.environment.controller.perform(.focusCapture)
        await settle(hostA)
        XCTAssertEqual(a.environment.store.destination, .inbox, "Tick opens on the Inbox")
        let field = try XCTUnwrap(descendants(hostA).compactMap { $0 as? NSTextField }
            .first { $0.placeholderString == "Add a task…" })
        XCTAssertTrue(windowA.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        // It names today, so it lands under the Inbox's Today, on screen in both windows.
        editor.insertText("buy oat milk today #errands", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await settle(hostA)
        let added = try XCTUnwrap(a.environment.store.tasks.first { $0.title == "buy oat milk #errands" })

        // What the system would do: A's publish delay runs out, and the folder change it
        // causes reaches B's watcher.
        a.scheduler.runPending()
        await a.environment.syncRunner?.idle()
        b.watcher.fire()
        await b.environment.syncRunner?.idle()
        await settle(hostB)
        // The production list animates rows in: let it finish before the screenshots.
        try await waitForFrames(hostA)
        try await waitForFrames(hostB)
        XCTAssertEqual(b.environment.store.task(id: added.id)?.title, "buy oat milk #errands")
        try snapshot(hostA, to: output.appendingPathComponent("01-a-captured-light.png"))
        try snapshot(hostB, to: output.appendingPathComponent("02-b-received-light.png"))
        try await screenshot(windowA, to: output.appendingPathComponent("01-a-captured-light-screen.png"))
        try await screenshot(windowB, to: output.appendingPathComponent("02-b-received-light-screen.png"))
        let received = try recognizedText(output.appendingPathComponent("02-b-received-light.png"))
        XCTAssertTrue(received.contains("buy oat milk"), "window B shows the task typed in window A: \(received)")

        // Window B: tick it off with the keyboard.
        b.environment.store.selectedTaskID = added.id
        b.environment.store.focus = .browsing
        XCTAssertTrue(b.environment.controller.handle(KeyChord(.space)))
        b.scheduler.runPending()
        await b.environment.syncRunner?.idle()
        a.watcher.fire()
        await a.environment.syncRunner?.idle()
        await settle(hostA)
        try await waitForFrames(hostA)
        try await waitForFrames(hostB)
        XCTAssertNotNil(a.environment.store.task(id: added.id)?.completedAt, "window A shows B's tick")
        try snapshot(hostA, to: output.appendingPathComponent("03-a-ticked-light.png"))
        try snapshot(hostB, to: output.appendingPathComponent("04-b-ticked-light.png"))
        try await screenshot(windowA, to: output.appendingPathComponent("03-a-ticked-light-screen.png"))
        try await screenshot(windowB, to: output.appendingPathComponent("04-b-ticked-light-screen.png"))

        for (window, host) in [(windowA, hostA), (windowB, hostB)] {
            window.appearance = NSAppearance(named: .darkAqua)
            await settle(host)
            try await waitForFrames(host)
        }
        try snapshot(hostA, to: output.appendingPathComponent("05-a-ticked-dark.png"))
        try snapshot(hostB, to: output.appendingPathComponent("06-b-ticked-dark.png"))
        try await screenshot(windowA, to: output.appendingPathComponent("05-a-ticked-dark-screen.png"))
        try await screenshot(windowB, to: output.appendingPathComponent("06-b-ticked-dark-screen.png"))
        let darkA = try recognizedText(output.appendingPathComponent("05-a-ticked-dark.png"))
        XCTAssertFalse(darkA.contains("buy oat milk"), "the row B ticked off has left A's list too: \(darkA)")
    }

    /// Done means check 9's screenshots: each sync message in the production footer, in
    /// light and dark, under a list with a task in it, for a pixel review.
    func testSyncStatusLines() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("sync-status", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let environment = AppEnvironment(openDatabase: { try TaskDatabase.inMemory() }, session: nil)
        environment.store.clock = AppFixtures.clock
        environment.store.lastSeenAt = AppFixtures.now
        await environment.load()
        environment.store.add(title: "renew passport #errands", dueAt: AppFixtures.now)
        let controller = environment.controller

        _ = NSApplication.shared
        let host = NSHostingView(rootView: WindowContents(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }

        let build = AppBuild(build: 140, version: "0.1.0", format: 1, sha256: String(repeating: "0", count: 64),
                             minimumSystem: "14.0", architectures: ["arm64", "x86_64"])
        let air = SyncDeviceID(rawValue: "air")
        let lines: [(name: String, problem: SyncProblem?, update: UpdateLine?)] = [
            ("1-icloud-off", .iCloudDriveOff, nil),
            ("2-cannot-write", .cannotWrite, nil),
            ("3-storage-full", .storageFull, nil),
            ("4-update-other-mac", .updateTick(on: "Joseph's MacBook Air"), nil),
            ("5-update-this-mac", .updateThisMac, nil),
            ("6-silent", .silent(name: "Joseph's MacBook Air", days: 8), nil),
            ("7-update-ready", .updateThisMac, .ready(build, from: air)),
            ("8-updating", nil, .installing),
            ("9-update-failed", nil, .failed(build, from: air)),
        ]
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: appearance)
            for (name, problem, update) in lines {
                controller.syncProblem = problem
                controller.updateLine = update
                await settle(host)
                try await waitForFrames(host)
                let file = output.appendingPathComponent("\(name)-\(suffix).png")
                try await screenshot(window, to: file)
                let text = try recognizedText(file)
                let message = update?.message ?? problem?.message ?? ""
                // OCR reads an ellipsis as three dots and drops apostrophes and line breaks,
                // so only the first letters and digits are compared, ignoring case.
                func letters(_ string: some StringProtocol) -> String {
                    String(string.lowercased().filter { $0.isLetter || $0.isNumber })
                }
                XCTAssertTrue(letters(text).contains(letters(message).prefix(12)), "the footer says \(message): \(text)")
            }
        }
    }

    /// The study timer's menu bar item idle, running, over an hour and running a timer, and
    /// its menu in each state, idle with the card's remembered setup first and
    /// with the classes Start offers, light and dark, for Tick and for the preview.
    ///
    /// The menu bar itself follows the system's appearance and wallpaper, so the item's
    /// label is drawn by the production code (``MenuBarLabel/apply(to:flavor:)``) on a
    /// stand-in button over a strip the menu bar's height, in its light and dark colours,
    /// beside a clock in the menu bar's font for scale. The menus are the real `NSMenu`s
    /// the item opens, popped up and captured from the window server. One more frame
    /// captures a real status item in the real menu bar, in whatever appearance it has.
    func testTheMenuBarTimer() async throws {
        guard let path = ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_DIR"] else {
            throw XCTSkip("Set TICK_UI_EVIDENCE_DIR to collect native UI evidence")
        }
        // The menu bar and its real menus show only on a screen, and a menu takes the pointer
        // and keyboard while open.
        try OffScreen.showOnScreen(in: self)
        let output = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("menu-bar-timer", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared

        let store = TaskStore(clock: AppFixtures.clock)
        store.lastSeenAt = AppFixtures.now
        for (tag, title) in [("history", "World History"), ("math", nil), ("chem", "Chemistry"), ("japan-trip", nil), ("art", nil),
                           ("maths-history", "Introduction to the History of Mathematics and Its Many Applications in Science")] {
            XCTAssertNotNil(store.createPage(tag: tag, title: title))
        }
        // Earlier study, so Start has recent classes: Chemistry, then Math, then History.
        for (tag, daysAgo) in [("history", 3), ("math", 2), ("chem", 1)] {
            let start = AppFixtures.now.addingTimeInterval(-Double(daysAgo) * 86_400)
            store.upsertSession(StudySession(pageTag: tag, startedAt: start, endedAt: start + 3_600,
                                             createdAt: start, updatedAt: start, timedHere: true))
        }
        let controller = AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: TickScheduler(), activity: RecordingActivity(), notifications: NotificationCenter()))
        func advance(_ interval: TimeInterval) {
            store.clock = FixedClock(now: store.now.addingTimeInterval(interval), calendar: AppFixtures.calendar)
        }

        // The menu bar's height on this screen, 37 pt beside a notch, where the status bar
        // reports its classic 22.
        let thickness = max(NSStatusBar.system.thickness, NSScreen.main.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 0)
        let strip = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: thickness))
        strip.wantsLayer = true
        /// The light and dark menu bar over a plain wallpaper.
        func stripColor(dark: Bool) -> CGColor {
            (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.93, alpha: 1)).cgColor
        }
        /// A stand-in for a status item's button. The menu bar draws a template image in its
        /// text colour; a button in a window that is never key would draw it dimmed.
        func standIn() -> NSButton {
            let button = NSButton(title: "", target: nil, action: nil)
            button.isBordered = false
            button.contentTintColor = .labelColor
            strip.addSubview(button)
            return button
        }
        // Tick's item, and the preview's beside it, as the two sit in one menu bar.
        let button = standIn()
        let previewButton = standIn()
        let clockText = NSTextField(labelWithString: "Tue 22 Sep  10:00")
        clockText.font = NSFont.menuBarFont(ofSize: 0)
        clockText.textColor = .labelColor
        strip.addSubview(clockText)
        let window = OffScreenWindow(contentRect: strip.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = strip
        window.setFrameOrigin(NSPoint(x: 200, y: 400))
        window.orderFrontRegardless()
        defer { window.close() }

        let preview = MenuBarTimer(controller: controller, flavor: .preview, button: previewButton)
        let timer = MenuBarTimer(controller: controller, flavor: .standard, button: button)
        timer.start()
        preview.start()

        /// The strip in `dark` or light, the label as the timer has it now.
        func label(_ name: String, expect text: String?) async throws {
            for dark in [false, true] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                strip.layer?.backgroundColor = stripColor(dark: dark)
                timer.tick()
                button.sizeToFit()
                button.setFrameOrigin(NSPoint(x: 16, y: ((thickness - button.frame.height) / 2).rounded()))
                previewButton.sizeToFit()
                previewButton.setFrameOrigin(NSPoint(x: button.frame.maxX + 14,
                                                     y: ((thickness - previewButton.frame.height) / 2).rounded()))
                clockText.sizeToFit()
                clockText.setFrameOrigin(NSPoint(x: strip.bounds.width - clockText.frame.width - 16,
                                                 y: ((thickness - clockText.frame.height) / 2).rounded()))
                await settle(strip)
                try await waitForFrames(strip)
                let file = output.appendingPathComponent("item-\(name)-\(dark ? "dark" : "light").png")
                try ContextMenuEvidenceDriver.snapshot(window, to: file)
                if let text {
                    let read = try recognizedText(file)
                    XCTAssertTrue(read.contains(text), "\(name): \(read)")
                }
            }
        }

        /// The menu `owner` opens, or one of its submenus, popped up below the item.
        func menu(_ name: String, of owner: MenuBarTimer, submenu: String? = nil, expect words: [String]) async throws {
            for dark in [false, true] {
                owner.rebuildMenu()
                var shown = owner.menu
                if let submenu {
                    // The submenu's own items, moved into a menu of their own, since a menu
                    // that is another's submenu does not pop up by itself.
                    let inner = try XCTUnwrap(owner.menu.item(withTitle: submenu)?.submenu)
                    shown = NSMenu(title: submenu)
                    shown.autoenablesItems = false
                    for item in inner.items {
                        inner.removeItem(item)
                        shown.addItem(item)
                    }
                }
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                strip.layer?.backgroundColor = stripColor(dark: dark)
                shown.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                await settle(strip)
                let file = output.appendingPathComponent("menu-\(name)-\(dark ? "dark" : "light").png")
                let peek = MenuPeek(window: window, screenshot: file)
                NotificationCenter.default.addObserver(peek, selector: #selector(MenuPeek.menuOpened(_:)),
                                                       name: NSMenu.didBeginTrackingNotification, object: nil)
                // Should the capture never run, the menu still closes, so the run never hangs.
                let watchdog = Timer(timeInterval: 5, target: shown, selector: #selector(NSMenu.cancelTracking),
                                     userInfo: nil, repeats: false)
                RunLoop.main.add(watchdog, forMode: .eventTracking)
                // Just below the strip, where a status item's menu opens.
                shown.popUp(positioning: nil, at: NSPoint(x: button.frame.minX, y: -6), in: strip)
                watchdog.invalidate()
                NotificationCenter.default.removeObserver(peek)
                if let error = peek.error { throw error }
                let read = try recognizedText(file)
                for word in words {
                    XCTAssertTrue(read.contains(word), "\(name) shows \(word): \(read)")
                }
            }
        }

        // The quick start card was last set to Chemistry, a 45 minute timer.
        let chemistryTimer = StudySetup(pageTag: "chem", mode: .timer, length: 45 * 60)
        store.studySetup = chemistryTimer
        try await label("1-idle", expect: nil)
        XCTAssertEqual(button.title, "")
        try await menu("1-idle", of: timer, expect: ["Start Chemistry", "45 min", "Start", "Open Study"])
        try await menu("2-start", of: timer, submenu: "Start",
                       expect: ["Chemistry", "math", "World History", "art", "Introduction", "Science", "japan trip", "No class"])

        store.startTimer(page: "history")
        advance(42)
        try await label("2-running", expect: "0:42")
        try await menu("3-running", of: timer, expect: ["World History", "Stopwatch", "Stop", "Open Study"])
        advance(3_600 + 5 * 60)
        try await label("3-running-over-an-hour", expect: "1:05:42")
        try await menu("4-preview-running", of: preview, expect: ["Tick Preview", "World History", "Stop"])

        // The card's timer, started from the menu: the clock counts down the time left.
        store.stopTimer()
        store.studySetup = chemistryTimer
        timer.perform(.startSetup)
        advance(17 * 60 + 21)
        try await label("5-running-timer", expect: "27:39")
        try await menu("5-running-timer", of: timer, expect: ["Chemistry", "Stop", "Open Study"])
        store.stopTimer()

        // A real status item in the real menu bar, as it shows on this Mac now.
        store.startTimer(page: "history")
        advance(42)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let real = try XCTUnwrap(item.button)
        MenuBarLabel.of(store).apply(to: real, flavor: .standard)
        await settle(real)
        try await waitForFrames(real)
        if let itemWindow = real.window {
            let file = output.appendingPathComponent("item-real-menu-bar-running.png")
            try ContextMenuEvidenceDriver.snapshot(itemWindow, to: file)
            XCTAssertTrue(try recognizedText(file).contains("0:42"), "the real item shows the time")
        }
        withExtendedLifetime(preview) {}
    }

    /// Let the native renderer present 30 frames, so an animation that started has ended
    /// before a screenshot.
    private func waitForFrames(_ view: NSView) async throws {
        let frames = DisplayFrames()
        let presented = expectation(description: "Native renderer presents 30 frames")
        frames.done = { presented.fulfill() }
        let link = try OffScreen.displayLink(target: frames, selector: #selector(DisplayFrames.tick(_:)))
        link.add(to: .main, forMode: .common)
        await fulfillment(of: [presented], timeout: 5)
        link.invalidate()
        await settle(view)
    }

    private func settle(_ view: NSView) async {
        for _ in 0..<8 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
        }
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    /// Where `text` sits in a screenshot, in Vision's normalised bottom-up coordinates:
    /// the box of those characters alone, even when Vision reads them as part of a longer
    /// line such as a title and its tag. The topmost match inside the top `band` wins.
    private func textBox(_ text: String, in url: URL, inTopFraction band: CGFloat = 1) throws -> CGRect? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(url: url).perform([request])
        let boxes = (request.results ?? []).compactMap { observation -> CGRect? in
            guard let candidate = observation.topCandidates(1).first,
                  let range = candidate.string.range(of: text),
                  let box = try? candidate.boundingBox(for: range)?.boundingBox,
                  box.midY > 1 - band else { return nil }
            return box
        }
        return boxes.max { $0.midY < $1.midY }
    }

    /// A real click on the first place `text` shows in `host`, found by OCR on a host-only
    /// snapshot so its coordinates match the host's bounds, then a wait for any collapse
    /// animation before the window is captured.
    private func clickText(_ text: String, in host: NSView, window: NSWindow, scratch: URL) async throws {
        let shot = scratch.appendingPathComponent("click-target.png")
        try snapshot(host, to: shot)
        defer { try? FileManager.default.removeItem(at: shot) }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(url: shot).perform([request])
        // OCR may merge a header's words into one line, so box just the matched word.
        let candidates = (request.results ?? []).compactMap { $0.topCandidates(1).first }
        let match = try XCTUnwrap(candidates.lazy.compactMap { candidate in
            candidate.string.range(of: text, options: .caseInsensitive).map { (candidate, $0) }
        }.first, "\(text) must be visible to click; saw \(candidates.map(\.string))")
        let box = try XCTUnwrap(try match.0.boundingBox(for: match.1)).boundingBox
        let point = NSPoint(x: box.midX * host.bounds.width,
                            y: (host.isFlipped ? 1 - box.midY : box.midY) * host.bounds.height)
        let location = host.convert(point, to: nil)
        let hit = try XCTUnwrap(host.hitTest(point))
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        hit.mouseDown(with: try event(.leftMouseDown))
        hit.mouseUp(with: try event(.leftMouseUp))
        try await _Concurrency.Task.sleep(for: .milliseconds(600))
        await settle(host)
    }

    private func recognizedText(_ url: URL) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        let size = NSImage(contentsOf: url)?.size ?? .zero
        guard size.width > 0, size.height > 0 else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "\(url.lastPathComponent) holds no image"])
        }
        try VNImageRequestHandler(url: url).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private func snapshot(_ view: NSView, to url: URL) throws {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: url)
    }
}

/// Runs a ScreenCaptureKit call, giving up after a few seconds.
///
/// ScreenCaptureKit never answers while the display is asleep or the screen is locked,
/// and it does not honour cancellation, so the call is raced against a timer rather than
/// awaited: an unattended run would otherwise hang forever. Running out of time skips the
/// test with the reason, the same way a missing `TICK_UI_EVIDENCE_DIR` does, because
/// window frames cannot be recorded without a live display.
@MainActor
private func withScreenDeadline<Value: Sendable>(
    seconds: Int = 10,
    _ operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    let outcome: Result<Value, any Error>? = await withCheckedContinuation { continuation in
        let gate = ResumeOnce(continuation)
        _Concurrency.Task.detached {
            do { gate.resume(.success(try await operation())) } catch { gate.resume(.failure(error)) }
        }
        _Concurrency.Task.detached {
            try? await _Concurrency.Task.sleep(for: .seconds(seconds))
            gate.resume(nil)
        }
    }
    guard let outcome else {
        throw XCTSkip("ScreenCaptureKit did not answer in \(seconds) s: the display is asleep or the screen is locked")
    }
    return try outcome.get()
}

/// Resumes a continuation exactly once, whichever of its racers gets there first.
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

@MainActor
private final class DisplayFrames: NSObject {
    var count = 0
    var done: (() -> Void)?
    @objc func tick(_ sender: CADisplayLink) {
        count += 1
        if count == 30 { done?() }
    }
}

/// The production window contents, ``RootContent``, over the window's own background.
///
/// A view snapshot does not include the window behind the view, and the capture area has
/// no background of its own, so without this it would come out white in dark mode.
private struct WindowContents: View {
    let controller: AppController

    var body: some View {
        RootContent(controller: controller)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// The production window contents, ``RootContent``, at a fixed size and appearance,
/// without `RootView`'s app lifecycle or frame autosave, both of which reach the user's
/// real profile.
///
/// Not a copy of the window's layout: a copy shows a window that does not exist the
/// moment the real one changes. `sidebar` sets whether the sidebar shows (on the test's
/// own controller, whose session is in memory); the window is its minimum width either
/// way unless `width` says otherwise.
private struct EvidenceSurface: View {
    let controller: AppController
    var dark = false
    var height: CGFloat = Theme.windowMinHeight
    var width: CGFloat?
    /// Off by default so still snapshots never catch a frame mid-animation.
    var animates = false

    init(controller: AppController, dark: Bool = false, height: CGFloat = Theme.windowMinHeight,
         width: CGFloat? = nil, animates: Bool = false, sidebar: Bool = false) {
        self.controller = controller
        self.dark = dark
        self.height = height
        self.width = width
        self.animates = animates
        controller.isSidebarVisible = sidebar
    }

    var body: some View {
        RootContent(controller: controller)
            .frame(width: width ?? Theme.windowMinWidth(sidebar: controller.isSidebarVisible), height: height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
            .transaction { if !animates { $0.disablesAnimations = true } }
    }
}

@MainActor
private final class ContextMenuEvidenceDriver: NSObject {
    let window: NSWindow
    let screenshot: URL
    var didSelectDelete = false
    var error: (any Error)?
    private var trackedMenu: NSMenu?

    init(window: NSWindow, screenshot: URL) {
        self.window = window
        self.screenshot = screenshot
    }

    /// Captures exactly this window by its window number.
    ///
    /// A screen-rectangle capture is wrong here twice over: on a multi-display desktop the
    /// rectangle computed from the first screen lands somewhere else, and whatever other
    /// app happens to sit on top of the test window ends up in the evidence (and in OCR).
    static func snapshot(_ window: NSWindow, to url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", url.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    /// The open context menu lives in its own pop-up-level window; capture that one.
    private static func openMenuWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.level == .popUpMenu }
    }

    @objc func menuOpened(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu else { return }
        trackedMenu = menu
        let timer = Timer(timeInterval: 0.25, repeats: false) { [self] _ in
            MainActor.assumeIsolated {
                guard let menu = trackedMenu else { return }
                do {
                    // The title carries its key hint, "Delete  (⌘⌫)".
                    let index = menu.items.firstIndex { $0.title.hasPrefix("Delete") } ?? -1
                    XCTAssertGreaterThanOrEqual(index, 0, "items: \(menu.items.map(\.title))")
                    guard index >= 0 else { menu.cancelTracking(); return }
                    try Self.snapshot(Self.openMenuWindow() ?? window, to: screenshot)
                    menu.cancelTracking()
                    menu.performActionForItem(at: index)
                    didSelectDelete = true
                } catch {
                    self.error = error
                    menu.cancelTracking()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .default)
    }
}

/// Screenshots an open context menu and closes it without choosing anything.
@MainActor
private final class MenuPeek: NSObject {
    let window: NSWindow
    let screenshot: URL
    var error: (any Error)?
    private var trackedMenu: NSMenu?
    private var hasEnded = false
    private var looks = 0

    init(window: NSWindow, screenshot: URL) {
        self.window = window
        self.screenshot = screenshot
        // A capture that never ran must not leave the last run's file to be read instead.
        try? FileManager.default.removeItem(at: screenshot)
    }

    @objc func menuOpened(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu, trackedMenu == nil else { return }
        trackedMenu = menu
        NotificationCenter.default.addObserver(self, selector: #selector(menuClosed(_:)),
                                               name: NSMenu.didEndTrackingNotification, object: menu)
        look(after: 0.25)
    }

    @objc func menuClosed(_ notification: Notification) {
        hasEnded = true
        NotificationCenter.default.removeObserver(self, name: NSMenu.didEndTrackingNotification, object: nil)
    }

    /// The window server's number for this process's menu window that is on screen and
    /// fully opaque, the newest of them: never the last menu's still fading away.
    private static func openMenuWindowNumber() -> Int? {
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.filter { info in
            (info[kCGWindowOwnerPID as String] as? Int32) == ProcessInfo.processInfo.processIdentifier
                && (info[kCGWindowLayer as String] as? Int) == level
                && ((info[kCGWindowAlpha as String] as? Double) ?? 0) >= 1
                && ((info[kCGWindowBounds as String] as? [String: Double])?["Height"] ?? 0) > 10
        }.compactMap { $0[kCGWindowNumber as String] as? Int }.max()
    }

    /// Capture the menu once its window is up, opaque and drawn, looking again every 50 ms,
    /// and again if a capture came back empty; never acting on a menu that has closed.
    private func look(after delay: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [self] _ in
            MainActor.assumeIsolated {
                guard !hasEnded else { return }
                looks += 1
                if let number = Self.openMenuWindowNumber() {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    process.arguments = ["-x", "-o", "-l\(number)", screenshot.path]
                    do {
                        try process.run()
                        process.waitUntilExit()
                    } catch {
                        self.error = error
                    }
                    let drawn = NSImage(contentsOf: screenshot).map { $0.size.width > 0 && $0.size.height > 0 } ?? false
                    if drawn || looks >= 60 {
                        trackedMenu?.cancelTracking()
                        return
                    }
                } else if looks >= 60 {
                    error = CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "the menu's window never appeared"])
                    trackedMenu?.cancelTracking()
                    return
                }
                look(after: 0.05)
            }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .default)
    }
}

private extension NSBitmapImageRep {
    /// This bitmap with `view` drawn into it, as the window last drew it.
    @MainActor
    func drawn(_ view: NSView) -> NSBitmapImageRep {
        view.cacheDisplay(in: view.bounds, to: self)
        return self
    }
}
