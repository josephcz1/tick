import Foundation
import XCTest
@testable import TickCore

/// Goals: the phrase a page's header reads, what counts toward one, the pace, and which
/// goal the Today footer names.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles, unless a test says otherwise.
@MainActor
final class GoalTests: XCTestCase {
    private let parser = GoalParser(calendar: Fixtures.calendar)

    private func goal(_ phrase: String, now: Date = Fixtures.now) -> Goal? {
        parser.parse(phrase, now: now)
    }

    // MARK: - The phrase

    func testAGoalPhraseIsACountAndAPeriod() {
        XCTAssertEqual(goal("12"), Goal(target: 12, start: Fixtures.date(2026, 1, 1), end: Fixtures.date(2027, 1, 1)),
                       "the current calendar year by default")
        XCTAssertEqual(goal("12 this year"), goal("12"))
        XCTAssertEqual(goal("4 this month"), Goal(target: 4, start: Fixtures.date(2026, 9, 1), end: Fixtures.date(2026, 10, 1)))
        XCTAssertEqual(goal("3 this week"), Goal(target: 3, start: Fixtures.date(2026, 9, 21), end: Fixtures.date(2026, 9, 28)))
        XCTAssertEqual(goal("6 next month"), Goal(target: 6, start: Fixtures.date(2026, 10, 1), end: Fixtures.date(2026, 11, 1)))
        XCTAssertEqual(goal("10 by nov 15"), Goal(target: 10, start: Fixtures.date(2026, 9, 22), end: Fixtures.date(2026, 11, 16)),
                       "from today to the end of that day")
        XCTAssertEqual(goal("  10 BY Friday "), Goal(target: 10, start: Fixtures.date(2026, 9, 22), end: Fixtures.date(2026, 9, 26)))
        XCTAssertEqual(goal("20 by end of year"), Goal(target: 20, start: Fixtures.date(2026, 9, 22), end: Fixtures.date(2027, 1, 1)))
    }

    func testAnythingElseIsNoGoal() {
        for phrase in ["", "twelve", "0", "-3", "+5", "12 sometime", "by nov 15", "12 books", "1.5", "10 by tomorrowish", "١٢"] {
            XCTAssertNil(goal(phrase), phrase)
        }
    }

    func testTabsAndOtherSpacesAreSpaces() {
        XCTAssertEqual(goal("12\tthis year"), goal("12"))
        XCTAssertEqual(goal("12\u{00A0}this\u{00A0}month"), goal("12 this month"))
    }

    func testAByGoalEndingTodayRunsToTheEndOfToday() {
        XCTAssertEqual(goal("3 by today"), Goal(target: 3, start: Fixtures.date(2026, 9, 22), end: Fixtures.date(2026, 9, 23)))
    }

    func testThisWeekFollowsTheCalendarsFirstWeekday() {
        var sundayFirst = Fixtures.calendar
        sundayFirst.firstWeekday = 1
        XCTAssertEqual(GoalParser(calendar: sundayFirst).parse("3 this week", now: Fixtures.now),
                       Goal(target: 3, start: Fixtures.date(2026, 9, 20), end: Fixtures.date(2026, 9, 27)))
    }

    func testPeriodsAcrossAYearEnd() {
        let december = Fixtures.date(2026, 12, 30, 9)
        XCTAssertEqual(goal("5 this year", now: december), Goal(target: 5, start: Fixtures.date(2026, 1, 1), end: Fixtures.date(2027, 1, 1)))
        XCTAssertEqual(goal("5 next year", now: december), Goal(target: 5, start: Fixtures.date(2027, 1, 1), end: Fixtures.date(2028, 1, 1)))
        XCTAssertEqual(goal("5 next month", now: december), Goal(target: 5, start: Fixtures.date(2027, 1, 1), end: Fixtures.date(2027, 2, 1)))
        XCTAssertEqual(goal("5 by jan 15", now: december), Goal(target: 5, start: Fixtures.date(2026, 12, 30), end: Fixtures.date(2027, 1, 16)),
                       "a date already past this year means next year's")
        XCTAssertEqual(goal("2 this week", now: december), Goal(target: 2, start: Fixtures.date(2026, 12, 28), end: Fixtures.date(2027, 1, 4)),
                       "a week that runs into the new year")
    }

    // MARK: - Pace

    func testThePaceIsTheTargetTimesTheElapsedShareAndBehindIsItsFloor() {
        let year = Goal(target: 12, start: Fixtures.date(2026, 1, 1), end: Fixtures.date(2027, 1, 1))
        let midYear = Date(timeIntervalSince1970: (year.start.timeIntervalSince1970 + year.end.timeIntervalSince1970) / 2)
        XCTAssertEqual(GoalProgress(goal: year, done: 6, now: midYear).expected, 6, accuracy: 1e-9)
        XCTAssertEqual(GoalProgress(goal: year, done: 4, now: midYear).behind, 2)
        XCTAssertEqual(GoalProgress(goal: year, done: 5, now: midYear).behind, 1)
        XCTAssertEqual(GoalProgress(goal: year, done: 6, now: midYear).behind, 0, "on pace")
        XCTAssertEqual(GoalProgress(goal: year, done: 9, now: midYear).behind, 0, "ahead is on pace")
        let justBefore = midYear.addingTimeInterval(-86_400)
        XCTAssertEqual(GoalProgress(goal: year, done: 5, now: justBefore).behind, 0,
                       "a little under six expected and five done is part of a task behind: on pace")
        XCTAssertEqual(GoalProgress(goal: year, done: 0, now: Fixtures.date(2025, 12, 1)).expected, 0, "before the period")
        let over = GoalProgress(goal: year, done: 3, now: Fixtures.date(2027, 3, 1))
        XCTAssertTrue(over.isOver)
        XCTAssertEqual(over.behind, 0, "once the period is over it is behind no longer: it ended")
        XCTAssertFalse(GoalProgress(goal: year, done: 3, now: midYear).isOver)
        // A shortfall that is exactly whole is not read as one less.
        let thirds = Goal(target: 3, start: Fixtures.date(2026, 1, 1), end: Fixtures.date(2026, 1, 4))
        XCTAssertEqual(GoalProgress(goal: thirds, done: 0, now: Fixtures.date(2026, 1, 3)).behind, 2)
        XCTAssertEqual(GoalProgress(goal: year, done: 3, now: midYear).fraction, 0.25)
        XCTAssertEqual(GoalProgress(goal: year, done: 30, now: midYear).fraction, 1)
    }

