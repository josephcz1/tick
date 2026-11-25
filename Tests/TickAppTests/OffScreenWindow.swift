import AppKit
import ObjectiveC
import XCTest

/// The one window class a test opens: placed beyond every screen, so a test run never shows
/// a window on any display of the Mac it runs on while the person at that Mac works.
///
/// It is an ordinary window in every other way: ordered in, laid out and drawn as the app's
/// is, so `cacheDisplay` reads what it draws and ScreenCaptureKit captures it, and a popover
/// the app opens from one of its views opens beside it, off every screen too. Only where it
/// sits differs, computed from the screens there are when it opens, never a fixed guess; every
/// later move is kept off them as well.
///
/// Off every screen, the real pointer can never rest over it, so a hover a test makes with its
/// synthesised tracking events is never taken by wherever the real pointer was left.
///
/// The test process never becomes the active app (see ``OffScreen/prepareProcess()``), so the
/// window is never truly key; ``drawsAsKey`` stands in where a test needs it to look key, and
/// `makeFirstResponder` stands in for the keyboard.
///
/// `TestSurfaceGuardTests` fails on a window made any other way, and ``OffScreen`` fails the
/// running test if any window of the process shows on a screen or the process becomes active.
class OffScreenWindow: NSWindow {
    /// Whether the window says it is key, as the active app's front window would: AppKit draws
    /// the field editor's caret only in the key window, and a capture then shows the window as
    /// it looks in use.
    var drawsAsKey = false

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask,
                  backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        OffScreen.prepareProcess()
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        // Placed after `init`, which pulls a frame given off every screen back onto one.
        super.setFrameOrigin(OffScreen.place(NSRect(origin: contentRect.origin, size: frame.size)).origin)
        isReleasedWhenClosed = false
    }

    override var isKeyWindow: Bool { drawsAsKey || super.isKeyWindow }

    /// Always a Retina window's, the hardware the app targets, whatever display the Mac shows
    /// on: off every screen, AppKit otherwise takes the main screen's scale, and with a 1x
    /// external display as the main one, `cacheDisplay` reads every probe at half the pixels,
    /// so a pixel count, a hairline or a measured edge reads differently from run to run.
    override var backingScaleFactor: CGFloat { 2 }

    /// Unchanged: AppKit keeps a titled window's title bar on a screen, and would pull the
    /// window back onto one as it is ordered in or moved.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(OffScreen.keepOff(frameRect), display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(OffScreen.keepOff(frameRect), display: displayFlag, animate: animateFlag)
    }

    override func setFrameOrigin(_ point: NSPoint) {
        super.setFrameOrigin(OffScreen.keepOff(NSRect(origin: point, size: frame.size)).origin)
    }

    override func setFrameTopLeftPoint(_ point: NSPoint) {
        let kept = OffScreen.keepOff(NSRect(origin: NSPoint(x: point.x, y: point.y - frame.height), size: frame.size))
        super.setFrameTopLeftPoint(NSPoint(x: kept.minX, y: kept.maxY))
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        OffScreen.check(self)
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        super.makeKeyAndOrderFront(sender)
        OffScreen.check(self)
    }
}

/// Where test windows go, and the guard that fails a test when anything it does could be seen
/// by, or take the keyboard from, the person at the Mac.
@MainActor
enum OffScreen {
    /// How far past the screens' right edge a window's own origin is placed, beyond any offset
    /// a test gives it; a test that places two windows side by side keeps them so.
    static let margin: CGFloat = 4_000

    /// Every screen's frame, in the global coordinates window frames use.
    static var screens: [NSRect] { NSScreen.screens.map(\.frame) }

    /// The screens' bounding box; a box at the origin when the process sees no screen.
    static var allScreens: NSRect {
        let union = screens.reduce(NSRect.null) { $0.union($1) }
        return union.isNull ? .zero : union
    }

    /// `rect` moved as a whole past every screen's right edge, keeping its size and its
    /// origin's offset, so a test's origin still says where its windows sit relative to each
    /// other; `rect` itself while a test shows its windows by consent.
    static func place(_ rect: NSRect) -> NSRect {
        guard !showsOnScreen else { return rect }
        let bounds = allScreens
        return NSRect(x: bounds.maxX + margin + rect.minX, y: bounds.minY + rect.minY,
                      width: rect.width, height: rect.height)
    }

