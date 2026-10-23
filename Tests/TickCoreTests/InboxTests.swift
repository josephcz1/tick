import Foundation
import XCTest
@testable import TickCore

/// The Inbox: every open task in one list ordered by day, Today's rows first as the Today
/// view shows them, then a group per day of the week ahead, one per month after that, and
/// No date; where a drop under each group puts a row; and what Tick opens on.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles.
@MainActor
final class InboxTests: XCTestCase {
    private let today = Fixtures.date(2026, 9, 22)
    private let undo = UndoManager()

    private func store(_ tasks: [TickTask] = []) -> TaskStore {
        let store = Fixtures.store(tasks: tasks)
        undo.groupsByEvent = false
        store.undoManager = undo
        store.lastSeenAt = Fixtures.now
        store.destination = .inbox
        return store
    }

    private func task(
        _ title: String, due: Date? = nil, planned: Date? = nil, deadline: Date? = nil,
        completed: Date? = nil, sortKey: Double = 0, parent: UUID? = nil
    ) -> TickTask {
        var task = Fixtures.task(title: title, dueAt: due, plannedFor: planned ?? due, completedAt: completed, sortKey: sortKey)
        task.deadlineAt = deadline
        task.parentID = parent
        return task
    }

    private func titles(_ rows: [TickTask]) -> [String] { rows.map(\.title) }

