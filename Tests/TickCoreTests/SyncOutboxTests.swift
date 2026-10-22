import Foundation
import GRDB
import XCTest
@testable import TickCore

/// Slice 2a: every store intent, its undo and its redo put exactly the ops their
/// commands declare into the outbox, in the same transaction as the rows; the day roll
/// puts none; and with sync off nothing is queued at all.
@MainActor
final class SyncOutboxTests: XCTestCase {
    private let macA = SyncDeviceID(rawValue: "mac-a")
    private var database: TaskDatabase!
    private var store: TaskStore!
    private var undo: UndoManager!

    /// The last drained outbox, so an assertion never has to await.
    private var sent: [String] = []

    override func setUp() async throws {
        database = try TaskDatabase.inMemory()
        store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        store.syncReplica = SyncReplica(device: macA)
        undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
    }

    override func tearDown() async throws {
        store = nil
        undo = nil
        database = nil
    }

    // MARK: - Helpers

    /// What the outbox holds since the last drain, as `"<title> <action>"` lines, then
    /// emptied so the next step starts clean.
    private func drain(file: StaticString = #filePath, line: UInt = #line) async throws -> [String] {
        try await store.flush()
        let ops = try database.loadOutbox()
        let stamps = ops.map(\.stamp)
        XCTAssertEqual(stamps, stamps.sorted(), "ops are queued in stamp order", file: file, line: line)
        XCTAssertEqual(Set(stamps).count, stamps.count, "no two ops share a stamp", file: file, line: line)
        try clearOutbox()
        return ops.map { (entry: SyncEntry) in entry.taskOp.map(describe) ?? "\(entry)" }
    }

    private func clearOutbox() throws {
        try database.writer.write { try $0.execute(sql: "DELETE FROM \(Migrations.Sync.outboxTable)") }
    }

    private func describe(_ op: SyncOp) -> String {
        let name = titles[op.taskID] ?? op.taskID.uuidString
        switch op.action {
        case .set(let field, let value): return "\(name) set \(field.rawValue)=\(describe(value))"
        case .delete: return "\(name) delete"
        case .undelete: return "\(name) undelete"
        }
    }

    private func describe(_ value: SyncValue) -> String {
        switch value {
        case .text(let text): return text
        case .number(let number):
            // Dates read as days from the pinned now, so expectations stay legible.
            let days = (number - Fixtures.now.timeIntervalSince1970) / 86_400
            return number > 1_000_000_000 ? "day\(days >= 0 ? "+" : "")\(String(format: "%g", days))" : String(format: "%g", number)
        case .flag(let flag): return String(flag)
        case .null: return "nil"
        }
    }

    /// The name each task was added under, for ``describe(_:)``.
    private var titles: [UUID: String] = [:]

    @discardableResult
    private func add(_ title: String, dueAt: Date? = nil, hasTime: Bool = false) -> TickTask {
        let task = store.add(title: title, dueAt: dueAt, hasTime: hasTime)
        titles[task.id] = title
        return task
    }

    private let today = Fixtures.date(2026, 9, 22)
    private let friday = Fixtures.date(2026, 9, 25)

    // MARK: - Adding

    func testAddingSendsEveryFieldAndItsUndoAndRedoSendDeleteAndUndelete() async throws {
        let task = add("buy milk", dueAt: friday)
        // The optional format 2 fields first, so the task is whole only with all of them.
        let expectedAdd = [
            "buy milk set deadlineAt=nil", "buy milk set deadlineHasTime=false", "buy milk set parent=nil",
            "buy milk set title=buy milk", "buy milk set notes=nil", "buy milk set dueAt=day+2.58333",
            "buy milk set dueHasTime=false", "buy milk set plannedFor=day+2.58333", "buy milk set completedAt=nil",
            "buy milk set sortKey=\(String(format: "%g", task.sortKey))", "buy milk set createdAt=day+0",
        ]
        sent = try await drain()
        XCTAssertEqual(sent, expectedAdd)

        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk delete"])
        store.redo()
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk undelete"], "a redone add is a reinsert, not a second add")
        XCTAssertEqual(store.task(id: task.id), task)
    }

