import Foundation
import XCTest
@testable import TickCore

/// The rows of the spec's performance contract that a unit test can actually decide.
///
/// Each one times work on a monotonic `ContinuousClock` while the store's own clock
/// stays pinned, so nothing here reads the wall clock for its logic and nothing sleeps.
/// They run in a debug build, which is the pessimistic case: the shipped binary is built
/// with `-c release`.
///
/// See `docs/performance-contract.md` for implemented test and signpost coverage
/// and measurement limits.
@MainActor
final class PerformanceBudgetTests: XCTestCase {
    /// Seconds the work took, as a `Duration`.
    private func time(_ work: () -> Void) -> Duration {
        let start = ContinuousClock.now
        work()
        return ContinuousClock.now - start
    }

    /// How many full sorts of `store`'s rows `work` costs, and how long it took.
    ///
    /// For the 5,000-task reads, whose wall-clock time says more about the machine than
    /// the code: the CI runner is a shared Mac, and when its performance cores are busy
    /// the whole test process can run several times slower for its entire life. Timing
    /// `work` against a sort of the same rows, alternately in the same process, cancels
    /// that out. The fastest of several rounds of each drops any round that was preempted.
    private func costInSorts(of store: TaskStore, _ work: () -> Void) -> (sorts: Double, elapsed: Duration) {
        var elapsed = Duration.seconds(1_000)
        var sort = Duration.seconds(1_000)
        for _ in 0..<9 {
            elapsed = min(elapsed, time(work))
            sort = min(sort, time { _ = store.tasks.sorted(by: Sectioning.isOrderedBefore) })
        }
        return (elapsed / sort, elapsed)
    }

    private func tasks(_ count: Int, dueAt: Date, hasTime: Bool = false) -> [TickTask] {
        (0..<count).map { index in
            Fixtures.task(
                title: "task \(index)",
                dueAt: dueAt,
                dueHasTime: hasTime,
                plannedFor: dueAt,
                sortKey: Double(index) * SortKey.gap
            )
        }
    }

    // MARK: - Midnight transition, 500 carried tasks: 220 ms

    func testTheMidnightTransitionAtFiveHundredCarriedTasksIsWithinBudget() {
        let yesterday = Fixtures.date(2026, 9, 21, 9, 0)
        let store = Fixtures.store(tasks: tasks(500, dueAt: yesterday, hasTime: true))
        store.lastSeenAt = yesterday

        let elapsed = time { store.rollDayForward() }

        XCTAssertEqual(store.tasks.filter { $0.dueAt == Fixtures.date(2026, 9, 22) }.count, 500)
        XCTAssertLessThan(elapsed, .milliseconds(220), "the whole boundary took \(elapsed)")
    }

    /// The roll is one command, so its undo carries the same budget.
    func testUndoingTheMidnightTransitionIsWithinTheSameBudget() {
        let yesterday = Fixtures.date(2026, 9, 21, 9, 0)
        let store = Fixtures.store(tasks: tasks(500, dueAt: yesterday, hasTime: true))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        store.lastSeenAt = yesterday
        store.rollDayForward()

        let elapsed = time { store.undo() }

        XCTAssertEqual(store.tasks.filter { $0.dueAt == yesterday }.count, 500)
        XCTAssertLessThan(elapsed, .milliseconds(220), "undoing the boundary took \(elapsed)")
    }

    // MARK: - Date key to row settled: 180 ms

    /// `T`, `M`, `W`, `N` and `X` all funnel into one `Reschedule`, and the row is
    /// "settled" once the list's read returns it under its new header. Both halves are
    /// timed together, over a list far larger than anyone's todo list.
    func testADateKeyToTheRowSettledInItsNewSectionIsWithinBudget() {
        let store = Fixtures.store(tasks: tasks(1_000, dueAt: Fixtures.date(2026, 9, 22)))
        guard let target = store.tasks.last else { return XCTFail("fixture missing") }
        let tomorrow = Fixtures.date(2026, 9, 23)

        var settled: [(section: Section, tasks: [TickTask])] = []
        let elapsed = time {
            store.reschedule(target.id, to: tomorrow, hasTime: false)
            settled = store.sectionedTasks()
        }

        XCTAssertEqual(settled.first { $0.section == .tomorrow }?.tasks.map(\.id), [target.id])
        XCTAssertLessThan(elapsed, .milliseconds(180), "the reschedule and the read took \(elapsed)")
    }

