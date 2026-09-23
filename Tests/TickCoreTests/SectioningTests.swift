import Foundation
import XCTest
@testable import TickCore

/// Sectioning is a pure function of a task's date and the current clock.
///
/// Every test here runs on ``Fixtures/clock`` - Tuesday 22 September 2026, 10:00 in
/// America/Los_Angeles - or on another pinned clock. Nothing reads the wall clock and
/// nothing sleeps.
final class SectioningTests: XCTestCase {
    private let now = Fixtures.now
    private let calendar = Fixtures.calendar

    private func section(_ task: TickTask, now: Date? = nil, calendar: Calendar? = nil) -> Section {
        Sectioning.section(for: task, now: now ?? self.now, calendar: calendar ?? self.calendar)
    }

    // MARK: - Today absorbs the past

    func testDueTodayIsToday() {
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 9, 22))), .today)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 9, 22, 6, 0), dueHasTime: true)), .today)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 9, 22, 23, 59), dueHasTime: true)), .today)
    }

    func testEverythingFromAnEarlierDayLandsInTodayAndThereIsNoOverdueSection() {
        let yesterday = Fixtures.task(dueAt: Fixtures.date(2026, 9, 21, 9, 30), dueHasTime: true)
        let lastWeek = Fixtures.task(dueAt: Fixtures.date(2026, 9, 15))
        let lastYear = Fixtures.task(dueAt: Fixtures.date(2025, 1, 2))

        XCTAssertEqual(section(yesterday), .today)
        XCTAssertEqual(section(lastWeek), .today)
        XCTAssertEqual(section(lastYear), .today)

        XCTAssertEqual(Section.allCases.count, 6)
        XCTAssertFalse(Section.allCases.map(\.rawValue).contains("overdue"))
    }

    func testACarriedTaskSectionsIntoTodayRegardlessOfWhenItWasPlanned() {
        let carried = Fixtures.task(
            dueAt: Fixtures.date(2026, 9, 22),
            plannedFor: Fixtures.date(2026, 9, 12, 9, 0)
        )
        XCTAssertEqual(section(carried), .today)
    }

    // MARK: - Tomorrow

    func testDueTomorrowIsTomorrow() {
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 9, 23))), .tomorrow)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 9, 23, 23, 59), dueHasTime: true)), .tomorrow)
        // One minute later is the day after tomorrow, which is the window, not Tomorrow.
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 9, 24, 0, 0))), .next7)
    }

    // MARK: - The rolling window

    func testNextSevenDaysIsARollingWindowNotTheCalendarWeek() {
        // Pinned now is Tuesday 22 September. With a Monday-first calendar, "this
        // calendar week" would end on Sunday 27 September - a window built that way
        // would wrongly push Monday 28 and Tuesday 29 into Later.
        let sunday = Fixtures.task(dueAt: Fixtures.date(2026, 9, 27))
        let monday = Fixtures.task(dueAt: Fixtures.date(2026, 9, 28))
        let tuesday = Fixtures.task(dueAt: Fixtures.date(2026, 9, 29))

        XCTAssertEqual(calendar.component(.weekday, from: Fixtures.date(2026, 9, 27)), 1, "27 Sep 2026 is a Sunday")
        XCTAssertEqual(section(sunday), .next7)
        XCTAssertEqual(section(monday), .next7, "the window rolls past the calendar week boundary")
        XCTAssertEqual(section(tuesday), .next7, "seven days out is still inside the window")
    }

    func testWindowEdgesAreTwoDaysOutThroughSevenDaysOut() {
        for offset in 2...Sectioning.rollingWindowDays {
            guard let due = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else {
                return XCTFail("offset \(offset) is not representable")
            }
            XCTAssertEqual(section(Fixtures.task(dueAt: due)), .next7, "offset \(offset)")
        }
    }

    func testEightDaysOutAndBeyondIsLater() {
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 9, 30))), .later)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 10, 15))), .later)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2027, 1, 1))), .later)
    }

    func testTheWindowIsMeasuredInCalendarDaysAcrossSpringForward() {
        // Saturday 7 March 2026, the day before US spring forward (Sunday 8 March).
        // Counting 86,400-second blocks loses an hour and would call 15 March - eight
        // calendar days out - the seventh day, putting it in the window by mistake.
        let clock = FixedClock(now: Fixtures.date(2026, 3, 7, 10, 0), calendar: calendar)
        let inWindow = Fixtures.task(dueAt: Fixtures.date(2026, 3, 14))
        let pastWindow = Fixtures.task(dueAt: Fixtures.date(2026, 3, 15))

        XCTAssertEqual(section(inWindow, now: clock.now), .next7)
        XCTAssertEqual(section(pastWindow, now: clock.now), .later)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 3, 8)), now: clock.now), .tomorrow)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 3, 8, 12, 0), dueHasTime: true), now: clock.now), .tomorrow)
    }

    func testTheWindowIsMeasuredInCalendarDaysAcrossFallBack() {
        // Saturday 31 October 2026, the day before US fall back (Sunday 1 November),
        // which is a 25-hour day.
        let saturday = Fixtures.date(2026, 10, 31, 10, 0)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 11, 1)), now: saturday), .tomorrow)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 11, 2)), now: saturday), .next7)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 11, 7)), now: saturday), .next7)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 11, 8)), now: saturday), .later)

        // And from inside the long day itself.
        let sunday = Fixtures.date(2026, 11, 1, 10, 0)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 11, 1)), now: sunday), .today)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 10, 31)), now: sunday), .today)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 11, 8)), now: sunday), .next7)
        XCTAssertEqual(section(Fixtures.task(dueAt: Fixtures.date(2026, 11, 9)), now: sunday), .later)
    }

    // MARK: - Someday and Done

    func testNoDateIsSomeday() {
        XCTAssertEqual(section(Fixtures.task(dueAt: nil)), .someday)
        XCTAssertTrue(Fixtures.task(dueAt: nil).isSomeday)
    }

    func testCompletedOnAnEarlierDayIsDoneWhateverItsDate() {
        let yesterday = Fixtures.task(
            dueAt: Fixtures.date(2026, 9, 21),
            completedAt: Fixtures.date(2026, 9, 21, 17, 0)
        )
        let completedLongAgoButDueLater = Fixtures.task(
            dueAt: Fixtures.date(2026, 12, 1),
            completedAt: Fixtures.date(2026, 9, 1, 8, 0)
        )
        let completedWithNoDate = Fixtures.task(dueAt: nil, completedAt: Fixtures.date(2026, 9, 20, 8, 0))

        XCTAssertEqual(section(yesterday), .done)
        XCTAssertEqual(section(completedLongAgoButDueLater), .done)
        XCTAssertEqual(section(completedWithNoDate), .done)
    }

    func testCompletedTodayStaysExactlyWhereItIs() {
        // Completing a task does not make it disappear: it dims and stays put until the
        // next day boundary.
        let today = Fixtures.task(dueAt: Fixtures.date(2026, 9, 22), completedAt: Fixtures.date(2026, 9, 22, 9, 0))
        let tomorrow = Fixtures.task(dueAt: Fixtures.date(2026, 9, 23), completedAt: Fixtures.date(2026, 9, 22, 9, 0))
        let someday = Fixtures.task(dueAt: nil, completedAt: Fixtures.date(2026, 9, 22, 9, 0))
        let later = Fixtures.task(dueAt: Fixtures.date(2026, 10, 30), completedAt: Fixtures.date(2026, 9, 22, 9, 59))

        XCTAssertEqual(section(today), .today)
        XCTAssertEqual(section(tomorrow), .tomorrow)
        XCTAssertEqual(section(someday), .someday)
        XCTAssertEqual(section(later), .later)
    }

    func testCompletedJustAfterMidnightIsStillTodaysWork() {
        let task = Fixtures.task(dueAt: Fixtures.date(2026, 9, 22), completedAt: Fixtures.date(2026, 9, 22, 0, 1))
        XCTAssertEqual(section(task), .today)

        let oneMinuteEarlier = Fixtures.task(
            dueAt: Fixtures.date(2026, 9, 22),
            completedAt: Fixtures.date(2026, 9, 21, 23, 59)
        )
        XCTAssertEqual(section(oneMinuteEarlier), .done)
    }

    // MARK: - Grouping

    func testGroupSortsBySortKeyOnlyAndOmitsEmptySections() {
        let a = Fixtures.task(title: "a", dueAt: Fixtures.date(2026, 9, 22), sortKey: 3072)
        let b = Fixtures.task(title: "b", dueAt: Fixtures.date(2026, 9, 22, 8, 0), dueHasTime: true, sortKey: 1024)
        let c = Fixtures.task(title: "c", dueAt: Fixtures.date(2026, 9, 22), sortKey: 2048)
        let someday = Fixtures.task(title: "d", dueAt: nil, sortKey: 0)

        let grouped = Sectioning.group([a, b, c, someday], now: now, calendar: calendar)

        XCTAssertEqual(grouped[.today]?.map(\.title), ["b", "c", "a"])
        XCTAssertEqual(grouped[.someday]?.map(\.title), ["d"])
        XCTAssertNil(grouped[.tomorrow])
        XCTAssertNil(grouped[.next7])
        XCTAssertNil(grouped[.later])
        XCTAssertNil(grouped[.done])
    }

    func testGroupIsTotalAndDeterministicWhenSortKeysTie() {
        let early = Fixtures.task(
            title: "early",
            dueAt: Fixtures.date(2026, 9, 23),
            sortKey: 512,
            createdAt: Fixtures.date(2026, 9, 20, 8, 0)
        )
        let late = Fixtures.task(
            title: "late",
            dueAt: Fixtures.date(2026, 9, 23),
            sortKey: 512,
            createdAt: Fixtures.date(2026, 9, 21, 8, 0)
        )

        let forwards = Sectioning.group([early, late], now: now, calendar: calendar)[.tomorrow]
        let backwards = Sectioning.group([late, early], now: now, calendar: calendar)[.tomorrow]

        XCTAssertEqual(forwards?.map(\.title), ["early", "late"])
        XCTAssertEqual(backwards?.map(\.title), ["early", "late"])
    }

    func testGroupPlacesEveryTaskInExactlyOneSection() {
        let tasks = [
            Fixtures.task(dueAt: Fixtures.date(2026, 9, 10)),
            Fixtures.task(dueAt: Fixtures.date(2026, 9, 22)),
            Fixtures.task(dueAt: Fixtures.date(2026, 9, 23)),
            Fixtures.task(dueAt: Fixtures.date(2026, 9, 26)),
            Fixtures.task(dueAt: Fixtures.date(2026, 11, 26)),
            Fixtures.task(dueAt: nil),
            Fixtures.task(dueAt: Fixtures.date(2026, 9, 19), completedAt: Fixtures.date(2026, 9, 19, 10, 0)),
        ]

        let grouped = Sectioning.group(tasks, now: now, calendar: calendar)
        XCTAssertEqual(grouped.values.reduce(0) { $0 + $1.count }, tasks.count)
        XCTAssertEqual(Set(grouped.values.flatMap { $0 }.map(\.id)).count, tasks.count)
        XCTAssertEqual(Set(grouped.keys), Set(Section.allCases))
    }

    func testEmptyInputGroupsToNothing() {
        XCTAssertTrue(Sectioning.group([], now: now, calendar: calendar).isEmpty)
    }

    // MARK: - Drop dates

    func testDropDatesAreStartOfDayAndMatchTheSectionTheyLandIn() {
        let expected: [Section: Date?] = [
            .today: Fixtures.date(2026, 9, 22),
            .tomorrow: Fixtures.date(2026, 9, 23),
            .next7: Fixtures.date(2026, 9, 24),
            .later: Fixtures.date(2026, 9, 30),
            .someday: nil,
            .done: nil,
        ]

        for section in Section.allCases {
            let dropped = Sectioning.dropDate(for: section, now: now, calendar: calendar)
            XCTAssertEqual(dropped, expected[section] ?? nil, "drop date for \(section.rawValue)")

            guard let dropped else { continue }
            XCTAssertEqual(dropped, calendar.startOfDay(for: dropped), "\(section.rawValue) must drop to an all-day date")
            XCTAssertEqual(
                Sectioning.section(for: Fixtures.task(dueAt: dropped), now: now, calendar: calendar),
                section,
                "a row dropped under \(section.rawValue) must stay there"
            )
        }
    }

    func testDoneIsNotADropTarget() {
        XCTAssertFalse(Section.done.acceptsDrop)
        XCTAssertNil(Sectioning.dropDate(for: .done, now: now, calendar: calendar))
    }

    func testDropDatesSurviveSpringForward() {
        let dayBefore = Fixtures.date(2026, 3, 7, 23, 30)
        XCTAssertEqual(Sectioning.dropDate(for: .tomorrow, now: dayBefore, calendar: calendar), Fixtures.date(2026, 3, 8))
        XCTAssertEqual(Sectioning.dropDate(for: .next7, now: dayBefore, calendar: calendar), Fixtures.date(2026, 3, 9))
        XCTAssertEqual(Sectioning.dropDate(for: .later, now: dayBefore, calendar: calendar), Fixtures.date(2026, 3, 15))
    }

    // MARK: - Header dates

    func testHeaderDates() {
        XCTAssertEqual(Sectioning.headerDate(for: .today, now: now, calendar: calendar), Fixtures.date(2026, 9, 22))
        XCTAssertEqual(Sectioning.headerDate(for: .tomorrow, now: now, calendar: calendar), Fixtures.date(2026, 9, 23))
        XCTAssertNil(Sectioning.headerDate(for: .next7, now: now, calendar: calendar))
        XCTAssertNil(Sectioning.headerDate(for: .later, now: now, calendar: calendar))
        XCTAssertNil(Sectioning.headerDate(for: .someday, now: now, calendar: calendar))
        XCTAssertNil(Sectioning.headerDate(for: .done, now: now, calendar: calendar))
    }

    // MARK: - Past due

    func testPastDueIsOnlyForATimedOpenTaskWhoseHourHasPassedToday() {
        let passed = Fixtures.task(dueAt: Fixtures.date(2026, 9, 22, 9, 30), dueHasTime: true)
        XCTAssertTrue(Sectioning.isPastDue(passed, now: now, calendar: calendar))

        let comingUp = Fixtures.task(dueAt: Fixtures.date(2026, 9, 22, 10, 1), dueHasTime: true)
        XCTAssertFalse(Sectioning.isPastDue(comingUp, now: now, calendar: calendar))

        let exactlyNow = Fixtures.task(dueAt: now, dueHasTime: true)
        XCTAssertFalse(Sectioning.isPastDue(exactlyNow, now: now, calendar: calendar))

        let allDay = Fixtures.task(dueAt: Fixtures.date(2026, 9, 22, 9, 30), dueHasTime: false)
        XCTAssertFalse(Sectioning.isPastDue(allDay, now: now, calendar: calendar), "all-day rows never go red")

        let completed = Fixtures.task(
            dueAt: Fixtures.date(2026, 9, 22, 9, 30),
            dueHasTime: true,
            completedAt: Fixtures.date(2026, 9, 22, 9, 45)
        )
        XCTAssertFalse(Sectioning.isPastDue(completed, now: now, calendar: calendar))

        let yesterday = Fixtures.task(dueAt: Fixtures.date(2026, 9, 21, 9, 30), dueHasTime: true)
        XCTAssertFalse(Sectioning.isPastDue(yesterday, now: now, calendar: calendar), "red is a today-only treatment")

        XCTAssertFalse(Sectioning.isPastDue(Fixtures.task(dueAt: nil), now: now, calendar: calendar))
    }

    func testPastDueUsesTheCalendarDayNotATwentyFourHourWindow() {
        // 03:00 on the day of spring forward: 23:30 the night before is less than 24
        // hours earlier but belongs to yesterday, so it is not a red row.
        let duringShortDay = Fixtures.date(2026, 3, 8, 3, 0)
        let lastNight = Fixtures.task(dueAt: Fixtures.date(2026, 3, 7, 23, 30), dueHasTime: true)
        XCTAssertFalse(Sectioning.isPastDue(lastNight, now: duringShortDay, calendar: calendar))

        let thisMorning = Fixtures.task(dueAt: Fixtures.date(2026, 3, 8, 1, 30), dueHasTime: true)
        XCTAssertTrue(Sectioning.isPastDue(thisMorning, now: duringShortDay, calendar: calendar))
    }

    // MARK: - Timezone independence

    func testSectionsAreComputedInTheSuppliedCalendarsTimezone() {
        // 23:30 in Los Angeles on 22 September is already 08:30 on 23 September in Berlin.
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        let lateNight = Fixtures.date(2026, 9, 22, 23, 30)
        let task = Fixtures.task(dueAt: lateNight, dueHasTime: true)

        XCTAssertEqual(Sectioning.section(for: task, now: lateNight, calendar: calendar), .today)
        XCTAssertEqual(Sectioning.section(for: task, now: lateNight, calendar: berlin), .today)

        let losAngelesTomorrow = Fixtures.date(2026, 9, 23, 12, 0)
        XCTAssertEqual(
            Sectioning.section(for: Fixtures.task(dueAt: losAngelesTomorrow), now: lateNight, calendar: calendar),
            .tomorrow
        )
        XCTAssertEqual(
            Sectioning.section(for: Fixtures.task(dueAt: losAngelesTomorrow), now: lateNight, calendar: berlin),
            .today,
            "in Berlin that instant is already today"
        )
    }
}
