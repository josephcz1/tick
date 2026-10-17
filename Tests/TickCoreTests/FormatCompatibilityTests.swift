import Foundation
import GRDB
import XCTest
@testable import TickCore

/// Format 2 against what today's Tick writes.
///
/// `Tests/Fixtures/format1` was captured from the format 1 encoder, on main at c65e0ef:
/// a log, a snapshot and a `device.json` from a Mac named "Joseph's MacBook Air", and a
/// database of that Mac's own with tasks, records, a tombstone, unsent outbox rows, a
/// read position, its identity, clock and tag colours. `Tests/Fixtures/format2` is what
/// this build writes, held to its bytes here so the files a format 1 Tick is shown to
/// refuse are the ones this build really writes.
@MainActor
final class FormatCompatibilityTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures", isDirectory: true)
    private let formatOne = fixtures.appendingPathComponent("format1", isDirectory: true)
    private let formatTwo = fixtures.appendingPathComponent("format2", isDirectory: true)

    /// The format 1 Mac's device id and the generation of its log.
    private let airDevice = SyncDeviceID(rawValue: "f1f1f1f1f1f1f1f1")
    private let airGeneration = "a0a0a0a0a0a0a0a0"
    private func fixtureID(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "F0000000-0000-4000-8000-%012d", n)) ?? UUID()
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tick-format-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func formatOneOps() throws -> [SyncEnvelope] {
        let data = try Data(contentsOf: formatOne.appendingPathComponent("log.jsonl"))
        let lines = SyncWire.lines(in: data)
        XCTAssertEqual(lines.partialTailLength, 0)
        return try lines.complete.map { line in
            guard case .op(let envelope) = SyncWire.decode(line) else {
                throw XCTSkip("unreachable: \(String(decoding: line, as: UTF8.self))")
            }
            return envelope
        }
    }

    // MARK: - 4(a): format 1 input reads as before

    func testEveryFormatOneLineReadsAndRebuildsItsTasksWithNoDeadlineAndNoParent() throws {
        let data = try Data(contentsOf: formatOne.appendingPathComponent("log.jsonl"))
        let lines = SyncWire.lines(in: data).complete
        XCTAssertEqual(lines.count, 6 * 8 + 6, "six tasks of eight fields, five edits and a delete")
        for line in lines {
            guard case .op(let envelope) = SyncWire.decode(line) else {
                return XCTFail("a format 1 line did not read: \(String(decoding: line, as: UTF8.self))")
            }
            XCTAssertEqual(envelope.device, airDevice)
        }
        var state = SyncState()
        state.apply(try formatOneOps().map(\.entry))

        let tasks = (1...6).compactMap { state[fixtureID($0)]?.syncedTask(id: fixtureID($0), updatedAt: Fixtures.now) }
        XCTAssertEqual(tasks.map(\.title), ["math pset #school", "call mom about the trip", "read dune #reading", "email Dieter #email", "taxes"],
                       "five tasks, the deleted one gone")
        for task in tasks {
            XCTAssertNil(task.deadlineAt)
            XCTAssertFalse(task.deadlineHasTime)
            XCTAssertNil(task.parentID)
        }
        XCTAssertTrue(state[fixtureID(6)]?.isDeleted ?? false)
    }

    func testAFormatOneSnapshotReadsAsTheSameState() throws {
        guard case .value(let snapshot) = SyncFiles.decodeSnapshot(try Data(contentsOf: formatOne.appendingPathComponent("snapshot.json"))) else {
            return XCTFail("a format 1 snapshot did not read")
        }
        var state = SyncState()
        state.apply(try formatOneOps().map(\.entry))
        XCTAssertEqual(snapshot.device, airDevice)
        XCTAssertEqual(snapshot.covers, [airGeneration: 54])
        XCTAssertEqual(snapshot.records, state.records)
    }

    func testAFormatOneDeviceFileReadsAndSaysItReadsOnlyFormatOne() throws {
        guard case .value(let info) = SyncFiles.decodeDevice(try Data(contentsOf: formatOne.appendingPathComponent("device.json"))) else {
            return XCTFail("a format 1 device.json did not read")
        }
        XCTAssertEqual(info.name, "Joseph's MacBook Air")
        XCTAssertEqual(info.reads, 1)
        XCTAssertEqual(Set(info.tagColors.keys), ["school", "reading", "email"])
    }

    // MARK: - 4(b): a task a format 1 Mac makes appears here

    func testTasksAFormatOneMacMadeAppearOnThisMac() async throws {
        let root = try temporaryFolder().appendingPathComponent("Tick Sync", isDirectory: true)
        let air = root.appendingPathComponent("devices/\(airDevice.rawValue)", isDirectory: true)
        try FileManager.default.createDirectory(at: air, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: formatOne.appendingPathComponent("log.jsonl"),
                                         to: air.appendingPathComponent("ops-\(airGeneration)-1.jsonl"))
        try FileManager.default.copyItem(at: formatOne.appendingPathComponent("device.json"), to: air.appendingPathComponent("device.json"))

        let mac = try await SimulatedMac("0123456789abcdef", folder: root)
        let read = try await XCTUnwrap(mac.engine).pull()
        XCTAssertTrue(read.stopped.isEmpty, "a format 1 Mac's files never stop this Tick")
        XCTAssertEqual(Set(mac.store.tasks.map(\.title)),
                       ["math pset #school", "call mom about the trip", "read dune #reading", "email Dieter #email", "taxes"])
        let task = try XCTUnwrap(mac.store.task(id: fixtureID(2)))
        XCTAssertNil(task.deadlineAt)
        XCTAssertNil(task.parentID)
        XCTAssertNil(mac.store.task(id: fixtureID(6)), "and the one it deleted stays deleted")
    }

    // MARK: - 4(c): a format 1 Mac is asked to update, and stops reading this one

    func testAMacThatReadsOnlyFormatOneIsAskedToUpdate() async throws {
        let container = try temporaryFolder()
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let air = root.appendingPathComponent("devices/\(airDevice.rawValue)", isDirectory: true)
        try FileManager.default.createDirectory(at: air, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: formatOne.appendingPathComponent("device.json"), to: air.appendingPathComponent("device.json"))
        // A heartbeat this recent is not silence.
        let database = try TaskDatabase.inMemory()
        let clock = FixedClock(now: Date(timeIntervalSince1970: 1_790_001_000), calendar: Fixtures.calendar)
        let store = TaskStore(clock: clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        let setup = SyncSetup(root: root, hardware: "HW-NEW", name: "Mac mini",
                              lockURL: container.appendingPathComponent("sync.lock"),
                              backupURL: container.appendingPathComponent("backup.sqlite"))
        let started = try await SyncEngine.start(store: store, database: database, setup: setup)
        let engine = try XCTUnwrap(started)
        try await engine.pull()
        XCTAssertEqual(engine.problem, .updateTick(on: "Joseph's MacBook Air"))
        XCTAssertEqual(engine.problem?.message, "Update Tick on Joseph's MacBook Air to sync.")
    }

    func testEverythingThisBuildWritesSaysFormatTwo() throws {
        XCTAssertEqual(SyncWire.version, 2)
        let op = SyncOp(taskID: fixtureID(1), action: .set(.deadlineAt, .number(1_790_000_000)),
                        stamp: SyncStamp(wall: 1, counter: 0, device: airDevice))
        let line = try SyncWire.encode(SyncEnvelope(op: op, generation: "g", seq: 1))
        XCTAssertTrue(String(decoding: line, as: UTF8.self).contains(#""v":2"#))
        let snapshot = try SyncFiles.encode(SyncSnapshot(device: airDevice, covers: [:], records: [:]))
        XCTAssertTrue(String(decoding: snapshot, as: UTF8.self).contains(#""v":2"#))
        let device = String(decoding: try SyncFiles.encode(SyncDeviceInfo(device: airDevice, name: "n", hardware: "h")), as: UTF8.self)
        XCTAssertTrue(device.contains(#""v":2"#))
        XCTAssertTrue(device.contains(#""reads":2"#))
    }

    /// A Mac that reads only part of a new task's ops shows it only once it is whole, and
    /// by then its deadline and parent are there: a step is never a loose row, not even
    /// for one pull.
    @MainActor
    func testAWholeTaskIsSentWithItsDeadlineAndParentBeforeItCanAppear() {
        let replica = SyncReplica(device: airDevice)
        let parent = fixtureID(31)
        let step = Task(id: fixtureID(32), title: "draft", createdAt: Fixtures.now, updatedAt: Fixtures.now,
                        deadlineAt: Fixtures.now.addingTimeInterval(86_400), deadlineHasTime: false, parentID: parent)
        let ops = replica.export([.upsert(step, .created)], now: Fixtures.now).ops
        XCTAssertEqual(ops.count, SyncField.allCases.count)
        for count in 1...ops.count {
            var state = SyncState()
            state.apply(ops.prefix(count))
            guard let shown = state[step.id]?.syncedTask(id: step.id, updatedAt: Fixtures.now) else { continue }
            XCTAssertEqual(count, ops.count, "whole only with its last op")
            XCTAssertEqual(shown.parentID, parent)
            XCTAssertEqual(shown.deadlineAt, step.deadlineAt)
        }
    }

    // MARK: - The format 2 fixtures are what this build writes

    /// What this build writes for two tasks, one with a deadline and a step, and a page:
    /// a log, the snapshot of its state and its `device.json`.
    private func formatTwoFiles() throws -> [String: Data] {
        let device = SyncDeviceID(rawValue: "f2f2f2f2f2f2f2f2")
        let generation = "c2c2c2c2c2c2c2c2"
        let day: TimeInterval = 1_790_060_400
        let parent = Task(id: fixtureID(21), title: "history essay #school", dueAt: Date(timeIntervalSince1970: day),
                          plannedFor: Date(timeIntervalSince1970: day), sortKey: 0,
                          createdAt: Date(timeIntervalSince1970: day), updatedAt: Date(timeIntervalSince1970: day),
                          deadlineAt: Date(timeIntervalSince1970: day + 3 * 86_400 + 15 * 3_600), deadlineHasTime: true)
        let step = Task(id: fixtureID(22), title: "draft", sortKey: 0,
                        createdAt: Date(timeIntervalSince1970: day), updatedAt: Date(timeIntervalSince1970: day), parentID: parent.id)
        let page = Page(tag: "school", title: "School", notes: "office hours tue", createdAt: Date(timeIntervalSince1970: day),
                        updatedAt: Date(timeIntervalSince1970: day))
        var ops: [SyncEntry] = []
        var n: Int64 = 0
        func stamp() -> SyncStamp {
            n += 1
            return SyncStamp(wall: 1_790_000_000_000 + n * 1_000, counter: 0, device: device)
        }
        for task in [parent, step] {
            for field in SyncField.sendOrder {
                ops.append(.task(SyncOp(taskID: task.id, action: .set(field, field.value(of: task)), stamp: stamp())))
            }
        }
        for field in PageField.sendOrder {
            ops.append(.page(PageOp(tag: page.tag, action: .set(field, field.value(of: page)), stamp: stamp())))
        }
        var log = Data()
        for (index, op) in ops.enumerated() {
            log += try SyncWire.encode(SyncEnvelope(entry: op, generation: generation, seq: Int64(index + 1)))
        }
        var state = SyncState()
        state.apply(ops)
        return [
            "log.jsonl": log,
            "snapshot.json": try SyncFiles.encode(SyncSnapshot(
                device: device, covers: [generation: Int64(ops.count)], records: state.records, pages: state.pages)),
            "device.json": try SyncFiles.encode(SyncDeviceInfo(device: device, name: "Mac mini", hardware: "HW-NEW", heartbeat: 1_790_000_999_000)),
        ]
    }

    /// Set `TICK_WRITE_FORMAT2_FIXTURES=1` to rewrite them after a deliberate change.
    func testTheFormatTwoFixturesAreExactlyWhatThisBuildWrites() throws {
        let files = try formatTwoFiles()
        if ProcessInfo.processInfo.environment["TICK_WRITE_FORMAT2_FIXTURES"] == "1" {
            try FileManager.default.createDirectory(at: formatTwo, withIntermediateDirectories: true)
            for (name, data) in files { try data.write(to: formatTwo.appendingPathComponent(name)) }
        }
        for (name, data) in files {
            XCTAssertEqual(try Data(contentsOf: formatTwo.appendingPathComponent(name)), data, name)
        }
        guard case .value(let snapshot) = SyncFiles.decodeSnapshot(try XCTUnwrap(files["snapshot.json"])) else {
            return XCTFail("this build cannot read its own snapshot")
        }
        let step = try XCTUnwrap(snapshot.records[fixtureID(22)]?.syncedTask(id: fixtureID(22), updatedAt: Fixtures.now))
        XCTAssertEqual(step.parentID, fixtureID(21))
        let parent = try XCTUnwrap(snapshot.records[fixtureID(21)]?.syncedTask(id: fixtureID(21), updatedAt: Fixtures.now))
        XCTAssertNotNil(parent.deadlineAt)
        XCTAssertTrue(parent.deadlineHasTime)
        XCTAssertEqual(snapshot.pages["school"]?.syncedPage(tag: "school", updatedAt: Fixtures.now)?.notes, "office hours tue")
    }

    // MARK: - 5: migrating a format 1 database

    /// A copy of the fixture database, as it sits on a Mac about to update.
    private func formatOneDatabaseCopy() throws -> URL {
        let url = try temporaryFolder().appendingPathComponent("tasks.sqlite")
        try FileManager.default.copyItem(at: formatOne.appendingPathComponent("tasks.sqlite"), to: url)
        return url
    }

    /// Everything a format 1 database holds, read with plain SQL so nothing of this
    /// build's coding is involved.
    private struct RawContents: Equatable {
        var tasks: [[String: String]]
        var records: [String: String]
        var outbox: [[String: String]]
        var positions: [[String: String]]
        var meta: [String: String]

        static func read(_ db: GRDB.Database, taskTable: String) throws -> RawContents {
            func rows(_ sql: String) throws -> [[String: String]] {
                try Row.fetchAll(db, sql: sql).map { row in
                    Dictionary(uniqueKeysWithValues: row.columnNames.map { name in
                        (name, (row[name] as DatabaseValue).description)
                    })
                }
            }
            let tenColumns = "id, title, notes, due_at, due_has_time, planned_for, completed_at, sort_key, created_at, updated_at"
            // After v3_pages the sync tables name their subject; every row a format 1
            // database held is a task's, so only those are read, under the old names.
            let migrated = taskTable != "task"
            let recordSQL = migrated
                ? "SELECT subject_id AS task_id, record FROM sync_record WHERE subject = 'task'"
                : "SELECT task_id, record FROM sync_record"
            let outboxColumns = "id, \(migrated ? "subject_id AS task_id" : "task_id"), action, field, value, wall, counter, device"
            let outboxFilter = migrated ? "WHERE subject = 'task'" : ""
            return RawContents(
                tasks: try rows("SELECT \(tenColumns) FROM \(taskTable) ORDER BY id"),
                records: Dictionary(uniqueKeysWithValues: try rows(recordSQL).map { ($0["task_id"] ?? "", $0["record"] ?? "") }),
                outbox: try rows("SELECT \(outboxColumns) FROM sync_outbox \(outboxFilter) ORDER BY id"),
                positions: try rows("SELECT * FROM sync_position ORDER BY device"),
                meta: Dictionary(uniqueKeysWithValues: try rows("SELECT key, value FROM sync_meta").map { ($0["key"] ?? "", $0["value"] ?? "") }))
        }
    }

    // Plain, synchronous reads: inside an async test GRDB would pick its async `read`.

    private func raw(_ url: URL, taskTable: String) throws -> RawContents {
        try DatabaseQueue(path: url.path).read { try RawContents.read($0, taskTable: taskTable) }
    }

    private func raw(_ database: TaskDatabase) throws -> RawContents {
        try database.writer.read { try RawContents.read($0, taskTable: Migrations.taskTableName) }
    }

    private func migrations(_ reader: any DatabaseReader) throws -> [String] {
        try reader.read { try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier") }
    }

    private func count(_ table: String, in database: TaskDatabase) throws -> Int? {
        try database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") }
    }

    private func syncState(storedIn url: URL) throws -> SyncState {
        try DatabaseQueue(path: url.path).read { db in
            var records: [UUID: SyncRecord] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT task_id, record FROM sync_record") {
                let id: String = row["task_id"]
                let json: String = row["record"]
                records[try XCTUnwrap(UUID(uuidString: id))] = try SyncJSON.decoder.decode(SyncRecord.self, from: Data(json.utf8))
            }
            return SyncState(records: records)
        }
    }

    func testMigratingAFormatOneDatabaseBacksItUpFirstAndLosesNothing() async throws {
        let url = try formatOneDatabaseCopy()
        let before = try raw(url, taskTable: "task")
        XCTAssertEqual(before.tasks.count, 5)
        XCTAssertEqual(before.records.count, 6)
        XCTAssertEqual(before.outbox.count, 4)

        let database = try TaskDatabase.open(at: url, now: Fixtures.now)
        defer { try? database.close() }

        // The backup: the database exactly as it was, beside it.
        let backup = TaskDatabase.pagesBackupURL(beside: url, now: Fixtures.now)
        XCTAssertTrue(backup.lastPathComponent.hasPrefix("tasks-backup-pre-v3-2026-09-"))
        XCTAssertEqual(backup.deletingLastPathComponent(), url.deletingLastPathComponent())
        XCTAssertEqual(try raw(backup, taskTable: "task"), before)
        XCTAssertEqual(try migrations(DatabaseQueue(path: backup.path)), ["v1_task", "v2_sync"])

        // The migrated database: every task, record, outbox row, position and meta key,
        // and nothing about any other subject.
        XCTAssertEqual(try raw(database), before)
        XCTAssertEqual(try count("sync_record WHERE subject <> 'task'", in: database), 0)
        XCTAssertEqual(try count("sync_outbox WHERE subject <> 'task'", in: database), 0)
        XCTAssertEqual(try migrations(database.writer), ["v1_task", "v2_sync", "v3_pages"])
        let tasks = try database.loadAll()
        XCTAssertEqual(tasks.count, 5)
        XCTAssertTrue(tasks.allSatisfy { $0.deadlineAt == nil && !$0.deadlineHasTime && $0.parentID == nil })
        XCTAssertEqual(try database.loadSyncState(), try syncState(storedIn: backup))
        XCTAssertEqual(try database.loadOutbox().count, 4)
        XCTAssertEqual(try database.loadIdentity()?.device, airDevice)
        XCTAssertEqual(try count(Migrations.pageTableName, in: database), 0)

        // An older Tick's first read now fails, so it loads nothing and writes nothing.
        XCTAssertThrowsError(try count("task", in: database))

        // Sync carries on as the same Mac: no new device, no reseed, no presync backup,
        // and the unsent ops still waiting to go.
        let container = try temporaryFolder()
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        XCTAssertEqual(store.tasks.count, 5)
        let presync = container.appendingPathComponent("presync.sqlite")
        let started = try await SyncEngine.start(store: store, database: database, setup: SyncSetup(
            root: container.appendingPathComponent("Tick Sync", isDirectory: true), hardware: "FFFFFFFF-1111-2222-3333-444444444444",
            name: "This Mac", lockURL: container.appendingPathComponent("sync.lock"), backupURL: presync))
        let engine = try XCTUnwrap(started)
        XCTAssertEqual(engine.folder.device, airDevice)
        XCTAssertFalse(FileManager.default.fileExists(atPath: presync.path))
        XCTAssertEqual(try database.loadOutbox().count, 4)
        XCTAssertEqual(try database.loadSyncState(), try syncState(storedIn: backup), "nothing was reseeded")
    }

    func testABackupAlreadyThereIsKeptAndTheMigrationStillRuns() throws {
        let url = try formatOneDatabaseCopy()
        let backup = TaskDatabase.pagesBackupURL(beside: url, now: Fixtures.now)
        try Data("an earlier backup".utf8).write(to: backup)

        let database = try TaskDatabase.open(at: url, now: Fixtures.now)
        defer { try? database.close() }
        XCTAssertEqual(try Data(contentsOf: backup), Data("an earlier backup".utf8))
        XCTAssertEqual(try database.loadAll().count, 5)
    }

    func testABackupCutShortByACrashIsNeverKeptAsTheBackup() throws {
        let url = try formatOneDatabaseCopy()
        let backup = TaskDatabase.pagesBackupURL(beside: url, now: Fixtures.now)
        let partial = URL(fileURLWithPath: backup.path + ".partial")
        try Data("half a copy".utf8).write(to: partial)

        let database = try TaskDatabase.open(at: url, now: Fixtures.now)
        defer { try? database.close() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertEqual(try raw(backup, taskTable: "task").tasks.count, 5, "the backup is a whole copy")
    }

    func testANewDatabaseAndAnAlreadyMigratedOneTakeNoBackup() throws {
        let folder = try temporaryFolder()
        let url = folder.appendingPathComponent("tasks.sqlite")
        try TaskDatabase.open(at: url, now: Fixtures.now).close()
        try TaskDatabase.open(at: url, now: Fixtures.now.addingTimeInterval(86_400 * 3)).close()
        let backups = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("tasks-backup") }
        XCTAssertEqual(backups, [])
    }
}
