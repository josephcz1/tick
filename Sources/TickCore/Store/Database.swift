import Foundation
import GRDB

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
        fatalError("unimplemented")
    }

    /// The GRDB configuration Tick uses: `journal_mode = WAL`, `synchronous = NORMAL`,
    /// and foreign keys left at GRDB's default.
    public static func configuration() -> Configuration {
        fatalError("unimplemented")
    }

    /// Open (creating if absent) the database at `url` and run every migration.
    public static func open(at url: URL) throws -> TaskDatabase {
        fatalError("unimplemented")
    }

    /// An empty, migrated, in-memory database. For tests and previews only.
    public static func inMemory() throws -> TaskDatabase {
        fatalError("unimplemented")
    }

    /// The whole table in one unordered `SELECT *`.
    ///
    /// There is no pagination, no cursors and no fetch windows: the store sorts in memory.
    public func loadAll() throws -> [Task] {
        fatalError("unimplemented")
    }

    /// Apply a batch of row changes in one transaction.
    ///
    /// Safe to call with duplicates for the same id; later entries win.
    public func apply(_ changes: [TaskChange]) throws {
        fatalError("unimplemented")
    }

    /// Delete completed rows whose `completed_at` is strictly before `cutoff`.
    /// - Returns: the rows that were deleted, so the caller can make the prune undoable.
    @discardableResult
    public func pruneDone(completedBefore cutoff: Date) throws -> [Task] {
        fatalError("unimplemented")
    }

    /// Close the underlying connection. Idempotent.
    public func close() throws {
        fatalError("unimplemented")
    }
}
