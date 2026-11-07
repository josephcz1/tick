import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The right-click menus as AppKit builds them from the views, read without opening them:
/// plain words, Delete in red, and the Color menu's dots in colour.
///
/// A view's `.contextMenu` becomes an `NSMenu` only when it is asked for one, so each test
/// mounts the real view off screen and asks it, at a point on the right row, the way a
/// right-click would. Nothing is tracked or shown.
@MainActor
final class MenuLookTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
    }

    func testTheRowMenuIsPlainWordsWithDeleteInRed() async throws {
        let task = AppFixtures.task("renew passport", dueAt: AppFixtures.date(2026, 9, 22))
        let controller = AppController(store: AppFixtures.store(tasks: [task]).store)
        let menu = try await menu(of: FocusHandoffSurface(controller: controller), size: NSSize(width: 420, height: 640),
                                  offering: "Complete")

        XCTAssertEqual(titles(menu), controller.rowMenu(for: task).map { $0.map(\.title) })
        assertPlainWordsAndRedDelete(menu, delete: "Delete")
    }

    func testThePageMenuIsPlainWordsWithDeleteInRedAndColouredDots() async throws {
        let made = AppFixtures.store(tasks: [AppFixtures.task("math pset #pset")])
        let controller = AppController(store: made.store)
        let menu = try await menu(of: SidebarView(controller: controller), size: NSSize(width: 240, height: 600),
                                  offering: "Rename…")

        XCTAssertEqual(titles(menu), [["Rename…", "Color"], ["Delete Page…"]])
        assertPlainWordsAndRedDelete(menu, delete: "Delete Page…", submenu: "Color")

        let colors = try XCTUnwrap(menu.item(withTitle: "Color")?.submenu)
        XCTAssertEqual(colors.items.map(\.title), Theme.tagColorNames)
        for item in colors.items {
            // A menu tints a template image grey, so each dot must be drawn as it is.
            let dot = try XCTUnwrap(item.image, "\(item.title) has its dot")
            XCTAssertFalse(dot.isTemplate, item.title)
        }
        let worn = try XCTUnwrap(made.store.tagColors.slot(for: "pset"))
        XCTAssertEqual(colors.items.filter { $0.state == .on }.map(\.title), [Theme.tagColorNames[worn]])
    }

    func testTheStudySessionMenuIsPlainWordsWithDeleteInRed() async throws {
        let controller = AppController(store: AppFixtures.store().store)
        let block = Color.clear.frame(width: 200, height: 40).contentShape(Rectangle()).contextMenu {
            StudySessionMenu(controller: controller, session: UUID(), day: AppFixtures.now)
        }
        let menu = try await menu(of: block, size: NSSize(width: 200, height: 40), offering: "Edit Session…")

        XCTAssertEqual(titles(menu), [["Edit Session…"], ["Delete Session"]])
        assertPlainWordsAndRedDelete(menu, delete: "Delete Session")
    }

    // MARK: - Harness

    /// The menu a right-click on `view` would open at the first point down its middle
    /// whose menu offers `first`.
    private func menu(of view: some View, size: NSSize, offering first: String) async throws -> NSMenu {
        let host = NSHostingView(rootView: view)
        let window = OffScreenWindow(contentRect: NSRect(origin: .zero, size: size),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        self.window = window
        window.contentView = host
        window.orderFrontRegardless()
        for _ in 0..<8 {
            await withCheckedContinuation { DispatchQueue.main.async(execute: $0.resume) }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        for y in stride(from: CGFloat(4), to: size.height, by: 8) {
            for x in [size.width / 4, size.width / 2] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: .rightMouseDown, location: host.convert(NSPoint(x: x, y: y), to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                // The view under the point answers, or the nearest one above it that has a menu.
                var view = host.hitTest(NSPoint(x: x, y: y))
                while let current = view {
                    if let menu = current.menu(for: event) {
                        if menu.items.first?.title == first { return menu }
                        break
                    }
                    view = current.superview
                }
            }
        }
        XCTFail("no point offered a menu starting \(first)")
        return NSMenu()
    }

    /// The items' titles, in the groups the separators make.
    private func titles(_ menu: NSMenu) -> [[String]] {
        menu.items.reduce(into: [[]]) { groups, item in
            if item.isSeparatorItem { groups.append([]) } else { groups[groups.count - 1].append(item.title) }
        }
    }

    /// Every item is its words alone: no icon, no key in the shortcut column, and no colour
    /// but Delete's red.
    private func assertPlainWordsAndRedDelete(_ menu: NSMenu, delete: String, submenu: String? = nil,
                                              file: StaticString = #filePath, line: UInt = #line) {
        for item in menu.items where !item.isSeparatorItem {
            XCTAssertNil(item.image, "\(item.title) has an icon", file: file, line: line)
            XCTAssertEqual(item.keyEquivalent, "", "\(item.title) shows a key", file: file, line: line)
            XCTAssertEqual(item.hasSubmenu, item.title == submenu, item.title, file: file, line: line)
            let color = item.attributedTitle?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            if item.title == delete {
                let red = color?.usingColorSpace(.sRGB)
                XCTAssertGreaterThan(red?.redComponent ?? 0, 0.8, "\(delete) is red", file: file, line: line)
                XCTAssertLessThan(red?.greenComponent ?? 1, 0.4, "\(delete) is red", file: file, line: line)
            } else {
                XCTAssertNil(color, "\(item.title) is plain", file: file, line: line)
            }
        }
    }
}