    // MARK: - A command on the selected row at 5,000 tasks

    /// What keeping the selection on screen adds to `step`, in sorts of the same 5,000
    /// tasks: `step` with `select` choosing a row first, against `step` with nothing
    /// selected. Each round ends with the read the window draws after a change.
    private func selectionShare(of store: TaskStore, select: @escaping () -> Void, _ step: @escaping () -> Void) -> Double {
        _ = store.groupedEntries()
        let bare = costInSorts(of: store) {
            store.selectedTaskID = nil
            step()
        }
        let selected = costInSorts(of: store) {
            select()
            step()
        }
        return selected.sorts - bare.sorts
    }

    /// Ticking off the selected row in the Inbox, which takes the selection to the row
    /// below, and undoing it: the list before each is the one the window last drew, and
    /// after it only the selected row, and the row below when it left, are asked whether
    /// they are on screen. About 0.4 sorts for the two; reading the list again after each,
    /// as the rule once did, cost about three more. Held under one sort.
    func testTickingTheSelectedRowAtFiveThousandTasksAddsNoReadOfTheList() throws {
        let store = Fixtures.store(tasks: lensSeeds())
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        store.destination = .inbox
        let target = try XCTUnwrap(store.todayRows().last)
        let share = selectionShare(of: store, select: { store.selectedTaskID = target.id }) {
            store.toggleComplete(target.id)
            _ = store.groupedEntries()
            store.undo()
            _ = store.groupedEntries()
        }
        XCTAssertNil(store.task(id: target.id)?.completedAt, "every tick was undone")
        XCTAssertLessThan(share, 1, "the selection added \(share) sorts to a tick and its undo")
    }

    /// A date key on the selected row in Today, which takes it out of the list and the
    /// selection to the row below, then back: about 0.4 sorts more with a row selected
    /// than without, held under one.
    func testADateKeyOnTheSelectedRowAtFiveThousandTasksAddsNoReadOfTheList() throws {
        let store = Fixtures.store(tasks: lensSeeds())
        store.destination = .today
        let target = try XCTUnwrap(store.todayRows().last)
        let share = selectionShare(of: store, select: { store.selectedTaskID = target.id }) {
            store.reschedule(target.id, to: Fixtures.date(2026, 9, 23), hasTime: false)
            _ = store.groupedEntries()
            store.reschedule(target.id, to: Fixtures.date(2026, 9, 22), hasTime: false)
            _ = store.groupedEntries()
        }
        XCTAssertLessThan(share, 1, "the selection added \(share) sorts to two date keys")
    }

    // MARK: - The list's read at 5,000 tasks

    /// The spec budgets scrolling 5,000 tasks at 120 fps, which is 8.3 ms a frame. The
    /// frame itself needs a window, but the read the frame is built from does not: this
    /// is the part of that budget a unit test can hold, and it is the part that used to
    /// cost 232 ms when the list asked for one section at a time.
    ///
    /// The bound is not 8.3 ms. This runs unoptimised - about 5 ms here against roughly
    /// 1 ms in the release build the user gets - and on a shared machine, so a wall-clock
    /// bound would be asserting the machine's mood. What it does assert is the shape: the
    /// read costs about one sort of the rows, one pass over the array, not one pass per
    /// section.
    func testTheWholeListReadAtFiveThousandTasksFitsInAFrame() {
        var seeds: [TickTask] = []
        for day in 0..<10 {
            let due = Fixtures.date(2026, 9, 15 + day)
            seeds += tasks(500, dueAt: due)
        }
        let store = Fixtures.store(tasks: seeds)
        XCTAssertEqual(store.tasks.count, 5_000)

        // One warm pass before the measured ones: the first call pays for the first-touch
        // page faults of an array this size, which is not what the budget is about.
        _ = store.sectionedTasks()
        var rows = 0
        let cost = costInSorts(of: store) { rows = store.sectionedTasks().reduce(0) { $0 + $1.tasks.count } }

        XCTAssertEqual(rows, 5_000)
        XCTAssertLessThan(cost.sorts, 3, "the list's whole read took \(cost.elapsed), \(cost.sorts) sorts")
    }

