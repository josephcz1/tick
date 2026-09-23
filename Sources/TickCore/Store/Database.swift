import Foundation
import GRDB

/// Something in the `task` table that cannot be turned back into a ``Task``.
///
/// Only reachable if the file was edited outside Tick, since every write goes through
/// ``TaskDatabase/apply(_:)``.
enum TaskDatabaseError: Error, CustomStringConvertible {
    /// A stored `id` is not a UUID string.
    case malformedIdentifier(String)

    var description: String {
        switch self {
        case .malformedIdentifier(let raw): "task.id is not a UUID: \(raw)"
        }
    }
}

/// The durable log behind the in-memory array.
///
/// The UI never waits on this type. Memory is the read path; SQLite is written behind
/// the user by ``WriteQueue``. GRDB's `ValueObservation` is deliberately NOT used: one
/// process, one window, one writer, so data flows one way, memory to disk.
///
/// Named `TaskDatabase` rather than `Database` because GRDB already owns that name and
/// shadowing it would break every `db: Database` closure in this module.
public struct TaskDatabase: Sendable {
    /// The underlying GRDB writer. Exposed for tests and for one-off maintenance queries.
    public let writer: any DatabaseWriter

    /// Wrap an already-open writer. Migrations are NOT run; call ``Migrations/migrate(_:)``.
    public init(writer: any DatabaseWriter) {
        self.writer = writer
    }

    /// `~/Library/Application Support/Tick/tasks.sqlite`, creating the directory if needed.
    public static func defaultURL() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = support.appendingPathComponent("Tick", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("tasks.sqlite", isDirectory: false)
    }

    /// The GRDB configuration Tick uses: `journal_mode = WAL`, `synchronous = NORMAL`,
    /// and foreign keys left at GRDB's default.
    ///
    /// WAL is established by ``open(at:)``; an in-memory database silently stays on its
    /// own journal mode, which is why the pragma does not live here.
    public static func configuration() -> Configuration {
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }
        return configuration
    }

    /// Open (creating if absent) the database at `url` and run every migration.
    public static func open(at url: URL) throws -> TaskDatabase {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let pool = try DatabasePool(path: url.path, configuration: configuration())
        try pool.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
        }
        try Migrations.migrate(pool)
        TickLog.database.info("opened database at \(url.path, privacy: .public)")
        return TaskDatabase(writer: pool)
    }

    /// An empty, migrated, in-memory database. For tests and previews only.
    public static func inMemory() throws -> TaskDatabase {
        let queue = try DatabaseQueue(configuration: configuration())
        try Migrations.migrate(queue)
        return TaskDatabase(writer: queue)
    }

    /// The whole table in one unordered `SELECT *`.
    ///
    /// There is no pagination, no cursors and no fetch windows: the store sorts in memory.
    public func loadAll() throws -> [Task] {
        let tasks: [Task] = try writer.read { db in
            try Row
                .fetchAll(db, sql: "SELECT * FROM \(Migrations.taskTableName)")
                .map(Self.task(from:))
        }
        TickLog.database.debug("loaded \(tasks.count) rows")
        return tasks
    }

    /// Apply a batch of row changes in one transaction.
    ///
    /// Safe to call with duplicates for the same id; later entries win.
    public func apply(_ changes: [TaskChange]) throws {
        let coalesced = TaskChange.coalesced(changes)
        guard !coalesced.isEmpty else { return }
        try writer.write { db in
            for change in coalesced {
                switch change {
                case .upsert(let task):
                    try Self.upsert(task, in: db)
                case .delete(let id):
                    try db.execute(
                        sql: "DELETE FROM \(Migrations.taskTableName) WHERE \(Migrations.Column.id) = ?",
                        arguments: [id.uuidString]
                    )
                }
            }
        }
    }

    /// Delete completed rows whose `completed_at` is strictly before `cutoff`.
    /// - Returns: the rows that were deleted, so the caller can make the prune undoable.
    @discardableResult
    public func pruneDone(completedBefore cutoff: Date) throws -> [Task] {
        try writer.write { db in
            let condition = """
                \(Migrations.Column.completedAt) IS NOT NULL \
                AND \(Migrations.Column.completedAt) < ?
                """
            let doomed = try Row
                .fetchAll(
                    db,
                    sql: "SELECT * FROM \(Migrations.taskTableName) WHERE \(condition)",
                    arguments: [cutoff.timeIntervalSince1970]
                )
                .map(Self.task(from:))
            guard !doomed.isEmpty else { return [] }
            try db.execute(
                sql: "DELETE FROM \(Migrations.taskTableName) WHERE \(condition)",
                arguments: [cutoff.timeIntervalSince1970]
            )
            return doomed
        }
    }

    /// Close the underlying connection. Idempotent.
    public func close() throws {
        do {
            try writer.close()
        } catch DatabaseError.SQLITE_MISUSE {
            // Already closed. GRDB reports a second close as a misuse of the C API.
        }
    }

    // MARK: - Row coding

    /// Decode one row of the ten-column table.
    private static func task(from row: Row) throws -> Task {
        let rawID: String = row[Migrations.Column.id]
        guard let id = UUID(uuidString: rawID) else {
            throw TaskDatabaseError.malformedIdentifier(rawID)
        }
        return Task(
            id: id,
            title: row[Migrations.Column.title],
            notes: row[Migrations.Column.notes],
            dueAt: date(row[Migrations.Column.dueAt]),
            dueHasTime: row[Migrations.Column.dueHasTime],
            plannedFor: date(row[Migrations.Column.plannedFor]),
            completedAt: date(row[Migrations.Column.completedAt]),
            sortKey: row[Migrations.Column.sortKey],
            createdAt: date(row[Migrations.Column.createdAt]) ?? Date(timeIntervalSince1970: 0),
            updatedAt: date(row[Migrations.Column.updatedAt]) ?? Date(timeIntervalSince1970: 0)
        )
    }

    /// Insert or replace one row. The ten values are bound positionally, in schema order.
    private static func upsert(_ task: Task, in db: GRDB.Database) throws {
        let columns = Migrations.allColumns.joined(separator: ", ")
        let placeholders = Array(repeating: "?", count: Migrations.allColumns.count).joined(separator: ", ")
        try db.execute(
            sql: "INSERT OR REPLACE INTO \(Migrations.taskTableName) (\(columns)) VALUES (\(placeholders))",
            arguments: [
                task.id.uuidString,
                task.title,
                task.notes,
                task.dueAt?.timeIntervalSince1970,
                task.dueHasTime,
                task.plannedFor?.timeIntervalSince1970,
                task.completedAt?.timeIntervalSince1970,
                task.sortKey,
                task.createdAt.timeIntervalSince1970,
                task.updatedAt.timeIntervalSince1970,
            ]
        )
    }

    /// Unix seconds back into a `Date`, preserving `NULL`.
    private static func date(_ seconds: Double?) -> Date? {
        seconds.map(Date.init(timeIntervalSince1970:))
    }
}