    func testUndoingAnAddTheOtherMacAlreadyDeletedQueuesNothingAndItsRedoLeavesItDeleted() async throws {
        let task = add("buy milk")
        _ = try await drain()

        // What slice 2b's import of the other Mac's delete will do: fold it into the
        // state and take the row away.
        var state = try XCTUnwrap(store.syncReplica).state
        let newest = try XCTUnwrap(state[task.id]?.newestStamp)
        state.apply(SyncOp(taskID: task.id, action: .delete,
                           stamp: SyncStamp(wall: newest.wall + 1, counter: 0, device: SyncDeviceID(rawValue: "mac-b"))))
        store.syncReplica = SyncReplica(device: macA, clock: store.syncReplica?.clock, state: state)
        store.remove(id: task.id)

        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, [], "the row was already gone, so no delete of this Mac's replaces the other Mac's")
        store.redo()
        sent = try await drain()
        XCTAssertEqual(sent, [], "the other Mac's delete is still the newest, so the redo sends no undelete")
        XCTAssertTrue(try XCTUnwrap(store.syncReplica?.state[task.id]).isDeleted)
    }

    func testDeletingATaskTheOtherMacAlreadyDeletedQueuesNothing() async throws {
        let task = add("buy milk")
        _ = try await drain()
        var state = try XCTUnwrap(store.syncReplica).state
        let newest = try XCTUnwrap(state[task.id]?.newestStamp)
        state.apply(SyncOp(taskID: task.id, action: .delete,
                           stamp: SyncStamp(wall: newest.wall + 1, counter: 0, device: SyncDeviceID(rawValue: "mac-b"))))
        store.syncReplica = SyncReplica(device: macA, clock: store.syncReplica?.clock, state: state)
        store.remove(id: task.id)

        store.perform(DeleteTask(task: task))
        sent = try await drain()
        XCTAssertEqual(sent, [])
    }

    func testRedoingClearDoneStillDeletesRowsTheDayRollHidMeanwhile() async throws {
        // Clear Done, undo it, let a roll hide the restored rows from memory, then redo:
        // the rows are gone from memory but alive on disk and in sync, so the redo must
        // still delete them on disk and tell the other Mac.
        let longAgo = Fixtures.date(2026, 9, 10, 9, 0)
        // Dated, so its history is Today's Done, which Clear Done clears from Today.
        let old = Fixtures.task(title: "finished long ago", dueAt: Fixtures.date(2026, 9, 10), completedAt: longAgo)
        store.perform(AddTask(task: old))
        titles[old.id] = old.title
        _ = try await drain()

        store.clearDone()
        sent = try await drain()
        XCTAssertEqual(sent, ["finished long ago delete"])
        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, ["finished long ago undelete"])

        store.clock = Fixtures.clock.advanced(byDays: 1)
        store.rollDayForward()
        XCTAssertNil(store.task(id: old.id), "the roll hid it from memory")
        XCTAssertEqual(try database.loadAll().map(\.id), [old.id], "but it is still on disk")

        undo.removeAllActions(withTarget: store as AnyObject)
        store.perform(DeleteTask(task: old))
        sent = try await drain()
        XCTAssertEqual(sent, ["finished long ago delete"])
        XCTAssertEqual(try database.loadAll(), [], "and the delete reached the disk")
    }

    // MARK: - Editing

    func testATitleEditSendsOnlyTheTitleBothWays() async throws {
        let task = add("buy milk")
        _ = try await drain()

        store.editTitle(task.id, to: "buy oat milk")
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk set title=buy oat milk"])
        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk set title=buy milk"])
        store.redo()
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk set title=buy oat milk"])
    }

    func testATitleEditThatMovesTheDateSendsTheTitleAndTheThreeDateFields() async throws {
        let task = add("call mom")
        _ = try await drain()

        store.editTitle(task.id, to: "call mom friday")
        sent = try await drain()
        XCTAssertEqual(sent, [
            "call mom set dueAt=day+2.58333", "call mom set dueHasTime=false", "call mom set plannedFor=day+2.58333",
        ], "the date phrase came out of the title, which is unchanged, so only the date is sent")

        store.editTitle(task.id, to: "call dad tomorrow")
        sent = try await drain()
        XCTAssertEqual(sent, [
            "call mom set title=call dad",
            "call mom set dueAt=day+0.583333", "call mom set dueHasTime=false", "call mom set plannedFor=day+0.583333",
        ])
        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, [
            "call mom set dueAt=day+2.58333", "call mom set dueHasTime=false", "call mom set plannedFor=day+2.58333",
            "call mom set title=call mom",
        ], "undo reverts the date, then the title")

        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, [
            "call mom set dueAt=nil", "call mom set dueHasTime=false", "call mom set plannedFor=nil",
        ], "the title came back unchanged, so only the date goes back")
    }

    func testANotesEditSendsOnlyTheNotesSoARenameOnTheOtherMacSurvives() async throws {
        let task = add("renew passport")
        _ = try await drain()

        store.editNotes(task.id, to: "form DS-82")
        sent = try await drain()
        XCTAssertEqual(sent, ["renew passport set notes=form DS-82"])
        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, ["renew passport set notes=nil"])
    }

    func testTickingOffSendsOnlyTheCompletion() async throws {
        let task = add("buy milk")
        _ = try await drain()

        store.toggleComplete(task.id)
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk set completedAt=day+0"])
        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk set completedAt=nil"])
        store.redo()
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk set completedAt=day+0"])
        store.toggleComplete(task.id)
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk set completedAt=nil"], "reopening")
    }

    func testEveryReschedulePathSendsTheThreeDateFieldsAndNothingElse() async throws {
        let task = add("ship the deck", dueAt: today)
        _ = try await drain()
        let dates = ["dueAt", "dueHasTime", "plannedFor"]

        store.reschedule(task.id, to: friday, hasTime: false)
        sent = try await drain()
        XCTAssertEqual(sent.map { $0.components(separatedBy: " set ")[1].components(separatedBy: "=")[0] }, dates)
        store.nudge(task.id, byDays: 1)
        sent = try await drain()
        XCTAssertEqual(sent.map { $0.components(separatedBy: " set ")[1].components(separatedBy: "=")[0] }, dates)
        store.clearDayAndDeadline(task.id)
        sent = try await drain()
        XCTAssertEqual(sent, [
            "ship the deck set dueAt=nil", "ship the deck set dueHasTime=false", "ship the deck set plannedFor=nil",
        ])
        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, [
            "ship the deck set dueAt=day+3.58333", "ship the deck set dueHasTime=false",
            "ship the deck set plannedFor=day+3.58333",
        ], "undo writes the nudged Saturday back, and only the three date fields")
    }

    func testUntickingAnOldCompletedTaskCarriesItHereButSendsOnlyTheCompletion() async throws {
        let monday = Fixtures.date(2026, 9, 21)
        let old = Fixtures.task(title: "ticked off monday", dueAt: monday, plannedFor: monday,
                                completedAt: Fixtures.date(2026, 9, 21, 17, 0))
        store.perform(AddTask(task: old))
        titles[old.id] = old.title
        sent = try await drain()

        store.toggleComplete(old.id)
        XCTAssertEqual(store.task(id: old.id)?.dueAt, today, "carried to today here, at once")
        sent = try await drain()
        XCTAssertEqual(sent, ["ticked off monday set completedAt=nil"], "the carry itself is never sent")

        store.undo()
        XCTAssertEqual(store.task(id: old.id)?.dueAt, monday, "undo puts the old date back")
        sent = try await drain()
        XCTAssertEqual(sent, ["ticked off monday set completedAt=day-0.708333"])
    }

    // MARK: - Ordering

    func testAReorderSendsOnlyTheMovedRowsSortKey() async throws {
        let first = add("first", dueAt: today)
        let second = add("second", dueAt: today)
        _ = try await drain()

        store.move(second.id, toIndex: 0, in: .section(.today))
        let moved = try XCTUnwrap(store.task(id: second.id))
        XCTAssertLessThan(moved.sortKey, first.sortKey)
        sent = try await drain()
        XCTAssertEqual(sent, ["second set sortKey=\(String(format: "%g", moved.sortKey))"])

        store.moveWithinSection(second.id, by: 1)
        let movedDown = try XCTUnwrap(store.task(id: second.id))
        XCTAssertGreaterThan(movedDown.sortKey, first.sortKey)
        sent = try await drain()
        XCTAssertEqual(sent, ["second set sortKey=\(String(format: "%g", movedDown.sortKey))"])
        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, ["second set sortKey=\(String(format: "%g", moved.sortKey))"],
                       "undo writes the key the move replaced, and only that")
    }

    func testADragUnderAnotherHeaderSendsTheDatesAndTheSortKey() async throws {
        let task = add("ship the deck", dueAt: today)
        _ = try await drain()

        store.move(task.id, toIndex: 0, in: .day(Fixtures.date(2026, 9, 23)))
        let sent = try await drain().map { $0.components(separatedBy: " set ")[1].components(separatedBy: "=")[0] }
        XCTAssertEqual(sent, ["dueAt", "dueHasTime", "plannedFor", "sortKey"])
    }

    func testARebalanceSendsEveryRenumberedSortKey() async throws {
        // Three rows packed too tightly to bisect between.
        let rows = (0..<3).map { index in
            Fixtures.task(title: "packed \(index)", dueAt: today, plannedFor: today, sortKey: Double(index) * 1e-5)
        }
        for row in rows {
            store.perform(AddTask(task: row))
            titles[row.id] = row.title
        }
        _ = try await drain()

        store.move(rows[2].id, toIndex: 1, in: .section(.today))
        let sent = try await drain()
        XCTAssertEqual(sent.count, 3, "the two other rows renumbered, then the moved row: \(sent)")
        XCTAssertTrue(sent.allSatisfy { $0.contains(" set sortKey=") })
    }

    // MARK: - Deleting

    func testADeleteSendsDeleteAndItsUndoSendsUndelete() async throws {
        let task = add("buy milk")
        _ = try await drain()

        store.delete(task.id)
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk delete"])
        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk undelete"])
        store.redo()
        sent = try await drain()
        XCTAssertEqual(sent, ["buy milk delete"])
    }

    func testClearDoneSendsADeleteForEachDoneRowAndItsUndoBringsThemAllBack() async throws {
        let yesterday = Fixtures.date(2026, 9, 21, 9, 0)
        for title in ["old one", "old two"] {
            let row = Fixtures.task(title: title, dueAt: Fixtures.date(2026, 9, 21), completedAt: yesterday)
            store.perform(AddTask(task: row))
            titles[row.id] = title
        }
        add("still open")
        _ = try await drain()

        store.clearDone()
        sent = try await drain()
        XCTAssertEqual(Set(sent), ["old one delete", "old two delete"])
        store.undo()
        sent = try await drain()
        XCTAssertEqual(Set(sent), ["old one undelete", "old two undelete"])
    }

    // MARK: - The day roll

    func testTheDayRollAndItsUndoSendNothing() async throws {
        let overdue = Fixtures.task(title: "carried", dueAt: Fixtures.date(2026, 9, 20, 9, 30), dueHasTime: true,
                                    plannedFor: Fixtures.date(2026, 9, 20, 9, 30))
        store.perform(AddTask(task: overdue))
        _ = try await drain()

        store.clock = Fixtures.clock.advanced(byDays: 1)
        store.rollDayForward()
        XCTAssertEqual(store.task(id: overdue.id)?.dueAt, Fixtures.date(2026, 9, 23), "the roll carried it")
        sent = try await drain()
        XCTAssertEqual(sent, [], "carries are never sent: each Mac derives them")
        let row = try XCTUnwrap(try database.loadAll().first)
        XCTAssertEqual(row.dueAt, Fixtures.date(2026, 9, 23), "but the carried row is saved locally")

        store.undo()
        sent = try await drain()
        XCTAssertEqual(sent, [], "and neither is its undo")
    }

    // MARK: - What is saved with the ops

    func testTheRecordsAndClockAreSavedWithTheOps() async throws {
        let task = add("buy milk")
        store.toggleComplete(task.id)
        store.delete(task.id)
        try await store.flush()

        let replica = try XCTUnwrap(store.syncReplica)
        XCTAssertEqual(try database.loadSyncState(), replica.state)
        XCTAssertEqual(try database.loadClock(), replica.clock)
        // Every field of the add, then the completion and the delete.
        XCTAssertEqual(try database.loadOutbox().count, SyncField.allCases.count + 2)
        XCTAssertFalse(try XCTUnwrap(database.loadSyncState()[task.id]).exists)
    }

    /// Makes every outbox insert fail, which happens after the row is written in the
    /// same transaction.
    private func refuseOutboxInserts(_ refuse: Bool) throws {
        try database.writer.write { db in
            if refuse {
                try db.execute(sql: """
                    CREATE TRIGGER refuse_outbox BEFORE INSERT ON \(Migrations.Sync.outboxTable)
                    BEGIN SELECT RAISE(ABORT, 'injected failure'); END
                    """)
            } else {
                try db.execute(sql: "DROP TRIGGER refuse_outbox")
            }
        }
    }

    func testARowAndItsOpsAreSavedTogetherOrNotAtAll() async throws {
        try refuseOutboxInserts(true)
        let task = add("buy milk")
        do {
            try await store.flush()
            XCTFail("the injected failure should surface")
        } catch {
            // Expected: the outbox insert failed after the row was written.
        }
        XCTAssertEqual(try database.loadAll(), [], "the row was rolled back with its ops")
        XCTAssertEqual(try database.loadSyncState(), SyncState())
        XCTAssertNil(try database.loadClock())

        try refuseOutboxInserts(false)
        try await store.flush()
        XCTAssertEqual(try database.loadAll(), [task], "the retry writes the row")
        XCTAssertEqual(try database.loadOutbox().count, SyncField.allCases.count, "and every one of its ops")
    }

    // MARK: - Sync off

    func testWithSyncOffNothingIsQueuedOrStamped() async throws {
        store.syncReplica = nil
        let task = add("buy milk")
        store.toggleComplete(task.id)
        store.delete(task.id)
        store.undo()
        try await store.flush()

        XCTAssertEqual(try database.loadOutbox(), [])
        XCTAssertEqual(try database.loadSyncState(), SyncState())
        XCTAssertNil(try database.loadClock())
    }
}