    /// Five thousand tasks over twenty days around today, carried, planned and coming up,
    /// with deadlines on some and two tags on each.
    private func lensSeeds() -> [TickTask] {
        var seeds: [TickTask] = []
        for day in 0..<20 {
            let due = Fixtures.date(2026, 9, 12 + day)
            seeds += (0..<250).map { index in
                var task = Fixtures.task(
                    title: "task \(index) for the week #course\(index % 20) #term",
                    dueAt: due,
                    plannedFor: due,
                    sortKey: Double(index) * SortKey.gap
                )
                if index % 25 == 0 { task.deadlineAt = Fixtures.date(2026, 9, 20 + index % 10) }
                return task
            }
        }
        // The roll has carried everything before today into it.
        return seeds.map { DayBoundary.carried($0, now: Fixtures.now, calendar: Fixtures.calendar) }
    }

    /// The Today view's read and its open count: every task classified by the lens, the
    /// rows it shows sorted into their groups, and the carried rows bucketed by the day they
    /// were planned for. About 1 sort; bounded under 3, as the day layout is.
    func testTheTodayLensAtFiveThousandTasksFitsInAFrame() {
        let store = Fixtures.store(tasks: lensSeeds())
        store.destination = .today
        _ = store.groupedTasks()
        var rows = 0
        var open = 0
        let cost = costInSorts(of: store) {
            rows = store.groupedTasks().reduce(0) { $0 + $1.tasks.count }
            open = store.openTodayCount
        }
        XCTAssertEqual(rows, 2_795, "eleven days carried or planned for today, and the forty-five later rows whose deadline was missed")
        XCTAssertEqual(open, rows)
        XCTAssertLessThan(cost.sorts, 3, "the Today view's read took \(cost.elapsed), \(cost.sorts) sorts")
    }

    /// The Inbox's read over dated tasks: Today's rows by the lens, the rest by day and by
    /// month, in one walk and a sort of each group. About 1.2 sorts; bounded under 3.
    func testTheInboxsDaysAtFiveThousandTasksFitInAFrame() {
        let store = Fixtures.store(tasks: lensSeeds())
        store.destination = .inbox
        _ = store.groupedTasks()
        var rows = 0
        let cost = costInSorts(of: store) { rows = store.groupedTasks().reduce(0) { $0 + $1.tasks.count } }
        XCTAssertEqual(rows, 5_000, "every task, each once")
        XCTAssertLessThan(cost.sorts, 3, "the Inbox's read took \(cost.elapsed), \(cost.sorts) sorts")
    }

    /// The Inbox's read and its sidebar count over a list half undated: every open task,
    /// the undated ones under No date; a tenth of the undated ones are ticked off, which no
    /// list shows.
    /// About 0.6 sorts; bounded under 3, as the other lists are.
    func testTheInboxAtFiveThousandTasksFitsInAFrame() {
        let seeds: [TickTask] = (0..<5_000).map { index in
            guard index % 2 == 0 else {
                let due = Fixtures.date(2026, 9, 12 + index % 20)
                return Fixtures.task(title: "task \(index) #course\(index % 20)", dueAt: due, plannedFor: due,
                                     sortKey: Double(index) * SortKey.gap)
            }
            return Fixtures.task(title: "thought \(index)", completedAt: index % 20 == 0 ? Fixtures.date(2026, 9, 21) : nil,
                                 sortKey: Double(5_000 - index) * SortKey.gap)
        }
        let store = Fixtures.store(tasks: seeds)
        store.destination = .inbox
        _ = store.groupedTasks()
        var rows = 0
        var open = 0
        let cost = costInSorts(of: store) {
            rows = store.groupedTasks().reduce(0) { $0 + $1.tasks.count }
            open = store.openInboxCount
        }
        XCTAssertEqual(rows, 4_750)
        XCTAssertEqual(open, 4_750)
        XCTAssertLessThan(cost.sorts, 3, "the Inbox's read took \(cost.elapsed), \(cost.sorts) sorts")
    }

