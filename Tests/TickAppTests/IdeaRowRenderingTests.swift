import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// An ideas page in a real window: its ideas draw a bullet in place of the checkbox a click
/// could tick, while its dated task keeps its checkbox.
///
/// SwiftUI builds no accessibility tree until an assistive client asks, so this reads the
/// pixels instead: the same rows drawn as a list page and as an ideas page must differ in
/// the checkbox column for exactly the ideas.
@MainActor
final class IdeaRowRenderingTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
    }

    private func mount(_ controller: AppController) async -> NSHostingView<FocusHandoffSurface> {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: FocusHandoffSurface(controller: controller))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        self.window = window
        await settle(host)
        return host
    }

    private func settle(_ host: NSView) async {
        for _ in 0..<8 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
    }

    private func bitmap(_ view: NSView) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    /// The bands of pixel rows, top to bottom, where `lhs` and `rhs` differ in their first
    /// `columnPixels` columns.
    private func differingBands(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep, columnPixels: Int, gap: Int) -> [ClosedRange<Int>] {
        var bands: [ClosedRange<Int>] = []
        for y in 0..<min(lhs.pixelsHigh, rhs.pixelsHigh) {
            let differs = (0..<columnPixels).contains { x in
                guard let a = lhs.colorAt(x: x, y: y), let b = rhs.colorAt(x: x, y: y) else { return false }
                return abs(a.brightnessComponent - b.brightnessComponent) > 0.1
            }
            guard differs else { continue }
            if let last = bands.last, y - last.upperBound <= gap {
                bands[bands.count - 1] = last.lowerBound...y
            } else {
                bands.append(y...y)
            }
        }
        return bands
    }

    func testAnIdeasPageDrawsBulletsForItsIdeasAndACheckboxForItsTask() async throws {
        let rows = [
            AppFixtures.task("a canoe trip #trips", sortKey: 1000),
            AppFixtures.task("Lisbon #trips", sortKey: 2000),
            AppFixtures.task("renew passports #trips", dueAt: AppFixtures.date(2026, 10, 2), sortKey: 3000),
        ]
        let (store, undo) = AppFixtures.store(tasks: rows)
        _ = undo
        let controller = AppController(store: store)
        controller.perform(.show(.page("trips")))
        let host = await mount(controller)
        let asList = try bitmap(host)

        controller.perform(.toggleIdeasPage)
        await settle(host)
        let asIdeas = try bitmap(host)

        // Left of where a row's title starts: the checkbox column.
        let scale = CGFloat(asList.pixelsWide) / host.bounds.width
        let bands = differingBands(asList, asIdeas, columnPixels: Int((Theme.separatorInset - 2) * scale), gap: Int(4 * scale))
        XCTAssertEqual(bands.count, 2, "the two ideas, and not the dated task, lose their checkbox: \(bands)")
        for band in bands {
            XCTAssertLessThanOrEqual(CGFloat(band.count), (Theme.checkboxDiameter + 2) * scale,
                                     "only the checkbox's square changes: \(band)")
        }
    }
}
