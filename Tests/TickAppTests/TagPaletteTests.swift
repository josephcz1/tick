import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

@MainActor
final class TagPaletteTests: XCTestCase {
    func testThePaletteHasAColourForEverySlot() {
        XCTAssertEqual(Theme.tagPalette.count, TagColors.slotCount)
    }

    func testATagWithNoSlotIsGrey() {
        XCTAssertEqual(Theme.tagColor(slot: nil), .secondary)
        XCTAssertEqual(Theme.tagColor(slot: TagColors.slotCount), .secondary)
    }
}