    /// A page of 1,250 tasks with three subtasks each, 5,000 tasks in all: the list's read
    /// with every task's subtasks under it, and the order `Up` / `Down` walk. The subtasks
    /// come from the step index, one lookup per task, so the read costs about what the
    /// page's own read does, about 0.3 sorts; a list asking every task for its subtasks by
    /// walking the array would cost far more. Bounded under 3.
    func testAListWithManySubtasksAtFiveThousandTasksFitsInAFrame() {
        var seeds: [TickTask] = []
        for index in 0..<1_250 {
            let task = Fixtures.task(title: "task \(index) #course", sortKey: Double(index) * SortKey.gap)
            seeds.append(task)
            for step in 0..<3 {
                var subtask = Fixtures.task(title: "step \(step) of \(index)", sortKey: Double(3 - step) * SortKey.gap)
                subtask.parentID = task.id
                seeds.append(subtask)
            }
        }
        let store = Fixtures.store(tasks: seeds)
        store.destination = .page("course")
        _ = store.groupedEntries()
        var rows = 0
        var walked = 0
        let cost = costInSorts(of: store) {
            rows = store.groupedEntries().reduce(0) { $0 + $1.entries.reduce(0) { $0 + 1 + $1.steps.count } }
            walked = store.orderedTaskIDs().count
        }
        XCTAssertEqual(rows, 5_000)
        XCTAssertEqual(walked, 5_000)
        XCTAssertEqual(store.groupedEntries().first?.entries.first?.steps.map(\.title), ["step 2 of 0", "step 1 of 0", "step 0 of 0"],
                       "each task's subtasks in their order")
        XCTAssertLessThan(cost.sorts, 3, "the list's read with its subtasks took \(cost.elapsed), \(cost.sorts) sorts")
    }

    /// The sidebar's pages: every task's tags from the store's tag index, counted per tag.
    /// About half a sort; bounded under 2.
    func testTheSidebarsPagesAtFiveThousandTasksFitInAFrame() {
        let store = Fixtures.store(tasks: lensSeeds())
        _ = store.sidebarPages()
        var pages = 0
        let cost = costInSorts(of: store) { pages = store.sidebarPages().count }
        XCTAssertEqual(pages, 21)
        XCTAssertLessThan(cost.sorts, 2, "the sidebar's pages took \(cost.elapsed), \(cost.sorts) sorts")
    }

    // MARK: - The running session among 5,000 sessions

    /// Done means 7 bounds the Study view at 5,000 sessions, and the menu bar reads the
    /// running one once a second.
    /// The read is a look in the store's index of the sessions running here, not a walk of
    /// every session, which is what each read used to cost.
    /// Ten reads cost about a thirtieth of one walk; held under one walk, where ten walks
    /// would cost ten.
    func testReadingTheRunningSessionAmongFiveThousandSessionsWalksNone() {
        let store = Fixtures.store()
        for index in 0..<4_997 {
            let start = Fixtures.now.addingTimeInterval(Double(index - 5_000) * 3_600)
            store.upsertSession(StudySession(kind: .study, startedAt: start, endedAt: start.addingTimeInterval(1_800),
                                             createdAt: start, updatedAt: start, timedHere: index.isMultiple(of: 2)))
        }
        // Two running here, the newest the one, and a newer one the other Mac is timing.
        let older = StudySession(kind: .study, startedAt: Fixtures.now.addingTimeInterval(-600), createdAt: Fixtures.now,
                                 updatedAt: Fixtures.now, timedHere: true)
        let newest = StudySession(kind: .homework, startedAt: Fixtures.now.addingTimeInterval(-300), createdAt: Fixtures.now,
                                  updatedAt: Fixtures.now, timedHere: true)
        let elsewhere = StudySession(kind: .study, startedAt: Fixtures.now, createdAt: Fixtures.now, updatedAt: Fixtures.now)
        for session in [older, newest, elsewhere] {
            store.upsertSession(session)
        }
        XCTAssertEqual(store.sessions.count, 5_000)

        var found: StudySession?
        var reads = Duration.seconds(1_000)
        var walk = Duration.seconds(1_000)
        for _ in 0..<9 {
            reads = min(reads, time { for _ in 0..<10 { found = store.runningSession } })
            walk = min(walk, time { _ = store.sessions.values.filter { $0.timedHere && $0.isRunning }.max { $0.startedAt < $1.startedAt } })
        }
        XCTAssertEqual(found, newest)
        XCTAssertLessThan(reads / walk, 1, "ten reads took \(reads), one walk of the sessions \(walk)")
    }

