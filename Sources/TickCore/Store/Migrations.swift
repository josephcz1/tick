import Foundation
import GRDB

/// The authoritative schema and migration history.
///
/// Floating-point columns use `REAL`: SQLite STRICT tables reject `DOUBLE`.
public enum Migrations {
    /// The table name.
    ///
    /// `v1_task` named it `task`; `v3_pages` renamed it, which is what makes a Tick from
    /// before `v3_pages` refuse the database instead of rewriting its rows without the
    /// new columns: its `SELECT * FROM task` fails, so it loads nothing, disables
    /// editing and writes nothing. GRDB's migrator itself opens a database holding
    /// migrations it does not know without complaint.
    public static let taskTableName = "tasks"

    /// The table's name before `v3_pages`.
    static let formatOneTaskTableName = "task"

    /// The page table: what a page holds beyond the tasks its tag files into it.
    public static let pageTableName = "page"

    /// The study session table: every stretch of timed study, the running one included.
    public static let sessionTableName = "study_session"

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
        public static let deadlineAt = "deadline_at"
        public static let deadlineHasTime = "deadline_has_time"
        public static let parentID = "parent_id"
    }

    /// The migration that adds deadlines, steps and pages, and renames the task table.
    public static let pagesMigration = "v3_pages"

    /// The migration that adds study sessions.
    public static let sessionsMigration = "v4_sessions"

    /// The migrations that change a database an older Tick wrote, each run only after a
    /// whole copy of that database is saved beside it: the way back to the older Tick.
    /// `v2_sync` came before Tick took backups, and only added empty tables.
    static let backedUpMigrations = [pagesMigration, sessionsMigration]

    /// `true` when `db` holds a `study_session` table with a `kind` column, as an earlier,
    /// unreleased build of this branch wrote it before a session's kind was removed and
    /// `v4_sessions` edited in place. Reads only.
    static func hasStaleStudySessions(_ db: GRDB.Database) throws -> Bool {
        guard try db.tableExists(sessionTableName) else { return false }
        return try db.columns(in: sessionTableName).contains { $0.name == "kind" }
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
        Column.deadlineAt,
        Column.deadlineHasTime,
        Column.parentID,
    ]

    /// The migrator holding every registered migration, oldest first.
    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_task") { db in
            try db.execute(sql: """
                CREATE TABLE \(formatOneTaskTableName) (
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
                ON \(formatOneTaskTableName)(\(Column.completedAt), \(Column.dueAt))
                """)
            try db.execute(sql: """
                CREATE INDEX \(bySortIndexName) ON \(formatOneTaskTableName)(\(Column.sortKey))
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
        migrator.registerMigration(pagesMigration) { db in
            // Renamed first: see `taskTableName`. Its indexes follow it.
            try db.execute(sql: "ALTER TABLE \(formatOneTaskTableName) RENAME TO \(taskTableName)")
            try db.execute(sql: "ALTER TABLE \(taskTableName) ADD COLUMN \(Column.deadlineAt) REAL")
            try db.execute(sql: "ALTER TABLE \(taskTableName) ADD COLUMN \(Column.deadlineHasTime) INTEGER NOT NULL DEFAULT 0")
            try db.execute(sql: "ALTER TABLE \(taskTableName) ADD COLUMN \(Column.parentID) TEXT")
            try db.execute(sql: """
                CREATE TABLE \(pageTableName) (
                    tag        TEXT    PRIMARY KEY NOT NULL,
                    title      TEXT,
                    created_at REAL    NOT NULL,
                    updated_at REAL    NOT NULL
                ) STRICT
                """)
            // Sync's bookkeeping now says which subject each row is about: a task by id,
            // or a page by tag. Every row already there is a task's.
            try db.execute(sql: """
                CREATE TABLE sync_record_v3 (
                    subject    TEXT NOT NULL,
                    subject_id TEXT NOT NULL,
                    record     TEXT NOT NULL,
                    PRIMARY KEY (subject, subject_id)
                ) STRICT
                """)
            try db.execute(sql: """
                INSERT INTO sync_record_v3 (subject, subject_id, record)
                SELECT '\(Sync.taskSubject)', task_id, record FROM \(Sync.recordTable)
                """)
            try db.execute(sql: "DROP TABLE \(Sync.recordTable)")
            try db.execute(sql: "ALTER TABLE sync_record_v3 RENAME TO \(Sync.recordTable)")
            try db.execute(sql: "ALTER TABLE \(Sync.outboxTable) RENAME COLUMN task_id TO subject_id")
            try db.execute(sql: "ALTER TABLE \(Sync.outboxTable) ADD COLUMN subject TEXT NOT NULL DEFAULT '\(Sync.taskSubject)'")
        }
        migrator.registerMigration(sessionsMigration) { db in
            // A table of its own: nothing an older Tick reads changes, so a Tick from
            // before it still opens the database and simply never sees the sessions, and
            // its sync refuses the session rows of `sync_record` and `sync_outbox` rather
            // than sending anything without them. `timed_here` is this Mac's own, never
            // synced: it marks the session this Mac's timer started.
            try db.execute(sql: """
                CREATE TABLE \(sessionTableName) (
                    id         TEXT    PRIMARY KEY NOT NULL,
                    page_tag   TEXT,
                    started_at REAL    NOT NULL,
                    ended_at   REAL,
                    created_at REAL    NOT NULL,
                    updated_at REAL    NOT NULL,
                    timed_here INTEGER NOT NULL DEFAULT 0
                ) STRICT
                """)
        }
        return migrator
    }

    /// The sync tables.
    public enum Sync {
        /// Each task's, page's and study session's merged sync record: every field's value
        /// and stamp, and its newest delete or undelete, as ``SubjectRecord`` JSON. Deleted
        /// ones keep theirs.
        public static let recordTable = "sync_record"

        /// Ops made on this Mac and not yet written to its folder in iCloud Drive,
        /// oldest first.
        public static let outboxTable = "sync_outbox"

        /// Small facts: this Mac's device id, its clock, its log's generation.
        public static let metaTable = "sync_meta"

        /// How far this Mac has read each device's log: the highest seq applied per
        /// device and generation.
        public static let positionTable = "sync_position"

        /// What `subject` says in `sync_record` and `sync_outbox` for a task's row,
        /// whose `subject_id` is the task's id.
        public static let taskSubject = "task"

        /// What `subject` says for a page's row, whose `subject_id` is the page's tag.
        public static let pageSubject = "page"

        /// What `subject` says for a study session's row, whose `subject_id` is the
        /// session's id.
        public static let sessionSubject = "session"
    }

    /// The first of ``backedUpMigrations`` that opening the database in `writer` will
    /// run, when it holds a database an older Tick wrote: the case that takes a backup
    /// first. `nil` for a new, empty database, which has nothing to back up, and for one
    /// already migrated.
    static func pendingBackedUpMigration(_ writer: any DatabaseWriter) throws -> String? {
        try writer.read { db in
            guard try db.tableExists("grdb_migrations") else { return nil }
            let applied = try migrator.appliedIdentifiers(db)
            guard applied.contains("v1_task") else { return nil }
            return backedUpMigrations.first { !applied.contains($0) }
        }
    }

    /// Run every pending migration against `writer`.
    public static func migrate(_ writer: any DatabaseWriter) throws {
        let migrator = self.migrator
        try migrator.migrate(writer)
        TickLog.database.debug("schema at \(migrator.migrations.last ?? "none", privacy: .public)")
    }
}
