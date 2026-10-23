import Foundation
import XCTest
@testable import TickCore

@MainActor
final class CompletedRetentionTests: XCTestCase {
    /// Author acceptance criterion: completed work is never deleted by the app.
    /// Hiding old completed rows from memory must not erase their durable records.
    func testCompletedTaskSurvivesEightDayBoundaryOnDisk() async throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("tick-retention-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let database = try TaskDatabase.open(at: temporary.appendingPathComponent("tasks.sqlite"))
        let queue = WriteQueue(database: database)
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: queue)
        try await store.load()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let task = store.add(title: "Completed work must remain recoverable")
        store.toggleComplete(task.id)
        try await store.flush()
        let before = try database.loadAll()
        XCTAssertNotNil(before.first { $0.id == task.id }?.completedAt)
        store.clock = FixedClock(now: Fixtures.date(2026, 9, 30, 10), calendar: Fixtures.calendar)
        store.rollDayForwardIfNeeded()
        XCTAssertNil(store.task(id: task.id), "Old completed rows are hidden from memory")
        try await store.flush()
        XCTAssertEqual(try database.loadAll(), before, "Pruning must preserve every completed field")
        undo.undo()
        XCTAssertEqual(store.task(id: task.id), before.first)
        try await store.flush()
        XCTAssertEqual(try database.loadAll(), before)
        undo.redo()
        XCTAssertNil(store.task(id: task.id))
        try await store.flush()
        try await queue.shutdown()
        let reopened = try TaskDatabase.open(at: temporary.appendingPathComponent("tasks.sqlite"))
        let after = try reopened.loadAll()
        if let path = ProcessInfo.processInfo.environment["TICK_RETENTION_EVIDENCE"] {
            let evidence: [String: Any] = [
                "completed_on": "2026-09-22", "boundary_on": "2026-09-30",
                "task_title": task.title, "persisted_before_boundary": before.contains { $0.id == task.id },
                "persisted_after_boundary_and_reopen": after.contains { $0.id == task.id },
            ]
            try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: path))
        }
        XCTAssertNotNil(after.first { $0.id == task.id }, "Day rollover must not delete completed work from SQLite")
    }
}
