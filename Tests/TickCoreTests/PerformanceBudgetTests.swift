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
    /// The bound is deliberately looser than 8.3 ms. This runs unoptimised - about 4.6 ms
    /// here against roughly 1 ms in the release build the user gets - so asserting the
    /// frame budget itself would be asserting the debug machine's mood. What it does
    /// assert is the shape: one pass over the array, not one pass per section.
    func testTheWholeListReadAtFiveThousandTasksFitsInAFrame() {
        var seeds: [TickTask] = []
        for day in 0..<10 {
            let due = Fixtures.date(2026, 9, 15 + day)
            seeds += tasks(500, dueAt: due)
        }
        let store = Fixtures.store(tasks: seeds)
        XCTAssertEqual(store.tasks.count, 5_000)

        // One warm pass, then the measured one: the first call pays for the first-touch
        // page faults of an array this size, which is not what the budget is about.
        _ = store.sectionedTasks()
        var rows = 0
        let elapsed = time { rows = store.sectionedTasks().reduce(0) { $0 + $1.tasks.count } }

        XCTAssertEqual(rows, 5_000)
        XCTAssertLessThan(elapsed, .milliseconds(25), "the list's whole read took \(elapsed)")
    }

    /// The same frame grouped by tag, with the tag bar's counts: every title is read for
    /// its tags, so this is the heavier of the two layouts. Held to the same loose bound,
    /// for the same reason: it asserts one pass per read rather than the frame budget.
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
        let elapsed = time {
            rows = store.groupedTasks().reduce(0) { $0 + $1.tasks.count }
            tags = store.tagCounts().count
            _ = store.openCount
        }

        XCTAssertEqual(rows, 5_000)
        XCTAssertEqual(tags, 21)
        XCTAssertLessThan(elapsed, .milliseconds(25), "the tag layout's read took \(elapsed)")
    }
}
