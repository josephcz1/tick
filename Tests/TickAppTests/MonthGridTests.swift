import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The popover's month grid. It is 42 cells, always, which is what lets the popover be
/// laid out in one pass inside its 60 ms budget.
final class MonthGridTests: XCTestCase {
    private let calendar = AppFixtures.calendar

    func testTheGridIsAlwaysFortyTwoCells() {
        for month in 1...12 {
            let start = AppFixtures.date(2026, month, 1)
            XCTAssertEqual(MonthGrid.cells(forMonthStarting: start, calendar: calendar).count, 42, "month \(month)")
        }
        // February 2027 starts on a Monday, the leanest possible month, and is still 42.
        let february = AppFixtures.date(2027, 2, 1)
        XCTAssertEqual(MonthGrid.cells(forMonthStarting: february, calendar: calendar).count, 42)
        XCTAssertEqual(MonthGrid.cellCount, 42)
    }

    func testTheGridStartsOnTheCalendarsFirstWeekday() {
        let start = MonthGrid.start(ofMonthContaining: AppFixtures.now, calendar: calendar)
        let cells = MonthGrid.cells(forMonthStarting: start, calendar: calendar)
        guard let first = cells.first else { return XCTFail("empty grid") }
        XCTAssertEqual(calendar.component(.weekday, from: first), calendar.firstWeekday)
    }

    func testTheGridContainsEveryDayOfItsMonth() {
        let start = MonthGrid.start(ofMonthContaining: AppFixtures.now, calendar: calendar)
        let cells = MonthGrid.cells(forMonthStarting: start, calendar: calendar)
        guard let range = calendar.range(of: .day, in: .month, for: start) else {
            return XCTFail("September 2026 has no days")
        }
        for day in range {
            let date = AppFixtures.date(2026, 9, day)
            XCTAssertTrue(
                cells.contains { calendar.isDate($0, inSameDayAs: date) },
                "the grid is missing 2026-09-\(day)"
            )
        }
    }

    func testTheGridIsContiguousAndInOrder() {
        let start = MonthGrid.start(ofMonthContaining: AppFixtures.now, calendar: calendar)
        let cells = MonthGrid.cells(forMonthStarting: start, calendar: calendar)
        for index in 1..<cells.count {
            let days = calendar.dateComponents([.day], from: cells[index - 1], to: cells[index]).day
            XCTAssertEqual(days, 1, "cells \(index - 1) and \(index) are not one day apart")
        }
    }

    func testStartOfMonthIsMidnightOnTheFirst() {
        let start = MonthGrid.start(ofMonthContaining: AppFixtures.now, calendar: calendar)
        XCTAssertEqual(start, AppFixtures.date(2026, 9, 1))
    }

    func testTheWeekdayHeaderIsRotatedToTheFirstWeekday() {
        let symbols = MonthGrid.weekdaySymbols(calendar: calendar)
        XCTAssertEqual(symbols.count, 7)
        // The fixture calendar is Monday-first.
        XCTAssertEqual(symbols.first, calendar.veryShortStandaloneWeekdaySymbols[1])
    }

    func testGridArithmeticSurvivesADaylightSavingBoundary() {
        // 1 November 2026 contains the US fall-back transition.
        let november = AppFixtures.date(2026, 11, 1)
        let cells = MonthGrid.cells(forMonthStarting: november, calendar: calendar)
        XCTAssertEqual(cells.count, 42)
        for cell in cells {
            XCTAssertEqual(cell, calendar.startOfDay(for: cell), "a cell drifted off midnight")
        }
    }
}