    // MARK: - The Study view at 5,000 sessions

    /// Five thousand sessions, seven a day back from today for about two years, in twenty
    /// classes and none, both kinds, the latest of each day running past midnight, and one
    /// running now: far more than anyone times.
    private func studySeeds() -> TaskStore {
        let store = Fixtures.store()
        let hours: [Double] = [8, 10.5, 13, 15.25, 17, 20.5, 23.5]
        for index in 0..<4_999 {
            let day = index / hours.count
            let start = Fixtures.date(2026, 9, 21).addingTimeInterval(Double(-day) * 86_400 + hours[index % hours.count] * 3_600)
            let tag = index % 21 == 0 ? nil : "course\(index % 21)"
            store.upsertSession(StudySession(pageTag: tag, kind: index.isMultiple(of: 3) ? .homework : .study, startedAt: start,
                                             endedAt: start.addingTimeInterval(Double(25 + index % 70) * 60), createdAt: start,
                                             updatedAt: start, timedHere: true))
        }
        store.upsertSession(StudySession(pageTag: "course1", kind: .study, startedAt: Fixtures.now.addingTimeInterval(-1_800),
                                         createdAt: Fixtures.now, updatedAt: Fixtures.now, timedHere: true))
        XCTAssertEqual(store.sessions.count, 5_000)
        return store
    }

    /// How many sorts of `store`'s sessions by start `work` costs, and how long it took, as
    /// ``costInSorts(of:_:)`` does for tasks.
    private func costInSessionSorts(of store: TaskStore, _ work: () -> Void) -> (sorts: Double, elapsed: Duration) {
        var elapsed = Duration.seconds(1_000)
        var sort = Duration.seconds(1_000)
        for _ in 0..<9 {
            elapsed = min(elapsed, time(work))
            sort = min(sort, time { _ = store.sessions.values.sorted { $0.startedAt < $1.startedAt } })
        }
        return (elapsed / sort, elapsed)
    }

    /// Done means 7: everything the Study view reads at 5,000 sessions - its four totals,
    /// time by class and by kind, a page's week, and the selected day's sessions - is a few
    /// walks of the sessions with a handful of comparisons each, never a calendar call per
    /// session.
    /// It costs about 0.4 sorts of the sessions; held under 1.5.
    func testTheStudyViewsTotalsAtFiveThousandSessionsCostAFewSorts() {
        let store = studySeeds()
        var totals: StudyTotals?
        var classes = 0
        var day = 0
        let week = StudyPeriod.week(containing: Fixtures.now)
        let cost = costInSessionSorts(of: store) {
            totals = store.studyTotals()
            classes = store.studyTimeByClass(in: .allTime).count
            _ = store.studyTimeByClass(in: week)
            _ = store.studyTimeByKind(in: .allTime)
            _ = store.studyTimeByKind(in: week)
            _ = store.studyTime(ofPage: "course1", in: week)
            day = store.studySessions(on: Fixtures.now).count
        }
        XCTAssertEqual(totals?.today, 1_860, "the half hour running and the minute past midnight")
        XCTAssertEqual(classes, 21)
        XCTAssertEqual(day, 2, "the one running, and the night before's past midnight")
        XCTAssertLessThan(cost.sorts, 1.5, "the Study view's totals took \(cost.elapsed), \(cost.sorts) sorts")
    }

