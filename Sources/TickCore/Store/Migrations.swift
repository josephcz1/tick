import Foundation
import GRDB

/// The schema. One table, ten columns.
///
/// ```sql
/// CREATE TABLE task (
///     id            TEXT    PRIMARY KEY NOT NULL,   -- UUID string
///     title         TEXT    NOT NULL,
///     notes         TEXT,
///     due_at        REAL,                           -- unix seconds; NULL means Someday
///     due_has_time  INTEGER NOT NULL DEFAULT 0,     -- 0 all-day, 1 timed
///     planned_for   REAL,                           -- the day the USER last chose
///     completed_at  REAL,                           -- NULL means open
///     sort_key      REAL    NOT NULL,
///     created_at    REAL    NOT NULL,
///     updated_at    REAL    NOT NULL
/// ) STRICT;
///
/// CREATE INDEX task_open_by_due ON task(completed_at, due_at);
/// CREATE INDEX task_by_sort     ON task(sort_key);
/// ```
///
/// - Note: the spec writes the floating point columns as `DOUBLE`. A `STRICT` table
///   accepts only `INT`, `INTEGER`, `REAL`, `TEXT`, `BLOB` and `ANY`, and SQLite rejects
///   `CREATE TABLE ... STRICT` outright for anything else, so the storage class the spec
///   asks for is spelled `REAL` here. It is the same 8-byte IEEE double either way.
public enum Migrations {
    /// The table name.
    public static let taskTableName = "task"

    /// Column names, exactly as they appear in the schema above.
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

    /// Every column, in schema order. The one list `SELECT` and `INSERT` are built from.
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
        return migrator
    }

    /// Run every pending migration against `writer`.
    public static func migrate(_ writer: any DatabaseWriter) throws {
        let migrator = self.migrator
        try migrator.migrate(writer)
        TickLog.database.debug("schema at \(migrator.migrations.last ?? "none", privacy: .public)")
    }
}
