import Foundation
import GRDB

/// The authoritative schema and migration history.
///
/// Floating-point columns use `REAL`: SQLite STRICT tables reject `DOUBLE`.
public enum Migrations {
    /// The table name.
    public static let taskTableName = "task"

    /// Column names shared by migrations and row encoding.
    public enum Column {
        public static let id = "id"
        public static let title = "title"
        public static let notes = "notes"
        public static let dueAt = "due_at"
        public static let dueHasTime = "due_has_time"
        public static let plannedFor = "planned_for"
        public static let completedAt = "completed_at"
        public static let sortKey = "sort_key"
        public static let createdAt = "created_at"
        public static let updatedAt = "updated_at"
    }

    /// The index over open tasks by due date.
    static let openByDueIndexName = "task_open_by_due"

    /// The index over manual ordering.
    static let bySortIndexName = "task_by_sort"

    /// Every column, in schema order, used to build inserts.
    static let allColumns: [String] = [
        Column.id,
        Column.title,
        Column.notes,
        Column.dueAt,
        Column.dueHasTime,
        Column.plannedFor,
        Column.completedAt,
        Column.sortKey,
        Column.createdAt,
        Column.updatedAt,
    ]

    /// The migrator holding every registered migration, oldest first.
    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_task") { db in
            try db.execute(sql: """
                CREATE TABLE \(taskTableName) (
                    \(Column.id)           TEXT    PRIMARY KEY NOT NULL,
                    \(Column.title)        TEXT    NOT NULL,
                    \(Column.notes)        TEXT,
                    \(Column.dueAt)        REAL,
                    \(Column.dueHasTime)   INTEGER NOT NULL DEFAULT 0,
                    \(Column.plannedFor)   REAL,
                    \(Column.completedAt)  REAL,
                    \(Column.sortKey)      REAL    NOT NULL,
                    \(Column.createdAt)    REAL    NOT NULL,
                    \(Column.updatedAt)    REAL    NOT NULL
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE INDEX \(openByDueIndexName) \
                ON \(taskTableName)(\(Column.completedAt), \(Column.dueAt))
                """)
            try db.execute(sql: """
                CREATE INDEX \(bySortIndexName) ON \(taskTableName)(\(Column.sortKey))
                """)
        }
        migrator.registerMigration("v2_sync") { db in
            // Sync's bookkeeping, beside the task table rather than in it: the task table
            // keeps holding exactly what the list shows. All four stay empty until sync
            // is switched on.
            try db.execute(sql: """
                CREATE TABLE \(Sync.recordTable) (
                    task_id TEXT PRIMARY KEY NOT NULL,
                    record  TEXT NOT NULL
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE TABLE \(Sync.outboxTable) (
                    id      INTEGER PRIMARY KEY AUTOINCREMENT,
                    task_id TEXT    NOT NULL,
                    action  TEXT    NOT NULL,
                    field   TEXT,
                    value   TEXT,
                    wall    INTEGER NOT NULL,
                    counter INTEGER NOT NULL,
                    device  TEXT    NOT NULL
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE TABLE \(Sync.metaTable) (
                    key   TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE TABLE \(Sync.positionTable) (
                    device     TEXT    NOT NULL,
                    generation TEXT    NOT NULL,
                    seq        INTEGER NOT NULL,
                    PRIMARY KEY (device, generation)
                ) STRICT
                """)
        }
        return migrator
    }

    /// The sync tables.
    public enum Sync {
        /// Each task's merged sync record: every field's value and stamp, and its newest
        /// delete or undelete, as ``SyncRecord`` JSON. Deleted tasks keep theirs.
        public static let recordTable = "sync_record"

        /// Ops made on this Mac and not yet written to its folder in iCloud Drive,
        /// oldest first.
        public static let outboxTable = "sync_outbox"

        /// Small facts: this Mac's device id, its clock, its log's generation.
        public static let metaTable = "sync_meta"

        /// How far this Mac has read each device's log: the highest seq applied per
        /// device and generation.
        public static let positionTable = "sync_position"
    }

    /// Run every pending migration against `writer`.
    public static func migrate(_ writer: any DatabaseWriter) throws {
        let migrator = self.migrator
        try migrator.migrate(writer)
        TickLog.database.debug("schema at \(migrator.migrations.last ?? "none", privacy: .public)")
    }
}
