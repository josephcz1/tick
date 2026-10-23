import Foundation
import GRDB

extension TaskChange {
    /// Collapse a batch so only the newest change per row survives, keeping the order
    /// in which each row was first touched.
    ///
    /// This is the coalescing rule the debounce window and ``TaskDatabase/apply(_:)``
    /// both use: holding a key down rewrites one row once.
    static func coalesced(_ changes: [TaskChange]) -> [TaskChange] {
        var newest: [SyncSubject: TaskChange] = [:]
        var order: [SyncSubject] = []
        for change in changes {
            if newest.updateValue(change, forKey: change.key) == nil {
                order.append(change.key)
            }
        }
        return order.compactMap { newest[$0] }
    }
}

/// Coalesces row changes and writes them behind the user.
///
/// Writes are debounced by 200 ms and dispatched off the main actor. Changes are
/// coalesced by ``TaskChange/id``: within one window only the newest change per row
/// survives, so holding a key down rewrites one row once. A task and a page are never
/// the same row, so a change to one never coalesces away a change to the other.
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

    /// Newest change per row, keyed by ``TaskChange/key``.
    private var newest: [SyncSubject: TaskChange] = [:]

    /// The order rows were first touched in, so a flush writes them the way they arrived.
    private var order: [SyncSubject] = []

    /// What the pending changes mean for sync, written in the same transaction as them.
    /// Its ops are never coalesced: each is a separate fact the other Mac must hear.
    private var sync = SyncWrite()

    /// The sleeping debounce timer, if one is armed.
    private var timer: _Concurrency.Task<Void, Never>?

    /// Set by ``shutdown()``; afterwards ``enqueue(_:)`` drops its argument.
    private var isShutDown = false

    public init(database: TaskDatabase, debounce: Duration = WriteQueue.defaultDebounce) {
        self.database = database
        self.debounce = debounce
    }

    /// Row changes still waiting to be written, newest per id.
    public var pending: [TaskChange] {
        order.compactMap { newest[$0] }
    }

    /// Hand changes to the queue and return immediately.
    ///
    /// Never throws: a write failure is logged, not surfaced, because the user's edit
    /// already landed in memory and the UI must not roll back under them.
    public func enqueue(_ changes: [TaskChange], sync: SyncWrite = SyncWrite()) {
        guard !isShutDown else {
            TickLog.database.error("write queue is shut down; dropped \(changes.count) change(s)")
            return
        }
        guard !changes.isEmpty || !sync.isEmpty else { return }
        self.sync.absorb(sync)
        for change in changes {
            if newest.updateValue(change, forKey: change.key) == nil {
                order.append(change.key)
            }
        }
        arm()
    }

    /// Write everything pending now, bypassing the debounce, and wait for it to land.
    ///
    /// Called at app termination and by every test that asserts on disk state.
    /// A test must call this instead of sleeping.
    ///
    /// Throws once the queue is shut down, as what was handed to it since was dropped:
    /// a caller that goes on only once its changes are on disk, such as sync saving its
    /// identity after the seed, must not go on.
    public func flush() async throws {
        guard !isShutDown else { throw WriteQueueError.shutDown }
        disarm()
        try write()
    }

    /// Cancel the pending timer, flush, and refuse further work.
    public func shutdown() async throws {
        disarm()
        try write()
        isShutDown = true
    }

    // MARK: - Debounce

    /// Start the debounce timer unless one is already sleeping.
    private func arm() {
        guard timer == nil, !order.isEmpty || !sync.isEmpty else { return }
        let window = debounce
        timer = _Concurrency.Task { [weak self] in
            try? await _Concurrency.Task.sleep(for: window)
            guard !_Concurrency.Task.isCancelled else { return }
            await self?.fire()
        }
    }

    /// Cancel any sleeping timer.
    private func disarm() {
        timer?.cancel()
        timer = nil
    }

    /// The debounce window elapsed: write, and swallow any failure.
    private func fire() {
        timer = nil
        do {
            try write()
        } catch {
            // The edit is already in memory and the UI must not roll back under the
            // user. The rows stay pending and the next enqueue retries them.
            TickLog.database.error("debounced write failed: \(error, privacy: .public)")
        }
    }

    /// Write every pending change in one transaction, then clear the buffer.
    ///
    /// Synchronous inside the actor, which is what makes the queue serial: nothing can
    /// interleave between reading the buffer and clearing it.
    private func write() throws {
        let changes = pending
        guard !changes.isEmpty || !sync.isEmpty else { return }
        try database.apply(changes, sync: sync)
        newest.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
        sync = SyncWrite()
        TickLog.database.debug("wrote \(changes.count) change(s)")
    }
}

/// Why a ``WriteQueue`` refused to flush.
public enum WriteQueueError: Error, LocalizedError {
    /// The app is quitting and has written for the last time.
    case shutDown

    public var errorDescription: String? {
        switch self {
        case .shutDown: "Tick is quitting and has already saved for the last time."
        }
    }
}
