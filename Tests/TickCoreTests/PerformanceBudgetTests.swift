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

    /// The same frame grouped by tag, with the tag bar's counts: every title is read for
    /// its tags, so this is the heavier of the two layouts, about two and a half sorts.
    /// Bounded the same way, for the same reason: reading every title on every pass
    /// instead of the store's tag index costs about eight.
    func testTheTagLayoutAndTagBarReadAtFiveThousandTasksFitInAFrame() {
        var seeds: [TickTask] = []
        for day in 0..<10 {
            let due = Fixtures.date(2026, 9, 15 + day)
            seeds += (0..<500).map { index in
                Fixtures.task(
                    title: "task \(index) for the week #course\(index % 20) #term",
                    dueAt: due,
                    plannedFor: due,
                    sortKey: Double(index) * SortKey.gap
                )
            }
        }
        let store = Fixtures.store(tasks: seeds)
        store.grouping = .tag

        _ = store.groupedTasks()
        var rows = 0
        var tags = 0
        let cost = costInSorts(of: store) {
            rows = store.groupedTasks().reduce(0) { $0 + $1.tasks.count }
            tags = store.tagCounts().count
            _ = store.openCount
        }

        XCTAssertEqual(rows, 5_000)
        XCTAssertEqual(tags, 21)
        XCTAssertLessThan(cost.sorts, 4, "the tag layout's read took \(cost.elapsed), \(cost.sorts) sorts")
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
