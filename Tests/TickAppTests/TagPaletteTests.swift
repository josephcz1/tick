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

    func testEveryColourHasAName() {
        XCTAssertEqual(Theme.tagColorNames.count, TagColors.slotCount)
        XCTAssertEqual(Set(Theme.tagColorNames).count, TagColors.slotCount)
    }

    /// A menu tints a template image grey, so each swatch must be drawn in its own colour,
    /// the light one in a light menu and the dark one in a dark menu, round with clear
    /// corners.
    func testEachSwatchIsADotInItsOwnColourInBothAppearances() throws {
        for slot in 0..<TagColors.slotCount {
            let swatch = Theme.tagSwatch(slot: slot)
            XCTAssertFalse(swatch.isTemplate)
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: name))
                let side = Int(Theme.tagSwatchSize)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                )?.retagging(with: .sRGB))
                var palette: [NSColor] = []
                appearance.performAsCurrentDrawingAppearance {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                    swatch.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
                    NSGraphicsContext.restoreGraphicsState()
                    palette = Theme.tagPalette.compactMap { NSColor($0).usingColorSpace(.sRGB) }
                }
                let center = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
                // The image passes through the display's colour space on its way, so the
                // test asks only that the swatch reads as its own colour and no other.
                func distance(_ color: NSColor) -> CGFloat {
                    let red = color.redComponent - center.redComponent
                    let green = color.greenComponent - center.greenComponent
                    let blue = color.blueComponent - center.blueComponent
                    return (red * red + green * green + blue * blue).squareRoot()
                }
                let nearest = palette.indices.min { distance(palette[$0]) < distance(palette[$1]) }
                XCTAssertEqual(nearest, slot, "slot \(slot) in \(name.rawValue)")
                XCTAssertLessThan(distance(palette[slot]), 0.15, "slot \(slot) in \(name.rawValue)")
                XCTAssertEqual(bitmap.colorAt(x: 0, y: 0)?.alphaComponent ?? 1, 0, accuracy: 0.01, "a dot, not a square")
            }
        }
    }

    /// The controller's path from the Color menu: the swap, then one undo.
    func testTheColorMenuSwapsColoursAndUndoes() {
        let made = AppFixtures.store(tasks: [AppFixtures.task("math pset #pset"), AppFixtures.task("email #email")])
        let controller = AppController(store: made.store)
        let pset = made.store.tagColors.slot(for: "pset")
        let email = made.store.tagColors.slot(for: "email")
        XCTAssertNotNil(pset)
        XCTAssertNotEqual(pset, email)

        controller.setTagColor("pset", to: email ?? 0)
        XCTAssertEqual(made.store.tagColors.slot(for: "pset"), email)
        XCTAssertEqual(made.store.tagColors.slot(for: "email"), pset, "the two swapped")
        controller.perform(.undo)
        XCTAssertEqual(made.store.tagColors.slot(for: "pset"), pset)
        XCTAssertEqual(made.store.tagColors.slot(for: "email"), email)
        withExtendedLifetime(made.undo) {}
    }
}
