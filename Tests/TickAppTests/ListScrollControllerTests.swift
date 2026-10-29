import AppKit
import XCTest
@testable import Tick

/// ``ListScrollController/onScroll`` is told of a scroll just after it, never during it.
///
/// AppKit moves the clip view inside SwiftUI's own layout too, as when a tick shortens a
/// list scrolled to its end; the list clearing its hovered row from inside that layout was
/// SwiftUI's "Modifying state during view update", logged on every such tick.
@MainActor
final class ListScrollControllerTests: XCTestCase {
    func testAScrollIsReportedAfterItAndABurstOnce() async {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 1_000))
        let controller = ListScrollController()
        controller.attach(scrollView)
        var calls = 0
        controller.onScroll = { calls += 1 }

        controller.scroll(by: 40)
        controller.scroll(by: 40)
        controller.scroll(by: -10)
        XCTAssertEqual(calls, 0, "not from inside the scroll")

        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(calls, 1, "once, for the whole burst")

        controller.scroll(by: 20)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(calls, 2, "and again for the next")
    }
}
