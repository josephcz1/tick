import Foundation
import GRDB
import XCTest
@testable import TickCore

@MainActor
final class ReviewRegressionTests: XCTestCase {
    func testFailedQueueShutdownRetainsWritesAndAcceptsRetry() async throws {
        let database = try TaskDatabase.inMemory()
        let queue = WriteQueue(database: database, debounce: .seconds(60))
        try await database.writer.write { db in
            try db.execute(sql: "CREATE TRIGGER reject_write BEFORE INSERT ON task BEGIN SELECT RAISE(FAIL, 'storage unavailable'); END")
        }
        let task = Fixtures.task(title: "original")
        await queue.enqueue([.upsert(task)])
        do {
            try await queue.shutdown()
            XCTFail("failed persistence must refuse shutdown")
        } catch {}
        let pending = await queue.pending
        XCTAssertEqual(pending, [.upsert(task)])
        var edited = task
        edited.title = "edited after failed quit"
        await queue.enqueue([.upsert(edited)])
        try await database.writer.write { db in
            try db.execute(sql: "DROP TRIGGER reject_write")
        }
        try await queue.shutdown()
        XCTAssertEqual(try database.loadAll(), [edited])
    }

    func testHydrationReconcilesCapturesEditsDeletesAndUndo() async throws {
        let database = try TaskDatabase.inMemory()
        let first = Fixtures.task(title: "first")
        let deleted = Fixtures.task(title: "deleted")
        let queue = WriteQueue(database: database, debounce: .seconds(60))
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: queue, tasks: [first, deleted])
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        try database.apply([.upsert(first), .upsert(deleted)])
        let early = store.add(DueDateParse.verbatim("before load"))
        var capturedID: UUID?
        try await store.hydrate {
            let snapshot = try database.loadAll()
            let captured = store.add(DueDateParse.verbatim("during load"))
            capturedID = captured.id
            store.editTitle(first.id, to: "edited during load", reparse: false)
            store.delete(deleted.id)
            _ = store.add(DueDateParse.verbatim("undone during load"))
            store.undo()
            return snapshot
        }
        XCTAssertEqual(Set(store.tasks.map(\.title)), ["before load", "during load", "edited during load"])
        XCTAssertNotNil(store.task(id: early.id))
        XCTAssertNotNil(store.task(id: try XCTUnwrap(capturedID)))
        XCTAssertNil(store.task(id: deleted.id))
        try await store.flush()
        XCTAssertEqual(Set(try database.loadAll().map(\.title)), Set(store.tasks.map(\.title)))
        store.redo()
        XCTAssertTrue(store.tasks.contains { $0.title == "undone during load" })
        try await store.flush()
        try await queue.shutdown()
        withExtendedLifetime(undo) {}
    }

    func testCompletedOnlyBoundaryDefersSectioningAndUndoRestoresIt() throws {
        let completed = Fixtures.task(dueAt: Fixtures.now, completedAt: Fixtures.now)
        let store = Fixtures.store(tasks: [completed])
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        store.lastSeenAt = Fixtures.now
        store.selectedTaskID = completed.id
        store.beginInteraction()
        store.clock = Fixtures.clock.advanced(byDays: 1)
        XCTAssertEqual(store.section(of: completed), .today)
        store.rollDayForwardIfNeeded()
        XCTAssertTrue(store.hasPendingRoll)
        XCTAssertEqual(store.tasks(in: .today), [completed])
        XCTAssertEqual(store.sectionedTasks().first?.tasks, [completed])
        XCTAssertEqual(store.boundaryRevision, 0)
        store.endInteraction()
        XCTAssertEqual(store.section(of: completed), .done)
        XCTAssertEqual(store.selectedTaskID, completed.id)
        XCTAssertEqual(store.boundaryRevision, 1)
        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.section(of: completed), .today)
        XCTAssertEqual(store.selectedTaskID, completed.id)
        XCTAssertEqual(store.boundaryRevision, 2)
        store.redo()
        XCTAssertEqual(store.section(of: completed), .done)
        XCTAssertEqual(store.selectedTaskID, completed.id)
        XCTAssertEqual(store.boundaryRevision, 3)
        withExtendedLifetime(undo) {}
    }

    func testTruncatedQualifiedPhrasesRejectInsteadOfParsingSuffixes() {
        let parser = DueDateParser(calendar: Fixtures.calendar)
        for input in ["call next thu at 3:30pm", "call this thu at 3:30pm", "call by next thu at 3:30pm", "call next thu at 3:30pm."] {
            let parsed = parser.parse(input, now: Fixtures.now)
            XCTAssertNil(parsed.dueAt, input)
            XCTAssertEqual(parsed.title, input)
        }
        let valid = parser.parse("call next thu 3pm", now: Fixtures.now)
        XCTAssertEqual(valid.dueAt, Fixtures.date(2026, 10, 1, 15))
    }
}
