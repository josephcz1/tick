import Foundation

/// Moves changes between the store and the sync folder.
///
/// ``publish(limit:)`` writes what the outbox holds to this Mac's log and then removes
/// it from the outbox; ``pull()`` reads what the other Macs' logs hold beyond the saved
/// positions and hands it to the store, which saves the new positions with what it
/// applied. Neither ever loses a change: a crash between the two halves of a publish
/// only publishes again, and a crash before an import's transaction only reads again,
/// and both are harmless because ops are idempotent.
///
/// The app decides when to call them (slice 4a: after local writes, on a folder change,
/// on wake and activation); tests call them directly, so nothing here waits or polls.
@MainActor
public final class SyncEngine {
    public let store: TaskStore
    public let database: TaskDatabase
    public let folder: SyncFolder

    /// The tail of the chain of publishes, so two never read the same outbox rows.
    private var publishing: _Concurrency.Task<[SyncOp], any Error>?

    public init(store: TaskStore, database: TaskDatabase, folder: SyncFolder) {
        self.store = store
        self.database = database
        self.folder = folder
    }

    /// Write up to `limit` queued ops to this Mac's log. Returns the ops written.
    @discardableResult
    public func publish(limit: Int = .max) async throws -> [SyncOp] {
        try await store.flush()
        let previous = publishing
        let database = database
        let folder = folder
        let next = _Concurrency.Task<[SyncOp], any Error> {
            _ = try? await previous?.value
            let batch = try await _Concurrency.Task.detached(priority: .utility) { try database.loadOutbox(limit: limit) }.value
            guard let last = batch.last else { return [] }
            let ops = batch.map(\.op)
            try await folder.append(ops)
            try await _Concurrency.Task.detached(priority: .utility) { try database.removeOutbox(through: last.id) }.value
            return ops
        }
        publishing = next
        return try await next.value
    }

    /// Read the other Macs' logs past the saved positions and hand the store what is new.
    ///
    /// - Parameter fromTheStart: Read every log from the beginning, as a re-delivered or
    ///   replaced file would make the store see it all again. For tests.
    @discardableResult
    public func pull(fromTheStart: Bool = false) async throws -> SyncFolderRead {
        try await store.flush()
        let database = database
        let positions = fromTheStart ? [:] : try await _Concurrency.Task.detached(priority: .utility) {
            try database.loadPositions()
        }.value
        let read = await folder.read(after: positions)
        for problem in read.problems {
            TickLog.sync.error("skipped in the sync folder: \(problem, privacy: .public)")
        }
        for (device, reason) in read.stopped {
            TickLog.sync.notice("stopped reading \(device.rawValue, privacy: .public): \(reason, privacy: .public)")
        }
        // Conflict versions are the only copy of what they hold until the store has saved
        // it, so they are resolved only after an applied batch reaches the disk.
        if store.receive(SyncIncoming(ops: read.ops, positions: read.positions)), !read.resolvable.isEmpty {
            try await store.flush()
            await folder.resolveConflicts(in: read.resolvable)
        }
        return read
    }
}
