import Foundation
import XCTest
@testable import TickCore

/// ``Sectioning/DayWindow`` classifies a task with three `Date` comparisons against
/// boundaries resolved once, instead of two `Calendar` round trips per task.
///
/// The optimisation is only worth anything if it is exactly equivalent, so these tests
/// hold it against the day-arithmetic definition it replaced - including across both DST
/// transitions, where a day is 23 or 25 hours long and comparing instants is exactly the
/// kind of thing that quietly goes wrong.
final class DayWindowTests: XCTestCase {
    /// The definition ``Sectioning/DayWindow`` replaced, kept here as the oracle.
    private func referenceSection(_ task: TickTask, now: Date, calendar: Calendar) -> Section {
        if let completedAt = task.completedAt,
           Sectioning.dayDelta(from: completedAt, to: now, calendar: calendar) > 0 {
            return .done
        }
        guard let dueAt = task.dueAt else { return .someday }

        switch Sectioning.dayDelta(from: now, to: dueAt, calendar: calendar) {
        case ..<1: return .today
        case 1: return .tomorrow
        case 2...Sectioning.rollingWindowDays: return .next7
        default: return .later
        }
    }

    /// Every hour of a 40-day span around `now`, as a due date and as a completion date.
    private func assertParity(
        now: Date,
        calendar: Calendar,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let window = Sectioning.DayWindow(now: now, calendar: calendar)
        let start = now.addingTimeInterval(-20 * 24 * 3600)

        for hour in 0..<(40 * 24) {
            let instant = start.addingTimeInterval(Double(hour) * 3600)

            let due = Fixtures.task(dueAt: instant)
            XCTAssertEqual(
                window.section(for: due),
                referenceSection(due, now: now, calendar: calendar),
                "due \(instant)", file: file, line: line
            )

            let completed = Fixtures.task(dueAt: now, completedAt: instant)
            XCTAssertEqual(
                window.section(for: completed),
                referenceSection(completed, now: now, calendar: calendar),
                "completed \(instant)", file: file, line: line
            )
        }
    }

    func testParityAcrossAnOrdinaryMonth() {
        assertParity(now: Fixtures.now, calendar: Fixtures.calendar)
    }

    /// Spring forward: 8 March 2026 in America/Los_Angeles is a 23-hour day.
    func testParityAcrossSpringForward() {
        assertParity(
            now: Fixtures.date(2026, 3, 8, 10, 0),
            calendar: Fixtures.calendar
        )
    }

    /// Fall back: 1 November 2026 in America/Los_Angeles is a 25-hour day.
    func testParityAcrossFallBack() {
        assertParity(
            now: Fixtures.date(2026, 11, 1, 10, 0),
            calendar: Fixtures.calendar
        )
    }

    func testParityInAnotherTimeZone() {
        let calendar = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        assertParity(
            now: Fixtures.date(2026, 9, 22, 10, 0, calendar: calendar),
            calendar: calendar
        )
    }

    /// A time zone whose offset is not a whole number of hours, where any assumption
    /// that a day boundary lands on the hour would break.
    func testParityInAHalfHourOffsetTimeZone() {
        guard let kolkata = TimeZone(identifier: "Asia/Kolkata") else {
            return XCTFail("Asia/Kolkata is missing")
        }
        let calendar = Fixtures.makeCalendar(timeZone: kolkata)
        assertParity(
            now: Fixtures.date(2026, 9, 22, 10, 0, calendar: calendar),
            calendar: calendar
        )
    }

    // MARK: - The boundaries themselves

    func testTheBoundariesAreStartOfDay() {
        let calendar = Fixtures.calendar
        let window = Sectioning.DayWindow(now: Fixtures.now, calendar: calendar)

        XCTAssertEqual(window.today, Fixtures.date(2026, 9, 22))
        XCTAssertEqual(window.tomorrow, Fixtures.date(2026, 9, 23))
        XCTAssertEqual(window.windowStart, Fixtures.date(2026, 9, 24))
        // The rolling window is seven days from today, so the eighth day starts Later.
        XCTAssertEqual(window.windowEnd, Fixtures.date(2026, 9, 30))
    }

    /// The edges, stated as rows rather than inferred from the oracle.
    func testTheExactEdges() {
        let window = Sectioning.DayWindow(now: Fixtures.now, calendar: Fixtures.calendar)
        let cases: [(Date, Section)] = [
            (Fixtures.date(2026, 9, 1), .today),            // carried forward
            (Fixtures.date(2026, 9, 22, 23, 59), .today),
            (Fixtures.date(2026, 9, 23), .tomorrow),
            (Fixtures.date(2026, 9, 23, 23, 59), .tomorrow),
            (Fixtures.date(2026, 9, 24), .next7),
            (Fixtures.date(2026, 9, 29, 23, 59), .next7),   // exactly seven days out
            (Fixtures.date(2026, 9, 30), .later),           // the first day past it
        ]
        for (dueAt, expected) in cases {
            XCTAssertEqual(window.section(for: Fixtures.task(dueAt: dueAt)), expected, "\(dueAt)")
        }
        XCTAssertEqual(window.section(for: Fixtures.task(dueAt: nil)), .someday)
    }

    /// A task completed today keeps its date section, dimmed and struck through, until
    /// the next day boundary. Only an earlier day's completion is Done.
    func testCompletedTodayIsNotYetDone() {
        let window = Sectioning.DayWindow(now: Fixtures.now, calendar: Fixtures.calendar)
        let today = Fixtures.task(
            dueAt: Fixtures.date(2026, 9, 22),
            completedAt: Fixtures.date(2026, 9, 22, 0, 1)
        )
        let yesterday = Fixtures.task(
            dueAt: Fixtures.date(2026, 9, 22),
            completedAt: Fixtures.date(2026, 9, 21, 23, 59)
        )
        XCTAssertEqual(window.section(for: today), .today)
        XCTAssertEqual(window.section(for: yesterday), .done)
    }
}
