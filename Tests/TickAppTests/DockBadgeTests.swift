import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The Dock badge: its text, its no-op on an unchanged value, and that it follows the
/// store. The real Dock tile is never touched; every badge here records into an array.
@MainActor
final class DockBadgeTests: XCTestCase {
    func testLabelFormatting() {
        XCTAssertNil(DockBadge.label(for: 0))
        XCTAssertNil(DockBadge.label(for: -1))
        XCTAssertEqual(DockBadge.label(for: 1), "1")
        XCTAssertEqual(DockBadge.label(for: 3), "3")
        XCTAssertEqual(DockBadge.label(for: 999), "999")
        XCTAssertEqual(DockBadge.label(for: 1000), "999+")
        XCTAssertEqual(DockBadge.label(for: 5000), "999+")
    }

    func testUnchangedLabelIsNotRewritten() {
        let (store, _) = AppFixtures.store()
        var written: [String?] = []
        let badge = DockBadge(store: store) { written.append($0) }

        badge.show(count: 0)
        XCTAssertEqual(written, [], "a fresh tile already has no badge")
        badge.show(count: 3)
        badge.show(count: 3)
        badge.show(count: 1200)
        badge.show(count: 1500)
        badge.show(count: 0)
        badge.show(count: 0)
        XCTAssertEqual(written, ["3", "999+", nil])
    }

    func testFollowsTheStoreButNotTheFilter() async {
        let today = AppFixtures.date(2026, 9, 22)
        let first = AppFixtures.task("ship the deck", dueAt: today)
        let (store, undo) = AppFixtures.store(tasks: [first])
        var written: [String?] = []
        var pending: XCTestExpectation?
        let badge = DockBadge(store: store) { label in
            written.append(label)
            pending?.fulfill()
        }

        badge.start()
        XCTAssertEqual(written, ["1"])

        pending = expectation(description: "add updates the badge")
        store.add(title: "call mom", dueAt: today)
        await fulfillment(of: [pending].compactMap { $0 }, timeout: 5)
        XCTAssertEqual(written, ["1", "2"])

        pending = expectation(description: "complete updates the badge")
        store.toggleComplete(first.id)
        await fulfillment(of: [pending].compactMap { $0 }, timeout: 5)
        XCTAssertEqual(written, ["1", "2", "1"])

        pending = expectation(description: "undo updates the badge")
        undo.undo()
        await fulfillment(of: [pending].compactMap { $0 }, timeout: 5)
        XCTAssertEqual(written, ["1", "2", "1", "2"])

        // Filtering is not observed at all, so there is nothing to wait for: the next
        // real change must be the only write after it.
        store.filterText = "deck"
        pending = expectation(description: "delete updates the badge")
        store.delete(first.id)
        await fulfillment(of: [pending].compactMap { $0 }, timeout: 5)
        XCTAssertEqual(written, ["1", "2", "1", "2", "1"])
        withExtendedLifetime(badge) {}
    }
}