/// The exporter's rules that need a state the store cannot reach alone in slice 2a: a
/// delete made by the other Mac.
@MainActor
final class SyncReplicaExportTests: XCTestCase {
    private let macA = SyncDeviceID(rawValue: "mac-a")
    private let macB = SyncDeviceID(rawValue: "mac-b")

    private func replica(withDeleteBy device: SyncDeviceID, of task: TickTask) -> SyncReplica {
        var state = SyncState()
        for field in SyncField.allCases {
            state.apply(SyncOp(taskID: task.id, action: .set(field, field.value(of: task)),
                               stamp: SyncStamp(wall: 1, counter: 0, device: macA)))
        }
        state.apply(SyncOp(taskID: task.id, action: .delete, stamp: SyncStamp(wall: 2, counter: 0, device: device)))
        return SyncReplica(device: macA, state: state)
    }

    func testAReinsertSendsAnUndeleteWhenThisMacMadeTheNewestDelete() {
        let task = Fixtures.task(title: "x")
        let write = replica(withDeleteBy: macA, of: task).export([.upsert(task, .reinsert)], now: Fixtures.now)
        XCTAssertEqual(write.ops.taskOps.map(\.action), [.undelete])
    }

    func testAReinsertSendsNothingWhenTheOtherMacMadeTheNewestDelete() {
        let task = Fixtures.task(title: "x")
        let write = replica(withDeleteBy: macB, of: task).export([.upsert(task, .reinsert)], now: Fixtures.now)
        XCTAssertEqual(write.ops, [], "the other Mac's delete wins")
        XCTAssertTrue(write.isEmpty)
    }

