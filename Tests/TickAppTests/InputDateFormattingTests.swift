import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The capture chip and the popover presets, which are the last date surface that used
/// to format in the system's time zone while doing its day arithmetic in the injected
/// calendar. Pinning a calendar here is what makes the two agree.
@MainActor
final class InputDateFormattingTests: XCTestCase {
    /// A calendar far enough east that an evening in it is a different day, and a
    /// different hour, from the same instant on the machine running the test.
    private let kolkata = InputDateFormattingTests.calendar(identifier: "Asia/Kolkata")
    private let losAngeles = InputDateFormattingTests.calendar(identifier: "America/Los_Angeles")

    private static func calendar(identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    /// 18:00 on Wednesday 23 September in Kolkata is 05:30 the same morning in Los
    /// Angeles. The chip must read the row the task will actually land on.
    func testTheChipReadsTheHourOfTheInjectedCalendarNotTheMachines() {
        guard let evening = kolkata.date(from: DateComponents(year: 2026, month: 9, day: 23, hour: 18)) else {
            return XCTFail("fixture date is not representable")
        }
        let now = kolkata.date(byAdding: .hour, value: -32, to: evening) ?? evening

        let text = InputDateFormatting.resolved(
            ResolvedDate(date: evening, hasTime: true),
            now: now,
            calendar: kolkata
        )

        XCTAssertTrue(text.hasPrefix("Tomorrow"), "read the day in the wrong zone: \(text)")
        XCTAssertTrue(text.contains("6"), "read the hour in the wrong zone: \(text)")
        XCTAssertFalse(text.contains("5:30"), "fell back to the machine's zone: \(text)")

        // The same instant, formatted in the western calendar, is a different day and a
        // different hour - which is exactly the disagreement this test exists to catch.
        let western = InputDateFormatting.resolved(
            ResolvedDate(date: evening, hasTime: true),
            now: now,
            calendar: losAngeles
        )
        XCTAssertNotEqual(text, western)
    }

    func testTheWeekdayInsideTheRollingWindowIsNamedInTheInjectedCalendar() {
        guard let now = kolkata.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 10)),
              let friday = kolkata.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 15))
        else {
            return XCTFail("fixture date is not representable")
        }

        XCTAssertEqual(InputDateFormatting.day(friday, now: now, calendar: kolkata), "Fri")
    }

    func testTodayAndTomorrowAreDecidedByTheInjectedCalendar() {
        guard let now = kolkata.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 23)),
              let soon = kolkata.date(from: DateComponents(year: 2026, month: 9, day: 23, hour: 1))
        else {
            return XCTFail("fixture date is not representable")
        }

        XCTAssertEqual(InputDateFormatting.day(now, now: now, calendar: kolkata), "Today")
        XCTAssertEqual(InputDateFormatting.day(soon, now: now, calendar: kolkata), "Tomorrow")
    }

    /// A week out shares today's weekday, so a bare weekday would read as today. On a
    /// Saturday, "This Weekend" resolves to next Saturday and must say its date.
    func testExactlyAWeekOutIsADateNotTodaysWeekday() {
        guard let saturday = kolkata.date(from: DateComponents(year: 2026, month: 9, day: 26, hour: 10)),
              let friday = kolkata.date(from: DateComponents(year: 2026, month: 10, day: 2)),
              let nextSaturday = kolkata.date(from: DateComponents(year: 2026, month: 10, day: 3))
        else {
            return XCTFail("fixture date is not representable")
        }

        XCTAssertEqual(InputDateFormatting.day(friday, now: saturday, calendar: kolkata), "Fri", "six days out")
        let text = InputDateFormatting.day(nextSaturday, now: saturday, calendar: kolkata)
        XCTAssertFalse(text.contains("Sat"), text)
        XCTAssertTrue(text.contains("3"), text)
        XCTAssertTrue(text.contains("Oct"), text)
    }

    func testADateBeyondTheWindowIsWrittenAsADay() {
        guard let now = kolkata.date(from: DateComponents(year: 2026, month: 9, day: 22, hour: 10)),
              let october = kolkata.date(from: DateComponents(year: 2026, month: 10, day: 15))
        else {
            return XCTFail("fixture date is not representable")
        }

        let text = InputDateFormatting.day(october, now: now, calendar: kolkata)
        XCTAssertTrue(text.contains("15"), text)
        XCTAssertTrue(text.contains("Oct"), text)
    }
}
