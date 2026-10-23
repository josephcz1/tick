import Foundation
import XCTest
@testable import TickCore

/// A ticked-off task or subtask leaves every list at once: no list and no search holds
/// one, a task takes its subtasks with it, `Cmd-Z` puts it back where it was, and its row
/// stays on disk whatever happens after.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles.
@MainActor
final class TickedOffTests: XCTestCase {
    private let today = Fixtures.date(2026, 9, 22)
    private let tomorrow = Fixtures.date(2026, 9, 23)
    private let undo = UndoManager()

    private func task(
        _ title: String, due: Date? = nil, planned: Date? = nil, deadline: Date? = nil,
        completed: Date? = nil, sortKey: Double = 0, parent: UUID? = nil
    ) -> TickTask {
        var task = Fixtures.task(title: title, dueAt: due, plannedFor: planned ?? due, completedAt: completed, sortKey: sortKey)
        task.deadlineAt = deadline
        task.parentID = parent
        return task
    }

    /// Every kind of row, open and ticked off: Today's planned, carried and deadline rows, a
    /// task with subtasks one of which is ticked off, three rows tomorrow, one next month,
    /// the Inbox's, a page's own, and rows ticked off today and on earlier days in each.
    private func world() -> (store: TaskStore, essay: TickTask, steps: [TickTask]) {
        let essay = task("essay #school", due: today, sortKey: 3)
        let tasks = [
            task("call mom", due: today, sortKey: 1),
            task("pay rent #home", due: today, sortKey: 2),
            essay,
            task("renew passport", due: today, planned: Fixtures.date(2026, 9, 19), sortKey: 1),
            task("lab report #school", deadline: Fixtures.date(2026, 9, 24)),
            task("dentist", due: tomorrow, sortKey: 1),
            task("groceries", due: tomorrow, sortKey: 2),
            task("gym", due: tomorrow, sortKey: 3),
            task("flight home", due: Fixtures.date(2026, 10, 20)),
            task("buy a card", sortKey: 1),
            task("sort the mail", sortKey: 2),
            task("frame the print", sortKey: 3),
            task("read Dune #reading", sortKey: 1),
            task("read Piranesi #reading", sortKey: 2),
            task("read Circe #reading", sortKey: 3),
            task("ticked off today", due: today, completed: Fixtures.date(2026, 9, 22, 9)),
            task("ticked off yesterday", due: Fixtures.date(2026, 9, 21), completed: Fixtures.date(2026, 9, 21, 9)),
            task("ticked off tomorrow's", due: tomorrow, completed: Fixtures.date(2026, 9, 22, 8)),
            task("ticked off undated", completed: Fixtures.date(2026, 9, 20, 9)),
            task("ticked off #reading", completed: Fixtures.date(2026, 9, 1, 9)),
            task("ticked off deadline", deadline: Fixtures.date(2026, 9, 23), completed: Fixtures.date(2026, 9, 22, 7)),
            task("ticked off subtask", completed: Fixtures.date(2026, 9, 22, 9), sortKey: 0, parent: essay.id),
        ]
        let store = Fixtures.store(tasks: tasks)
        undo.groupsByEvent = false
        store.undoManager = undo
        store.lastSeenAt = Fixtures.now
        let steps = ["outline", "draft", "edit"].compactMap { store.addStep(to: essay.id, title: $0) }
        undo.removeAllActions()
        return (store, essay, steps)
    }

    private static let destinations: [Destination] = [.today, .inbox, .page("school"), .page("home"),
                                                      .page("reading"), .study]
    private static let searches = ["", "e", "#school", "#reading", "ticked", "essay"]

    /// What `store` shows in `destination` with `search` typed: each group, and each task
    /// in it with the subtasks under it.
    private func shown(_ store: TaskStore, _ destination: Destination, search: String = "") -> [String] {
        store.destination = destination
        store.filterText = search
        return store.groupedEntries().map { group, entries in
            "\(group.id): " + entries.map { entry in
                ([entry.task.title] + entry.steps.map { "  " + $0.title }).joined(separator: ", ")
            }.joined(separator: " | ")
        }
    }

    /// Every list and every search, each as it shows.
    private func everything(_ store: TaskStore) -> [String: [String]] {
        var lists: [String: [String]] = [:]
        for destination in Self.destinations {
            for search in Self.searches {
                lists["\(destination) '\(search)'"] = shown(store, destination, search: search)
            }
        }
        store.destination = .today
        store.filterText = ""
        return lists
    }

