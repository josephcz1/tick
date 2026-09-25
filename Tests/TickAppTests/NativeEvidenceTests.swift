import AppKit
import SwiftUI
import Vision
import XCTest
@testable import Tick
@testable import TickCore

/// Opt-in native rendering and field-editor check. Run with TICK_UI_EVIDENCE_DIR
/// pointing at a writable evidence directory. This never opens the user's database.
@MainActor
final class NativeEvidenceTests: XCTestCase {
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        func capture(_ text: String, verbatim: Bool = false) async throws {
            controller.perform(.focusCapture)
            await settle(host)
            let field = try XCTUnwrap(descendants(host).compactMap { $0 as? NSTextField }
                .first { $0.placeholderString == "What needs doing?" })
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(controller.captureText, text)
            await settle(host)
            if text == "ship the deck by friday 3pm" && !verbatim {
                XCTAssertEqual(controller.capturePreview.resolved?.date, AppFixtures.date(2026, 9, 25, 15))
                try snapshot(host, to: output.appendingPathComponent("01-capture-preview.png"))
            }
            editor.doCommand(by: verbatim
                ? #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
                : #selector(NSResponder.insertNewline(_:)))
            await settle(host)
            XCTAssertEqual(controller.captureText, "")
        }

        try await capture("ship the deck by friday 3pm")
        try await capture("read chapter 5")
        try await capture("buy 2 tickets")
        try await capture("pay invoice 5")
        try await capture("review at noon")
        try await capture("water the plants tonight")
        try await capture("taxes oct 15")
        try await capture("call mom tomorrow at 6")
        try await capture("ship the deck by friday 3pm", verbatim: true)
        XCTAssertEqual(store.tasks.count, 9)
        // No date phrase, or no parsing at all, lands all-day in Today.
        for title in ["read chapter 5", "buy 2 tickets", "pay invoice 5", "ship the deck by friday 3pm"] {
            let task = try XCTUnwrap(store.tasks.first { $0.title == title })
            XCTAssertEqual(task.dueAt, AppFixtures.date(2026, 9, 22))
            XCTAssertFalse(task.dueHasTime)
        }
        let deck = try XCTUnwrap(store.tasks.first { $0.title == "ship the deck" })
        XCTAssertEqual(deck.dueAt, AppFixtures.date(2026, 9, 25, 15))
        let review = try XCTUnwrap(store.tasks.first { $0.title == "review" })
        let plants = try XCTUnwrap(store.tasks.first { $0.title == "water the plants" })
        controller.perform(.clearCaptureAndBrowse)
        store.selectedTaskID = plants.id
        XCTAssertTrue(controller.handle(KeyChord(.upArrow, .command)))
        // The four undated captures sit above, all-day before timed.
        XCTAssertEqual(store.tasks(in: .today).map(\.id).suffix(2), [plants.id, review.id])
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        XCTAssertEqual(store.tasks(in: .today).map(\.id).suffix(2), [plants.id, review.id])
        XCTAssertNotNil(store.task(id: plants.id)?.completedAt)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("02-grouped-completed-light.png"))
        window.appearance = NSAppearance(named: .darkAqua)
        host.rootView = EvidenceSurface(controller: controller, dark: true)
        await settle(host)
        try snapshot(host, to: output.appendingPathComponent("03-grouped-completed-dark.png"))

        store.selectedTaskID = deck.id
        XCTAssertTrue(controller.handle(KeyChord(.character("m"))))
        XCTAssertEqual(store.task(id: deck.id)?.plannedFor, AppFixtures.date(2026, 9, 23))
        XCTAssertTrue(controller.handle(KeyChord(.character("z"), .command)))
        XCTAssertEqual(store.task(id: deck.id), deck)
        controller.perform(.beginFilter)
        store.filterText = "deck"
        await settle(host)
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
        let link = host.displayLink(target: frames, selector: #selector(DisplayFrames.tick(_:)))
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
        XCTAssertEqual(rendered.components(separatedBy: "\n").filter { $0 == "Today" }.count, 7,
                       "All seven carried rows (three dated, four undated captures) must render Today")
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

    private func recognizedText(_ url: URL) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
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

@MainActor
private final class DisplayFrames: NSObject {
    var count = 0
    var done: (() -> Void)?
    @objc func tick(_ sender: CADisplayLink) {
        count += 1
        if count == 30 { done?() }
    }
}

/// Production components and bindings, without RootView's global app lifecycle or
/// frame autosave (both intentionally target the user's real profile).
private struct EvidenceSurface: View {
    let controller: AppController
    var dark = false
    private var store: TaskStore { controller.store }
    var body: some View {
        VStack(spacing: 0) {
            CaptureBar(controller: controller)
            Rectangle().fill(Theme.separatorColor).frame(height: Theme.separatorHeight)
            TaskListView(store: store,
                selection: Binding(get: { store.selectedTaskID }, set: { store.selectedTaskID = $0 }),
                focus: Binding(get: { store.focus }, set: { controller.setFocus($0) }),
                editor: InlineEditor(
                    text: Binding(get: { controller.inlineEditText }, set: { controller.inlineEditText = $0 }),
                    begin: { controller.beginInlineEdit(for: $0) },
                    commit: { controller.perform(.commitInlineEdit) },
                    cancel: { controller.perform(.cancelInlineEdit) }),
                datePopover: DatePopoverPresenter(targetID: controller.datePopoverTaskID,
                    open: { controller.requestDatePopover(for: $0) },
                    close: { controller.datePopoverTaskID = nil },
                    content: { AnyView(DatePopover(controller: controller)) }),
                onDelete: { controller.deleteTask($0) })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            FooterView(store: store)
        }
        .frame(width: 420, height: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, dark ? .dark : .light)
        .transaction { $0.disablesAnimations = true }
    }
}
