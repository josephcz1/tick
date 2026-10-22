import Foundation
import GRDB
import XCTest
@testable import TickCore

/// The schema, the row coding, the debounced write queue and durability across a
/// close and reopen.
///
/// Every database here lives in a fresh temporary directory, and nothing sleeps: the
/// write queue is driven with ``WriteQueue/flush()``, never with a timer.
final class PersistenceTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        try super.setUpWithError()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tick-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directory = url
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
        try super.tearDownWithError()
    }

    /// A fresh file URL inside this test's temporary directory.
    private func databaseURL(named name: String = "tasks.sqlite") throws -> URL {
        try XCTUnwrap(directory).appendingPathComponent(name, isDirectory: false)
    }

    // MARK: - Schema

    func testSchemaIsTheOneTableTheSpecDescribes() throws {
        let database = try TaskDatabase.inMemory()
        try database.writer.read { db in
            let columns = try db.columns(in: Migrations.taskTableName)
            XCTAssertEqual(columns.map(\.name), Migrations.allColumns)

            let byName = Dictionary(columns.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            XCTAssertEqual(byName[Migrations.Column.id]?.type, "TEXT")
            XCTAssertEqual(byName[Migrations.Column.title]?.type, "TEXT")
            XCTAssertEqual(byName[Migrations.Column.notes]?.type, "TEXT")
            XCTAssertEqual(byName[Migrations.Column.dueAt]?.type, "REAL")
            XCTAssertEqual(byName[Migrations.Column.dueHasTime]?.type, "INTEGER")
            XCTAssertEqual(byName[Migrations.Column.sortKey]?.type, "REAL")

            XCTAssertTrue(byName[Migrations.Column.title]?.isNotNull ?? false)
            XCTAssertTrue(byName[Migrations.Column.dueHasTime]?.isNotNull ?? false)
            XCTAssertTrue(byName[Migrations.Column.sortKey]?.isNotNull ?? false)
            XCTAssertFalse(byName[Migrations.Column.notes]?.isNotNull ?? true)
            XCTAssertFalse(byName[Migrations.Column.dueAt]?.isNotNull ?? true)
        }
    }

    /// A page record holds its tag, its name and when it was made: nothing else.
    func testThePageTableHoldsOnlyAPagesName() throws {
        let database = try TaskDatabase.inMemory()
        try database.writer.read { db in
            let columns = try db.columns(in: Migrations.pageTableName)
            XCTAssertEqual(columns.map(\.name), ["tag", "title", "created_at", "updated_at"])
            let sql = try String.fetchOne(
                db,
                sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
                arguments: [Migrations.pageTableName]
            )
            XCTAssertTrue(sql?.hasSuffix("STRICT") ?? false, "the table must be declared STRICT")
        }
        let page = Page(tag: "school", title: "Classes", createdAt: Fixtures.now, updatedAt: Fixtures.now)
        try database.apply([.upsertPage(page, .local)])
        XCTAssertEqual(try database.loadPages(), [page])
    }

    func testTableIsStrictAndCarriesBothIndexes() throws {
        let database = try TaskDatabase.inMemory()
        try database.writer.read { db in
            let sql = try String.fetchOne(
                db,
                sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
                arguments: [Migrations.taskTableName]
            )
            XCTAssertTrue(sql?.hasSuffix("STRICT") ?? false, "the table must be declared STRICT")

            let indexes = try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = ? ORDER BY name",
                arguments: [Migrations.taskTableName]
            )
            XCTAssertTrue(indexes.contains(Migrations.openByDueIndexName))
            XCTAssertTrue(indexes.contains(Migrations.bySortIndexName))
        }
    }

    func testStrictTableRejectsAWrongTypedValue() throws {
        let database = try TaskDatabase.inMemory()
        XCTAssertThrowsError(
            try database.writer.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO task (id, title, due_has_time, sort_key, created_at, updated_at)
                        VALUES ('not-a-uuid', 'x', 0, 'text where a REAL belongs', 0, 0)
                        """
                )
            },
            "a STRICT table must refuse text in a REAL column"
        )
    }

    func testMigratingTwiceIsANoOp() throws {
        let url = try databaseURL()
        let first = try TaskDatabase.open(at: url)
        try first.close()

        let second = try TaskDatabase.open(at: url)
        XCTAssertEqual(try second.loadAll().count, 0)
        try second.close()
    }

    func testFileDatabaseRunsInWalWithSynchronousNormal() throws {
        let database = try TaskDatabase.open(at: databaseURL())
        defer { try? database.close() }

        try database.writer.read { db in
            let journal = try String.fetchOne(db, sql: "PRAGMA journal_mode")
            XCTAssertEqual(journal?.lowercased(), "wal")

            let synchronous = try Int.fetchOne(db, sql: "PRAGMA synchronous")
            XCTAssertEqual(synchronous, 1, "1 is NORMAL")
        }
    }

    func testDefaultURLIsUnderApplicationSupport() throws {
        let url = try TaskDatabase.defaultURL()
        XCTAssertEqual(url.lastPathComponent, "tasks.sqlite")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Tick")
        XCTAssertTrue(url.path.contains("Application Support"))
    }

    func testCloseIsIdempotent() throws {
        let database = try TaskDatabase.open(at: databaseURL())
        try database.close()
        XCTAssertNoThrow(try database.close())
    }

    // MARK: - Row coding

    func testEveryColumnSurvivesARoundTrip() throws {
        let database = try TaskDatabase.inMemory()
        let full = Fixtures.task(
            title: "ship the deck",
            notes: "slides 4 and 9",
            dueAt: Fixtures.date(2026, 9, 25, 15, 0),
            dueHasTime: true,
            plannedFor: Fixtures.date(2026, 9, 22),
            completedAt: Fixtures.date(2026, 9, 24, 8, 15),
            sortKey: 1536.5,
            createdAt: Fixtures.date(2026, 9, 1, 7, 30),
            updatedAt: Fixtures.date(2026, 9, 24, 8, 15)
        )
        let bare = Fixtures.task(title: "read chapter 5", sortKey: -1024)

        try database.apply([.upsert(full, .created), .upsert(bare, .created)])

        let loaded = try database.loadAll().sorted { $0.title < $1.title }
        XCTAssertEqual(loaded, [full, bare].sorted { $0.title < $1.title })

        let reloadedBare = try XCTUnwrap(loaded.first { $0.id == bare.id })
        XCTAssertNil(reloadedBare.notes)
        XCTAssertNil(reloadedBare.dueAt)
        XCTAssertNil(reloadedBare.plannedFor)
        XCTAssertNil(reloadedBare.completedAt)
        XCTAssertFalse(reloadedBare.dueHasTime)
    }

    func testApplyReplacesAndDeletesInOneTransaction() throws {
        let database = try TaskDatabase.inMemory()
        let task = Fixtures.task(title: "first")
        try database.apply([.upsert(task, .created)])

        var edited = task
        edited.title = "second"
        try database.apply([.upsert(edited, .created)])
        XCTAssertEqual(try database.loadAll(), [edited])

        try database.apply([.delete(id: task.id)])
        XCTAssertTrue(try database.loadAll().isEmpty)

        XCTAssertNoThrow(try database.apply([.delete(id: UUID())]), "deleting nothing is fine")
        XCTAssertNoThrow(try database.apply([]))
    }

    func testCoalescingKeepsOnlyTheNewestChangePerRow() throws {
        let database = try TaskDatabase.inMemory()
        let task = Fixtures.task(title: "v1")
        var second = task
        second.title = "v2"
        var third = task
        third.title = "v3"

        try database.apply([.upsert(task, .created), .upsert(second, .created), .upsert(third, .created)])
        XCTAssertEqual(try database.loadAll().first?.title, "v3")

        // A delete arriving after an upsert for the same row wins.
        try database.apply([.upsert(third, .created), .delete(id: task.id)])
        XCTAssertTrue(try database.loadAll().isEmpty)
    }

    func testCoalescedKeepsTheOrderRowsWereFirstTouched() {
        let first = Fixtures.task(title: "a")
        let second = Fixtures.task(title: "b")
        var firstAgain = first
        firstAgain.title = "a2"

        let coalesced = TaskChange.coalesced([.upsert(first, .created), .upsert(second, .created), .upsert(firstAgain, .created)])
        XCTAssertEqual(coalesced, [.upsert(firstAgain, .created), .upsert(second, .created)])
    }

    // MARK: - Write queue

    func testWriteQueueCoalescesBeforeItWrites() async throws {
        let database = try TaskDatabase.inMemory()
        let queue = WriteQueue(database: database)
        let task = Fixtures.task(title: "v1")
        var edited = task
        edited.title = "v2"

        await queue.enqueue([.upsert(task, .created)])
        await queue.enqueue([.upsert(edited, .created)])
        let pending = await queue.pending
        XCTAssertEqual(pending, [.upsert(edited, .created)], "one row waiting, holding the newest value")
        XCTAssertTrue(try database.loadAll().isEmpty, "nothing reaches disk before the flush")

        try await queue.flush()
        XCTAssertEqual(try database.loadAll(), [edited])
        let drained = await queue.pending
        XCTAssertTrue(drained.isEmpty)
    }

    func testFlushingAnEmptyQueueDoesNothing() async throws {
        let queue = WriteQueue(database: try TaskDatabase.inMemory())
        try await queue.flush()
        let pending = await queue.pending
        XCTAssertTrue(pending.isEmpty)
    }

    func testShutdownFlushesAndThenRefusesWork() async throws {
        let database = try TaskDatabase.inMemory()
        let queue = WriteQueue(database: database)
        let task = Fixtures.task(title: "last words")

        await queue.enqueue([.upsert(task, .created)])
        try await queue.shutdown()
        XCTAssertEqual(try database.loadAll(), [task])

        await queue.enqueue([.upsert(Fixtures.task(title: "too late"), .created)])
        let pending = await queue.pending
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(try database.loadAll(), [task])
    }

    // MARK: - Store lifecycle

    @MainActor
    func testStoreLoadsWhatWasWrittenBehindTheUser() async throws {
        let url = try databaseURL()
        let database = try TaskDatabase.open(at: url)
        let queue = WriteQueue(database: database)
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: queue)

        let task = Fixtures.task(title: "ship the deck", dueAt: Fixtures.date(2026, 9, 25))
        store.perform(AddTask(task: task))
        XCTAssertEqual(store.tasks, [task], "the array changes synchronously, before any disk work")

        try await store.flush()
        try database.close()

        let reopened = try TaskDatabase.open(at: url)
        defer { try? reopened.close() }
        let fresh = TaskStore(clock: Fixtures.clock, database: reopened)
        try await fresh.load()
        XCTAssertEqual(fresh.tasks, [task])
        XCTAssertEqual(fresh.lastSeenAt, Fixtures.now, "loading records when the app was last seen")
    }

    @MainActor
    func testRapidEditsToOneRowPersistInTheOrderTheyWereMade() async throws {
        let database = try TaskDatabase.inMemory()
        let queue = WriteQueue(database: database)
        let task = Fixtures.task(title: "v0")
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: queue, tasks: [task])

        for version in 1...20 {
            store.editTitle(task.id, to: "v\(version)", reparse: false)
        }

        try await store.flush()
        XCTAssertEqual(try database.loadAll().first?.title, "v20")
    }

    @MainActor
    func testUndoIsPersistedToo() async throws {
        let database = try TaskDatabase.inMemory()
        let queue = WriteQueue(database: database)
        let manager = UndoManager()
        manager.groupsByEvent = false
        let task = Fixtures.task(title: "taxes")
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: queue, tasks: [task])
        store.undoManager = manager

        store.delete(task.id)
        try await store.flush()
        XCTAssertTrue(try database.loadAll().isEmpty)

        store.undo()
        try await store.flush()
        XCTAssertEqual(try database.loadAll(), [task], "Cmd-Z has to reach the disk as well")
    }

    /// A thousand tasks, written behind the user, survive a close and a reopen.
    @MainActor
    func testAThousandTasksSurviveACloseAndReopen() async throws {
        let url = try databaseURL()
        let database = try TaskDatabase.open(at: url)
        let queue = WriteQueue(database: database)
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: queue)

        for index in 0..<1_000 {
            store.perform(
                AddTask(
                    task: Fixtures.task(
                        title: "task \(index)",
                        notes: index.isMultiple(of: 3) ? "note \(index)" : nil,
                        dueAt: index.isMultiple(of: 2) ? Fixtures.date(2026, 9, 22) : nil,
                        dueHasTime: index.isMultiple(of: 5),
                        sortKey: Double(index) * SortKey.gap,
                        createdAt: Fixtures.now,
                        updatedAt: Fixtures.now
                    )
                )
            )
        }
        XCTAssertEqual(store.tasks.count, 1_000)

        // The termination path: drain the store's hand-offs, then stop the queue.
        try await store.flush()
        try await queue.shutdown()
        try database.close()

        let reopened = try TaskDatabase.open(at: url)
        defer { try? reopened.close() }
        let restored = TaskStore(clock: Fixtures.clock, database: reopened)
        try await restored.load()

        XCTAssertEqual(restored.tasks.count, 1_000)
        XCTAssertEqual(
            Set(restored.tasks.map(\.id)),
            Set(store.tasks.map(\.id)),
            "every row comes back, and only those rows"
        )
        XCTAssertEqual(
            restored.tasks.sorted { $0.sortKey < $1.sortKey },
            store.tasks.sorted { $0.sortKey < $1.sortKey },
            "every column of every row comes back unchanged"
        )
    }
}
