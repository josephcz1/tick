import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The fixed-width date column's text, which is a pure function of the task and the
/// injected clock.
///
/// Every case is pinned to Tuesday 22 September 2026, 10:00 America/Los_Angeles, in
/// `en_US_POSIX`; nothing here reads the wall clock. The expected strings are in that
/// locale's order (`Oct 15`, not `15 Oct`) precisely because the column is localized -
/// the rule under test is which *components* appear, never a hard-coded arrangement.
@MainActor
final class DateColumnTests: XCTestCase {
    private let now = AppFixtures.now
    private let calendar = AppFixtures.calendar

    /// ICU separates the time from its meridiem with a narrow no-break space, not a
    /// plain one. Spelling it out keeps a failure legible instead of "9 AM" != "9 AM".
    private let nbsp = "\u{202F}"

    private func text(_ task: TickTask) -> String {
        DateColumn.text(for: task, now: now, calendar: calendar)
    }

    // MARK: - All day

    /// No date means nothing in the column: no dash, no badge.
    func testNoDateShowsNothing() {
        XCTAssertEqual(text(AppFixtures.task("read chapter 5")), "")
    }

    func testAllDayToday() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22))
        XCTAssertEqual(text(task), "Today")
    }

    func testAllDayTomorrow() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 23))
        XCTAssertEqual(text(task), "Tomorrow")
    }

    /// Inside 2...6 days the weekday is unambiguous, so it reads better than a date.
    func testAllDayInsideTheWeekIsAWeekday() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 25))
        XCTAssertEqual(text(task), "Fri")
    }

    /// At exactly 7 days the weekday repeats today's, which would read as "this coming
    /// Tuesday" for a task a week out. It falls through to a date instead.
    func testSevenDaysOutIsADateNotAWeekday() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 29))
        XCTAssertEqual(text(task), "Sep 29")
    }

    func testAllDayBeyondTheWeekIsADayAndMonth() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 10, 15))
        XCTAssertEqual(text(task), "Oct 15")
    }

    /// Next year has to say so, or 15 October reads as three weeks away.
    func testYearRollover() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2027, 10, 15))
        XCTAssertEqual(text(task), "Oct 15, 27")
    }

    /// A task not yet carried forward is still in the past. It must not fall out into a
    /// weekday or a negative case.
    func testAPastDateFallsThroughToADate() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 19))
        XCTAssertEqual(text(task), "Sep 19")
    }

    // MARK: - Timed

    /// Due today, the day is dropped: the Today header already said it, and dropping it
    /// is what keeps the red past-time case inside the 76 pt column.
    func testTimedTodayDropsTheDay() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22, 15, 0), hasTime: true)
        XCTAssertEqual(text(task), "3\(nbsp)PM")
    }

    func testOnTheHourDropsTheMinutes() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22, 9, 0), hasTime: true)
        XCTAssertEqual(text(task), "9\(nbsp)AM")
    }

    func testOffTheHourKeepsTheMinutes() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22, 9, 30), hasTime: true)
        XCTAssertEqual(text(task), "9:30\(nbsp)AM")
    }

    /// Timed and not today: an abbreviated weekday, never the word Tomorrow, because
    /// "Tomorrow 3 PM" does not fit 76 pt.
    func testTimedTomorrowUsesTheWeekdayNotTheWord() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 23, 18, 0), hasTime: true)
        XCTAssertEqual(text(task), "Wed 6\(nbsp)PM")
    }

    func testTimedBeyondTheWeek() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 10, 15, 14, 30), hasTime: true)
        XCTAssertEqual(text(task), "Oct 15 2:30\(nbsp)PM")
    }

    // MARK: - Headers

    /// Only the two single-day sections resolve to a date. The rest span a range or have
    /// none at all.
    func testHeaderDates() {
        XCTAssertEqual(DateColumn.headerText(for: .today, now: now, calendar: calendar), "Tue, Sep 22")
        XCTAssertEqual(DateColumn.headerText(for: .tomorrow, now: now, calendar: calendar), "Wed, Sep 23")
        for section in [TickCore.Section.next7, .later, .undated] {
            XCTAssertNil(DateColumn.headerText(for: section, now: now, calendar: calendar))
        }
    }

    func testCarryText() {
        // Just the number: an arrow glyph read as "repeats".
        XCTAssertEqual(DateColumn.carryText(days: 3), "3")
        XCTAssertEqual(DateColumn.carryText(days: 12), "12")
    }

    /// Pale yellow at one day, a step warmer every day, red from a week on.
    func testCarryHeatRampsFromYellowToRedOverAWeek() {
        XCTAssertEqual(Theme.carryHeat(days: 1), 0)
        XCTAssertEqual(Theme.carryHeat(days: 4), 0.5)
        XCTAssertEqual(Theme.carryHeat(days: Theme.carryRedDays), 1)
        XCTAssertEqual(Theme.carryHeat(days: 30), 1)
        let ramp = (1...Theme.carryRedDays).map { Theme.carryHeat(days: $0) }
        XCTAssertEqual(ramp, ramp.sorted())
        XCTAssertEqual(Set(ramp).count, ramp.count, "every day up to red is its own step")
    }

    // MARK: - Time zones

    /// The column is keyed off the injected calendar, not the process time zone: "today"
    /// means today *where the calendar says you are*. 22 Sep 18:00 PDT is 23 Sep 13:00 in
    /// Auckland - but so is `now`, so the task is still due today there and the day is
    /// still dropped. Both the clock and the due date move together, which is the whole
    /// point of routing every comparison through one calendar.
    func testTheColumnFollowsTheInjectedTimeZone() {
        let task = AppFixtures.task(
            "a",
            dueAt: AppFixtures.date(2026, 9, 22, 18, 0),
            hasTime: true
        )

        var auckland = AppFixtures.calendar
        auckland.timeZone = TimeZone(identifier: "Pacific/Auckland") ?? .gmt

        XCTAssertEqual(DateColumn.text(for: task, now: now, calendar: calendar), "6\(nbsp)PM")
        XCTAssertEqual(DateColumn.text(for: task, now: now, calendar: auckland), "1\(nbsp)PM")
    }

    /// A westward hop: the same instant is a day *earlier* in Honolulu, so a task due at
    /// 22 Sep 01:00 PDT is still 21 Sep there and reads as a past date rather than Today.
    func testAWestwardTimeZoneHop() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22, 1, 0))

        var honolulu = AppFixtures.calendar
        honolulu.timeZone = TimeZone(identifier: "Pacific/Honolulu") ?? .gmt

        XCTAssertEqual(DateColumn.text(for: task, now: now, calendar: calendar), "Today")
        XCTAssertEqual(DateColumn.text(for: task, now: now, calendar: honolulu), "Sep 21")
    }
}