    func testAReinsertOfATaskSyncNeverHeardOfSendsEveryField() {
        let task = Fixtures.task(title: "made before sync was on")
        let write = SyncReplica(device: macA).export([.upsert(task, .reinsert)], now: Fixtures.now)
        XCTAssertEqual(write.ops.taskOps.compactMap { if case .set(let field, _) = $0.action { field } else { nil } }, SyncField.sendOrder)
    }

    func testUndoingTheDeleteOfATaskMadeBeforeSyncSendsItsFieldsThenTheUndelete() {
        let task = Fixtures.task(title: "made before sync was on")
        let replica = SyncReplica(device: macA)
        _ = replica.export([.delete(id: task.id)], now: Fixtures.now)
        let write = replica.export([.upsert(task, .reinsert)], now: Fixtures.now)
        XCTAssertEqual(write.ops.count, SyncField.allCases.count + 1)
        XCTAssertEqual(write.ops.taskOps.last?.action, .undelete)
        XCTAssertTrue(replica.state[task.id]?.exists ?? false)
        XCTAssertEqual(replica.state[task.id]?.fields[.title]?.value, .text("made before sync was on"))
    }

    func testAReinsertOfATaskMissingSomeFieldsSendsEveryField() {
        let task = Fixtures.task(title: "made before sync was on")
        var partial = SyncState()
        partial.apply(SyncOp(taskID: task.id, action: .set(.title, .text(task.title)),
                             stamp: SyncStamp(wall: 1, counter: 0, device: macA)))
        partial.apply(SyncOp(taskID: task.id, action: .delete, stamp: SyncStamp(wall: 2, counter: 0, device: macA)))
        let write = SyncReplica(device: macA, state: partial).export([.upsert(task, .reinsert)], now: Fixtures.now)
        XCTAssertEqual(write.ops.taskOps.compactMap { if case .set(let field, _) = $0.action { field } else { nil } }, SyncField.sendOrder)
        XCTAssertEqual(write.ops.taskOps.last?.action, .undelete)
    }

