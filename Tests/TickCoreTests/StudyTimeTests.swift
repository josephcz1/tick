import Foundation
import XCTest
@testable import TickCore

/// The day maths: a session's length, a day's study time as each session's time inside it,
/// weeks from Monday to Sunday, months and all time, time by class and by kind, a day's
/// sessions, the week graphic's blocks and hour axis, and the one way a time is written.
/// Every rule runs on an injected clock and a pinned calendar, across midnight, both DST
/// changes and a westward timezone hop.
@MainActor
final class StudyTimeTests: XCTestCase {
    private let calendar = Fixtures.calendar

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        Fixtures.date(year, month, day, hour, minute)
    }

    private func session(
        _ tag: String? = "history", _ kind: StudySession.Kind = .study, from start: Date, to end: Date?
    ) -> StudySession {
        StudySession(pageTag: tag, kind: kind, startedAt: start, endedAt: end, createdAt: start, updatedAt: start)
    }

    private let hour: TimeInterval = 3_600
    private func minutes(_ count: Double) -> TimeInterval { count * 60 }

    private func dayTime(_ sessions: [StudySession], on day: Date, now: Date = Fixtures.now, calendar: Calendar = Fixtures.calendar) -> TimeInterval {
        StudyTime.total(of: sessions, in: .day(containing: day), now: now, calendar: calendar)
    }

    // MARK: - A session's length

    func testASessionsLengthIsItsEndLessItsStart() {
        let ended = session(from: date(2026, 9, 22, 14, 10), to: date(2026, 9, 22, 14, 55))
        XCTAssertEqual(ended.length(now: date(2026, 9, 30)), minutes(45), "an ended session ignores the clock")
        XCTAssertEqual(ended.end(now: date(2026, 9, 30)), date(2026, 9, 22, 14, 55))
    }

    func testARunningSessionsLengthGrowsWithTheClock() {
        let running = session(from: date(2026, 9, 22, 9, 0), to: nil)
        XCTAssertEqual(running.length(now: date(2026, 9, 22, 9, 0)), 0)
        XCTAssertEqual(running.length(now: date(2026, 9, 22, 9, 42)), minutes(42))
        XCTAssertEqual(running.length(now: date(2026, 9, 23, 9, 0)), 24 * hour)
        XCTAssertEqual(running.end(now: date(2026, 9, 22, 10, 0)), date(2026, 9, 22, 10, 0))
    }

    func testALengthIsNeverLessThanNothing() {
        // The other Mac's clock ahead of this one's: its running session starts in this
        // Mac's future.
        let ahead = session(from: date(2026, 9, 22, 11, 0), to: nil)
        XCTAssertEqual(ahead.length(now: date(2026, 9, 22, 10, 0)), 0)
        XCTAssertEqual(dayTime([ahead], on: date(2026, 9, 22), now: date(2026, 9, 22, 10, 0)), 0)
    }

    // MARK: - Days

    func testASessionAcrossMidnightCountsOnBothDays() {
        let late = session(from: date(2026, 9, 22, 23, 0), to: date(2026, 9, 23, 1, 30))
        XCTAssertEqual(dayTime([late], on: date(2026, 9, 22, 12)), hour)
        XCTAssertEqual(dayTime([late], on: date(2026, 9, 23, 12)), 1.5 * hour)
        XCTAssertEqual(dayTime([late], on: date(2026, 9, 24, 12)), 0)
        XCTAssertEqual(dayTime([late], on: date(2026, 9, 21, 12)), 0)
    }

    func testADaysTimeSumsEverySessionInsideIt() {
        let sessions = [
            session(from: date(2026, 9, 21, 22, 0), to: date(2026, 9, 22, 0, 30)),
            session("math", .homework, from: date(2026, 9, 22, 9, 0), to: date(2026, 9, 22, 9, 50)),
            session(nil, from: date(2026, 9, 22, 13, 0), to: date(2026, 9, 22, 13, 25)),
            session(from: date(2026, 9, 23, 8, 0), to: date(2026, 9, 23, 9, 0)),
        ]
        XCTAssertEqual(dayTime(sessions, on: date(2026, 9, 22)), minutes(30 + 50 + 25))
    }

    func testTheRunningSessionCountsLiveAcrossMidnight() {
        let running = session(from: date(2026, 9, 22, 23, 0), to: nil)
        let now = date(2026, 9, 23, 0, 30)
        XCTAssertEqual(dayTime([running], on: date(2026, 9, 22), now: now), hour)
        XCTAssertEqual(dayTime([running], on: date(2026, 9, 23), now: now), minutes(30))
        XCTAssertEqual(dayTime([running], on: date(2026, 9, 23), now: now.addingTimeInterval(minutes(10))), minutes(40))
    }

    func testTheDayDSTStartsIsTwentyThreeHoursAndCountsRealTime() {
        // Los Angeles springs forward at 2 AM on Sunday 8 March 2026: 2:00 to 3:00 never happens.
        let spring = date(2026, 3, 8, 12)
        XCTAssertEqual(StudyPeriod.day(containing: spring).interval(in: calendar)?.duration, 23 * hour)
        let acrossTheJump = session(from: date(2026, 3, 8, 1, 30), to: date(2026, 3, 8, 3, 30))
        XCTAssertEqual(acrossTheJump.length(now: spring), hour, "an hour on the clock is skipped, not studied")
        XCTAssertEqual(dayTime([acrossTheJump], on: spring, now: spring), hour)
        let allDay = session(from: date(2026, 3, 7, 22, 0), to: date(2026, 3, 9, 2, 0))
        XCTAssertEqual(dayTime([allDay], on: spring, now: date(2026, 3, 10)), 23 * hour)
        XCTAssertEqual(dayTime([allDay], on: date(2026, 3, 7), now: date(2026, 3, 10)), 2 * hour)
        XCTAssertEqual(dayTime([allDay], on: date(2026, 3, 9), now: date(2026, 3, 10)), 2 * hour)
    }

    func testTheDayDSTEndsIsTwentyFiveHoursAndCountsRealTime() {
        // Los Angeles falls back at 2 AM on Sunday 1 November 2026: 1:00 to 2:00 happens twice.
        let autumn = date(2026, 11, 1, 12)
        XCTAssertEqual(StudyPeriod.day(containing: autumn).interval(in: calendar)?.duration, 25 * hour)
        let acrossTheRepeat = session(from: date(2026, 11, 1, 0, 30), to: date(2026, 11, 1, 2, 30))
        XCTAssertEqual(acrossTheRepeat.length(now: autumn), 3 * hour, "the repeated hour is studied twice")
        XCTAssertEqual(dayTime([acrossTheRepeat], on: autumn, now: autumn), 3 * hour)
        let allDay = session(from: date(2026, 10, 31, 23, 0), to: date(2026, 11, 2, 1, 0))
        XCTAssertEqual(dayTime([allDay], on: autumn, now: date(2026, 11, 3)), 25 * hour)
    }

    /// The days follow the Mac's current timezone: flying west moves midnight, and with it
    /// which day a late session counts on.
    func testAWestwardHopMovesTheDaysWithTheClock() {
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        // 23:30 to 00:30 in Berlin is 14:30 to 15:30 in Los Angeles.
        let start = Fixtures.date(2026, 9, 22, 23, 30, calendar: berlin)
        let late = session(from: start, to: start.addingTimeInterval(hour))
        let now = start.addingTimeInterval(2 * hour)

        XCTAssertEqual(dayTime([late], on: start, now: now, calendar: berlin), minutes(30))
        XCTAssertEqual(dayTime([late], on: start.addingTimeInterval(hour), now: now, calendar: berlin), minutes(30))
        XCTAssertEqual(dayTime([late], on: start, now: now, calendar: calendar), hour, "one afternoon in Los Angeles")

        // A session running while the Mac flies west counts every second, on the days the
        // clock now keeps.
        let running = session(from: start, to: nil)
        let landed = start.addingTimeInterval(12 * hour)
        XCTAssertEqual(StudyTime.total(of: [running], in: .allTime, now: landed, calendar: calendar), 12 * hour)
        XCTAssertEqual(dayTime([running], on: start, now: landed, calendar: calendar), 9.5 * hour, "14:30 to midnight")
        XCTAssertEqual(dayTime([running], on: landed, now: landed, calendar: calendar), 2.5 * hour, "midnight to 02:30")
    }

    func testTheStoresDaysFollowItsClocksTimezone() async throws {
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        let start = Fixtures.date(2026, 9, 22, 23, 30, calendar: berlin)
        let store = TaskStore(clock: FixedClock(now: start.addingTimeInterval(2 * hour), calendar: berlin))
        store.upsertSession(session(from: start, to: start.addingTimeInterval(hour)))
        XCTAssertEqual(store.studyTime(in: .day(containing: store.now)), minutes(30))
        store.clock = FixedClock(now: store.now, calendar: calendar)
        XCTAssertEqual(store.studyTime(in: .day(containing: store.now)), hour)
    }

    // MARK: - Weeks, months and all time

    func testAWeekRunsMondayToSundayWhateverTheCalendarsFirstWeekday() {
        var sundayFirst = calendar
        sundayFirst.firstWeekday = 1
        let week = StudyPeriod.week(containing: date(2026, 9, 22)).interval(in: sundayFirst)
        XCTAssertEqual(week, DateInterval(start: date(2026, 9, 21), end: date(2026, 9, 28)))
        XCTAssertEqual(StudyPeriod.week(containing: date(2026, 9, 27, 23, 59)).interval(in: sundayFirst)?.start, date(2026, 9, 21),
                       "Sunday ends the week")
        XCTAssertEqual(StudyPeriod.week(containing: date(2026, 9, 21, 0, 0)).interval(in: sundayFirst)?.start, date(2026, 9, 21))

        let sessions = [
            session(from: date(2026, 9, 20, 20, 0), to: date(2026, 9, 20, 21, 0)),
            session(from: date(2026, 9, 21, 9, 0), to: date(2026, 9, 21, 10, 0)),
            session(from: date(2026, 9, 27, 23, 30), to: date(2026, 9, 28, 0, 45)),
        ]
        XCTAssertEqual(StudyTime.total(of: sessions, in: .week(containing: date(2026, 9, 22)), now: date(2026, 10, 1), calendar: sundayFirst),
                       hour + minutes(30), "Monday's hour and Sunday's last half hour")
    }

    func testAWeekAcrossTheChangeBackIsOneHundredAndSixtyNineHours() {
        let week = StudyPeriod.week(containing: date(2026, 11, 1, 12)).interval(in: calendar)
        XCTAssertEqual(week?.start, date(2026, 10, 26))
        XCTAssertEqual(week?.duration, 169 * hour)
        XCTAssertEqual(StudyPeriod.week(containing: date(2026, 3, 8, 12)).interval(in: calendar)?.duration, 167 * hour)
    }

    func testTheTotalsAreTodayThisWeekThisMonthAndAllTime() {
        let now = date(2026, 9, 22, 10, 0)
        let sessions = [
            session(from: date(2026, 8, 31, 23, 0), to: date(2026, 9, 1, 1, 0)),     // 1h in August, 1h in September
            session(from: date(2026, 9, 14, 9, 0), to: date(2026, 9, 14, 11, 0)),    // last week
            session(from: date(2026, 9, 20, 23, 30), to: date(2026, 9, 21, 0, 30)),  // Sunday into Monday
            session(from: date(2026, 9, 21, 15, 0), to: date(2026, 9, 21, 16, 15)),  // Monday
            session(from: date(2026, 9, 22, 8, 0), to: date(2026, 9, 22, 9, 0)),     // today
            session(from: date(2026, 9, 22, 9, 30), to: nil),                         // running today
        ]
        let totals = StudyTime.totals(of: sessions, now: now, calendar: calendar)
        XCTAssertEqual(totals.today, hour + minutes(30))
        XCTAssertEqual(totals.week, minutes(30) + minutes(75) + hour + minutes(30))
        XCTAssertEqual(totals.month, hour + 2 * hour + hour + minutes(75) + hour + minutes(30))
        XCTAssertEqual(totals.allTime, 2 * hour + 2 * hour + hour + minutes(75) + hour + minutes(30))

        for (total, period) in [(totals.today, StudyPeriod.day(containing: now)), (totals.week, .week(containing: now)),
                                (totals.month, .month(containing: now)), (totals.allTime, .allTime)] {
            XCTAssertEqual(StudyTime.total(of: sessions, in: period, now: now, calendar: calendar), total, "\(period)")
        }
        let later = StudyTime.totals(of: sessions, now: now.addingTimeInterval(minutes(10)), calendar: calendar)
        XCTAssertEqual(later.today - totals.today, minutes(10), "the running session counts live")
        XCTAssertEqual(later.allTime - totals.allTime, minutes(10))
    }

    // MARK: - By class and by kind

    func testTimeByClassIsLargestFirstAndCountsOnlyThePeriod() {
        let now = date(2026, 9, 22, 23, 0)
        let sessions = [
            session("math", from: date(2026, 9, 22, 9, 0), to: date(2026, 9, 22, 9, 30)),
            session("history", from: date(2026, 9, 22, 10, 0), to: date(2026, 9, 22, 11, 0)),
            session("history", .homework, from: date(2026, 9, 21, 23, 0), to: date(2026, 9, 22, 0, 30)),
            session(nil, from: date(2026, 9, 22, 13, 0), to: date(2026, 9, 22, 13, 30)),
            session("art", from: date(2026, 9, 22, 14, 0), to: date(2026, 9, 22, 14, 30)),
            session("biology", from: date(2026, 9, 20, 14, 0), to: date(2026, 9, 20, 18, 0)),
        ]
        XCTAssertEqual(StudyTime.byClass(of: sessions, in: .day(containing: now), now: now, calendar: calendar), [
            ClassTime(pageTag: "history", time: minutes(90)),
            ClassTime(pageTag: "art", time: minutes(30)),
            ClassTime(pageTag: "math", time: minutes(30)),
            ClassTime(pageTag: nil, time: minutes(30)),
        ], "only the half hour after midnight of the late session; biology had none today")
        XCTAssertEqual(StudyTime.byClass(of: sessions, in: .allTime, now: now, calendar: calendar).first,
                       ClassTime(pageTag: "biology", time: 4 * hour))
    }

    func testTimeByKindSplitsHomeworkFromStudy() {
        let now = date(2026, 9, 22, 23, 0)
        let sessions = [
            session("math", .homework, from: date(2026, 9, 22, 9, 0), to: date(2026, 9, 22, 9, 40)),
            session("math", .study, from: date(2026, 9, 22, 10, 0), to: date(2026, 9, 22, 11, 0)),
            session(nil, .homework, from: date(2026, 9, 22, 22, 0), to: nil),
            session("history", .study, from: date(2026, 9, 1, 10, 0), to: date(2026, 9, 1, 12, 0)),
        ]
        XCTAssertEqual(StudyTime.byKind(of: sessions, in: .day(containing: now), now: now, calendar: calendar),
                       KindTime(homework: minutes(40) + hour, study: hour))
        XCTAssertEqual(StudyTime.byKind(of: sessions, in: .month(containing: now), now: now, calendar: calendar),
                       KindTime(homework: minutes(100), study: 3 * hour))
    }

    // MARK: - A day's sessions

    func testADaysSessionsAreNewestFirstAndIncludeOnesAcrossMidnight() {
        let now = date(2026, 9, 23, 12, 0)
        let fromYesterday = session(from: date(2026, 9, 21, 23, 0), to: date(2026, 9, 22, 0, 20))
        let morning = session(from: date(2026, 9, 22, 9, 0), to: date(2026, 9, 22, 10, 0))
        let evening = session(from: date(2026, 9, 22, 19, 0), to: date(2026, 9, 22, 20, 0))
        let intoTomorrow = session(from: date(2026, 9, 22, 23, 30), to: date(2026, 9, 23, 0, 45))
        let endsAtMidnight = session(from: date(2026, 9, 21, 22, 0), to: date(2026, 9, 22, 0, 0))
        let running = session(from: date(2026, 9, 23, 11, 0), to: nil)
        let all = [morning, running, fromYesterday, intoTomorrow, evening, endsAtMidnight]
        XCTAssertEqual(StudyTime.sessions(of: all, on: date(2026, 9, 22, 15), now: now, calendar: calendar),
                       [intoTomorrow, evening, morning, fromYesterday], "a session ending at midnight has no time in the day after")
        XCTAssertEqual(StudyTime.sessions(of: all, on: now, now: now, calendar: calendar), [running, intoTomorrow])
    }

    // MARK: - The store's reads

    func testAPagesWeekTotalCountsOnlyItsSessions() {
        let store = TaskStore(clock: Fixtures.clock)
        for session in [
            session("history", from: date(2026, 9, 21, 9, 0), to: date(2026, 9, 21, 10, 0)),
            session("history", .homework, from: date(2026, 9, 22, 8, 0), to: date(2026, 9, 22, 8, 20)),
            session("history", from: date(2026, 9, 22, 9, 50), to: nil),
            session("history", from: date(2026, 9, 18, 9, 0), to: date(2026, 9, 18, 12, 0)),
            session("math", from: date(2026, 9, 21, 12, 0), to: date(2026, 9, 21, 14, 0)),
            session(nil, from: date(2026, 9, 21, 15, 0), to: date(2026, 9, 21, 16, 0)),
        ] {
            store.upsertSession(session)
        }
        let week = StudyPeriod.week(containing: store.now)
        XCTAssertEqual(store.studyTime(ofPage: "history", in: week), hour + minutes(20) + minutes(10))
        XCTAssertEqual(store.studyTime(ofPage: "math", in: week), 2 * hour)
        XCTAssertEqual(store.studyTime(ofPage: "art", in: week), 0)
        XCTAssertEqual(store.studyTime(in: week), hour + minutes(30) + 2 * hour + hour)
        XCTAssertEqual(store.studySessions(on: store.now).count, 2)
        XCTAssertEqual(store.studyTimeByClass(in: week).map(\.pageTag), ["math", "history", nil])
        XCTAssertEqual(store.studyTimeByKind(in: week), KindTime(homework: minutes(20), study: 4 * hour + minutes(10)))
        XCTAssertEqual(store.studyTotals().week, store.studyTime(in: week))
        XCTAssertEqual(store.studyWeek(containing: store.now).blocks.count, 5)
    }

    // MARK: - The week graphic

    func testTheWeekGraphicPlacesEachSessionInItsDaysColumn() {
        let now = date(2026, 9, 26, 12, 0)
        let monday = session("math", .homework, from: date(2026, 9, 21, 18, 20), to: date(2026, 9, 21, 19, 5))
        let wednesday = session(from: date(2026, 9, 23, 20, 45), to: date(2026, 9, 23, 21, 10))
        let lastWeek = session(from: date(2026, 9, 20, 20, 0), to: date(2026, 9, 20, 21, 0))
        let nextWeek = session(from: date(2026, 9, 28, 20, 0), to: date(2026, 9, 28, 21, 0))
        let week = StudyWeek(of: [wednesday, lastWeek, monday, nextWeek], containing: date(2026, 9, 24), now: now, calendar: calendar)

        XCTAssertEqual(week.days.map(\.interval.start), (21...27).map { date(2026, 9, $0) }, "Monday to Sunday")
        XCTAssertEqual(week.days[0].blocks.map(\.session), [monday])
        XCTAssertEqual(week.days[0].blocks.first?.startHour ?? 0, 18 + 20 / 60, accuracy: 1e-9)
        XCTAssertEqual(week.days[0].blocks.first?.endHour ?? 0, 19 + 5 / 60, accuracy: 1e-9)
        XCTAssertEqual(week.days[2].blocks.map(\.session), [wednesday])
        XCTAssertEqual(week.days.map(\.blocks.count), [1, 0, 1, 0, 0, 0, 0], "other weeks left out")
        XCTAssertEqual(week.hours, Optional(18..<22), "the earliest start to the latest end, rounded out to whole hours")
    }

    func testTheWeekGraphicSplitsASessionAcrossMidnight() {
        let late = session(from: date(2026, 9, 22, 22, 30), to: date(2026, 9, 23, 1, 15))
        let week = StudyWeek(of: [late], containing: date(2026, 9, 22), now: date(2026, 9, 26), calendar: calendar)
        let tuesday = try? XCTUnwrap(week.days[1].blocks.first)
        let wednesday = try? XCTUnwrap(week.days[2].blocks.first)
        XCTAssertEqual(tuesday?.start, date(2026, 9, 22, 22, 30))
        XCTAssertEqual(tuesday?.end, date(2026, 9, 23), "clipped at midnight")
        XCTAssertEqual(tuesday?.startHour, 22.5)
        XCTAssertEqual(tuesday?.endHour, 24)
        XCTAssertEqual(wednesday?.start, date(2026, 9, 23))
        XCTAssertEqual(wednesday?.startHour, 0)
        XCTAssertEqual(wednesday?.endHour, 1.25)
        XCTAssertEqual(tuesday?.session, late, "each block names the whole session")
        XCTAssertEqual(week.hours, Optional(0..<24))

        // Across Sunday midnight, only the week's own part is drawn.
        let intoNextWeek = session(from: date(2026, 9, 27, 23, 0), to: date(2026, 9, 28, 2, 0))
        let sunday = StudyWeek(of: [intoNextWeek], containing: date(2026, 9, 22), now: date(2026, 9, 29), calendar: calendar)
        XCTAssertEqual(sunday.blocks.map(\.startHour), [23])
        XCTAssertEqual(sunday.blocks.map(\.endHour), [24])
        XCTAssertEqual(StudyWeek(of: [intoNextWeek], containing: date(2026, 9, 28), now: date(2026, 9, 29), calendar: calendar).blocks.map(\.endHour), [2])
    }

    func testTheWeekGraphicsRunningBlockGrowsWithTheClock() {
        let running = session(from: date(2026, 9, 22, 19, 10), to: nil)
        let early = StudyWeek(of: [running], containing: date(2026, 9, 22), now: date(2026, 9, 22, 19, 40), calendar: calendar)
        XCTAssertEqual(early.blocks.map(\.endHour), [19 + 40.0 / 60])
        XCTAssertEqual(early.hours, Optional(19..<20))
        let later = StudyWeek(of: [running], containing: date(2026, 9, 22), now: date(2026, 9, 22, 21, 5), calendar: calendar)
        XCTAssertEqual(later.blocks.map(\.end), [date(2026, 9, 22, 21, 5)])
        XCTAssertEqual(later.hours, Optional(19..<22))
    }

    func testASessionStartedThisSecondIsListedAndDrawn() {
        let now = date(2026, 9, 22, 19, 0)
        let justStarted = session(from: now, to: nil)
        XCTAssertEqual(StudyTime.sessions(of: [justStarted], on: now, now: now, calendar: calendar), [justStarted])
        let week = StudyWeek(of: [justStarted], containing: now, now: now, calendar: calendar)
        XCTAssertEqual(week.days[1].blocks.map(\.startHour), [19])
        XCTAssertEqual(week.days[1].blocks.map(\.endHour), [19])
        XCTAssertEqual(week.hours, Optional(19..<20))
        XCTAssertEqual(StudyTime.sessions(of: [justStarted], on: date(2026, 9, 21), now: now, calendar: calendar), [], "only on its own day")
    }

    // MARK: - Sessions that share an hour

    /// Each block of Wednesday 23 September's column as `tag: lane of lanes`, earliest
    /// first, for sessions on both Macs.
    private func lanes(of sessions: [StudySession], now: Date? = nil) -> [String] {
        StudyWeek(of: sessions, containing: date(2026, 9, 23), now: now ?? date(2026, 9, 26), calendar: calendar)
            .days[2].blocks.map { "\($0.session.pageTag ?? "none"): \($0.lane) of \($0.lanes)" }
    }

    /// Sessions apart, or one ending as the next begins, as a Pause and a Resume leave
    /// them, each take the whole column.
    func testSessionsThatDoNotOverlapEachTakeTheWholeColumn() {
        XCTAssertEqual(lanes(of: [
            session("history", from: date(2026, 9, 23, 18), to: date(2026, 9, 23, 19)),
            session("calc", from: date(2026, 9, 23, 19), to: date(2026, 9, 23, 20)),
            session("chem", from: date(2026, 9, 23, 21), to: date(2026, 9, 23, 22)),
        ]), ["history: 0 of 1", "calc: 0 of 1", "chem: 0 of 1"])
    }

    /// Two Macs timing at once: the two sessions split the column, and a later session
    /// overlapping neither has it whole again.
    func testTwoOverlappingSessionsSitSideBySide() {
        XCTAssertEqual(lanes(of: [
            session("history", from: date(2026, 9, 23, 18), to: date(2026, 9, 23, 19, 30)),
            session("calc", from: date(2026, 9, 23, 18, 30), to: date(2026, 9, 23, 20)),
            session("chem", from: date(2026, 9, 23, 21), to: date(2026, 9, 23, 22)),
        ]), ["history: 0 of 2", "calc: 1 of 2", "chem: 0 of 1"])
    }

    /// A session inside another takes a lane of its own rather than hiding under it.
    func testASessionInsideAnotherTakesALaneOfItsOwn() {
        XCTAssertEqual(lanes(of: [
            session("calc", from: date(2026, 9, 23, 19), to: date(2026, 9, 23, 20)),
            session("history", from: date(2026, 9, 23, 18), to: date(2026, 9, 23, 21)),
        ]), ["history: 0 of 2", "calc: 1 of 2"])
    }

    /// Three at once take three lanes; three in a chain, the first ended before the third
    /// began, share two, the third taking the first's lane, all of them one cluster.
    func testThreeOverlappingSessionsTakeThreeLanesAndAChainTakesTwo() {
        XCTAssertEqual(lanes(of: [
            session("history", from: date(2026, 9, 23, 18), to: date(2026, 9, 23, 20)),
            session("calc", from: date(2026, 9, 23, 18, 30), to: date(2026, 9, 23, 19, 30)),
            session("chem", from: date(2026, 9, 23, 19), to: date(2026, 9, 23, 21)),
        ]), ["history: 0 of 3", "calc: 1 of 3", "chem: 2 of 3"])
        XCTAssertEqual(lanes(of: [
            session("history", from: date(2026, 9, 23, 18), to: date(2026, 9, 23, 19)),
            session("calc", from: date(2026, 9, 23, 18, 30), to: date(2026, 9, 23, 20)),
            session("chem", from: date(2026, 9, 23, 19, 15), to: date(2026, 9, 23, 21)),
        ]), ["history: 0 of 2", "calc: 1 of 2", "chem: 0 of 2"])
    }

    /// The running block takes a lane beside the other Mac's session it overlaps, and as it
    /// grows into a session that began after it, that one moves beside it; a block of no
    /// length yet, a session started this very second, sits beside one that began at the
    /// same instant rather than on it, and after one that ended then.
    func testTheRunningBlockTakesALane() {
        let running = session("history", from: date(2026, 9, 23, 21), to: nil)
        let otherMac = session("chem", from: date(2026, 9, 23, 20, 50), to: date(2026, 9, 23, 21, 20))
        XCTAssertEqual(lanes(of: [running, otherMac], now: date(2026, 9, 23, 21, 40)), ["chem: 0 of 2", "history: 1 of 2"])
        let later = session("calc", from: date(2026, 9, 23, 21, 30), to: date(2026, 9, 23, 22))
        XCTAssertEqual(lanes(of: [running, later], now: date(2026, 9, 23, 21, 20)), ["history: 0 of 1", "calc: 0 of 1"])
        XCTAssertEqual(lanes(of: [running, later], now: date(2026, 9, 23, 21, 40)), ["history: 0 of 2", "calc: 1 of 2"])

        let nine = date(2026, 9, 23, 21)
        let sameStart = session("calc", from: nine, to: date(2026, 9, 23, 22))
        // Equal starts go by id, which is random here, so which takes the first lane is not
        // fixed; that the two sit side by side is.
        let sideBySide = lanes(of: [running, sameStart], now: nine).map { String($0.drop { $0 != ":" }) }
        XCTAssertEqual(sideBySide.sorted(), [": 0 of 2", ": 1 of 2"])
        let endedAtNine = session("calc", from: date(2026, 9, 23, 20), to: nine)
        XCTAssertEqual(lanes(of: [running, endedAtNine], now: nine), ["calc: 0 of 1", "history: 0 of 1"])
    }

    func testAnEmptyWeekHasNoHours() {
        let week = StudyWeek(of: [session(from: date(2026, 9, 14, 9), to: date(2026, 9, 14, 10))],
                             containing: date(2026, 9, 22), now: Fixtures.now, calendar: calendar)
        XCTAssertEqual(week.days.count, 7)
        XCTAssertTrue(week.blocks.isEmpty)
        XCTAssertNil(week.hours)
    }

    func testTheWeekGraphicDrawsClockHoursOnBothDSTDays() {
        // Spring: 3:00 to 4:00 sits at 3 to 4, though only two hours have passed since midnight.
        let spring = session(from: date(2026, 3, 8, 3, 0), to: date(2026, 3, 8, 4, 0))
        let march = StudyWeek(of: [spring], containing: date(2026, 3, 8), now: date(2026, 3, 9), calendar: calendar)
        XCTAssertEqual(march.days[6].interval.duration, 23 * 3_600)
        XCTAssertEqual(march.days[6].blocks.map(\.startHour), [3])
        XCTAssertEqual(march.days[6].blocks.map(\.endHour), [4])
        XCTAssertEqual(march.hours, Optional(3..<4))

        // Autumn: 1:40 the first time to 1:20 the second is 40 minutes, inside the hour the
        // clocks repeat, and is never drawn ending before it starts.
        let first = date(2026, 11, 1, 1, 40)
        let inTheRepeat = session(from: first, to: first.addingTimeInterval(minutes(40)))
        let november = StudyWeek(of: [inTheRepeat], containing: first, now: date(2026, 11, 2), calendar: calendar)
        let block = try? XCTUnwrap(november.days[6].blocks.first)
        XCTAssertEqual(november.days[6].interval.duration, 25 * 3_600)
        XCTAssertEqual(block?.startHour ?? 0, 1 + 40 / 60, accuracy: 1e-9)
        XCTAssertEqual(block?.endHour ?? 0, 1 + 40 / 60, accuracy: 1e-9)
        XCTAssertEqual(block.map { $0.end.timeIntervalSince($0.start) }, minutes(40))
        XCTAssertEqual(november.hours, Optional(1..<2))
    }

    func testTheWeekGraphicStartsOnMondayWhateverTheCalendarsFirstWeekday() {
        var sundayFirst = calendar
        sundayFirst.firstWeekday = 1
        let sunday = session(from: date(2026, 9, 27, 10), to: date(2026, 9, 27, 11))
        let week = StudyWeek(of: [sunday], containing: date(2026, 9, 27), now: date(2026, 9, 28), calendar: sundayFirst)
        XCTAssertEqual(week.days.first?.interval.start, date(2026, 9, 21))
        XCTAssertEqual(week.days.last?.blocks.map(\.session), [sunday])
    }

    // MARK: - Writing a time

    func testATimeIsWrittenInHoursAndMinutes() {
        XCTAssertEqual(StudyTime.text(85 * 60), "1h 25m")
        XCTAssertEqual(StudyTime.text(25 * 60), "25m")
        XCTAssertEqual(StudyTime.text(25 * 60 + 59), "25m", "a minute shows once it is over")
        XCTAssertEqual(StudyTime.text(60), "1m")
        XCTAssertEqual(StudyTime.text(3_600), "1h", "on the hour")
        XCTAssertEqual(StudyTime.text(3_600 + 59), "1h")
        XCTAssertEqual(StudyTime.text(2 * 3_600 + 60), "2h 1m")
        XCTAssertEqual(StudyTime.text(125 * 3_600 + 3 * 60), "125h 3m")
    }

    func testATimeUnderAMinuteNeverReadsNoneUnlessItIsNone() {
        XCTAssertEqual(StudyTime.text(StudySession.shortest), "<1m", "the shortest session kept")
        XCTAssertEqual(StudyTime.text(59.9), "<1m")
        XCTAssertEqual(StudyTime.text(0.5), "<1m")
        XCTAssertEqual(StudyTime.text(0), "0m")
        XCTAssertEqual(StudyTime.text(-30), "0m")
        XCTAssertEqual(StudyTime.text(.nan), "0m")
        XCTAssertFalse(StudyTime.text(1e300).isEmpty, "a corrupt length cannot trap")
    }

    /// The menu bar's running and break clocks count seconds, where totals count minutes.
    func testARunningClockIsWrittenInMinutesAndSecondsThenHours() {
        XCTAssertEqual(StudyTime.clock(42), "0:42")
        XCTAssertEqual(StudyTime.clock(5 * 60 + 10), "5:10")
        XCTAssertEqual(StudyTime.clock(42 * 60 + 5), "42:05")
        XCTAssertEqual(StudyTime.clock(59 * 60 + 59.999), "59:59", "a second shows once it is over")
        XCTAssertEqual(StudyTime.clock(3_600), "1:00:00")
        XCTAssertEqual(StudyTime.clock(3_600 + 5 * 60 + 42), "1:05:42")
        XCTAssertEqual(StudyTime.clock(10 * 3_600 + 59), "10:00:59")
        XCTAssertEqual(StudyTime.clock(125 * 3_600), "125:00:00")
        XCTAssertEqual(StudyTime.clock(0.99), "0:00")
        XCTAssertEqual(StudyTime.clock(0), "0:00")
        XCTAssertEqual(StudyTime.clock(-30), "0:00")
        XCTAssertEqual(StudyTime.clock(.nan), "0:00")
        XCTAssertFalse(StudyTime.clock(1e300).isEmpty, "a corrupt length cannot trap")
    }

    // MARK: - The classes Start offers

    func testStartOffersRecentPagesFirstThenTheOthersInTheSidebarsOrder() {
        let store = Fixtures.store()
        for tag in ["history", "math", "art", "chem", "japan-trip"] {
            XCTAssertNotNil(store.createPage(tag: tag, title: nil))
        }
        let timed: [(String, Double)] = [("chem", 1), ("math", 2), ("history", 3), ("art", 4), ("gone", 5), ("math", 0)]
        for (tag, hoursAgo) in timed {
            let start = Fixtures.now.addingTimeInterval(-hoursAgo * 3_600)
            // One from the other Mac counts as recent as this Mac's own.
            store.upsertSession(StudySession(pageTag: tag, kind: .study, startedAt: start, endedAt: hoursAgo == 0 ? nil : start + 600,
                                             createdAt: start, updatedAt: start, timedHere: tag != "art"))
        }
        store.upsertSession(StudySession(kind: .homework, startedAt: Fixtures.now, createdAt: Fixtures.now, updatedAt: Fixtures.now))

        let classes = store.studyClasses()
        XCTAssertEqual(classes.recent.map(\.tag), ["math", "chem", "history"], "newest start first, three at most")
        XCTAssertEqual(classes.others.map(\.displayName), ["Art", "Japan trip"], "the rest in the sidebar's order")
        XCTAssertEqual(store.studyClasses(recent: 0).others.map(\.tag), store.sidebarPages().map(\.tag))
        XCTAssertFalse((classes.recent + classes.others).contains { $0.tag == "gone" }, "a tag with no page is not offered")
    }
}
