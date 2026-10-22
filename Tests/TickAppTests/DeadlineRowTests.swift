import AppKit
import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// What a row with a deadline shows: the countdown or missed box in the carry badge's
/// place, and `due Fri`, `due today`, `due 3 PM` or `was due Fri` in the date column, red
/// once missed. Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles, `en_US_POSIX`.
@MainActor
final class DeadlineRowTests: XCTestCase {
    private let now = AppFixtures.now
    private let calendar = AppFixtures.calendar
    /// ICU separates the time from its meridiem with a narrow no-break space.
    private let nbsp = "\u{202F}"

    private func row(due: Date? = nil, deadline: ResolvedDate?, completed: Bool = false) -> TickTask {
        var task = AppFixtures.task("essay", dueAt: due)
        task.deadlineAt = deadline?.date
        task.deadlineHasTime = deadline?.hasTime ?? false
        if completed { task.completedAt = AppFixtures.date(2026, 9, 22, 9) }
        return task
    }

    private func allDay(_ month: Int, _ day: Int) -> ResolvedDate {
        ResolvedDate(date: AppFixtures.date(2026, month, day), hasTime: false)
    }

    private func timed(_ month: Int, _ day: Int, _ hour: Int) -> ResolvedDate {
        ResolvedDate(date: AppFixtures.date(2026, month, day, hour), hasTime: true)
    }

    private func text(_ task: TickTask) -> String { DateColumn.text(for: task, now: now, calendar: calendar) }
    private func badge(_ task: TickTask, carried: Int = 0) -> DateColumn.Badge? {
        DateColumn.badge(for: task, carriedDays: carried, now: now, calendar: calendar)
    }
    private func isRed(_ task: TickTask) -> Bool { DateColumn.isPastDue(task, now: now, calendar: calendar) }

    func testAheadCountsDownWithAnOutlinedBoxAndReadsDue() {
        let friday = row(deadline: allDay(9, 25))
        XCTAssertEqual(badge(friday), .countdown(3))
        XCTAssertEqual(text(friday), "due Fri")
        XCTAssertFalse(isRed(friday))

        let tomorrow = row(deadline: timed(9, 23, 15))
        XCTAssertEqual(badge(tomorrow), .countdown(1))
        XCTAssertEqual(text(tomorrow), "due Wed", "a weekday rather than Tomorrow, to fit beside due")
    }

    func testOnTheDayThereIsNoBoxAndTheDateSaysDueTodayOrTheTime() {
        let allDayToday = row(deadline: allDay(9, 22))
        XCTAssertNil(badge(allDayToday))
        XCTAssertEqual(text(allDayToday), "due today")
        XCTAssertFalse(isRed(allDayToday))

        let threePM = row(deadline: timed(9, 22, 15))
        XCTAssertNil(badge(threePM))
        XCTAssertEqual(text(threePM), "due 3\(nbsp)PM")
        XCTAssertFalse(isRed(threePM))
    }

    func testOnceMissedTheBoxIsRedWithTheDaysSinceAndTheDateReadsWasDue() {
        let friday = row(deadline: allDay(9, 18))
        XCTAssertEqual(badge(friday), .missed(4))
        XCTAssertEqual(text(friday), "was due Fri")
        XCTAssertTrue(isRed(friday))

        let earlierToday = row(deadline: timed(9, 22, 9))
        XCTAssertNil(badge(earlierToday), "missed earlier today: the red date says it")
        XCTAssertEqual(text(earlierToday), "was due 9\(nbsp)AM")
        XCTAssertTrue(isRed(earlierToday))

        let longAgo = row(deadline: allDay(9, 1))
        XCTAssertEqual(badge(longAgo), .missed(21))
        XCTAssertEqual(text(longAgo), "was due Sep 1", "past six days, a date rather than a weekday")
    }

    func testTheCountdownTakesTheCarrysPlace() {
        let both = row(due: AppFixtures.date(2026, 9, 22), deadline: allDay(9, 24))
        XCTAssertEqual(badge(both, carried: 5), .countdown(2))
        XCTAssertEqual(text(both), "due Thu")
        let far = row(due: AppFixtures.date(2026, 9, 22), deadline: allDay(10, 30))
        XCTAssertEqual(badge(far, carried: 5), .carry(5), "a deadline still far off leaves the carry")
        XCTAssertEqual(text(far), "Today", "and the day to do it")
    }

    func testADeadlineOnlyRowFarOffReadsItsDeadlineWithNoBox() {
        let far = row(deadline: allDay(10, 30))
        XCTAssertNil(badge(far))
        XCTAssertEqual(text(far), "due Oct 30")
    }

    func testADeadlineDueTodaySpeaksLouderThanOneAheadAndADeadlineIsNeverTheUndatedDash() {
        func emphasis(_ task: TickTask) -> DateColumn.Emphasis { DateColumn.emphasis(of: task, now: now, calendar: calendar) }
        XCTAssertEqual(emphasis(row(deadline: allDay(9, 22))), .primary)
        XCTAssertEqual(emphasis(row(deadline: timed(9, 22, 15))), .primary)
        XCTAssertEqual(emphasis(row(deadline: allDay(9, 25))), .secondary)
        XCTAssertEqual(emphasis(row(deadline: allDay(10, 30))), .secondary, "a far deadline is still a date, not a dash")
        XCTAssertEqual(emphasis(row(deadline: allDay(9, 18))), .pastDue)
        XCTAssertEqual(emphasis(row(deadline: nil)), .tertiary)
        XCTAssertEqual(emphasis(AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 24))), .secondary)
    }

    func testATickedOffRowWithADayShowsItsDay() {
        let done = row(due: AppFixtures.date(2026, 9, 22), deadline: allDay(9, 24), completed: true)
        XCTAssertEqual(text(done), "Today")
        XCTAssertEqual(text(row(deadline: allDay(9, 24), completed: true)), "due Thu", "with no day, the deadline is all it has")
    }

    /// The longest texts a deadline gives the 76 pt column fit it, at most shrunk to the
    /// column's minimum scale, in the font the column draws with.
    func testTheLongestDeadlineTextsFitTheColumn() {
        let font = NSFont.monospacedDigitSystemFont(ofSize: Theme.dateFontSize, weight: .regular)
        let longest = [
            text(row(deadline: timed(9, 22, 9).with(minute: 30))),
            text(row(deadline: allDay(9, 1))),
            text(row(deadline: ResolvedDate(date: AppFixtures.date(2025, 12, 28), hasTime: false))),
            text(row(deadline: timed(9, 22, 22).with(minute: 30))),
            text(row(deadline: allDay(11, 30))),
            text(row(deadline: ResolvedDate(date: AppFixtures.date(2027, 1, 30), hasTime: false))),
        ]
        for string in longest {
            let width = (string as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(width * Theme.dateMinimumScale, Theme.dateColumnWidth, "\(string) is \(width) pt")
        }
    }

    func testATickedOffRowNoLongerCountsDown() {
        let done = row(deadline: allDay(9, 18), completed: true)
        XCTAssertNil(badge(done))
        XCTAssertFalse(isRed(done))
        XCTAssertNil(badge(row(deadline: allDay(9, 24), completed: true)))
    }
}

private extension ResolvedDate {
    /// The same instant at `minute` past its hour.
    func with(minute: Int) -> ResolvedDate {
        ResolvedDate(date: AppFixtures.calendar.date(bySetting: .minute, value: minute, of: date) ?? date, hasTime: hasTime)
    }
}
