import Foundation
import XCTest
@testable import TickCore

/// Carry-forward: the centrepiece behaviour, and the part most likely to be subtly wrong.
///
/// Every test drives ``FixedClock`` by assignment. Nothing sleeps, nothing reads the wall
/// clock, and every date assertion is written against ``Fixtures/calendar``
/// (America/Los_Angeles), which observes both DST transitions.
final class DayBoundaryTests: XCTestCase {
    private let calendar = Fixtures.calendar

    // MARK: - Harness

    /// Plan and apply one boundary against the store's current clock.
    /// Returns the command, or `nil` when the roll would change nothing.
    @MainActor
    @discardableResult
    private func roll(_ store: TaskStore, awayDays: Int = 0) -> RollDayForward? {
        let plan = DayBoundary.plan(tasks: store.tasks, now: store.now, calendar: store.calendar)
        guard !plan.isEmpty else { return nil }
        let command = RollDayForward(plan: plan, tasks: store.tasks, now: store.now, awayDays: awayDays)
        command.apply(to: store)
        return command
    }

    /// Move the store's clock forward and run the boundary, the way a missed midnight
    /// reaches the app: one jump, one roll.
    @MainActor
    @discardableResult
    private func advance(_ store: TaskStore, days: Int) -> RollDayForward? {
        guard let clock = store.clock as? FixedClock else {
            XCTFail("tests must run on a FixedClock")
            return nil
        }
        store.clock = clock.advanced(byDays: days)
        return roll(store)
    }

    /// The derived carry counter for a task that is in the store.
    @MainActor
    private func carriedDays(of id: UUID, in store: TaskStore) -> Int {
        guard let task = store.task(id: id) else {
            XCTFail("task is not in the store")
            return -1
        }
        return DayBoundary.carriedDays(plannedFor: task.plannedFor, dueAt: task.dueAt, calendar: store.calendar)
    }

    /// A 09:30 timed task planned for, and due on, the pinned day.
    private func appointment(
        id: UUID = UUID(),
        title: String = "standup",
        on day: Date = Fixtures.date(2026, 9, 22, 9, 30)
    ) -> TickTask {
        Fixtures.task(id: id, title: title, dueAt: day, dueHasTime: true, plannedFor: day)
    }

    // MARK: - Advancing one, four and thirty days

    @MainActor
    func testOneDayCarriesTheTaskClearsItsTimeAndCountsOne() {
        let task = appointment()
        let store = Fixtures.store(tasks: [task])

        XCTAssertEqual(carriedDays(of: task.id, in: store), 0, "a task starts on the day the user chose")

        let command = advance(store, days: 1)
        XCTAssertNotNil(command)

        guard let carried = store.task(id: task.id) else { return XCTFail("task disappeared") }
        XCTAssertEqual(carried.dueAt, Fixtures.date(2026, 9, 23))
        XCTAssertFalse(carried.dueHasTime, "a carried task becomes all-day, deliberately")
        XCTAssertEqual(carried.plannedFor, Fixtures.date(2026, 9, 22, 9, 30), "planned_for is never touched by the roll")
        XCTAssertEqual(carriedDays(of: task.id, in: store), 1)
        XCTAssertEqual(store.section(of: carried), .today)
        XCTAssertFalse(store.isPastDue(carried), "an all-day row is never red")

        // Title, notes, ordering and creation stamp are untouched; only updatedAt moves.
        XCTAssertEqual(carried.title, task.title)
        XCTAssertEqual(carried.sortKey, task.sortKey)
        XCTAssertEqual(carried.createdAt, task.createdAt)
        XCTAssertEqual(carried.updatedAt, store.now)
    }