    /// `rect` itself when it touches no screen, otherwise ``place(_:)`` of it.
    static func keepOff(_ rect: NSRect) -> NSRect {
        showingScreen(rect) == nil ? rect : place(rect)
    }

    /// The first screen `rect` overlaps, if any.
    static func showingScreen(_ rect: NSRect) -> NSRect? {
        screens.first { $0.intersects(rect) }
    }

    /// A failure for `window` if any part of it could be seen on a screen.
    ///
    /// Judged by its frame, not its occlusion state: the window server reports a window off
    /// every screen as visible while ScreenCaptureKit captures it.
    static func offence(of window: NSWindow) -> String? {
        guard window.isVisible, !showsOnScreen, let screen = showingScreen(window.frame) else { return nil }
        return "a test window (\(type(of: window)), \(window.frame)) is on the screen at \(screen)"
    }

    /// Fails the running test if `window` shows on a screen or the process is active.
    static func check(_ window: NSWindow) {
        if let offence = offence(of: window) { report(offence) }
        if NSApp.isActive { report("the test process became the active app") }
    }

    /// A display link on the screen's frames, for a test that waits for frames to be drawn:
    /// a window off every screen has no display of its own, so a link one of its views makes
    /// never fires, while the window still lays out and draws itself. A sleeping display
    /// draws no frames either, so a link on it never fires and the wait times out with no
    /// word of why: that is said here instead.
    static func displayLink(target: Any, selector: Selector) throws -> CADisplayLink {
        let screen = try XCTUnwrap(NSScreen.screens.first, "a display to count frames by")
        if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
           CGDisplayIsAsleep(number) != 0 {
            XCTFail("the display is asleep, so it draws no frames to count: keep it awake for the run, as CI does with caffeinate -dimsu")
        }
        return screen.displayLink(target: target, selector: selector)
    }

    // MARK: Evidence that needs a screen

    /// Whether this test shows its windows, menus and menu bar items on the screen.
    private(set) static var showsOnScreen = false

    /// For evidence of the real menu bar or a real menu: only a screen shows them, and a menu
    /// takes the pointer and the keyboard while it is open. Skips the test unless
    /// `TICK_UI_EVIDENCE_ON_SCREEN` is set, which a run may only do when the person at the
    /// Mac has agreed to it; otherwise, until the test ends, its windows open where it asks
    /// and the guard stands down.
    static func showOnScreen(in test: XCTestCase) throws {
        guard ProcessInfo.processInfo.environment["TICK_UI_EVIDENCE_ON_SCREEN"] != nil else {
            throw XCTSkip("Shows windows, menus and the menu bar on screen: set TICK_UI_EVIDENCE_ON_SCREEN only with the agreement of whoever is at the Mac")
        }
        prepareProcess()
        showsOnScreen = true
        test.addTeardownBlock { @MainActor in OffScreen.showsOnScreen = false }
    }

    // MARK: Popovers

    /// Where a shown popover is anchored, as it was asked to show.
    private struct Anchor {
        weak var popover: NSPopover?
        weak var view: NSView?
        let rect: NSRect
        let edge: NSRectEdge
    }

    private static var anchors: [Anchor] = []

    fileprivate static func popover(_ popover: NSPopover, showsAt rect: NSRect, of view: NSView, edge: NSRectEdge) {
        anchors.removeAll { $0.popover == nil || $0.popover === popover }
        anchors.append(Anchor(popover: popover, view: view, rect: rect, edge: edge))
    }

