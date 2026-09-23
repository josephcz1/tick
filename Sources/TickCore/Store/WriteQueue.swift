import Foundation
import GRDB

/// Coalesces row changes and writes them behind the user.
///
/// Writes are debounced by 200 ms and dispatched off the main actor. Changes are
/// coalesced by ``TaskChange/id``: within one window only the newest change per row
/// survives, so holding a key down rewrites one row once.
///
/// - Note: Inside this module `Task` is ``TickCore/Task``. Spell the concurrency type
///   `_Concurrency.Task` when scheduling the debounce.
public actor WriteQueue {
    /// The coalescing window.
    public static let defaultDebounce: Duration = .milliseconds(200)

    /// The database this queue writes to.
    public let database: TaskDatabase

    /// How long a change waits for company before being flushed.
    public let debounce: Duration

    public init(database: TaskDatabase, debounce: Duration = WriteQueue.defaultDebounce) {
        self.database = database
        self.debounce = debounce
    }

    /// Row changes still waiting to be written, newest per id.
    public var pending: [TaskChange] {
        fatalError("unimplemented")
    }

    /// Hand changes to the queue and return immediately.
    ///
    /// Never throws: a write failure is logged, not surfaced, because the user's edit
    /// already landed in memory and the UI must not roll back under them.
    public func enqueue(_ changes: [TaskChange]) {
        fatalError("unimplemented")
    }

    /// Write everything pending now, bypassing the debounce, and wait for it to land.
    ///
    /// Called at app termination and by every test that asserts on disk state.
    /// A test must call this instead of sleeping.
    public func flush() async throws {
        fatalError("unimplemented")
    }

    /// Cancel the pending timer, flush, and refuse further work.
    public func shutdown() async {
        fatalError("unimplemented")
    }
}