    func testAUserEditOfATaskMadeBeforeSyncSendsEveryFieldSoTheOtherMacHasAllOfThem() {
        var task = Fixtures.task(title: "made before sync was on", notes: "kept", dueAt: Fixtures.now, sortKey: 3)
        task.title = "renamed"
        let write = SyncReplica(device: macA).export([.upsert(task, .user([.title]))], now: Fixtures.now)
        XCTAssertEqual(write.ops.taskOps.compactMap { if case .set(let field, _) = $0.action { field } else { nil } }, SyncField.sendOrder,
                       "each field once, in order, the touched title included")

        var otherMac = SyncState()
        otherMac.apply(write.ops)
        let record = otherMac[task.id]
        XCTAssertEqual(record?.fields.count, SyncField.allCases.count)
        XCTAssertTrue(record?.exists ?? false)
        for field in SyncField.allCases {
            XCTAssertEqual(record?.fields[field]?.value, field.value(of: task), "\(field)")
        }
    }

    func testASecondUserEditOfATaskSyncHasWholeSendsOnlyItsField() {
        let task = Fixtures.task(title: "made before sync was on")
        let replica = SyncReplica(device: macA)
        let write = replica.export([.upsert(task, .user([.title])), .upsert(task, .user([.notes]))], now: Fixtures.now)
        XCTAssertEqual(write.ops.count, SyncField.allCases.count + 1, "the first edit sent every field, the second only notes")
        XCTAssertEqual(write.ops.taskOps.last?.action, .set(.notes, SyncField.notes.value(of: task)))
    }

