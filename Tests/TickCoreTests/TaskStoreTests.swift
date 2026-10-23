import Foundation
import XCTest
@testable import TickCore

/// A deterministic generator, so a failing property test fails the same way twice.
///
/// SplitMix64. Named for this file rather than something generic, because the test
/// target is shared with every other slice.
struct StoreRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The store, the commands and the undo machinery.
///
/// Everything here runs on the pinned clock from ``Fixtures``. Nothing sleeps and
/// nothing reads the wall clock.
@MainActor
final class TaskStoreTests: XCTestCase {
    // MARK: - Commands

    func testAddTaskInsertsAndRevertsCleanly() {
        let store = Fixtures.store()
        let task = Fixtures.task(title: "ship the deck", sortKey: 1024)
        let command = AddTask(task: task)

        let changes = command.apply(to: store)
        XCTAssertEqual(store.tasks, [task])
        XCTAssertEqual(changes, [.upsert(task, .created)])
        XCTAssertEqual(command.undoName, "Add Task")

        let reverted = command.revert(in: store)
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertEqual(reverted, [.delete(id: task.id)])
    }

    func testDeleteTaskRestoresTheRowExactly() {
        let task = Fixtures.task(
            title: "renew passport",
            notes: "form DS-82",
            dueAt: Fixtures.date(2026, 10, 1),
            plannedFor: Fixtures.date(2026, 9, 30),
            sortKey: 7.5
        )
        let store = Fixtures.store(tasks: [task])

        let command = DeleteTask(task: task)
        XCTAssertEqual(command.apply(to: store), [.delete(id: task.id)])
        XCTAssertTrue(store.tasks.isEmpty)

        XCTAssertEqual(command.revert(in: store), [.upsert(task, .reinsert)])
        XCTAssertEqual(store.tasks, [task], "one Cmd-Z restores every column, sort key included")
    }

    func testToggleCompleteLeavesTheSortKeyAlone() {
        let task = Fixtures.task(title: "water the plants", sortKey: 512)
        let store = Fixtures.store(tasks: [task])

        store.toggleComplete(task.id)
        let completed = store.task(id: task.id)
        XCTAssertEqual(completed?.completedAt, Fixtures.now)
        XCTAssertEqual(completed?.sortKey, 512, "completing must not change the sort key, so reopening restores the place")
        XCTAssertEqual(completed?.updatedAt, Fixtures.now)

        store.toggleComplete(task.id)
        XCTAssertNil(store.task(id: task.id)?.completedAt)
    }