    /// Checks no list, no search, no walk of the rows and no group answer holds a ticked-off
    /// task or subtask; returns how many rows were shown in all, so a check that saw
    /// nothing cannot pass.
    @discardableResult
    private func assertNothingTickedShows(_ store: TaskStore, file: StaticString = #filePath, line: UInt = #line) -> Int {
        var rows = 0
        for destination in Self.destinations {
            for search in Self.searches {
                store.destination = destination
                store.filterText = search
                let entries = store.groupedEntries().flatMap(\.entries)
                rows += entries.count + entries.reduce(0) { $0 + $1.steps.count }
                let where_ = "\(destination), search '\(search)'"
                for entry in entries {
                    XCTAssertFalse(entry.task.isCompleted, "\(entry.task.title) shows in \(where_)", file: file, line: line)
                    for step in entry.steps {
                        XCTAssertFalse(step.isCompleted, "\(step.title) shows under \(entry.task.title) in \(where_)",
                                       file: file, line: line)
                    }
                }
                let walked = Set(store.orderedTaskIDs())
                for ticked in store.tasks where ticked.isCompleted {
                    XCTAssertFalse(walked.contains(ticked.id), "Up and Down reach \(ticked.title) in \(where_)", file: file, line: line)
                    XCTAssertNil(store.group(of: ticked), "\(ticked.title) has a group in \(where_)", file: file, line: line)
                    XCTAssertNil(store.todayGroup(of: ticked), "\(ticked.title) is in Today", file: file, line: line)
                }
                if search.isEmpty {
                    XCTAssertEqual(store.openCountOnScreen, store.groupedTasks().reduce(0) { $0 + $1.tasks.count },
                                   "the footer counts what \(where_) shows", file: file, line: line)
                }
            }
        }
        for (section, tasks) in store.sectionedTasks() {
            XCTAssertFalse(tasks.contains(where: \.isCompleted), "a ticked-off row in \(section)", file: file, line: line)
        }
        store.destination = .today
        store.filterText = ""
        return rows
    }

    // MARK: - No list holds a ticked-off row

    func testNoListOrSearchHoldsATickedTaskOrSubtask() throws {
        let (store, essay, steps) = world()
        XCTAssertGreaterThan(assertNothingTickedShows(store), 100, "the lists show rows")
        store.filterText = "ticked"
        XCTAssertTrue(store.groupedTasks().isEmpty, "a search finds nothing ticked off, however it is worded")
        store.filterText = ""

        // Ticked off here and now, by every path a tick takes: a task, a subtask, a page's
        // task, the Inbox's, a deadline, a carried row.
        for title in ["call mom", "read Dune #reading", "buy a card", "lab report #school", "renew passport", "groceries"] {
            store.toggleComplete(try XCTUnwrap(store.tasks.first { $0.title == title }).id)
        }
        store.toggleComplete(steps[1].id)
        XCTAssertGreaterThan(assertNothingTickedShows(store), 60, "the lists still show rows")
        store.destination = .page("school")
        XCTAssertEqual(store.groupedEntries().first?.entries.map { [$0.task.title] + $0.steps.map(\.title) },
                       [[essay.title, "outline", "edit"]], "the essay with its two open subtasks, the lab report gone")
    }

    // MARK: - The last open subtask

    func testTickingTheLastOpenSubtaskTakesTheTaskAndItsSubtasksOutOfEveryListInOneUndoStep() {
        let (store, essay, steps) = world()
        store.toggleComplete(steps[0].id)
        store.toggleComplete(steps[2].id)
        undo.removeAllActions()
        let before = everything(store)
        let ids = Set([essay.id] + steps.map(\.id))
        XCTAssertTrue(before.values.joined().contains { $0.contains("essay #school, " + "  draft") }, "the essay shows with its draft")

        store.toggleComplete(steps[1].id)
        XCTAssertNotNil(store.task(id: essay.id)?.completedAt, "the last open subtask ticked off its task")
        assertNothingTickedShows(store)
        for (list, rows) in everything(store) {
            XCTAssertFalse(rows.contains { $0.contains("essay #school") || $0.contains("draft") }, "\(list): \(rows)")
        }
        XCTAssertTrue(store.tasks.filter { ids.contains($0.id) }.allSatisfy(\.isCompleted))

        XCTAssertEqual(undo.undoActionName, "Complete")
        store.undo()
        XCTAssertFalse(store.canUndo, "it was one undo step")
        XCTAssertEqual(everything(store), before, "one Cmd-Z puts the task and its subtask back in every list")
    }