    private func name(_ group: ListGroup) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Fixtures.calendar
        formatter.timeZone = Fixtures.timeZone
        formatter.dateFormat = "MMM d"
        switch group {
        case .section(let section): return section.rawValue
        case .day(let day): return formatter.string(from: day)
        case .month(let month): return "month " + formatter.string(from: month)
        case .noDate: return "no date"
        case .page(let tag): return "page \(tag)"
        }
    }

    private func layout(_ store: TaskStore) -> [String] {
        store.groupedTasks().map { "\(name($0.group)): \(titles($0.tasks).joined(separator: ", "))" }
    }

    /// One of every kind of task: Today's three kinds, a day ahead with a deadline missed,
    /// the days of the week, a deadline with no day, the months, the year after, an
    /// undated task with a tag and without, an orphan step, a task's steps, and ticked-off
    /// rows of each, which no group holds.
    private func world() -> (store: TaskStore, tasks: [TickTask]) {
        let essay = task("history essay #school", due: today, sortKey: 3)
        let tasks = [
            task("missed deadline", deadline: Fixtures.date(2026, 9, 18)),
            task("deadline today", deadline: today),
            task("renew passport", due: today, planned: Fixtures.date(2026, 9, 19), sortKey: 1),
            task("call mom", due: today, sortKey: 1),
            essay,
            task("draft", parent: essay.id),
            task("monday, deadline yesterday", due: Fixtures.date(2026, 9, 28), deadline: Fixtures.date(2026, 9, 21)),
            task("laundry", due: Fixtures.date(2026, 9, 23), sortKey: 2),
            task("pay rent #home", due: Fixtures.date(2026, 9, 23), sortKey: 1),
            task("deadline thursday", deadline: Fixtures.date(2026, 9, 24)),
            task("dentist at three", due: Fixtures.date(2026, 9, 25, 15)),
            task("a week out", due: Fixtures.date(2026, 9, 29)),
            task("eight days out", due: Fixtures.date(2026, 9, 30)),
            task("taxes", due: Fixtures.date(2026, 10, 15)),
            task("new year", due: Fixtures.date(2027, 1, 5)),
            task("call the bank", sortKey: 2),
            task("read Dune #reading", sortKey: 1),
            task("loose step, its task gone", sortKey: 3, parent: UUID()),
            task("ticked off today", due: today, completed: Fixtures.date(2026, 9, 22, 9)),
            task("ticked off tomorrow's", due: Fixtures.date(2026, 9, 23), completed: Fixtures.date(2026, 9, 22, 9)),
            task("ticked off, undated", completed: Fixtures.date(2026, 9, 21, 9)),
        ]
        return (store(tasks), tasks)
    }

    // MARK: - One list

    func testTheInboxShowsEveryOpenTaskByDay() {
        let (store, _) = world()
        XCTAssertEqual(layout(store), [
            "today: missed deadline, monday, deadline yesterday, deadline today, renew passport, call mom, history essay #school",
            "Sep 23: pay rent #home, laundry",
            "Sep 24: deadline thursday",
            "Sep 25: dentist at three",
            "Sep 29: a week out",
            "month Sep 1: eight days out",
            "month Oct 1: taxes",
            "month Jan 1: new year",
            "no date: read Dune #reading, call the bank, loose step, its task gone",
        ])
        XCTAssertEqual(store.groupedEntries().first?.entries.last?.steps.map(\.title), ["draft"], "a step shows under its task")
        XCTAssertEqual(store.openInboxCount, 17, "the sidebar counts every open task")
        XCTAssertEqual(store.openCountOnScreen, 17)
    }

    /// Every open task that is not a subtask is in exactly one of the Inbox's groups, the
    /// one ``TaskStore/group(of:)`` names; no subtask and no ticked-off task is in any.
    func testEveryOpenTaskIsInExactlyOneGroup() {
        let (store, tasks) = world()
        let groups = store.groupedTasks()
        for task in tasks {
            let holding = groups.filter { $0.tasks.contains { $0.id == task.id } }.map(\.group)
            if task.isCompleted || store.isSubtask(task) {
                XCTAssertEqual(holding, [], task.title)
                XCTAssertNil(store.group(of: task), task.title)
            } else {
                XCTAssertEqual(holding.count, 1, "\(task.title) is in \(holding)")
                XCTAssertEqual(holding.first, store.group(of: task), task.title)
            }
        }
        // Over the days of a month too, as the week moves on and dates fall into Today.
        for days in 1...40 {
            store.clock = Fixtures.clock.advanced(byDays: days)
            store.rollDayForwardIfNeeded()
            let shown = store.groupedTasks().flatMap(\.tasks).map(\.id)
            XCTAssertEqual(shown.count, Set(shown).count, "day \(days): no row twice")
            XCTAssertEqual(Set(shown), Set(store.listRows().filter { !$0.isCompleted }.map(\.id)), "day \(days): every open row")
        }
    }

    /// The Inbox's Today group is the Today view, row for row and in its order, and there is
    /// none when Today is empty.
    func testTheInboxsTodayGroupIsTheTodayView() {
        let (store, _) = world()
        store.destination = .today
        let todayView = store.groupedTasks()
        store.destination = .inbox
        XCTAssertEqual(store.groupedTasks().first?.group, .section(.today))
        XCTAssertEqual(store.groupedTasks().first?.tasks, todayView.first?.tasks)
        XCTAssertEqual(store.groupedTasks().first?.tasks, store.todayRows())

        let quiet = self.store([task("call the bank"), task("laundry", due: Fixtures.date(2026, 9, 23))])
        XCTAssertEqual(quiet.groupedTasks().map(\.group).first, .day(Fixtures.date(2026, 9, 23)), "no Today group when Today is empty")
    }

    /// A task with a deadline and no day is under its deadline's day in the Inbox, and in
    /// Today only on that day, and from then on once missed.
    func testADeadlineOnlyTaskIsUnderItsDayAndInTodayOnlyOnItsDayOrOnceMissed() throws {
        let thursday = task("lab report", deadline: Fixtures.date(2026, 9, 24))
        let store = store([thursday])
        func group() throws -> ListGroup? { store.group(of: try XCTUnwrap(store.task(id: thursday.id))) }

        XCTAssertEqual(try group(), .day(Fixtures.date(2026, 9, 24)), "Tuesday: under Thursday")
        XCTAssertNil(store.todayGroup(of: thursday), "and not in Today two days early")
        store.clock = Fixtures.clock.advanced(byDays: 1)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(try group(), .day(Fixtures.date(2026, 9, 24)), "Wednesday: still under Thursday, tomorrow")
        XCTAssertEqual(store.openTodayCount, 0, "nor counted on the badge the day before")
        store.clock = Fixtures.clock.advanced(byDays: 2)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(try group(), .section(.today), "Thursday: in Today")
        XCTAssertEqual(store.todayGroup(of: try XCTUnwrap(store.task(id: thursday.id))), .deadline)
        store.clock = Fixtures.clock.advanced(byDays: 5)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(try group(), .section(.today), "once missed, in Today")
        XCTAssertEqual(store.openTodayCount, 1)
    }

    // MARK: - Dropping

    /// A drop under No date takes the row's day and deadline away, as No Date does, and
    /// places it there, as one undo step.
    func testADropUnderNoDateClearsTheDayAndTheDeadlineAsOneUndoStep() throws {
        let essay = task("essay", due: Fixtures.date(2026, 9, 23), deadline: Fixtures.date(2026, 10, 2), sortKey: 5)
        let store = store([essay, task("call the bank", sortKey: 1), task("read Dune #reading", sortKey: 2)])
        store.move(essay.id, toIndex: 1, in: .noDate)
        let after = try XCTUnwrap(store.task(id: essay.id))
        XCTAssertNil(after.dueAt)
        XCTAssertNil(after.plannedFor)
        XCTAssertNil(after.deadlineAt)
        XCTAssertEqual(layout(store), ["no date: call the bank, essay, read Dune #reading"], "where it was dropped")
        XCTAssertEqual(undo.undoActionName, "Move Task")
        store.undo()
        XCTAssertEqual(store.task(id: essay.id), essay, "one undo step")
        XCTAssertFalse(store.canUndo)
    }

    /// A row dropped under Today from another group takes today, as a carried row dropped
    /// among today's does, landing among today's rows below the deadlines and carried ones.
    func testADropUnderTodayGivesTheRowToday() throws {
        let laundry = task("laundry", due: Fixtures.date(2026, 9, 23))
        let thought = task("call the bank")
        let store = store([task("missed", deadline: Fixtures.date(2026, 9, 18)), task("call mom", due: today, sortKey: 1),
                           laundry, thought])
        store.move(laundry.id, toIndex: 0, in: .section(.today))
        XCTAssertEqual(store.task(id: laundry.id)?.dueAt, today)
        XCTAssertEqual(titles(store.todayRows()), ["missed", "laundry", "call mom"], "held below the deadline")
        store.move(thought.id, toIndex: 9, in: .section(.today))
        XCTAssertEqual(store.task(id: thought.id)?.dueAt, today, "an undated row too")
        XCTAssertEqual(titles(store.todayRows()).last, "call the bank")
    }

    /// `Cmd-Up` and `Cmd-Down` in No date step among its open rows alone: the last open row
    /// has nowhere further down to go, whatever ticked-off rows no list shows lie beyond it,
    /// so `Cmd-Down` there changes nothing and records no undo step.
    func testCmdUpAndCmdDownInNoDateStepAmongItsOpenRowsAlone() {
        let first = task("first", sortKey: 1)
        let last = task("last", sortKey: 2)
        let ticked = task("ticked off", completed: Fixtures.date(2026, 9, 22, 8), sortKey: 3)
        let store = store([first, last, ticked])
        XCTAssertEqual(layout(store), ["no date: first, last"])
        store.moveInInbox(last.id, by: 1)
        XCTAssertEqual(store.task(id: last.id)?.sortKey, last.sortKey, "nowhere further down")
        XCTAssertFalse(undo.canUndo, "and no undo step")
        store.moveInInbox(first.id, by: 1)
        XCTAssertEqual(layout(store), ["no date: last, first"], "one step down is past last")
    }

    /// No date reorders by hand, and captures land at its bottom in the order they were
    /// added.
    func testNoDateIsOrderedByHandAndCapturesLandAtItsBottom() {
        let a = task("a", sortKey: 1)
        let b = task("b #reading", sortKey: 2)
        let c = task("c", sortKey: 3)
        let store = store([a, b, c])
        store.move(c.id, toIndex: 0, in: .noDate)
        XCTAssertEqual(layout(store), ["no date: c, a, b #reading"])
        store.moveWithinSection(a.id, by: 1)
        XCTAssertEqual(layout(store), ["no date: c, b #reading, a"])
        store.moveWithinSection(c.id, by: -1)
        XCTAssertEqual(layout(store), ["no date: c, b #reading, a"], "nothing above the first row")
        XCTAssertTrue(store.tasks.allSatisfy { $0.dueAt == nil }, "a reorder never dates")

        let fresh = self.store([task("first, already here", sortKey: 5_000)])
        var clock = Fixtures.clock
        for title in ["second", "third"] {
            clock = clock.advanced(by: 60)
            fresh.clock = clock
            fresh.add(title: title)
        }
        XCTAssertEqual(layout(fresh), ["no date: first, already here, second, third"])
    }

    // MARK: - The carry badge

    /// A task with a day that is not done carries into Today with its badge, as before; a
    /// task with no day never carries and stays under No date.
    func testTheCarryBadgeIsUnchangedForATaskWithADay() {
        let planned = task("renew passport", due: Fixtures.date(2026, 9, 19))
        let undated = task("call the bank")
        let store = store([planned, undated])
        store.lastSeenAt = Fixtures.date(2026, 9, 19, 10)
        store.rollDayForwardIfNeeded()
        let carried = store.tasks.first { $0.id == planned.id }
        XCTAssertEqual(carried?.dueAt, today, "carried into today")
        XCTAssertEqual(carried.map(store.carriedDays(for:)), 3, "with three days on its badge")
        XCTAssertEqual(carried.flatMap(store.todayGroup(of:)), .carried)
        XCTAssertNil(store.task(id: undated.id)?.dueAt, "an undated task is never carried")
        XCTAssertEqual(layout(store), ["today: renew passport", "no date: call the bank"])
    }

    // MARK: - Opening

    /// Tick opens on the Inbox with the capture field holding the keyboard, whatever list an
    /// earlier build remembered at its last quit, which is read no more.
    func testLaunchShowsTheInboxWithTheCaptureFieldFocusedWhateverWasRemembered() throws {
        let suite = "tick.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for remembered in ["today", "study", "page:school", "scheduled", "upcoming", "inbox"] {
            defaults.set(remembered, forKey: "tick.destination")
            let store = TaskStore(clock: Fixtures.clock, session: UserDefaultsSessionState(defaults: defaults))
            XCTAssertEqual(store.destination, .inbox, "remembered \(remembered)")
            XCTAssertEqual(store.focus, .capturing, "remembered \(remembered)")
        }
    }
}
