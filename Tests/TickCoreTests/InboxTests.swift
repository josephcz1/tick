import Foundation
import XCTest
@testable import TickCore

/// The Inbox: every open task with no day, no deadline and no tag, by hand, with what was
/// ticked off sinking below it and then into Done; where an undated capture goes; and how
/// the three lists and a page share the same tasks.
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

    private func layout(_ store: TaskStore) -> [String] {
        store.groupedTasks().map { group, rows in
            let name: String
            switch group {
            case .inbox: name = "inbox"
            case .section(let section): name = section.rawValue
            case .day: name = "day"
            case .month: name = "month"
            case .page(let tag): name = "page \(tag)"
            }
            return "\(name): \(titles(rows).joined(separator: ", "))"
        }
    }

    // MARK: - Done

    /// A task ticked off on an earlier day shows in exactly one Done: Today's with a day or
    /// a deadline and no tag, the Inbox's with neither and no tag, a page's with its tag.
    func testATickedOffTaskShowsInExactlyOneDone() {
        let yesterday = Fixtures.date(2026, 9, 21, 9)
        let dated = task("filed the report", due: Fixtures.date(2026, 9, 21), completed: yesterday)
        let deadline = task("sent the form", deadline: Fixtures.date(2026, 9, 21), completed: yesterday)
        let undated = task("looked up the bus times", completed: yesterday)
        let tagged = task("read Dune #reading", completed: yesterday)
        let store = store([dated, deadline, undated, tagged])

        var shown: [UUID: [Destination]] = [:]
        for destination in [Destination.today, .inbox, .scheduled, .page("reading")] {
            store.destination = destination
            let done = store.groupedTasks().first { $0.group == .section(.done) }?.tasks ?? []
            for row in done { shown[row.id, default: []].append(destination) }
            for row in [dated, deadline, undated, tagged] {
                XCTAssertEqual(store.group(of: row) == .section(.done), done.contains { $0.id == row.id },
                               "\(row.title) in \(destination): group(of:) agrees with the list")
            }
        }
        XCTAssertEqual(shown[dated.id], [.today])
        XCTAssertEqual(shown[deadline.id], [.today])
        XCTAssertEqual(shown[undated.id], [.inbox], "an undated task's history is the Inbox's, not also Today's")
        XCTAssertEqual(shown[tagged.id], [.page("reading")])
        XCTAssertEqual(Set(store.todayDoneRows().map(\.id)), [dated.id, deadline.id])
    }

    /// Clear Done clears the Done on screen, Today's or the Inbox's, and only its own rows,
    /// as one undo step; elsewhere it clears nothing.
    func testClearDoneClearsOnlyTheDoneOnScreen() {
        let yesterday = Fixtures.date(2026, 9, 21, 9)
        let dated = task("filed the report", due: Fixtures.date(2026, 9, 21), completed: yesterday)
        let undated = task("looked up the bus times", completed: yesterday)
        let undatedToo = task("sorted the mail", completed: Fixtures.date(2026, 9, 20, 9), sortKey: 1)
        let tagged = task("read Dune #reading", completed: yesterday)
        let store = store([dated, undated, undatedToo, tagged])
        let all = Set([dated.id, undated.id, undatedToo.id, tagged.id])

        for destination in [Destination.scheduled, .page("reading")] {
            store.destination = destination
            XCTAssertFalse(store.offersClearDone, "\(destination)")
            XCTAssertFalse(store.hasClearableDoneRows, "\(destination)")
            store.clearDone()
            XCTAssertEqual(Set(store.tasks.map(\.id)), all, "\(destination) clears nothing")
        }

        store.destination = .inbox
        XCTAssertTrue(store.offersClearDone)
        XCTAssertTrue(store.hasClearableDoneRows)
        store.clearDone()
        XCTAssertEqual(Set(store.tasks.map(\.id)), [dated.id, tagged.id], "the Inbox clears its own two")
        XCTAssertFalse(store.hasClearableDoneRows)
        store.undo()
        XCTAssertEqual(Set(store.tasks.map(\.id)), all, "one undo step brings both back")

        store.destination = .today
        XCTAssertTrue(store.hasClearableDoneRows)
        store.clearDone()
        XCTAssertEqual(Set(store.tasks.map(\.id)), [undated.id, undatedToo.id, tagged.id], "Today clears only its own")
        store.undo()
        XCTAssertEqual(Set(store.tasks.map(\.id)), all)

        store.destination = .inbox
        store.filterText = "bus"
        XCTAssertFalse(store.offersClearDone, "a search's Done is only the matches")
        store.clearDone()
        XCTAssertEqual(Set(store.tasks.map(\.id)), all)
    }

    /// What enables Clear Done never drifts from what it deletes: in Today, the Inbox,
    /// Scheduled, a page and a search, across mixed sets, including a ticked-off step that
    /// is not a row of its own and an orphan step that is.
    func testHasClearableDoneRowsAgreesWithTheRowsClearDoneDeletes() {
        let yesterday = Fixtures.date(2026, 9, 21, 9)
        let earlier = Fixtures.date(2026, 9, 18, 9)
        let parent = task("essay", due: today)
        let sets: [String: [TickTask]] = [
            "mixed": [
                task("filed the report", due: Fixtures.date(2026, 9, 21), completed: yesterday),
                task("sent the form", deadline: Fixtures.date(2026, 9, 21), completed: earlier),
                task("looked up the bus times", completed: yesterday),
                task("read Dune #reading", completed: yesterday),
                task("ticked today", due: today, completed: Fixtures.date(2026, 9, 22, 9)),
                task("ticked today, undated", completed: Fixtures.date(2026, 9, 22, 9)),
                task("open", due: today),
                task("open, undated"),
                parent,
                task("outline", completed: yesterday, parent: parent.id),
                task("orphan step", completed: yesterday, parent: UUID()),
            ],
            "only the Inbox's": [task("looked up the bus times", completed: yesterday), task("open", due: today)],
            "only Today's": [task("filed the report", due: Fixtures.date(2026, 9, 21), completed: yesterday)],
            "only a page's": [task("read Dune #reading", completed: yesterday)],
            "only a step": [parent, task("outline", completed: yesterday, parent: parent.id)],
            "nothing": [],
        ]
        for (name, tasks) in sets {
            let store = store(tasks)
            for destination in [Destination.today, .inbox, .scheduled, .page("reading")] {
                for search in ["", "e"] {
                    store.destination = destination
                    store.filterText = search
                    XCTAssertEqual(store.hasClearableDoneRows, !store.clearableDoneRows().isEmpty,
                                   "\(name) in \(destination), search '\(search)'")
                }
            }
        }
        // The cases above hold both answers, so the agreement is not all `false`.
        let store = store(sets["mixed"] ?? [])
        store.destination = .inbox
        XCTAssertEqual(Set(titles(store.clearableDoneRows())), ["looked up the bus times", "orphan step"])
        XCTAssertTrue(store.hasClearableDoneRows)
        store.destination = .today
        XCTAssertEqual(Set(titles(store.clearableDoneRows())), ["filed the report", "sent the form"])
        let step = self.store(sets["only a step"] ?? [])
        XCTAssertFalse(step.hasClearableDoneRows, "a step is cleared with its task, never on its own")
    }

    // MARK: - Membership

    /// The Inbox holds every open task with no day, no deadline and no tag, by hand; what
    /// was ticked off today sinks below the open ones, and what was ticked off on an
    /// earlier day is its Done. A dated task, a deadline, a tag and a step are not its.
    func testTheInboxHoldsEveryTaskWithNoDateAndNoTag() {
        let parent = task("history essay", due: today)
        let store = store([
            task("call the bank", sortKey: 2),
            task("buy a card", sortKey: 1),
            task("bus times, ticked off today", completed: Fixtures.date(2026, 9, 22, 9), sortKey: 0),
            task("old thought, ticked off yesterday", completed: Fixtures.date(2026, 9, 21, 9)),
            task("today", due: today),
            task("tomorrow", due: Fixtures.date(2026, 9, 23)),
            task("deadline next month", deadline: Fixtures.date(2026, 10, 20)),
            task("missed deadline", deadline: Fixtures.date(2026, 9, 1)),
            task("read Dune #reading"),
            parent,
            task("draft, a step", parent: parent.id),
            task("loose step, its task gone", sortKey: 3, parent: UUID()),
        ])
        XCTAssertEqual(layout(store), [
            "inbox: buy a card, call the bank, loose step, its task gone, bus times, ticked off today",
            "done: old thought, ticked off yesterday",
        ])
        XCTAssertEqual(store.openInboxCount, 3, "the sidebar counts what is open")
        XCTAssertEqual(store.openCountOnScreen, 3)
        XCTAssertEqual(store.group(of: store.tasks[0]), .inbox)
        XCTAssertNil(store.group(of: store.tasks[4]), "a dated task is not the Inbox's")
    }

    /// An undated, untagged task is in the Inbox and not in Today; an undated tagged one is
    /// only in its page: not in Today, the Inbox or Scheduled.
    func testAnUndatedTaskIsTheInboxsOrOnlyItsPagesNeverTodays() {
        let loose = task("call the bank")
        let tagged = task("read Dune #reading")
        let store = store([loose, tagged])
        for destination in [Destination.today, .inbox, .scheduled, .page("reading")] {
            store.destination = destination
            let shown = Set(store.groupedTasks().flatMap(\.tasks).map(\.id))
            XCTAssertEqual(shown.contains(loose.id), destination == .inbox, "\(destination)")
            XCTAssertEqual(shown.contains(tagged.id), destination == .page("reading"), "\(destination)")
        }
        XCTAssertNil(store.todayGroup(of: loose))
        XCTAssertEqual(store.openTodayCount, 0, "neither is counted on the badge")
    }

    /// A capture's words name its date and nothing else does: a capture that names none
    /// has no day and no deadline, so it goes to the Inbox, or to its page with a tag.
    func testACaptureThatNamesNoDateGoesToTheInboxOrItsPage() throws {
        let store = store()
        store.destination = .today
        let thought = store.add(store.parser.parse("call mom", now: store.now))
        let dune = store.add(store.parser.parse("read Dune #reading", now: store.now))
        let dated = store.add(store.parser.parse("call mom today", now: store.now))
        let due = store.add(store.parser.parse("essay before thursday", now: store.now))
        XCTAssertNil(thought.dueAt)
        XCTAssertNil(thought.deadlineAt)
        XCTAssertNil(dune.dueAt)
        XCTAssertEqual(dated.dueAt, today)
        XCTAssertNil(due.dueAt)
        XCTAssertEqual(due.deadlineAt, Fixtures.date(2026, 9, 23), "before Thursday is due Wednesday")
        XCTAssertEqual(titles(store.todayRows()), ["essay", "call mom"], "the deadline in range, then today's")
        store.destination = .inbox
        XCTAssertEqual(store.orderedTaskIDs(), [thought.id])
        store.destination = .page("reading")
        XCTAssertEqual(store.orderedTaskIDs(), [dune.id])
    }

    /// Captures land at the bottom of the Inbox, in the order they were added.
    func testCapturesLandInTheOrderTheyWereAdded() {
        let store = store([task("first, already here", sortKey: 5_000)])
        var clock = Fixtures.clock
        for title in ["second", "third", "fourth"] {
            clock = clock.advanced(by: 60)
            store.clock = clock
            store.add(title: title)
        }
        XCTAssertEqual(titles(store.groupedTasks().first?.tasks ?? []), ["first, already here", "second", "third", "fourth"])
    }

    /// A drag or a `Cmd` arrow in the Inbox only reorders, never gives a date, and a row
    /// that is not the Inbox's does not move there.
    func testTheInboxReordersByHandAndNeverGivesADate() {
        let a = task("a", sortKey: 1)
        let b = task("b", sortKey: 2)
        let c = task("c", sortKey: 3)
        let dated = task("tomorrow", due: Fixtures.date(2026, 9, 23))
        let store = store([a, b, c, dated])
        store.move(c.id, toIndex: 0, in: .inbox)
        XCTAssertEqual(titles(store.groupedTasks().first?.tasks ?? []), ["c", "a", "b"])
        store.moveWithinSection(a.id, by: 1)
        XCTAssertEqual(titles(store.groupedTasks().first?.tasks ?? []), ["c", "b", "a"])
        store.moveWithinSection(c.id, by: -1)
        XCTAssertEqual(titles(store.groupedTasks().first?.tasks ?? []), ["c", "b", "a"], "nothing above the first row")
        XCTAssertTrue(store.tasks.filter { $0.title != "tomorrow" }.allSatisfy { $0.dueAt == nil }, "a reorder never dates")
        store.move(dated.id, toIndex: 0, in: .inbox)
        XCTAssertEqual(store.task(id: dated.id), dated, "a dated row is not the Inbox's to place")
        store.undo()
        XCTAssertEqual(titles(store.groupedTasks().first?.tasks ?? []), ["c", "a", "b"], "one undo per move")
    }

    /// No Date (`X`) on a dated task takes its day and its deadline away: with no tag it goes
    /// to the Inbox, with a tag only to its page.
    func testNoDateMovesATaskToTheInboxOrItsPage() {
        let loose = task("call the bank", due: Fixtures.date(2026, 9, 23))
        let tagged = task("read Dune #reading", due: Fixtures.date(2026, 9, 23))
        let due = task("essay", due: Fixtures.date(2026, 9, 23), deadline: Fixtures.date(2026, 10, 2), sortKey: 1)
        let store = store([loose, tagged, due])
        XCTAssertEqual(store.openInboxCount, 0)
        for id in [loose.id, tagged.id, due.id] { store.clearDayAndDeadline(id) }
        XCTAssertEqual(store.orderedTaskIDs(), [loose.id, due.id], "a deadline goes with the day")
        store.destination = .scheduled
        XCTAssertEqual(store.orderedTaskIDs(), [])
        store.destination = .page("reading")
        XCTAssertEqual(store.orderedTaskIDs(), [tagged.id])
    }

    // MARK: - The carry badge

    /// A task with a day that is not done carries to the next day with its badge, as
    /// before; a task with no day never carries and has none.
    func testTheCarryBadgeIsUnchangedForATaskWithADay() {
        let planned = task("renew passport", due: Fixtures.date(2026, 9, 19))
        let undated = task("call the bank")
        let store = store([planned, undated])
        store.clock = FixedClock(now: Fixtures.date(2026, 9, 22, 10), calendar: Fixtures.calendar)
        store.rollDayForwardIfNeeded()
        let carried = store.tasks.first { $0.id == planned.id }
        XCTAssertEqual(carried?.dueAt, today, "carried into today")
        XCTAssertEqual(carried.map(store.carriedDays(for:)), 3, "with three days on its badge")
        XCTAssertEqual(carried.flatMap(store.todayGroup(of:)), .carried)
        XCTAssertNil(store.task(id: undated.id)?.dueAt, "an undated task is never carried")
        XCTAssertEqual(store.task(id: undated.id).map(store.carriedDays(for:)), 0)
        XCTAssertEqual(store.orderedTaskIDs(), [undated.id], "and stays in the Inbox")
    }

    // MARK: - Remembering the list

    /// The list on screen is remembered as `inbox` or `scheduled`; a preview build of this
    /// branch remembered Scheduled as `upcoming`, which still restores to Scheduled.
    func testTheRememberedListRestoresAndUpcomingMeansScheduled() throws {
        XCTAssertEqual(Destination(rawValue: "inbox"), .inbox)
        XCTAssertEqual(Destination(rawValue: "scheduled"), .scheduled)
        XCTAssertEqual(Destination(rawValue: "upcoming"), .scheduled)
        XCTAssertEqual(Destination.inbox.rawValue, "inbox")
        XCTAssertEqual(Destination.scheduled.rawValue, "scheduled")

        let suite = "tick.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("upcoming", forKey: "tick.destination")
        let session = UserDefaultsSessionState(defaults: defaults)
        XCTAssertEqual(session.destination, .scheduled)
        XCTAssertEqual(TaskStore(clock: Fixtures.clock, session: session).destination, .scheduled)
        session.destination = .inbox
        XCTAssertEqual(defaults.string(forKey: "tick.destination"), "inbox")
    }
}
