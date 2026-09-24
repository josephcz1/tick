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
        return migrator
    }

    /// Run every pending migration against `writer`.
    public static func migrate(_ writer: any DatabaseWriter) throws {
        let migrator = self.migrator
        try migrator.migrate(writer)
        TickLog.database.debug("schema at \(migrator.migrations.last ?? "none", privacy: .public)")
    }
}