    /// Where `window`, a popover's, sits beside its anchor, as AppKit places it on a screen
    /// with room for it: its edge on the anchor's edge, centred along it.
    ///
    /// AppKit gives up placing a popover whose anchor is on no screen and puts it at a
    /// screen's corner, on the screen, each time it places it; the guard moves it here as
    /// AppKit tells of the move, before the popover is ordered in or drawn. AppKit still
    /// draws the popover's arrow as for an anchor it could not find, at the popover's edge,
    /// so only evidence run on the screen, by consent, shows where an arrow points; making
    /// AppKit place the arrow meant moving the anchor's window onto a screen for a moment,
    /// which updated its views in the middle of showing the popover and now and then crashed
    /// the class picker as its field took the keyboard.
    static func besideAnchor(_ window: NSWindow) -> NSRect? {
        guard let anchor = anchors.first(where: { $0.popover?.contentViewController?.view.window === window }),
              let view = anchor.view, let parent = view.window else { return nil }
        let a = parent.convertToScreen(view.convert(anchor.rect.isEmpty ? view.bounds : anchor.rect, to: nil))
        let size = window.frame.size
        // A window's origin falls on a whole point, as AppKit sets it.
        func at(_ x: CGFloat, _ y: CGFloat) -> NSRect {
            NSRect(origin: NSPoint(x: x.rounded(.down), y: y.rounded(.down)), size: size)
        }
        let above = at(a.midX - size.width / 2, a.maxY)
        let below = at(a.midX - size.width / 2, a.minY - size.height)
        switch anchor.edge {
        case .minX: return at(a.minX - size.width, a.midY - size.height / 2)
        case .maxX: return at(a.maxX, a.midY - size.height / 2)
        case .minY: return view.isFlipped ? above : below
        case .maxY: return view.isFlipped ? below : above
        @unknown default: return nil
        }
    }

    // MARK: The process

    private static var prepared = false
    private static var observers: [any NSObjectProtocol] = []

    /// Once per test process, before its first window: a process that may never become the
    /// active app, with no Dock icon and no menu bar of its own, which is what `xctest` is
    /// unless something changes it; and the guard, watching every window of the process and
    /// the app's activation.
    ///
    /// A window the app opens beside a test's window, such as a popover, is placed by AppKit,
    /// which keeps it on a screen. AppKit tells of each move as it makes it, before the window
    /// is ordered in or drawn, so the guard puts it back off every screen then, in the same
    /// turn of the main queue: a popover beside its anchor, anything else past the screens. A
    /// window the window server reports as visible on a screen fails the test.
    static func prepareProcess() {
        guard !prepared else { return }
        prepared = true
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        XCTestObservationCenter.shared.addTestObserver(GuardObserver.shared)
        // Prepared from inside a test: the test that opened the first window is running.
        GuardObserver.shared.running = true
        if let original = class_getInstanceMethod(NSPopover.self, #selector(NSPopover.show(relativeTo:of:preferredEdge:))),
           let recording = class_getInstanceMethod(NSPopover.self, #selector(NSPopover.offScreenShow(relativeTo:of:preferredEdge:))) {
            method_exchangeImplementations(original, recording)
        }

        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let window, !showsOnScreen else { return }
                    keepOff(window)
                }
            })
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    if let window, let offence = offence(of: window) { report(offence) }
                }
            })
        }
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            // Read, not taken from the notification, which a test may post to stand in for it.
            MainActor.assumeIsolated {
                if NSApp.isActive { report("the test process became the active app") }
            }
        })
    }

    /// Moves a window the app placed back off every screen.
    private static func keepOff(_ window: NSWindow) {
        if let beside = besideAnchor(window), showingScreen(beside) == nil {
            if beside.origin != window.frame.origin { window.setFrameOrigin(beside.origin) }
        } else if showingScreen(window.frame) != nil {
            window.setFrameOrigin(place(window.frame).origin)
        }
    }

    /// Recorded against the running test, or, between tests, against the next one.
    static func report(_ offence: String) {
        if GuardObserver.shared.running {
            XCTFail(offence)
        } else {
            GuardObserver.shared.pending.append(offence)
        }
    }
}

extension NSPopover {
    /// In place of `show(relativeTo:of:preferredEdge:)` once the guard has swapped the two:
    /// notes the anchor, then shows the popover as AppKit does.
    @objc dynamic func offScreenShow(relativeTo rect: NSRect, of view: NSView, preferredEdge edge: NSRectEdge) {
        OffScreen.popover(self, showsAt: rect, of: view, edge: edge)
        offScreenShow(relativeTo: rect, of: view, preferredEdge: edge)
    }
}

/// Knows whether a test is running, and hands an offence made between tests to the next.
/// XCTest calls it on the main thread, where ``OffScreen`` reads it.
private final class GuardObserver: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared = GuardObserver()
    var running = false
    var pending: [String] = []

    func testCaseWillStart(_ testCase: XCTestCase) {
        running = true
        for offence in pending {
            testCase.record(XCTIssue(type: .assertionFailure, compactDescription: "between tests: \(offence)"))
        }
        pending = []
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
        running = false
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        for offence in pending { print("error: after the last test: \(offence)") }
    }
}