    /// Done means 7: the week graphic at 5,000 sessions walks them once, and asks the
    /// calendar only about the week's own few.
    /// It costs about 0.04 sorts of the sessions; held under 0.5.
    func testTheWeekGraphicAtFiveThousandSessionsCostsAFewSorts() {
        let store = studySeeds()
        var week: StudyWeek?
        let cost = costInSessionSorts(of: store) { week = store.studyWeek(containing: Fixtures.now) }
        XCTAssertEqual(week?.days.count, 7)
        XCTAssertEqual(week?.hours, Optional(0..<24))
        XCTAssertLessThan(cost.sorts, 0.5, "the week graphic took \(cost.elapsed), \(cost.sorts) sorts")
    }

    // MARK: - Importing a batch from the other Mac

    /// A thousand changes from the other Mac arriving at once into a 5,000-task list are
    /// one change to ``TaskStore/tasks`` - one re-render - and cost a few sorts' worth, not
    /// one walk of the array per change.
    ///
    /// It costs about 5.7 sorts: re-reading the tags of the thousand renamed titles, which
    /// any rename costs, one index of the rows, and the merge itself. Held under 9. Before
    /// the carry rule hoisted its start of day and tags were read once, it was 18.
    func testImportingAThousandRemoteChangesIntoFiveThousandTasksIsOneChangeAndAFewSorts() async {
        let due = Fixtures.date(2026, 9, 25)
        let seeds = (0..<5_000).map { index in
            Fixtures.task(title: "task \(index) #course\(index % 20)", dueAt: due, plannedFor: due, sortKey: Double(index) * SortKey.gap)
        }
        let store = Fixtures.store(tasks: seeds)
        try? await store.startSync(SyncReplica(device: SyncDeviceID(rawValue: "mac-a")), seedingTagColors: true)

        // Ten batches, each renaming a different thousand tasks with newer stamps, so
        // every round of the measurement imports real changes.
        let other = SyncDeviceID(rawValue: "mac-b")
        let wall = HybridLogicalClock.milliseconds(Fixtures.now) + 60_000
        let batches = (0..<10).map { round in
            SyncIncoming(ops: seeds[(round % 5) * 1_000..<(round % 5) * 1_000 + 1_000].enumerated().map { offset, task in
                SyncOp(taskID: task.id, action: .set(.title, .text("renamed \(round) \(offset) #course\(offset % 20)")),
                       stamp: SyncStamp(wall: wall + Int64(round), counter: Int64(offset), device: other))
            })
        }

        let changes = countChanges(to: store) { store.receive(batches[0]) }
        XCTAssertEqual(changes, 1, "a batch is one change to the list")
        XCTAssertEqual(store.tasks.filter { $0.title.hasPrefix("renamed 0 ") }.count, 1_000)

        // Batches in stamp order, so every measured round renames a thousand tasks.
        var round = 1
        let cost = costInSorts(of: store) {
            store.receive(batches[round])
            round += 1
        }
        XCTAssertEqual(store.tasks.filter { $0.title.hasPrefix("renamed 9 ") }.count, 1_000, "every round imported")
        XCTAssertLessThan(cost.sorts, 9, "importing a thousand changes took \(cost.elapsed), \(cost.sorts) sorts")
    }

    /// How many times `work` changes ``TaskStore/tasks``, as the list observing it sees.
    private func countChanges(to store: TaskStore, _ work: () -> Void) -> Int {
        let counter = ChangeCounter()
        Self.observe(store, counter)
        work()
        return counter.count
    }

    /// Count the next change to `store.tasks`, and keep watching for the one after.
    private static func observe(_ store: TaskStore, _ counter: ChangeCounter) {
        withObservationTracking {
            _ = store.tasks
        } onChange: {
            counter.count += 1
            MainActor.assumeIsolated { observe(store, counter) }
        }
    }
}

/// A count an observation callback can bump.
private final class ChangeCounter: @unchecked Sendable {
    var count = 0
}