// MARK: - 24-hour locales

/// The minutes are only dropped where the locale leaves a meridiem behind.
///
/// `en_GB` writes 24-hour times, so `15:00` must stay `15:00`: dropping the minutes
/// leaves `15`, which in a column that also holds `15 Oct` reads as a day of the month,
/// and `Wed 18` reads as a date outright. This was visible in the running app before it
/// was fixed.
@MainActor
final class DateColumnTwentyFourHourTests: XCTestCase {
    private let now = AppFixtures.now

    private var calendar: Calendar {
        var calendar = AppFixtures.calendar
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }

    private func text(_ task: TickTask) -> String {
        DateColumn.text(for: task, now: now, calendar: calendar)
    }

    func testOnTheHourKeepsTheMinutes() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22, 15, 0), hasTime: true)
        XCTAssertEqual(text(task), "15:00")
    }

    func testOffTheHourIsUnchanged() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22, 23, 30), hasTime: true)
        XCTAssertEqual(text(task), "23:30")
    }

    /// The one that read as a date.
    func testAWeekdayAndAnHourIsNeverJustTwoNumbers() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 23, 18, 0), hasTime: true)
        XCTAssertEqual(text(task), "Wed 18:00")
    }

    /// The 12-hour locale still drops them, because `3 PM` is unmistakably a time.
    func testATwelveHourLocaleStillDropsTheMinutes() {
        var us = AppFixtures.calendar
        us.locale = Locale(identifier: "en_US")
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22, 15, 0), hasTime: true)
        XCTAssertEqual(DateColumn.text(for: task, now: now, calendar: us), "3\u{202F}PM")
    }

    /// Midnight is the worst case in either locale: a bare `12` or a bare `0`.
    func testMidnightIsStillATime() {
        let task = AppFixtures.task("a", dueAt: AppFixtures.date(2026, 9, 22, 0, 0), hasTime: true)
        XCTAssertEqual(text(task), "00:00")
    }
}