    // MARK: - Cmd-Z

    /// In every list, a row ticked off from the middle of its group, and a subtask from the
    /// middle of its task's, come back exactly where they were with one `Cmd-Z`.
    func testUndoingATickPutsTheRowBackAtItsPlace() throws {
        let cases: [(Destination, String)] = [(.today, "pay rent #home"), (.inbox, "sort the mail"),
                                              (.inbox, "groceries"), (.page("reading"), "read Piranesi #reading"),
                                              (.page("school"), "essay #school"), (.today, "draft")]
        for (destination, title) in cases {
            let (store, _, _) = world()
            store.destination = destination
            let before = shown(store, destination)
            let id = try XCTUnwrap(store.tasks.first { $0.title == title }).id
            let index = try XCTUnwrap(store.orderedTaskIDs().firstIndex(of: id), "\(title) shows in \(destination)")
            XCTAssertGreaterThan(index, 0, "\(title) is not first")
            XCTAssertLessThan(index, store.orderedTaskIDs().count - 1, "nor last")

            store.toggleComplete(id)
            XCTAssertFalse(store.orderedTaskIDs().contains(id), "\(title) left \(destination)")
            XCTAssertNotEqual(shown(store, destination), before)
            store.undo()
            XCTAssertEqual(shown(store, destination), before, "\(title) is back in its place in \(destination)")
            XCTAssertEqual(store.orderedTaskIDs()[index], id)
        }
    }

    // MARK: - What a list fades on

    /// A tick and a redone tick move ``TaskStore/tickedOffRevision``, an undone tick
    /// ``TaskStore/reopenedRevision``, and nothing else moves either: an add, a subtask
    /// added, an edit, a reschedule, a delete and its undo, and a day roll that hides old
    /// completed rows leave both as they were, so none of them fades a row as a tick does.
    func testOnlyATickOrItsUndoMovesTheTickRevisions() throws {
        let (store, essay, steps) = world()
        func revisions() -> [Int] { [store.tickedOffRevision, store.reopenedRevision] }
        let start = revisions()

        let added = store.add(title: "a new thought")
        store.addStep(to: essay.id, title: "proofread")
        store.editTitle(added.id, to: "a newer thought", reparse: false)
        store.reschedule(added.id, to: tomorrow, hasTime: false)
        store.delete(added.id)
        store.undo()
        store.clock = Fixtures.clock.advanced(byDays: 9)
        store.rollDayForwardIfNeeded()
        XCTAssertNil(store.task(id: try XCTUnwrap(store.tasks.first { $0.title == "renew passport" }).id)?.completedAt)
        XCTAssertFalse(store.tasks.contains { $0.title == "ticked off yesterday" }, "the roll hid an old completed row")
        XCTAssertEqual(revisions(), start, "none of those is a tick")

        store.toggleComplete(steps[0].id)
        XCTAssertEqual(revisions(), [start[0] + 1, start[1]], "a tick")
        store.undo()
        XCTAssertEqual(revisions(), [start[0] + 1, start[1] + 1], "its undo")
        store.redo()
        XCTAssertEqual(revisions(), [start[0] + 2, start[1] + 1], "its redo")
        store.toggleComplete(steps[1].id)
        store.toggleComplete(steps[2].id)
        XCTAssertEqual(revisions()[0], start[0] + 4)
        let proofread = try XCTUnwrap(store.steps(of: essay.id).first { $0.title == "proofread" })
        store.toggleComplete(proofread.id)
        XCTAssertEqual(revisions()[0], start[0] + 6, "the last open subtask ticks off its task in the same change")
    }

    // MARK: - The selection

