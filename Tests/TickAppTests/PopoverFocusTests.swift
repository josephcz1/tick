import XCTest
@testable import Tick

/// The date popover's `Tab` and `Shift-Tab`: they jump between its four parts - the
/// presets, the field, the grid, No date - round in a loop, so every part is a key away.
final class PopoverFocusTests: XCTestCase {
    /// The grid's landing cell: the day to do it, or the month's first day.
    private let cell = 17

    func testTabGoesForwardFromEachPartRoundTheLoop() {
        let cases: [(PopoverFocus, PopoverFocus)] = [
            (.preset(0), .field),
            (.preset(3), .field),
            (.field, .grid(cell)),
            (.grid(0), .noDate),
            (.grid(41), .noDate),
            (.noDate, .preset(0)),
        ]
        for (from, to) in cases {
            XCTAssertEqual(from.tabbed(backward: false, gridCell: cell), to, "Tab from \(from)")
        }
    }

    func testShiftTabGoesBackwardFromEachPartRoundTheLoop() {
        let cases: [(PopoverFocus, PopoverFocus)] = [
            (.preset(0), .noDate),
            (.preset(3), .noDate),
            (.field, .preset(0)),
            (.grid(0), .field),
            (.grid(41), .field),
            (.noDate, .grid(cell)),
        ]
        for (from, to) in cases {
            XCTAssertEqual(from.tabbed(backward: true, gridCell: cell), to, "Shift-Tab from \(from)")
        }
    }

    /// Four presses visit the four parts once each and come back, either way round.
    func testFourPressesComeBackWhereTheyStartedEitherWay() {
        for backward in [false, true] {
            var focus = PopoverFocus.preset(0)
            var visited: [PopoverFocus] = []
            for _ in 0..<4 {
                focus = focus.tabbed(backward: backward, gridCell: cell)
                visited.append(focus)
            }
            XCTAssertEqual(focus, .preset(0), "backward: \(backward)")
            XCTAssertEqual(visited, backward
                ? [.noDate, .grid(cell), .field, .preset(0)]
                : [.field, .grid(cell), .noDate, .preset(0)])
        }
    }
}
