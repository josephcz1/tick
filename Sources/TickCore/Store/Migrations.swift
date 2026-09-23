import Foundation
import GRDB

/// The schema. One table, ten columns.
///
/// ```sql
/// CREATE TABLE task (
///     id            TEXT    PRIMARY KEY NOT NULL,   -- UUID string
///     title         TEXT    NOT NULL,
///     notes         TEXT,
///     due_at        DOUBLE,                         -- unix seconds; NULL means Someday
///     due_has_time  INTEGER NOT NULL DEFAULT 0,     -- 0 all-day, 1 timed
///     planned_for   DOUBLE,                         -- the day the USER last chose
///     completed_at  DOUBLE,                         -- NULL means open
///     sort_key      DOUBLE  NOT NULL,
///     created_at    DOUBLE  NOT NULL,
///     updated_at    DOUBLE  NOT NULL
/// ) STRICT;
///
/// CREATE INDEX task_open_by_due ON task(completed_at, due_at);
/// CREATE INDEX task_by_sort     ON task(sort_key);
/// ```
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

    /// The migrator holding every registered migration, oldest first.
    public static var migrator: DatabaseMigrator {
        fatalError("unimplemented")
    }

    /// Run every pending migration against `writer`.
    public static func migrate(_ writer: any DatabaseWriter) throws {
        fatalError("unimplemented")
    }
}