    /// The selection never stays on a row that has left the screen, whatever took it off:
    /// an undo of an add, a redo of a tick, a reschedule, as well as a tick. It moves to the
    /// row that takes its place, the next one below, else the last one above, so `Space`
    /// never reaches a row no longer shown. A change that keeps the row leaves it be.
    /// A tick or its undo holds the other Mac's changes from the moment it is made, for as
    /// long as the list says its rows move, and lets them through once released; with no
    /// motion, as with Reduce Motion on, nothing is held.
    func testATickHoldsTheOtherMacsChangesWhileTheListsRowsMove() {
        let (store, row, _) = world()
        var releases: [@MainActor () -> Void] = []
        var asked: [Duration] = []
        store.afterRowMotion = { duration, release in
            asked.append(duration)
            releases.append(release)
        }
        store.toggleComplete(row.id)
        XCTAssertFalse(store.isHoldingIncoming, "no motion set, nothing held")
        store.undo()

        store.rowMotionDuration = .milliseconds(450)
        store.toggleComplete(row.id)
        XCTAssertTrue(store.isHoldingIncoming, "held from the tick")
        store.undo()
        XCTAssertEqual(asked, [.milliseconds(450), .milliseconds(450)], "the tick and its undo each hold")
        releases.removeFirst()()
        XCTAssertTrue(store.isHoldingIncoming, "until the last motion ends")
        releases.removeFirst()()
        XCTAssertFalse(store.isHoldingIncoming)
    }

    func testTheSelectionMovesOffARowThatAnyChangeTakesOffTheScreen() throws {
        let card = task("buy a card", due: today, sortKey: 1)
        let mail = task("sort the mail", due: today, sortKey: 2)
        let print = task("frame the print", due: today, sortKey: 3)
        let store = Fixtures.store(tasks: [card, mail, print])
        undo.groupsByEvent = false
        store.undoManager = undo
        store.destination = .today
        XCTAssertEqual(store.orderedTaskIDs(), [card.id, mail.id, print.id])

        // Made a minute later, so it is placed after the others whatever their ids.
        store.clock = Fixtures.clock.advanced(by: 60)
        let added = store.add(title: "post the letter", dueAt: today)
        XCTAssertEqual(store.orderedTaskIDs().last, added.id)
        store.selectedTaskID = added.id
        store.undo()
        XCTAssertEqual(store.selectedTaskID, print.id, "the add undone, the row above takes the selection")

        store.selectedTaskID = mail.id
        store.toggleComplete(mail.id)
        XCTAssertEqual(store.selectedTaskID, print.id, "a tick moves it to the row below")
        store.undo()
        store.selectedTaskID = mail.id
        store.redo()
        XCTAssertEqual(store.selectedTaskID, print.id, "and so does the tick redone")

        store.selectedTaskID = card.id
        store.reschedule(card.id, to: tomorrow, hasTime: false)
        XCTAssertEqual(store.selectedTaskID, print.id, "a row given another day leaves Today, and the selection with it")

        store.editTitle(print.id, to: "frame the poster", reparse: false)
        XCTAssertEqual(store.selectedTaskID, print.id, "a change that keeps the row keeps the selection")
        store.toggleComplete(print.id)
        XCTAssertNil(store.selectedTaskID, "with no row left there is nothing to select")
    }

    // MARK: - Kept on disk

    /// Ticking off, a subtask ticking off its task, the days rolling past and Tick opening
    /// again: every completed row stays on disk, ticked off, whether or not it is still in
    /// memory.
    func testNothingDeletesCompletedRowsFromDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tick-ticked-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("tasks.sqlite")
        let database = try TaskDatabase.open(at: url)
        let queue = WriteQueue(database: database)
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: queue)
        try await store.load()
        undo.groupsByEvent = false
        store.undoManager = undo
        let call = store.add(title: "call mom", dueAt: today)
        let essay = store.add(title: "essay #school", dueAt: today)
        let thought = store.add(title: "a stray thought")
        let steps = ["outline", "draft"].compactMap { store.addStep(to: essay.id, title: $0) }
        store.toggleComplete(call.id)
        store.toggleComplete(thought.id)
        for step in steps { store.toggleComplete(step.id) }
        try await store.flush()
        let ticked = Set([call.id, thought.id, essay.id] + steps.map(\.id))
        let saved = try database.loadAll()
        XCTAssertEqual(Set(saved.filter { $0.completedAt != nil }.map(\.id)), ticked, "every tick is saved, none deleted")

        for days in [1, 3, 9, 30] {
            store.clock = Fixtures.clock.advanced(byDays: days)
            store.rollDayForwardIfNeeded()
            try await store.flush()
            XCTAssertEqual(try database.loadAll(), saved, "\(days) days on, every completed row is on disk as it was")
        }
        XCTAssertNil(store.task(id: call.id), "an old untagged row has left memory")
        XCTAssertNotNil(store.task(id: essay.id), "a page's stays")
        try await queue.shutdown()
        try database.close()

        let reopened = try TaskDatabase.open(at: url)
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.loadAll(), saved, "and after Tick opens again")
    }
}