    func testAReinsertOfALiveTaskSendsNothing() {
        let task = Fixtures.task(title: "x")
        let replica = SyncReplica(device: macA)
        _ = replica.export([.upsert(task, .created)], now: Fixtures.now)
        XCTAssertEqual(replica.export([.upsert(task, .reinsert)], now: Fixtures.now).ops, [])
    }

    func testTwoOpsForOneFieldInOneBatchLetTheLaterWin() {
        let task = Fixtures.task(title: "x", sortKey: 5)
        var moved = task
        moved.sortKey = 7
        let replica = SyncReplica(device: macA)
        _ = replica.export([.upsert(task, .user([.sortKey])), .upsert(moved, .user([.sortKey]))], now: Fixtures.now)
        XCTAssertEqual(replica.state[task.id]?.fields[.sortKey]?.value, .number(7))
    }
}

/// The migration that adds the sync tables leaves an existing list exactly as it was.
final class SyncMigrationTests: XCTestCase {
    func testMigratingAVersionOneDatabaseKeepsEveryTaskAndAddsEmptySyncTables() throws {
        let queue = try DatabaseQueue(configuration: TaskDatabase.configuration())
        try Migrations.migrator.migrate(queue, upTo: "v1_task")
        let task = Fixtures.task(title: "made before sync", notes: "kept", dueAt: Fixtures.now, sortKey: 3)
        let database = TaskDatabase(writer: queue)
        // Written as the first Tick wrote it: ten columns, in the table's first name.
        try queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO task (id, title, notes, due_at, due_has_time, planned_for, completed_at, sort_key, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [task.id.uuidString, task.title, task.notes, task.dueAt?.timeIntervalSince1970, task.dueHasTime,
                            task.plannedFor?.timeIntervalSince1970, nil, task.sortKey,
                            task.createdAt.timeIntervalSince1970, task.updatedAt.timeIntervalSince1970])
        }

        try Migrations.migrate(queue)
        XCTAssertEqual(try database.loadAll(), [task])
        XCTAssertEqual(try database.loadOutbox(), [])
        XCTAssertEqual(try database.loadSyncState(), SyncState())
        XCTAssertNil(try database.loadClock())
        let positions = try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(Migrations.Sync.positionTable)") }
        XCTAssertEqual(positions, 0)
    }
}