    func testReopeningATaskTickedOffOnAnEarlierDayCarriesItToTodayAndUndoPutsItBack() throws {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let monday = Fixtures.date(2026, 9, 21, 9, 30)
        let task = Fixtures.task(title: "pay rent", dueAt: monday, dueHasTime: true, plannedFor: monday, completedAt: monday)
        let store = Fixtures.store(tasks: [task])
        store.undoManager = manager

        store.toggleComplete(task.id)
        let reopened = try XCTUnwrap(store.task(id: task.id))
        XCTAssertNil(reopened.completedAt)
        XCTAssertEqual(reopened.dueAt, Fixtures.date(2026, 9, 22), "carried to today at once, not at the next roll")
        XCTAssertFalse(reopened.dueHasTime, "and all-day, as the roll would make it")
        XCTAssertEqual(reopened.plannedFor, monday, "plannedFor is untouched")
        XCTAssertEqual(store.carriedDays(for: reopened), 1)
        XCTAssertEqual(store.section(of: reopened), .today)

        store.undo()
        XCTAssertEqual(store.tasks, [task], "undo puts back the exact date and time it found")

        store.redo()
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 22), "redo carries it again")
        XCTAssertEqual(store.task(id: task.id)?.dueHasTime, false)
    }

    func testUndoingACompletionMadeOnAnEarlierDayCarriesTheTaskToTodayAndRedoPutsItBack() {
        let monday = Fixtures.date(2026, 9, 21, 9, 30)
        let task = Fixtures.task(title: "pay rent", dueAt: monday, dueHasTime: true, plannedFor: monday)
        let store = Fixtures.store(tasks: [task])
        let complete = ToggleComplete(
            taskID: task.id,
            previousCompletedAt: nil,
            newCompletedAt: monday,
            previousDueAt: monday,
            previousDueHasTime: true,
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: monday
        )

        complete.apply(to: store)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, monday, "completing leaves the date alone")

        complete.revert(in: store)
        XCTAssertNil(store.task(id: task.id)?.completedAt)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 22), "open again, so carried to today")
        XCTAssertEqual(store.task(id: task.id)?.dueHasTime, false)

        complete.reapply(to: store)
        XCTAssertEqual(store.task(id: task.id)?.completedAt, monday)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, monday, "redo puts back the date the completion found")
        XCTAssertEqual(store.task(id: task.id)?.dueHasTime, true)
    }

    func testReopeningATaskDueTodayOrLaterLeavesItsDateAlone() {
        let friday = Fixtures.date(2026, 9, 25, 15, 0)
        let task = Fixtures.task(title: "ship it", dueAt: friday, dueHasTime: true, plannedFor: friday, completedAt: Fixtures.now)
        let store = Fixtures.store(tasks: [task])

        store.toggleComplete(task.id)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, friday)
        XCTAssertEqual(store.task(id: task.id)?.dueHasTime, true)
    }

    func testToggleCompleteUndoNameReadsRight() {
        let complete = ToggleComplete(
            taskID: UUID(),
            previousCompletedAt: nil,
            newCompletedAt: Fixtures.now,
            previousDueAt: nil,
            previousDueHasTime: false,
            previousUpdatedAt: Fixtures.now,
            newUpdatedAt: Fixtures.now
        )
        XCTAssertEqual(complete.undoName, "Complete Task")

        let reopen = ToggleComplete(
            taskID: UUID(),
            previousCompletedAt: Fixtures.now,
            newCompletedAt: nil,
            previousDueAt: nil,
            previousDueHasTime: false,
            previousUpdatedAt: Fixtures.now,
            newUpdatedAt: Fixtures.now
        )
        XCTAssertEqual(reopen.undoName, "Reopen Task")
    }

    func testCommandsOnAMissingRowAreHarmless() {
        let store = Fixtures.store()
        let ghost = UUID()
        store.toggleComplete(ghost)
        store.reschedule(ghost, to: Fixtures.now, hasTime: false)
        store.delete(ghost)
        store.editNotes(ghost, to: "nope")
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertFalse(store.canUndo, "nothing happened, so nothing is undoable")
    }

    // MARK: - Reschedule

    func testRescheduleSetsPlannedForWhichIsWhatResetsTheCarryCounter() {
        let task = Fixtures.task(
            title: "ship the deck",
            dueAt: Fixtures.date(2026, 9, 22),
            plannedFor: Fixtures.date(2026, 9, 18)
        )
        let store = Fixtures.store(tasks: [task])
        let friday = Fixtures.date(2026, 9, 25, 15, 0)

        store.reschedule(task.id, to: friday, hasTime: true)

        let moved = store.task(id: task.id)
        XCTAssertEqual(moved?.dueAt, friday)
        XCTAssertTrue(moved?.dueHasTime ?? false)
        XCTAssertEqual(
            moved?.plannedFor,
            friday,
            "every reschedule path sets plannedFor to the new date"
        )
    }

    func testRescheduleRevertsEveryDateColumnTogether() {
        let original = Fixtures.task(
            dueAt: Fixtures.date(2026, 9, 22, 9, 30),
            dueHasTime: true,
            plannedFor: Fixtures.date(2026, 9, 20)
        )
        let store = Fixtures.store(tasks: [original])
        let command = Reschedule(
            taskID: original.id,
            before: Reschedule.Schedule(of: original),
            after: .chosen(Fixtures.date(2026, 10, 1), hasTime: false),
            previousUpdatedAt: original.updatedAt,
            newUpdatedAt: Fixtures.now.addingTimeInterval(60)
        )

        command.apply(to: store)
        command.revert(in: store)
        XCTAssertEqual(store.tasks, [original])
    }

    func testNoDateLeavesTheTaskWithNoDay() {
        let task = Fixtures.task(dueAt: Fixtures.date(2026, 9, 25), dueHasTime: true)
        let store = Fixtures.store(tasks: [task])

        store.clearDayAndDeadline(task.id)

        let cleared = store.task(id: task.id)
        XCTAssertNil(cleared?.dueAt)
        XCTAssertNil(cleared?.plannedFor)
        XCTAssertFalse(cleared?.dueHasTime ?? true)
        XCTAssertTrue(cleared?.isUndated ?? false)
    }

    func testNudgeMovesWholeDaysAndKeepsTheTimeOfDay() {
        let task = Fixtures.task(dueAt: Fixtures.date(2026, 9, 22, 9, 30), dueHasTime: true)
        let store = Fixtures.store(tasks: [task])

        store.nudge(task.id, byDays: 1)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 23, 9, 30))

        store.nudge(task.id, byDays: 7)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 30, 9, 30))

        store.nudge(task.id, byDays: -1)
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 29, 9, 30))
        XCTAssertTrue(store.task(id: task.id)?.dueHasTime ?? false)
    }

    func testNudgeKeepsTheWallClockHourAcrossSpringForward() {
        // America/Los_Angeles springs forward on Sunday 8 March 2026.
        let task = Fixtures.task(dueAt: Fixtures.date(2026, 3, 7, 9, 30), dueHasTime: true)
        let store = Fixtures.store(tasks: [task])

        store.nudge(task.id, byDays: 2)

        XCTAssertEqual(
            store.task(id: task.id)?.dueAt,
            Fixtures.date(2026, 3, 9, 9, 30),
            "date arithmetic goes through Calendar, never through arithmetic on seconds"
        )
    }

    func testNudgeIgnoresATaskWithNoDay() {
        let task = Fixtures.task()
        let store = Fixtures.store(tasks: [task])
        store.nudge(task.id, byDays: 1)
        XCTAssertNil(store.task(id: task.id)?.dueAt)
        XCTAssertFalse(store.canUndo)
    }

    /// The nudge arrows are a reschedule path, so they carry the rule every reschedule
    /// path carries: `plannedFor` becomes the new date and the carry counter resets.
    /// The behaviour is right today only because `nudge` delegates to `reschedule`; this
    /// is what would catch a refactor that built the command inline instead.
    func testNudgeResetsTheCarryCounterByAssigningPlannedFor() {
        for days in [1, 7, -1, -7] {
            let task = Fixtures.task(
                dueAt: Fixtures.date(2026, 9, 22),
                plannedFor: Fixtures.date(2026, 9, 19)
            )
            let store = Fixtures.store(tasks: [task])
            XCTAssertEqual(store.carriedDays(for: task), 3, "fixture should start carried")

            store.nudge(task.id, byDays: days)

            guard let moved = store.task(id: task.id) else { return XCTFail("the row vanished") }
            XCTAssertEqual(moved.plannedFor, moved.dueAt, "nudge by \(days) did not re-plan the row")
            XCTAssertEqual(store.carriedDays(for: moved), 0, "nudge by \(days) left the counter running")
        }
    }

    // MARK: - Interactions

    /// The guard is a counter and not a flag, because interactions overlap: starting a
    /// drag on one row closes an inline edit on another, and with a flag that close would
    /// release the drag's own guard mid-gesture and let a day roll fire under the pointer.
    func testInteractionsNestSoClosingOneDoesNotReleaseTheOther() {
        let overdue = Fixtures.task(dueAt: Fixtures.date(2026, 9, 19), plannedFor: Fixtures.date(2026, 9, 19))
        let store = Fixtures.store(tasks: [overdue])
        store.lastSeenAt = Fixtures.date(2026, 9, 21, 18, 0)

        store.beginInteraction()  // the inline edit
        store.beginInteraction()  // the drag, begun on top of it

        store.rollDayForwardIfNeeded()
        XCTAssertTrue(store.hasPendingRoll, "the roll should be deferred")

        store.endInteraction()  // the edit commits, mid-drag
        XCTAssertTrue(store.isInteracting, "the drag's own guard was released by the edit")
        XCTAssertTrue(store.hasPendingRoll, "the roll ran under the pointer")
        XCTAssertEqual(store.task(id: overdue.id)?.dueAt, Fixtures.date(2026, 9, 19))

        store.endInteraction()  // the drag ends
        XCTAssertFalse(store.isInteracting)
        XCTAssertFalse(store.hasPendingRoll)
        XCTAssertEqual(store.task(id: overdue.id)?.dueAt, Fixtures.date(2026, 9, 22), "the deferred roll never ran")
    }

    func testClosingMoreInteractionsThanWereOpenedIsHarmless() {
        let store = Fixtures.store()
        store.endInteraction()
        store.endInteraction()
        XCTAssertFalse(store.isInteracting)

        store.beginInteraction()
        XCTAssertTrue(store.isInteracting, "the depth went negative and swallowed a real interaction")
        store.endInteraction()
        XCTAssertFalse(store.isInteracting)
    }

    /// The `Date ▸ Roll Day Forward` menu item forces the roll, but it is still not a
    /// reason to yank rows out from under an open edit or drag.
    func testTheForcedRollIsDeferredWhileAnInteractionIsOpen() {
        let overdue = Fixtures.task(dueAt: Fixtures.date(2026, 9, 19), plannedFor: Fixtures.date(2026, 9, 19))
        let store = Fixtures.store(tasks: [overdue])
        store.lastSeenAt = Fixtures.now

        store.beginInteraction()
        store.requestRollDayForward()

        XCTAssertTrue(store.hasPendingRoll)
        XCTAssertEqual(store.task(id: overdue.id)?.dueAt, Fixtures.date(2026, 9, 19))

        store.endInteraction()
        XCTAssertEqual(store.task(id: overdue.id)?.dueAt, Fixtures.date(2026, 9, 22))
    }

    // MARK: - Titles and notes

    func testEditTitleVerbatimLeavesTheDateAlone() {
        let task = Fixtures.task(title: "old", dueAt: Fixtures.date(2026, 9, 25))
        let store = Fixtures.store(tasks: [task])

        store.editTitle(task.id, to: "  new title  ", reparse: false)

        XCTAssertEqual(store.task(id: task.id)?.title, "new title")
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 25))
    }

    func testEditTitleIgnoresAnEmptyOrUnchangedTitle() {
        let task = Fixtures.task(title: "keep me")
        let store = Fixtures.store(tasks: [task])

        store.editTitle(task.id, to: "   ", reparse: false)
        store.editTitle(task.id, to: "keep me", reparse: false)

        XCTAssertEqual(store.task(id: task.id)?.title, "keep me")
        XCTAssertFalse(store.canUndo)
    }

    func testEditNotesNormalisesBlankToNil() {
        let task = Fixtures.task(notes: "something")
        let store = Fixtures.store(tasks: [task])

        store.editNotes(task.id, to: "   ")
        XCTAssertNil(store.task(id: task.id)?.notes)

        store.editNotes(task.id, to: " a note ")
        XCTAssertEqual(store.task(id: task.id)?.notes, "a note")
    }

    func testEditNotesNamesItselfInTheEditMenu() {
        let notes = EditTitle(
            taskID: UUID(),
            previousTitle: "t",
            newTitle: "t",
            previousNotes: nil,
            newNotes: "n",
            touchesNotes: true,
            previousUpdatedAt: Fixtures.now,
            newUpdatedAt: Fixtures.now
        )
        XCTAssertEqual(notes.undoName, "Edit Notes")

        let title = EditTitle(
            taskID: UUID(),
            previousTitle: "t",
            newTitle: "u",
            previousUpdatedAt: Fixtures.now,
            newUpdatedAt: Fixtures.now
        )
        XCTAssertEqual(title.undoName, "Edit Title")
    }

    func testEditTitleOnlyCommandLeavesNotesAlone() {
        let task = Fixtures.task(title: "old", notes: "keep me")
        let store = Fixtures.store(tasks: [task])

        store.editTitle(task.id, to: "new", reparse: false)

        XCTAssertEqual(store.task(id: task.id)?.notes, "keep me")
    }

    // MARK: - Move

    func testMoveTaskRewritesExactlyOneSortKey() {
        let rows = (0..<4).map { Fixtures.task(title: "row \($0)", sortKey: Double($0) * SortKey.gap) }
        let store = Fixtures.store(tasks: rows)
        let moved = rows[3]

        let command = MoveTask(
            taskID: moved.id,
            previousSortKey: moved.sortKey,
            newSortKey: 512,
            previousUpdatedAt: moved.updatedAt,
            newUpdatedAt: Fixtures.now.addingTimeInterval(1)
        )
        command.apply(to: store)

        XCTAssertEqual(orderedTitles(store), ["row 0", "row 3", "row 1", "row 2"])
        for original in rows.dropLast() {
            XCTAssertEqual(store.task(id: original.id), original, "no other row is touched")
        }

        command.revert(in: store)
        XCTAssertEqual(store.tasks.sorted { $0.sortKey < $1.sortKey }, rows)
    }

    func testMoveTaskRebalancesAndRevertsTheWholeSection() {
        let rows = [
            Fixtures.task(title: "a", sortKey: 0),
            Fixtures.task(title: "b", sortKey: SortKey.minimumGap / 8),
            Fixtures.task(title: "c", sortKey: SortKey.gap),
        ]
        let store = Fixtures.store(tasks: rows)
        let moved = rows[2]

        let peers = [rows[0], rows[1]]
        var keys: [UUID: Double] = [:]
        var previousKeys: [UUID: Double] = [:]
        for (index, peer) in peers.enumerated() {
            keys[peer.id] = Double(index) * SortKey.gap
            previousKeys[peer.id] = peer.sortKey
        }
        let command = MoveTask(
            taskID: moved.id,
            previousSortKey: moved.sortKey,
            newSortKey: SortKey.gap / 2,
            rebalance: keys,
            previousKeys: previousKeys,
            previousUpdatedAt: moved.updatedAt,
            newUpdatedAt: Fixtures.now.addingTimeInterval(1)
        )

        command.apply(to: store)
        XCTAssertEqual(orderedTitles(store), ["a", "c", "b"])

        command.revert(in: store)
        XCTAssertEqual(store.tasks.sorted { $0.sortKey < $1.sortKey }, rows)
    }

    // MARK: - Composites

    func testCompositeCommandRevertsItsChildrenInReverseOrder() {
        let task = Fixtures.task(title: "one")
        let store = Fixtures.store(tasks: [task])
        let stamp = Fixtures.now.addingTimeInterval(1)

        let first = EditTitle(
            taskID: task.id,
            previousTitle: "one",
            newTitle: "two",
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: stamp
        )
        let second = EditTitle(
            taskID: task.id,
            previousTitle: "two",
            newTitle: "three",
            previousUpdatedAt: stamp,
            newUpdatedAt: stamp
        )
        let composite = CompositeCommand(undoName: "Edit Title", [first, second])

        composite.apply(to: store)
        XCTAssertEqual(store.task(id: task.id)?.title, "three")

        composite.revert(in: store)
        XCTAssertEqual(store.tasks, [task], "reverting in order would have left 'two' behind")
    }

    // MARK: - Undo

    func testUndoAndRedoRunThroughTheUndoManager() {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let task = Fixtures.task(title: "call mom", dueAt: Fixtures.date(2026, 9, 22))
        let store = Fixtures.store(tasks: [task])
        store.undoManager = manager

        XCTAssertFalse(store.canUndo)
        store.reschedule(task.id, to: Fixtures.date(2026, 9, 24), hasTime: false)
        XCTAssertTrue(store.canUndo)
        XCTAssertEqual(manager.undoActionName, "Reschedule")

        store.undo()
        XCTAssertEqual(store.tasks, [task])
        XCTAssertTrue(store.canRedo)

        store.redo()
        XCTAssertEqual(store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 24))

        store.undo()
        XCTAssertEqual(store.tasks, [task])
    }

    func testUndoNameComesFromTheCallingIntent() {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let task = Fixtures.task(dueAt: Fixtures.date(2026, 9, 22))
        let store = Fixtures.store(tasks: [task])
        store.undoManager = manager

        store.clearDayAndDeadline(task.id)
        XCTAssertEqual(manager.undoActionName, "Clear Date")

        store.reschedule(task.id, to: Fixtures.date(2026, 9, 23), hasTime: false)
        store.nudge(task.id, byDays: 1)
        XCTAssertEqual(manager.undoActionName, "Change Date")
    }

    func testDeleteAndUndoRestoresTheRowExactly() {
        let manager = UndoManager()
        manager.groupsByEvent = false
        let task = Fixtures.task(title: "taxes", notes: "1099s", dueAt: Fixtures.date(2026, 10, 15), sortKey: 3.25)
        let store = Fixtures.store(tasks: [task])
        store.undoManager = manager
        store.selectedTaskID = task.id

        store.delete(task.id)
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertNil(store.selectedTaskID)

        store.undo()
        XCTAssertEqual(store.tasks, [task])
    }

    /// What the test below leaves out: ticking, unticking, undo and redo on overdue tasks,
    /// with day rolls in between. However they interleave, an open row is never left
    /// overdue and uncarried, and a redo straight after an undo lands exactly where the
    /// undo started.
    func testRandomTicksAndUndoOnOverdueTasksKeepOpenRowsCarried() {
        for seed in 0..<100 as Range<UInt64> {
            var random = StoreRandom(seed: 0x71C4_0000_0000_0000 ^ seed)
            let manager = UndoManager()
            manager.groupsByEvent = false
            let rows = (0..<6).map { index -> TickTask in
                let offset = [-4, -1, 0, 2, -2, -6][index]
                let due = Fixtures.calendar.date(byAdding: .day, value: offset, to: Fixtures.date(2026, 9, 22))
                let ticked = Bool.random(using: &random) ? Fixtures.calendar.date(byAdding: .day, value: Int.random(in: -3...0, using: &random), to: Fixtures.now) : nil
                return Fixtures.task(title: "row \(index)", dueAt: index == 5 ? nil : due, plannedFor: due,
                                     completedAt: ticked, sortKey: Double(index) * SortKey.gap)
            }
            let store = Fixtures.store(tasks: rows)
            store.undoManager = manager
            store.rollDayForward()
            // Undoing a roll rightly puts overdue dates back; this test is about ticks, so
            // rolls stay off the undo stack.
            manager.removeAllActions()

            for _ in 0..<30 {
                switch Int.random(in: 0..<10, using: &random) {
                case 0...4:
                    let row = store.tasks[Int.random(in: 0..<store.tasks.count, using: &random)]
                    store.toggleComplete(row.id)
                case 5, 6:
                    let before = store.tasks.sorted { $0.id.uuidString < $1.id.uuidString }
                    guard manager.canUndo else { continue }
                    store.undo()
                    store.redo()
                    XCTAssertEqual(store.tasks.sorted { $0.id.uuidString < $1.id.uuidString }, before,
                                   "seed \(seed): a redo after an undo is not where the undo started")
                case 7:
                    store.undo()
                case 8:
                    store.redo()
                default:
                    store.clock = (store.clock as? FixedClock ?? Fixtures.clock).advanced(byDays: 1)
                    store.rollDayForwardIfNeeded()
                    manager.removeAllActions()
                }
                for row in store.tasks where !row.isCompleted {
                    XCTAssertEqual(row, DayBoundary.carried(row, now: store.sectionDate, calendar: store.sectionCalendar),
                                   "seed \(seed): \(row.title) is open but overdue and not carried")
                }
            }
        }
    }

    /// 200 randomised steps of perform / undo / redo against a reference history.
    /// The store must match the reference after every single step, and unwinding the
    /// whole history must land on the exact starting state.
    ///
    /// Rows start, and are added, due today or later, as the day roll leaves them: a task
    /// that comes back open takes the carry rule, so undoing the completion of a task the
    /// roll never reached is not an exact inverse, by design.
    func testRandomisedUndoRedoAlwaysReturnsToTheStartingState() {
        var random = StoreRandom(seed: 0x5EED_0000_D00D_1111)
        let manager = UndoManager()
        manager.groupsByEvent = false

        let seeded = (0..<6).map { index in
            Fixtures.task(
                title: "seed \(index)",
                dueAt: index.isMultiple(of: 2) ? Fixtures.date(2026, 9, 22 + index) : nil,
                sortKey: Double(index) * SortKey.gap
            )
        }
        let store = Fixtures.store(tasks: seeded)
        store.undoManager = manager

        let start = snapshot(store)
        var history: [[TickTask]] = [start]
        var cursor = 0

        for step in 0..<200 {
            let roll = Int.random(in: 0..<10, using: &random)
            if roll <= 5 {
                store.perform(randomCommand(in: store, using: &random))
                // A fresh command clears the redo stack, and so must the reference.
                history.removeSubrange((cursor + 1)..<history.count)
                history.append(snapshot(store))
                cursor += 1
            } else if roll <= 8, cursor > 0 {
                XCTAssertTrue(store.canUndo, "step \(step) should have something to undo")
                store.undo()
                cursor -= 1
            } else if cursor < history.count - 1 {
                XCTAssertTrue(store.canRedo, "step \(step) should have something to redo")
                store.redo()
                cursor += 1
            }
            XCTAssertEqual(snapshot(store), history[cursor], "diverged at step \(step)")
        }

        while cursor > 0 {
            store.undo()
            cursor -= 1
            XCTAssertEqual(snapshot(store), history[cursor])
        }
        XCTAssertEqual(snapshot(store), start, "unwinding must land on the exact starting state")

        while cursor < history.count - 1 {
            store.redo()
            cursor += 1
            XCTAssertEqual(snapshot(store), history[cursor])
        }
    }

    /// 10,000 randomised reorders. The list stays internally consistent, a rebalance is
    /// forced along the way, and no row is ever lost or duplicated.
    ///
    /// Reordering is driven here rather than through ``TaskStore/move(_:toIndex:in:)``
    /// so the property holds on one list of rows without depending on `Sectioning`.
    func testRandomisedReorderingStaysConsistentAndLosesNoRows() {
        var random = StoreRandom(seed: 0x5EED_0000_D00D_2222)
        let seeded = (0..<12).map { index in
            Fixtures.task(title: "row \(index)", sortKey: Double(index) * SortKey.gap)
        }
        let store = Fixtures.store(tasks: seeded)
        let identifiers = Set(seeded.map(\.id))
        var rebalances = 0

        for step in 0..<10_000 {
            let ordered = sortedRows(store)
            let subject = ordered[Int.random(in: 0..<ordered.count, using: &random)]
            let destination = Int.random(in: 0..<ordered.count, using: &random)
            if reorder(store, id: subject.id, toIndex: destination) { rebalances += 1 }

            let after = sortedRows(store)
            XCTAssertEqual(after.count, seeded.count, "step \(step) lost or duplicated a row")
            XCTAssertEqual(Set(after.map(\.id)), identifiers, "step \(step) changed the row set")
            XCTAssertEqual(
                after.firstIndex { $0.id == subject.id },
                destination,
                "step \(step) did not land the row where it was dropped"
            )
            XCTAssertEqual(
                Set(after.map(\.sortKey)).count,
                after.count,
                "step \(step) produced duplicate sort keys"
            )
            for (lower, upper) in zip(after, after.dropFirst()) {
                XCTAssertLessThan(lower.sortKey, upper.sortKey, "step \(step) broke the ordering")
            }
        }

        XCTAssertGreaterThan(rebalances, 0, "10,000 reorders must exhaust a gap at least once")
    }

    // MARK: - Helpers

    /// Tasks by id, so two states compare regardless of array order.
    private func snapshot(_ store: TaskStore) -> [TickTask] {
        store.tasks.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    private func sortedRows(_ store: TaskStore) -> [TickTask] {
        store.tasks.sorted { $0.sortKey < $1.sortKey }
    }

    private func orderedTitles(_ store: TaskStore) -> [String] {
        sortedRows(store).map(\.title)
    }

    /// Move one row to `index` within the whole list, renumbering first when the
    /// neighbours have run out of room. Mirrors what ``TaskStore/move(_:toIndex:in:)``
    /// does inside one section.
    /// - Returns: `true` when a rebalance was needed.
    private func reorder(_ store: TaskStore, id: UUID, toIndex index: Int) -> Bool {
        guard let task = store.task(id: id) else {
            XCTFail("moving a row that is not in the store")
            return false
        }
        let rows = sortedRows(store).filter { $0.id != id }

        var keys: [UUID: Double] = [:]
        var previousKeys: [UUID: Double] = [:]
        var rebalanced = false
        let newKey: Double

        if let key = SortKey.key(forInserting: index, into: rows) {
            newKey = key
        } else {
            rebalanced = true
            let fresh = SortKey.rebalanced(count: rows.count)
            var renumbered = rows
            for position in rows.indices {
                keys[rows[position].id] = fresh[position]
                previousKeys[rows[position].id] = rows[position].sortKey
                renumbered[position].sortKey = fresh[position]
            }
            newKey = SortKey.key(forInserting: index, into: renumbered) ?? Double(index) * SortKey.gap
        }

        store.perform(
            MoveTask(
                taskID: id,
                previousSortKey: task.sortKey,
                newSortKey: newKey,
                rebalance: keys,
                previousKeys: previousKeys,
                previousUpdatedAt: task.updatedAt,
                newUpdatedAt: store.now
            )
        )
        return rebalanced
    }

    /// One random mutation, built the way the matching intent would build it.
    private func randomCommand(in store: TaskStore, using random: inout StoreRandom) -> any Command {
        let stamp = Fixtures.now.addingTimeInterval(Double(Int.random(in: 1...9_000, using: &random)))
        let victim = store.tasks.isEmpty
            ? nil
            : store.tasks[Int.random(in: 0..<store.tasks.count, using: &random)]

        guard let task = victim, Int.random(in: 0..<5, using: &random) > 0 else {
            let fresh = Fixtures.task(
                title: "added \(Int.random(in: 0..<1_000, using: &random))",
                dueAt: Fixtures.date(2026, 9, Int.random(in: 22...28, using: &random)),
                sortKey: Double(Int.random(in: 0..<100_000, using: &random))
            )
            return AddTask(task: fresh)
        }

        switch Int.random(in: 0..<5, using: &random) {
        case 0:
            return DeleteTask(task: task)
        case 1:
            return ToggleComplete(
                taskID: task.id,
                previousCompletedAt: task.completedAt,
                newCompletedAt: task.isCompleted ? nil : stamp,
                previousDueAt: task.dueAt,
                previousDueHasTime: task.dueHasTime,
                previousUpdatedAt: task.updatedAt,
                newUpdatedAt: stamp
            )
        case 2:
            let day = Int.random(in: 1...28, using: &random)
            let hasTime = Bool.random(using: &random)
            let date = hasTime
                ? Fixtures.date(2026, 10, day, Int.random(in: 0...23, using: &random))
                : Fixtures.date(2026, 10, day)
            return Reschedule(
                taskID: task.id,
                before: Reschedule.Schedule(of: task),
                after: .chosen(Bool.random(using: &random) ? date : nil, hasTime: hasTime),
                previousUpdatedAt: task.updatedAt,
                newUpdatedAt: stamp
            )
        case 3:
            return EditTitle(
                taskID: task.id,
                previousTitle: task.title,
                newTitle: "edited \(Int.random(in: 0..<1_000, using: &random))",
                previousNotes: task.notes,
                newNotes: Bool.random(using: &random) ? "note \(Int.random(in: 0..<99, using: &random))" : nil,
                touchesNotes: true,
                previousUpdatedAt: task.updatedAt,
                newUpdatedAt: stamp
            )
        default:
            return MoveTask(
                taskID: task.id,
                previousSortKey: task.sortKey,
                newSortKey: Double(Int.random(in: 0..<100_000, using: &random)),
                previousUpdatedAt: task.updatedAt,
                newUpdatedAt: stamp
            )
        }
    }
}