    // MARK: - Counting

    private func store(_ tasks: [TickTask]) -> TaskStore {
        Fixtures.store(tasks: tasks)
    }

    private func done(_ title: String, _ date: Date) -> TickTask {
        Fixtures.task(title: title, completedAt: date)
    }

    func testAGoalCountsThePagesTasksTickedOffInItsPeriod() {
        let essay = Fixtures.task(title: "history essay #reading")
        let store = store([
            done("dune #reading", Fixtures.date(2026, 3, 1, 9)),
            done("piranesi #reading #fiction", Fixtures.date(2026, 9, 1, 9)),
            done("last year's #reading", Fixtures.date(2025, 12, 31, 9)),
            done("untagged", Fixtures.date(2026, 5, 1, 9)),
            done("other #school", Fixtures.date(2026, 5, 1, 9)),
            Fixtures.task(title: "open #reading"),
            essay,
        ])
        store.addStep(to: essay.id, title: "read #reading chapter 1")
        store.addStep(to: essay.id, title: "read chapter 2")
        // One of two steps: the essay stays open, and the ticked step is no row of its own.
        if let step = store.steps(of: essay.id).first { store.toggleStep(step.id) }
        XCTAssertTrue(store.setPageGoal("reading", phrase: "12 this year"))
        XCTAssertTrue(store.setPageGoal("fiction", phrase: "2 this month"))
        let progress = store.goalProgress()
        XCTAssertEqual(progress["reading"]?.done, 2, "this year's, not last year's, not open, not a step")
        XCTAssertEqual(progress["fiction"]?.done, 1, "a task with two tags counts in both")
        XCTAssertNil(progress["school"], "no goal, no progress")
        XCTAssertFalse(store.setPageGoal("school", phrase: "lots"))
        XCTAssertNil(store.page("school"))
    }

    func testTickingOffAndReopeningMovesTheCountAtOnce() {
        let task = Fixtures.task(title: "dune #reading")
        let store = store([task])
        store.setPageGoal("reading", phrase: "12")
        XCTAssertEqual(store.goalProgress()["reading"]?.done, 0)
        store.toggleComplete(task.id)
        XCTAssertEqual(store.goalProgress()["reading"]?.done, 1)
        store.toggleComplete(task.id)
        XCTAssertEqual(store.goalProgress()["reading"]?.done, 0)
    }

    func testCompletionsFromTheOtherMacCountWithoutARelaunch() async throws {
        let macs = try await TwoMacs.make()
        let book = macs.a.store.add(title: "dune #reading")
        macs.a.store.setPageGoal("reading", phrase: "12")
        try await macs.sync()
        macs.b.store.toggleComplete(book.id)
        try await macs.deliver(from: macs.b, to: macs.a)
        XCTAssertEqual(macs.a.store.goalProgress()["reading"]?.done, 1)
        XCTAssertEqual(macs.b.store.goalProgress()["reading"]?.done, 1, "and the goal itself arrived on the other Mac")
    }

    // MARK: - The footer's goal

    func testTheFooterNamesTheGoalFurthestBehindAndNothingWhenNoneIs() {
        let store = store([done("dune #reading", Fixtures.date(2026, 2, 1, 9))])
        XCTAssertNil(store.goalFurthestBehind(), "no goal")
        store.setPageGoal("reading", phrase: "12")   // about 8.6 expected by late September
        store.setPageGoal("running", phrase: "40")   // about 28.7 expected
        store.setPageGoal("cooking", phrase: "1 this year")
        let behind = store.goalFurthestBehind()
        XCTAssertEqual(behind?.tag, "running")
        XCTAssertEqual(behind?.progress.behind, 28)

        let tied = self.store([])
        tied.setPageGoal("zebra", phrase: "12")
        tied.setPageGoal("apple", phrase: "12")
        XCTAssertEqual(tied.goalFurthestBehind()?.tag, "apple", "a tie goes to the name that sorts first")

        let ended = self.store([])
        ended.setPageGoal("running", target: 40, start: Fixtures.date(2026, 1, 1), end: Fixtures.date(2026, 9, 1))
        XCTAssertNil(ended.goalFurthestBehind(), "a goal whose period is over nags no more")

        let onPace = self.store([done("one #cooking", Fixtures.date(2026, 2, 1, 9))])
        onPace.setPageGoal("cooking", phrase: "1 this year")
        XCTAssertNil(onPace.goalFurthestBehind())
    }
}
