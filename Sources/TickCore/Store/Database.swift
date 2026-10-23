import Foundation
import GRDB

/// Something in the `tasks` table that cannot be turned back into a ``Task``.
///
/// Only reachable if the file was edited outside Tick, since every write goes through
/// ``TaskDatabase/apply(_:)``.
enum TaskDatabaseError: LocalizedError, Equatable, CustomStringConvertible {
    /// A stored `id` or `parent_id` is not a UUID string.
    case malformedIdentifier(String)

    /// A stored page's tag is not a tag.
    case malformedPage(String)

    /// A stored study session's id is not a UUID, or its class is not a tag.
    case malformedSession(String)

    /// The `study_session` table has the `kind` column an earlier, unreleased build of
    /// Tick gave it, which this build never fills, so it could save no session there.
    case staleStudySessions

    /// What the window says after `Task storage is unavailable.`: the description itself.
    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .malformedIdentifier(let raw): "a task id is not a UUID: \(raw)"
        case .malformedPage(let tag): "page \(tag) cannot be read"
        case .malformedSession(let id): "study session \(id) cannot be read"
        case .staleStudySessions:
            "the database was written by an earlier build of Tick whose study sessions had a kind, which this build cannot save; reseed Tick Preview with a fresh copy to replace it"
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

    /// The file the database lives in, or `:memory:` for an in-memory one.
    public var path: String { writer.path }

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
        return try defaultURL(in: support, folder: "Tick")
    }

    /// `<support>/<folder>/tasks.sqlite`, creating `folder` if needed and nothing else.
    public static func defaultURL(in support: URL, folder: String) throws -> URL {
        let directory = support.appendingPathComponent(folder, isDirectory: true)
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
    ///
    /// A database an older Tick wrote is first copied whole, with `VACUUM INTO`, to
    /// `tasks-backup-pre-v3-<day>.sqlite` beside it when `v3_pages` will run, or
    /// `tasks-backup-pre-v4-<day>.sqlite` when `v4_sessions` is the first to run, `day`
    /// being `now`'s date here: that copy is the way back to the older Tick, which refuses
    /// a database after `v3_pages`. The copy is skipped when that file already exists.
    ///
    /// A database whose `study_session` table still has the `kind` column an earlier,
    /// unreleased build gave it is refused with ``TaskDatabaseError/staleStudySessions``
    /// before anything is written to it, since this build could save no session there and
    /// a failed write would take the task edits saved beside it down too.
    public static func open(at url: URL, now: Date = Date()) throws -> TaskDatabase {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let pool = try DatabasePool(path: url.path, configuration: configuration())
        if try pool.read(Migrations.hasStaleStudySessions) {
            TickLog.database.error("refused a database whose study sessions have a kind")
            throw TaskDatabaseError.staleStudySessions
        }
        try pool.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
        }
        if let migration = try Migrations.pendingBackedUpMigration(pool) {
            let backup = backupURL(beside: url, before: migration, now: now)
            try TaskDatabase(writer: pool).backUp(to: backup)
            TickLog.database.notice("backed up the database to \(backup.path, privacy: .public) before \(migration, privacy: .public)")
        }
        try Migrations.migrate(pool)
        TickLog.database.info("opened database at \(url.path, privacy: .public)")
        return TaskDatabase(writer: pool)
    }

    /// Where ``open(at:now:)`` copies a database before `migration` migrates it:
    /// `tasks-backup-pre-v3-<day>.sqlite` before `v3_pages`, named for the migration's
    /// version.
    public static func backupURL(beside url: URL, before migration: String, now: Date) -> URL {
        let day = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate])
        let version = migration.prefix { $0 != "_" }
        return url.deletingLastPathComponent().appendingPathComponent("tasks-backup-pre-\(version)-\(day).sqlite")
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

    /// Every page record, in one unordered `SELECT *`.
    public func loadPages() throws -> [Page] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM \(Migrations.pageTableName)").map(Self.page(from:))
        }
    }

    /// Every study session, in one unordered `SELECT *`.
    public func loadSessions() throws -> [StudySession] {
        try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM \(Migrations.sessionTableName)").map(Self.session(from:))
        }
    }

    /// Apply a batch of row changes, and what they mean for sync, in one transaction.
    ///
    /// Safe to call with duplicates for the same id; later entries win. If any part
    /// fails, none of it is written: a row is never saved without its ops, nor ops
    /// without their row.
    public func apply(_ changes: [TaskChange], sync: SyncWrite = SyncWrite()) throws {
        let coalesced = TaskChange.coalesced(changes)
        guard !coalesced.isEmpty || !sync.isEmpty else { return }
        try writer.write { db in
            for change in coalesced {
                switch change {
                case .upsert(let task, _):
                    try Self.upsert(task, in: db)
                case .delete(let id):
                    try db.execute(
                        sql: "DELETE FROM \(Migrations.taskTableName) WHERE \(Migrations.Column.id) = ?",
                        arguments: [id.uuidString]
                    )
                case .upsertPage(let page, _):
                    try Self.upsert(page, in: db)
                case .deletePage(let tag):
                    try db.execute(sql: "DELETE FROM \(Migrations.pageTableName) WHERE tag = ?", arguments: [tag])
                case .upsertSession(let session, _):
                    try Self.upsert(session, in: db)
                case .deleteSession(let id):
                    try db.execute(sql: "DELETE FROM \(Migrations.sessionTableName) WHERE id = ?", arguments: [id.uuidString])
                }
            }
            try Self.write(sync, in: db)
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

    /// Decode one row of the task table.
    private static func task(from row: Row) throws -> Task {
        let rawID: String = row[Migrations.Column.id]
        guard let id = UUID(uuidString: rawID) else {
            throw TaskDatabaseError.malformedIdentifier(rawID)
        }
        let rawParent: String? = row[Migrations.Column.parentID]
        let parentID = try rawParent.map { raw in
            guard let parent = UUID(uuidString: raw) else { throw TaskDatabaseError.malformedIdentifier(raw) }
            return parent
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
            updatedAt: date(row[Migrations.Column.updatedAt]) ?? Date(timeIntervalSince1970: 0),
            deadlineAt: date(row[Migrations.Column.deadlineAt]),
            deadlineHasTime: row[Migrations.Column.deadlineHasTime],
            parentID: parentID
        )
    }

    /// Insert or replace one row. The values are bound positionally, in schema order.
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
                task.deadlineAt?.timeIntervalSince1970,
                task.deadlineHasTime,
                task.parentID?.uuidString,
            ]
        )
    }

    /// Decode one row of the page table.
    private static func page(from row: Row) throws -> Page {
        let tag: String = row["tag"]
        guard Tags.isName(tag) else { throw TaskDatabaseError.malformedPage(tag) }
        return Page(
            tag: tag,
            title: row["title"],
            createdAt: date(row["created_at"]) ?? Date(timeIntervalSince1970: 0),
            updatedAt: date(row["updated_at"]) ?? Date(timeIntervalSince1970: 0)
        )
    }

    /// Insert or replace one page row.
    private static func upsert(_ page: Page, in db: GRDB.Database) throws {
        try db.execute(
            sql: """
                INSERT OR REPLACE INTO \(Migrations.pageTableName)
                (tag, title, created_at, updated_at)
                VALUES (?, ?, ?, ?)
                """,
            arguments: [
                page.tag, page.title,
                page.createdAt.timeIntervalSince1970, page.updatedAt.timeIntervalSince1970,
            ]
        )
    }

    /// Decode one row of the study session table.
    private static func session(from row: Row) throws -> StudySession {
        let rawID: String = row["id"]
        let pageTag: String? = row["page_tag"]
        guard let id = UUID(uuidString: rawID), pageTag.map(Tags.isName) ?? true else {
            throw TaskDatabaseError.malformedSession(rawID)
        }
        return StudySession(
            id: id,
            pageTag: pageTag,
            startedAt: date(row["started_at"]) ?? Date(timeIntervalSince1970: 0),
            endedAt: date(row["ended_at"]),
            createdAt: date(row["created_at"]) ?? Date(timeIntervalSince1970: 0),
            updatedAt: date(row["updated_at"]) ?? Date(timeIntervalSince1970: 0),
            timedHere: row["timed_here"]
        )
    }

    /// Insert or replace one study session row.
    private static func upsert(_ session: StudySession, in db: GRDB.Database) throws {
        try db.execute(
            sql: """
                INSERT OR REPLACE INTO \(Migrations.sessionTableName)
                (id, page_tag, started_at, ended_at, created_at, updated_at, timed_here)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                session.id.uuidString, session.pageTag,
                session.startedAt.timeIntervalSince1970, session.endedAt?.timeIntervalSince1970,
                session.createdAt.timeIntervalSince1970, session.updatedAt.timeIntervalSince1970,
                session.timedHere,
            ]
        )
    }

    /// Unix seconds back into a `Date`, preserving `NULL`.
    private static func date(_ seconds: Double?) -> Date? {
        seconds.map(Date.init(timeIntervalSince1970:))
    }
}