    @MainActor
    func testFourDaysAwayCountsFourAndLandsOnToday() {
        let task = appointment()
        let store = Fixtures.store(tasks: [task])

        advance(store, days: 4)

        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 26))
        XCTAssertEqual(store.task(id: task.id)?.dueHasTime, false)
        XCTAssertEqual(carriedDays(of: task.id, in: store), 4)
    }

    @MainActor
    func testThirtyDaysAwayCountsThirty() {
        let task = appointment()
        let store = Fixtures.store(tasks: [task])

        advance(store, days: 30)

        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 10, 22))
        XCTAssertEqual(carriedDays(of: task.id, in: store), 30)
    }

    @MainActor
    func testACounterCannotDriftWhetherTheAppSawEveryMidnightOrNone() {
        // The counter is derived from planned_for, so thirty separate rolls and one
        // thirty-day jump must land on exactly the same row.
        let id = UUID()
        let daily = Fixtures.store(tasks: [appointment(id: id)])
        for _ in 1...30 {
            advance(daily, days: 1)
        }

        let asleep = Fixtures.store(tasks: [appointment(id: id)])
        advance(asleep, days: 30)

        XCTAssertEqual(daily.task(id: id)?.dueAt, asleep.task(id: id)?.dueAt)
        XCTAssertEqual(daily.task(id: id)?.plannedFor, asleep.task(id: id)?.plannedFor)
        XCTAssertEqual(carriedDays(of: id, in: daily), 30)
        XCTAssertEqual(carriedDays(of: id, in: asleep), 30)
    }

    // MARK: - DST

    @MainActor
    func testCarryAcrossSpringForwardCountsCalendarDaysNotTwentyFourHourBlocks() {
        // Friday 6 March 2026 09:00, rolled to Wednesday 11 March. Sunday 8 March is 23
        // hours long, so counting seconds would report four days instead of five.
        let planned = Fixtures.date(2026, 3, 6, 9, 0)
        let task = Fixtures.task(dueAt: planned, dueHasTime: true, plannedFor: planned)
        let store = Fixtures.store(tasks: [task], clock: FixedClock(now: planned, calendar: calendar))

        advance(store, days: 5)

        XCTAssertEqual(store.now, Fixtures.date(2026, 3, 11, 9, 0))
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 3, 11))
        XCTAssertEqual(store.task(id: task.id)?.dueHasTime, false)
        XCTAssertEqual(carriedDays(of: task.id, in: store), 5)
    }

    @MainActor
    func testRollingOnTheDayOfSpringForwardLandsOnLocalMidnight() {
        let planned = Fixtures.date(2026, 3, 7, 22, 0)
        let task = Fixtures.task(dueAt: planned, dueHasTime: true, plannedFor: planned)
        let store = Fixtures.store(tasks: [task], clock: FixedClock(now: Fixtures.date(2026, 3, 8, 3, 0), calendar: calendar))

        roll(store)

        let expected = Fixtures.date(2026, 3, 8)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, expected)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, calendar.startOfDay(for: store.now))
        XCTAssertEqual(calendar.component(.hour, from: expected), 0, "start of a short day is still local midnight")
        XCTAssertEqual(carriedDays(of: task.id, in: store), 1)
    }

    @MainActor
    func testCarryAcrossFallBackCountsCalendarDays() {
        // Friday 30 October 2026 19:00, rolled to Tuesday 3 November. Sunday 1 November
        // is 25 hours long.
        let planned = Fixtures.date(2026, 10, 30, 19, 0)
        let task = Fixtures.task(dueAt: planned, dueHasTime: true, plannedFor: planned)
        let store = Fixtures.store(tasks: [task], clock: FixedClock(now: planned, calendar: calendar))

        advance(store, days: 4)

        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 11, 3))
        XCTAssertEqual(store.task(id: task.id)?.dueHasTime, false)
        XCTAssertEqual(carriedDays(of: task.id, in: store), 4)
    }

    @MainActor
    func testRollingOnTheDayOfFallBackLandsOnLocalMidnight() {
        let planned = Fixtures.date(2026, 10, 31, 8, 0)
        let task = Fixtures.task(dueAt: planned, dueHasTime: true, plannedFor: planned)
        let store = Fixtures.store(
            tasks: [task],
            clock: FixedClock(now: Fixtures.date(2026, 11, 1, 10, 0), calendar: calendar)
        )

        roll(store)

        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 11, 1))
        XCTAssertEqual(store.task(id: task.id)?.dueAt, calendar.startOfDay(for: store.now))
        XCTAssertEqual(carriedDays(of: task.id, in: store), 1)
    }

    // MARK: - Westward hop

    @MainActor
    func testAWestwardHopClampsTheCounterToZeroRatherThanGoingNegative() {
        // Planned in Berlin for the morning of 24 September; the user then flies to
        // Los Angeles, where that instant is still 24 September but "today" is the 23rd.
        // Naive subtraction gives -1.
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        let plannedInBerlin = Fixtures.date(2026, 9, 24, 9, 0, calendar: berlin)
        XCTAssertEqual(
            calendar.dateComponents([.day], from: plannedInBerlin).day,
            24,
            "the planned instant falls on the 24th in Los Angeles too"
        )

        let dueInLosAngeles = Fixtures.date(2026, 9, 23)
        let raw = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: plannedInBerlin),
            to: calendar.startOfDay(for: dueInLosAngeles)
        ).day
        XCTAssertEqual(raw, -1, "the unclamped difference really is negative")

        XCTAssertEqual(
            DayBoundary.carriedDays(plannedFor: plannedInBerlin, dueAt: dueInLosAngeles, calendar: calendar),
            0,
            "the counter clamps at zero"
        )
    }

    @MainActor
    func testAWestwardHopMidCarryStillNeverShowsANegativeCount() {
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        let planned = Fixtures.date(2026, 9, 23, 9, 0, calendar: berlin)
        let task = Fixtures.task(dueAt: planned, dueHasTime: true, plannedFor: planned)

        // The app wakes up in Los Angeles at 22:00 on 22 September - still "yesterday"
        // relative to the Berlin plan.
        let store = Fixtures.store(
            tasks: [task],
            clock: FixedClock(now: Fixtures.date(2026, 9, 22, 22, 0), calendar: calendar)
        )

        XCTAssertNil(roll(store), "a task planned for a later local day is not past due, so nothing carries")
        XCTAssertGreaterThanOrEqual(carriedDays(of: task.id, in: store), 0)
        XCTAssertEqual(carriedDays(of: task.id, in: store), 0)
    }

    // MARK: - A fresh decision resets the counter

    @MainActor
    func testReschedulingMidCarryResetsTheCounterToZero() {
        let task = appointment()
        let store = Fixtures.store(tasks: [task])

        advance(store, days: 3)
        XCTAssertEqual(carriedDays(of: task.id, in: store), 3)

        // Every reschedule path sets planned_for to the newly chosen date. This is the
        // storage primitive that stands in for the Reschedule command.
        guard let chosen = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: store.now)) else {
            return XCTFail("tomorrow is not representable")
        }
        store.mutate(id: task.id) { row in
            row.dueAt = chosen
            row.dueHasTime = false
            row.plannedFor = chosen
        }
        XCTAssertEqual(carriedDays(of: task.id, in: store), 0)

        // And the count starts again from the fresh decision, not from the original one.
        advance(store, days: 3)
        XCTAssertEqual(carriedDays(of: task.id, in: store), 2)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 28))
    }

    // MARK: - Idempotence

    @MainActor
    func testRunningTheBoundaryTwiceInTheSameDayChangesNothingTheSecondTime() {
        let store = Fixtures.store(tasks: [
            appointment(title: "standup"),
            Fixtures.task(title: "someday", dueAt: nil),
            Fixtures.task(
                title: "done today",
                dueAt: Fixtures.date(2026, 9, 22),
                completedAt: Fixtures.date(2026, 9, 22, 9, 0)
            ),
        ])

        advance(store, days: 1)
        let afterFirst = store.tasks.sorted { $0.id.uuidString < $1.id.uuidString }

        let plan = DayBoundary.plan(tasks: store.tasks, now: store.now, calendar: store.calendar)
        XCTAssertTrue(plan.isEmpty, "a second roll in the same day has nothing to do")
        XCTAssertTrue(plan.carries.isEmpty)
        XCTAssertTrue(plan.pruned.isEmpty)

        let command = RollDayForward(plan: plan, tasks: store.tasks, now: store.now, awayDays: 0)
        XCTAssertTrue(command.apply(to: store).isEmpty)
        XCTAssertEqual(store.tasks.sorted { $0.id.uuidString < $1.id.uuidString }, afterFirst)
    }

    @MainActor
    func testTheBoundaryIsAlsoIdempotentWhenItIsRunRepeatedlyWithinTheDay() {
        let task = appointment()
        let store = Fixtures.store(tasks: [task])
        advance(store, days: 2)
        let settled = store.tasks

        for hour in [11, 14, 23] {
            store.clock = FixedClock(now: Fixtures.date(2026, 9, 24, hour, 0), calendar: calendar)
            XCTAssertNil(roll(store), "no roll is due later the same day")
        }
        XCTAssertEqual(store.tasks, settled)
        XCTAssertEqual(carriedDays(of: task.id, in: store), 2)
    }

    // MARK: - What is and is not carried

    @MainActor
    func testSomedayAndFutureAndCompletedRowsAreNeverCarried() {
        let someday = Fixtures.task(title: "someday", dueAt: nil)
        let tomorrow = Fixtures.task(
            title: "tomorrow",
            dueAt: Fixtures.date(2026, 9, 23, 9, 0),
            dueHasTime: true,
            plannedFor: Fixtures.date(2026, 9, 23, 9, 0)
        )
        let completedYesterday = Fixtures.task(
            title: "done",
            dueAt: Fixtures.date(2026, 9, 21),
            plannedFor: Fixtures.date(2026, 9, 21),
            completedAt: Fixtures.date(2026, 9, 21, 17, 0)
        )
        let store = Fixtures.store(tasks: [someday, tomorrow, completedYesterday])

        let plan = DayBoundary.plan(tasks: store.tasks, now: store.now, calendar: store.calendar)
        XCTAssertTrue(plan.carries.isEmpty)
        XCTAssertTrue(plan.pruned.isEmpty)

        XCTAssertNil(roll(store))
        XCTAssertEqual(store.task(id: someday.id)?.dueAt, nil)
        XCTAssertEqual(store.task(id: tomorrow.id)?.dueHasTime, true, "a future timed task keeps its hour")
        XCTAssertEqual(store.task(id: completedYesterday.id)?.dueAt, Fixtures.date(2026, 9, 21))
    }

    /// A task due Monday, ticked off on Tuesday before Tuesday's roll reached it, sits on
    /// Tuesday like one the roll had carried first, so both Macs show the same row
    /// whichever order the roll and the tick came in. It is not counted as carried.
    @MainActor
    func testACompletedTaskTickedOffBeforeTheRollReachedItSettlesOnTheDayItWasTickedOff() {
        let monday = Fixtures.date(2026, 9, 21, 9, 30)
        let ticked = Fixtures.task(
            title: "ticked before the roll",
            dueAt: monday,
            dueHasTime: true,
            plannedFor: monday,
            completedAt: Fixtures.date(2026, 9, 22, 8, 0)
        )
        let open = Fixtures.task(title: "still open", dueAt: monday, plannedFor: monday)
        let store = Fixtures.store(tasks: [ticked, open])
        store.lastSeenAt = Fixtures.date(2026, 9, 21, 20, 0)

        store.rollDayForward()

        let settled = store.task(id: ticked.id)
        XCTAssertEqual(settled?.dueAt, Fixtures.date(2026, 9, 22))
        XCTAssertEqual(settled?.dueHasTime, false)
        XCTAssertEqual(settled.map { DayBoundary.carried($0, now: store.now, calendar: store.calendar) }, settled,
                       "the roll leaves it exactly as the carry rule says")
        XCTAssertEqual(store.awaySummary, AwaySummary(days: 1, carried: 1), "only the open task counts as carried")
    }

    @MainActor
    func testTheCarryRuleIsThePureFunctionTheRollApplies() {
        let calendar = Fixtures.calendar
        let now = Fixtures.now
        let monday = Fixtures.date(2026, 9, 21, 9, 30)
        let open = Fixtures.task(dueAt: monday, dueHasTime: true, plannedFor: monday)
        XCTAssertEqual(DayBoundary.carried(open, now: now, calendar: calendar).dueAt, Fixtures.date(2026, 9, 22))
        XCTAssertFalse(DayBoundary.carried(open, now: now, calendar: calendar).dueHasTime)

        let doneSameDay = Fixtures.task(dueAt: monday, completedAt: Fixtures.date(2026, 9, 21, 17, 0))
        XCTAssertEqual(DayBoundary.carried(doneSameDay, now: now, calendar: calendar), doneSameDay)

        let future = Fixtures.task(dueAt: Fixtures.date(2026, 9, 25))
        XCTAssertEqual(DayBoundary.carried(future, now: now, calendar: calendar), future)

        let someday = Fixtures.task(dueAt: nil)
        XCTAssertEqual(DayBoundary.carried(someday, now: now, calendar: calendar), someday)

        // Completed "later" than now by the other Mac's fast clock: carried no further than today.
        let aheadOfUs = Fixtures.task(dueAt: monday, completedAt: Fixtures.date(2026, 9, 23, 1, 0))
        XCTAssertEqual(DayBoundary.carried(aheadOfUs, now: now, calendar: calendar).dueAt, Fixtures.date(2026, 9, 22))
    }

    /// The carry rule counts calendar days, so a 23- or 25-hour day is still one day, and a
    /// carry always lands on a start of day, across both DST changes and a westward hop.
    @MainActor
    func testTheCarryRuleCountsCalendarDaysAcrossDSTAndAWestwardHop() {
        let calendar = Fixtures.calendar
        // Spring forward: Sunday 8 March 2026 has 23 hours in Los Angeles.
        let beforeSpring = Fixtures.date(2026, 3, 7, 23, 30)
        let afterSpring = Fixtures.date(2026, 3, 9, 0, 30)
        let open = Fixtures.task(dueAt: beforeSpring, dueHasTime: true, plannedFor: beforeSpring)
        XCTAssertEqual(DayBoundary.carried(open, now: afterSpring, calendar: calendar).dueAt, Fixtures.date(2026, 3, 9))

        // Fall back: Sunday 1 November 2026 has 25 hours.
        let saturday = Fixtures.date(2026, 10, 31)
        let completedMonday = Fixtures.task(dueAt: saturday, completedAt: Fixtures.date(2026, 11, 2, 0, 15))
        XCTAssertEqual(
            DayBoundary.carried(completedMonday, now: Fixtures.date(2026, 11, 5, 9, 0), calendar: calendar).dueAt,
            Fixtures.date(2026, 11, 2), "a completed task sits on the day it was ticked off")
        let completedSunday = Fixtures.task(dueAt: Fixtures.date(2026, 11, 1, 0, 30), completedAt: Fixtures.date(2026, 11, 1, 23, 30))
        XCTAssertEqual(DayBoundary.carried(completedSunday, now: Fixtures.date(2026, 11, 5), calendar: calendar), completedSunday,
                       "due and ticked off on the 25-hour day itself: not carried")

        // A westward hop: due Tuesday in Berlin, read in Los Angeles on what is still
        // Monday there. Nothing is carried backwards.
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        let tuesdayInBerlin = Fixtures.date(2026, 9, 22, 1, 0, calendar: berlin)
        let task = Fixtures.task(dueAt: tuesdayInBerlin, plannedFor: tuesdayInBerlin)
        let mondayInLosAngeles = Fixtures.date(2026, 9, 21, 17, 0)
        XCTAssertEqual(DayBoundary.carried(task, now: mondayInLosAngeles, calendar: calendar), task)
    }

    @MainActor
    func testATaskDueLaterTodayIsNotCarriedEvenWhenItsHourHasPassed() {
        let thisMorning = Fixtures.date(2026, 9, 22, 8, 0)
        let task = Fixtures.task(dueAt: thisMorning, dueHasTime: true, plannedFor: thisMorning)
        let store = Fixtures.store(tasks: [task])

        XCTAssertNil(roll(store))
        XCTAssertEqual(store.task(id: task.id)?.dueAt, thisMorning)
        XCTAssertEqual(store.task(id: task.id)?.dueHasTime, true, "the red past-time row keeps its hour until midnight")
        XCTAssertTrue(store.isPastDue(task))
    }

    @MainActor
    func testEveryCarriedRowLandsInTodayAndKeepsItsOrder() {
        let old = Fixtures.task(title: "old", dueAt: Fixtures.date(2026, 8, 1), sortKey: 2048)
        let yesterday = Fixtures.task(title: "yesterday", dueAt: Fixtures.date(2026, 9, 21), sortKey: 1024)
        let store = Fixtures.store(tasks: [old, yesterday])

        advance(store, days: 1)

        let today = Sectioning.group(store.tasks, now: store.now, calendar: store.calendar)[.today]
        XCTAssertEqual(today?.map(\.title), ["yesterday", "old"], "carrying never rewrites sort keys")
        XCTAssertEqual(store.task(id: old.id)?.dueAt, Fixtures.date(2026, 9, 23))
        XCTAssertEqual(store.task(id: yesterday.id)?.dueAt, Fixtures.date(2026, 9, 23))
    }

    @MainActor
    func testFiveHundredCarriedRowsAllLandOnTodayInOneCommand() {
        let tasks = (0..<500).map { index in
            Fixtures.task(
                title: "task \(index)",
                dueAt: Fixtures.date(2026, 9, 21, 9, 0),
                dueHasTime: true,
                plannedFor: Fixtures.date(2026, 9, 21, 9, 0),
                sortKey: Double(index) * SortKey.gap
            )
        }
        let store = Fixtures.store(tasks: tasks)

        guard let command = advance(store, days: 1) else { return XCTFail("the roll must not be empty") }
        XCTAssertEqual(command.carries.count, 500)
        XCTAssertEqual(store.tasks.filter { $0.dueAt == Fixtures.date(2026, 9, 23) }.count, 500)
        XCTAssertTrue(store.tasks.allSatisfy { $0.dueHasTime == false })
        XCTAssertTrue(store.tasks.allSatisfy { DayBoundary.carriedDays(plannedFor: $0.plannedFor, dueAt: $0.dueAt, calendar: calendar) == 2 })
    }

    // MARK: - Done, pruning and the footer count

    @MainActor
    func testCompletedWorkIsPrunedOnlyOnceItIsOlderThanSevenDays() {
        let sevenDaysAgo = Fixtures.task(
            title: "kept",
            dueAt: Fixtures.date(2026, 9, 15),
            completedAt: Fixtures.date(2026, 9, 15, 12, 0)
        )
        let eightDaysAgo = Fixtures.task(
            title: "pruned",
            dueAt: Fixtures.date(2026, 9, 14),
            completedAt: Fixtures.date(2026, 9, 14, 12, 0)
        )
        let store = Fixtures.store(tasks: [sevenDaysAgo, eightDaysAgo])

        let plan = DayBoundary.plan(tasks: store.tasks, now: store.now, calendar: store.calendar)
        XCTAssertEqual(plan.pruned.map(\.title), ["pruned"])
        XCTAssertEqual(DayBoundary.donePruneDays, 7)

        guard let command = roll(store) else { return XCTFail("the prune must produce a command") }
        XCTAssertEqual(store.tasks.map(\.title), ["kept"])
        XCTAssertEqual(command.apply(to: store).isEmpty, true, "re-applying a finished prune removes nothing twice")
    }

    @MainActor
    func testOpenWorkIsNeverPrunedHoweverOldItIs() {
        let ancient = Fixtures.task(
            title: "ancient",
            dueAt: Fixtures.date(2024, 1, 1),
            plannedFor: Fixtures.date(2024, 1, 1)
        )
        let store = Fixtures.store(tasks: [ancient])

        advance(store, days: 1)

        XCTAssertEqual(store.tasks.count, 1)
        guard let carried = store.task(id: ancient.id) else { return XCTFail("open work must never be pruned") }
        XCTAssertEqual(carried.dueAt, Fixtures.date(2026, 9, 23))
        XCTAssertEqual(store.section(of: carried), .today)
    }

    // MARK: - Away summary

    func testAwayDaysCountsWholeCalendarDaysAndNeverGoesNegative() {
        let now = Fixtures.now
        XCTAssertEqual(DayBoundary.awayDays(since: nil, now: now, calendar: calendar), 0)
        XCTAssertEqual(DayBoundary.awayDays(since: Fixtures.date(2026, 9, 22, 0, 1), now: now, calendar: calendar), 0)
        XCTAssertEqual(DayBoundary.awayDays(since: Fixtures.date(2026, 9, 21, 23, 59), now: now, calendar: calendar), 1)
        XCTAssertEqual(DayBoundary.awayDays(since: Fixtures.date(2026, 9, 17, 8, 0), now: now, calendar: calendar), 5)
        XCTAssertEqual(
            DayBoundary.awayDays(since: Fixtures.date(2026, 9, 23, 8, 0), now: now, calendar: calendar),
            0,
            "a clock moved backwards reports zero, never a negative"
        )
    }

    func testAwayDaysCountsCalendarDaysAcrossSpringForward() {
        let now = Fixtures.date(2026, 3, 11, 9, 0)
        XCTAssertEqual(DayBoundary.awayDays(since: Fixtures.date(2026, 3, 6, 9, 0), now: now, calendar: calendar), 5)
    }

    func testNeedsRollOnlyWhenTheCalendarDayHasMoved() {
        let now = Fixtures.now
        XCTAssertTrue(DayBoundary.needsRoll(lastSeen: nil, now: now, calendar: calendar), "no record means a roll is due")
        XCTAssertFalse(DayBoundary.needsRoll(lastSeen: Fixtures.date(2026, 9, 22, 0, 0), now: now, calendar: calendar))
        XCTAssertFalse(DayBoundary.needsRoll(lastSeen: Fixtures.date(2026, 9, 22, 23, 59), now: now, calendar: calendar))
        XCTAssertTrue(DayBoundary.needsRoll(lastSeen: Fixtures.date(2026, 9, 21, 23, 59), now: now, calendar: calendar))
        XCTAssertFalse(
            DayBoundary.needsRoll(lastSeen: Fixtures.date(2026, 9, 24, 8, 0), now: now, calendar: calendar),
            "a clock moved backwards does not roll"
        )
    }

    @MainActor
    func testTheCommandCarriesTheAwaySummaryNumbers() {
        let store = Fixtures.store(tasks: [appointment(), appointment(title: "invoice")])
        store.clock = Fixtures.clock.advanced(byDays: 6)

        let plan = DayBoundary.plan(tasks: store.tasks, now: store.now, calendar: store.calendar)
        let away = DayBoundary.awayDays(since: Fixtures.now, now: store.now, calendar: store.calendar)
        let command = RollDayForward(plan: plan, tasks: store.tasks, now: store.now, awayDays: away)

        XCTAssertEqual(command.awayDays, 6)
        XCTAssertEqual(command.carries.count, 2)
        XCTAssertEqual(AwaySummary(days: command.awayDays, carried: command.carries.count).carried, 2)
    }

    // MARK: - Undo

    @MainActor
    func testUndoOfABoundaryRestoresEveryFieldExactly() {
        let timed = Fixtures.task(
            title: "timed",
            notes: "bring slides",
            dueAt: Fixtures.date(2026, 9, 21, 9, 30),
            dueHasTime: true,
            plannedFor: Fixtures.date(2026, 9, 18, 9, 30),
            sortKey: 1024,
            createdAt: Fixtures.date(2026, 9, 18, 8, 0),
            updatedAt: Fixtures.date(2026, 9, 20, 8, 0)
        )
        let allDay = Fixtures.task(
            title: "all day",
            dueAt: Fixtures.date(2026, 9, 10),
            plannedFor: Fixtures.date(2026, 9, 10),
            sortKey: 2048,
            createdAt: Fixtures.date(2026, 9, 10, 8, 0),
            updatedAt: Fixtures.date(2026, 9, 10, 8, 0)
        )
        let stale = Fixtures.task(
            title: "completed long ago",
            dueAt: Fixtures.date(2026, 9, 1),
            plannedFor: Fixtures.date(2026, 9, 1),
            completedAt: Fixtures.date(2026, 9, 1, 17, 0),
            sortKey: 3072,
            createdAt: Fixtures.date(2026, 9, 1, 8, 0),
            updatedAt: Fixtures.date(2026, 9, 1, 17, 0)
        )
        let someday = Fixtures.task(title: "someday", sortKey: 4096)

        let original = [timed, allDay, stale, someday]
        let store = Fixtures.store(tasks: original)

        guard let command = advance(store, days: 1) else { return XCTFail("the roll must not be empty") }
        XCTAssertEqual(command.carries.count, 2)
        XCTAssertEqual(command.pruned.map(\.id), [stale.id])
        XCTAssertEqual(store.tasks.count, 3, "the stale done row was pruned")

        let changes = command.revert(in: store)

        XCTAssertEqual(
            store.tasks.sorted { $0.sortKey < $1.sortKey },
            original,
            "undo restores every field of every row, including the pruned one"
        )
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(Set(changes.compactMap(\.taskID)), Set(original.prefix(2).map(\.id)))

        // Redo puts the day back exactly as the roll left it.
        command.apply(to: store)
        XCTAssertEqual(store.tasks.count, 3)
        XCTAssertEqual(store.task(id: timed.id)?.dueAt, Fixtures.date(2026, 9, 23))
        XCTAssertEqual(store.task(id: timed.id)?.dueHasTime, false)
        XCTAssertEqual(store.task(id: timed.id)?.updatedAt, store.now)
        XCTAssertEqual(carriedDays(of: timed.id, in: store), 5)
    }

    @MainActor
    func testUndoRestoresTheOriginalUpdatedStampNotTheRollsStamp() {
        let planned = Fixtures.date(2026, 9, 20, 9, 30)
        let task = Fixtures.task(
            dueAt: planned,
            dueHasTime: true,
            plannedFor: planned,
            updatedAt: Fixtures.date(2026, 9, 20, 9, 31)
        )
        let store = Fixtures.store(tasks: [task])

        guard let command = advance(store, days: 1) else { return XCTFail("the roll must not be empty") }
        XCTAssertEqual(store.task(id: task.id)?.updatedAt, store.now)

        command.revert(in: store)
        XCTAssertEqual(store.task(id: task.id)?.updatedAt, Fixtures.date(2026, 9, 20, 9, 31))
        XCTAssertEqual(store.task(id: task.id), task)
    }

    @MainActor
    func testTheWholeDayIsOneCommandSoOneUndoReversesAllOfIt() {
        let carriedA = Fixtures.task(title: "a", dueAt: Fixtures.date(2026, 9, 20), plannedFor: Fixtures.date(2026, 9, 20))
        let carriedB = Fixtures.task(title: "b", dueAt: Fixtures.date(2026, 9, 19), plannedFor: Fixtures.date(2026, 9, 19))
        let prunedA = Fixtures.task(title: "c", completedAt: Fixtures.date(2026, 9, 5, 9, 0))
        let prunedB = Fixtures.task(title: "d", completedAt: Fixtures.date(2026, 9, 6, 9, 0))
        let store = Fixtures.store(tasks: [carriedA, carriedB, prunedA, prunedB])

        guard let command = roll(store) else { return XCTFail("the roll must not be empty") }
        XCTAssertEqual(command.undoName, "Roll Day Forward")
        XCTAssertEqual(store.tasks.count, 2)

        command.revert(in: store)
        XCTAssertEqual(Set(store.tasks.map(\.title)), ["a", "b", "c", "d"])
        XCTAssertEqual(store.task(id: carriedA.id), carriedA)
        XCTAssertEqual(store.task(id: carriedB.id), carriedB)
        XCTAssertEqual(store.task(id: prunedA.id), prunedA)
        XCTAssertEqual(store.task(id: prunedB.id), prunedB)
    }

    @MainActor
    func testPruningChangesVisibilityWithoutDeletingCompletedRecords() {
        let carried = Fixtures.task(dueAt: Fixtures.date(2026, 9, 21), plannedFor: Fixtures.date(2026, 9, 21))
        let pruned = Fixtures.task(completedAt: Fixtures.date(2026, 9, 1, 9, 0))
        let untouched = Fixtures.task(dueAt: Fixtures.date(2026, 10, 30))
        let store = Fixtures.store(tasks: [carried, pruned, untouched])

        guard let command = roll(store) else { return XCTFail("the roll must not be empty") }
        let settled = store.tasks

        // Applying the very same command again is value-idempotent: it rewrites the
        // carried row to the values it already holds and finds nothing left to prune.
        let replayed = command.apply(to: store)
        XCTAssertEqual(store.tasks, settled)
        XCTAssertEqual(replayed.compactMap(\.taskID), [carried.id])
        XCTAssertTrue(replayed.allSatisfy { if case .upsert = $0 { return true } else { return false } })

        // Undo and redo change the pruned row's visibility without writing or
        // deleting it. Only the carried row needs a persistence change.
        command.revert(in: store)
        let reapplied = command.apply(to: store)
        XCTAssertEqual(reapplied.compactMap(\.taskID), [carried.id])
        XCTAssertTrue(reapplied.allSatisfy { if case .upsert = $0 { return true } else { return false } })
        XCTAssertFalse(reapplied.compactMap(\.taskID).contains(untouched.id))
        XCTAssertNil(store.task(id: pruned.id))
        XCTAssertEqual(store.task(id: untouched.id), untouched)
    }
}
