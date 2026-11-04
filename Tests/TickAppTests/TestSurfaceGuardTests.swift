import AppKit
import SwiftUI
import XCTest

/// The tests run while the person at the Mac works, so none may show them a window, put an
/// item in their menu bar, take their keyboard or move their pointer: every test window is an
/// ``OffScreenWindow``, off every screen, and ``OffScreen`` keeps it and the windows the app
/// opens beside it there, in a process that can never become the active app.
@MainActor
final class TestSurfaceGuardTests: XCTestCase {
    // MARK: - The test sources

    /// What no test may do itself, with why. Only the off-screen window's own file may make
    /// a window or set the activation policy, and only the opt-in evidence of the menu bar,
    /// shown by consent, may put an item in it.
    private static let forbidden: [(pattern: String, why: String, allowedIn: Set<String>)] = [
        (#"\b(NSWindow|NSPanel)\s*\("#, "a window made other than as an OffScreenWindow", []),
        (#"(class|struct)\s+\w+\s*:\s*(NSWindow|NSPanel)\b"#, "a window class other than OffScreenWindow", ["OffScreenWindow.swift"]),
        (#"\bactivate\s*\(|activateIgnoringOtherApps|\.unhide\s*\("#, "the test process brought forward", []),
        (#"setActivationPolicy"#, "the activation policy changed", ["OffScreenWindow.swift"]),
        (#"NSStatusBar\.system\.statusItem"#, "an item put in the real menu bar", ["NativeEvidenceTests.swift"]),
        (#"\bCGEvent\s*\(|\.post\s*\(\s*tap:|CGWarpMouseCursorPosition|CGDisplayMoveCursorToPoint|CGAssociateMouseAndMouseCursorPosition"#,
         "a real event posted, or the real pointer moved", []),
    ]

    func testNoTestOpensAWindowOrReachesTheScreenAnyOtherWay() throws {
        let here = URL(fileURLWithPath: #filePath)
        let tests = here.deletingLastPathComponent().deletingLastPathComponent()
        let files = try FileManager.default.subpathsOfDirectory(atPath: tests.path)
            .filter { $0.hasSuffix(".swift") && !$0.hasSuffix(here.lastPathComponent) }
        XCTAssertTrue(files.contains { $0.hasSuffix("OffScreenWindow.swift") }, "the scan reads the test sources: \(files)")
        var found: [String] = []
        for file in files {
            let source = try String(contentsOf: tests.appendingPathComponent(file), encoding: .utf8)
            let name = URL(fileURLWithPath: file).lastPathComponent
            for (number, line) in source.components(separatedBy: .newlines).enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//") else { continue }
                for rule in Self.forbidden where !rule.allowedIn.contains(name)
                    && code.range(of: rule.pattern, options: .regularExpression) != nil {
                    found.append("\(file):\(number + 1): \(rule.why): \(code)")
                }
            }
        }
        XCTAssertEqual(found, [], "\n" + found.joined(separator: "\n"))
    }

    // MARK: - The window

    private func assertOffEveryScreen(_ window: NSWindow, _ step: String, line: UInt = #line) {
        XCTAssertNil(OffScreen.showingScreen(window.frame), "\(step): \(window.frame) is on a screen", line: line)
        XCTAssertFalse(window.occlusionState.contains(.visible), "\(step): the window server shows it", line: line)
    }

    /// A titled window, which AppKit keeps on a screen by its title bar, opens off every
    /// screen at any origin a test gives it, and stays off them wherever it is moved or
    /// however it is sized, keeping a size taller than any screen.
    func testATitledWindowOpensOffEveryScreenAndStaysOffThem() {
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = NSView()
        window.orderFrontRegardless()
        defer { window.close() }
        XCTAssertTrue(window.isVisible, "ordered in, as a mounted test's window is")
        assertOffEveryScreen(window, "opened at the origin")

        for screen in NSScreen.screens.map(\.frame) {
            window.setFrameOrigin(screen.origin)
            assertOffEveryScreen(window, "moved to a screen's origin")
            window.setFrame(screen.insetBy(dx: 40, dy: 40), display: true)
            assertOffEveryScreen(window, "framed inside a screen")
            window.setFrame(screen, display: true, animate: false)
            assertOffEveryScreen(window, "framed as a screen")
            window.setFrameTopLeftPoint(NSPoint(x: screen.midX, y: screen.maxY))
            assertOffEveryScreen(window, "its top left put on a screen")
            window.center()
            assertOffEveryScreen(window, "centred")
        }
        let tallest = NSScreen.screens.map(\.frame.height).max() ?? 0
        window.setContentSize(NSSize(width: 420, height: tallest + 1_000))
        XCTAssertEqual(window.contentRect(forFrameRect: window.frame).height, tallest + 1_000, "never cut to a screen's height")
        assertOffEveryScreen(window, "taller than any screen")
    }

    /// Two windows a test places side by side stay side by side, off every screen.
    func testWindowsKeepTheirPlacesRelativeToEachOther() {
        let left = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                                   styleMask: [.titled], backing: .buffered, defer: false)
        let right = OffScreenWindow(contentRect: NSRect(x: 440, y: 0, width: 420, height: 640),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        XCTAssertEqual(right.frame.minX - left.frame.minX, 440)
        XCTAssertEqual(right.frame.minY, left.frame.minY)
        XCTAssertNil(OffScreen.showingScreen(left.frame))
        XCTAssertNil(OffScreen.showingScreen(right.frame))
    }

    // MARK: - The process

    /// The test process cannot become the active app, so it never takes the keyboard from
    /// the app in use, has no Dock icon and never shows its menu bar; ordering a window in and
    /// making it key leaves it so.
    func testTheTestProcessNeverBecomesTheActiveApp() {
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.close() }
        XCTAssertEqual(NSApp.activationPolicy(), .prohibited)
        window.makeKeyAndOrderFront(nil)
        XCTAssertFalse(NSApp.isActive)
        XCTAssertNil(OffScreen.showingScreen(window.frame))
    }

    /// The real pointer, wherever the person at the Mac has left it, is on a screen, so never
    /// over a test window: a hover is only ever the one a test makes.
    func testTheRealPointerIsNeverOverATestWindow() {
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSView()
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        XCTAssertFalse(window.frame.contains(NSEvent.mouseLocation))
        XCTAssertFalse(host.bounds.contains(host.convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    // MARK: - Windows the app opens

    /// A SwiftUI popover opened from a view in a test window: AppKit puts a popover whose
    /// anchor is on no screen at a screen's corner, so the guard puts it back beside its
    /// anchor, where AppKit would on a screen with room for it, and the window server never
    /// shows it.
    func testAPopoverOpensBesideItsAnchorOffEveryScreen() async throws {
        let shown = PopoverProbe.Model()
        let host = NSHostingView(rootView: PopoverProbe(model: shown))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            shown.isPresented = false
            window.close()
        }
        shown.isPresented = true
        // SwiftUI opens it on an update of its own, by the clock and not after so many turns of
        // the main queue, which can all pass before it comes.
        var popover: NSWindow?
        let giveUp = Date().addingTimeInterval(5)
        while popover == nil, Date() < giveUp {
            try await Task.sleep(for: .milliseconds(5))
            popover = NSApp.windows.first { $0.isVisible && $0.parent === window }
        }
        let opened = try XCTUnwrap(popover, "the popover opened")
        let beside = try XCTUnwrap(OffScreen.besideAnchor(opened), "the guard knows the popover's anchor")
        XCTAssertEqual(opened.frame, beside)
        XCTAssertLessThan(abs(opened.frame.midX - window.frame.midX), 1, "centred on the anchor, which is centred in the window")
        assertOffEveryScreen(opened, "the popover")
    }

    /// Placing a rectangle: one on a screen is moved off every screen, one already off them
    /// is left where it is.
    func testOnlyARectangleOnAScreenIsMoved() {
        for screen in NSScreen.screens.map(\.frame) {
            XCTAssertEqual(OffScreen.showingScreen(screen.insetBy(dx: 10, dy: 10)), screen)
            XCTAssertNil(OffScreen.showingScreen(OffScreen.keepOff(screen)))
        }
        let off = OffScreen.place(NSRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertEqual(OffScreen.keepOff(off), off)
    }
}

/// A button with a popover, as the app's views open theirs.
private struct PopoverProbe: View {
    @MainActor final class Model: ObservableObject {
        @Published var isPresented = false
    }

    @ObservedObject var model: Model

    var body: some View {
        Text("anchor")
            .frame(width: 80, height: 24)
            .popover(isPresented: $model.isPresented, arrowEdge: .bottom) {
                Text("in the popover").padding()
            }
            .frame(width: 300, height: 200)
    }
}
