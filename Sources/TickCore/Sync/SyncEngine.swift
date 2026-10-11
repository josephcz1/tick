import Foundation

/// Where sync lives on this Mac and who this Mac is: what turning sync on needs.
public struct SyncSetup: Sendable {
    /// `Tick Sync`, inside iCloud Drive's own folder.
    public var root: URL
    /// The Mac's hardware UUID, so a database copied to a new Mac becomes a new device.
    public var hardware: String
    /// The Mac's name, for the other Mac's status line.
    public var name: String
    /// The file this process locks so no second Tick on this Mac syncs.
    public var lockURL: URL
    /// Where the database is copied before the first sync ever runs.
    public var backupURL: URL

    public init(root: URL, hardware: String, name: String, lockURL: URL, backupURL: URL) {
        self.root = root
        self.hardware = hardware
        self.name = name
        self.lockURL = lockURL
        self.backupURL = backupURL
    }
}

/// Moves changes between the store and the sync folder.
///
/// ``publish(limit:)`` writes what the outbox holds to this Mac's log and then removes
/// it from the outbox; ``pull()`` reads what the other Macs' snapshots and logs hold
/// beyond the saved positions and hands it to the store, which saves the new positions
/// with what it applied. Neither ever loses a change: a crash between the two halves of a
/// publish only publishes again, and a crash before an import's transaction only reads
/// again, and both are harmless because ops are idempotent.
///
/// The app decides when to call them (slice 4a: after local writes, on a folder change,
/// on wake and activation); tests call them directly, so nothing here waits or polls.
@MainActor
public final class SyncEngine {
    /// Log bytes appended since the last snapshot past which the next publish writes a
    /// new snapshot and deletes the logs it covers.
    public static let snapshotThreshold = 1 << 20

    public let store: TaskStore
    public let database: TaskDatabase
    public let folder: SyncFolder

    /// This Mac's name and hardware UUID, for its `device.json`.
    public let name: String
    public let hardware: String

    /// What every other device last said about itself, for the status line.
    public private(set) var devices: [SyncDeviceID: SyncDeviceInfo] = [:]

    /// Devices whose files held something only a newer Tick reads at the last pull, with
    /// what it was.
    public private(set) var stopped: [SyncDeviceID: String] = [:]

    /// The claim to sync on this Mac, held for the engine's life.
    private let lock: SyncInstanceLock?

    /// `true` until this launch's `device.json` is written; a publish retries it.
    private var deviceFileUnpublished = false

    /// The tail of the chain of publishes, so two never read the same outbox rows.
    private var publishing: _Concurrency.Task<[SyncOp], any Error>?

    public init(
        store: TaskStore,
        database: TaskDatabase,
        folder: SyncFolder,
        name: String = "Mac",
        hardware: String = "",
        lock: SyncInstanceLock? = nil
    ) {
        self.store = store
        self.database = database
        self.folder = folder
        self.name = name
        self.hardware = hardware
        self.lock = lock
    }

    // MARK: - Turning sync on

    /// Turn sync on for `store`, after its ``TaskStore/load()``: take this Mac's lock,
    /// back the database up the first time, settle which device this Mac is, seed every
    /// task's record, and publish this Mac's device file and, if it has none, a snapshot.
    ///
    /// - Returns: `nil` when another Tick process on this Mac already syncs; this one then
    ///   runs without sync.
    public static func start(store: TaskStore, database: TaskDatabase, setup: SyncSetup) async throws -> SyncEngine? {
        let lock: SyncInstanceLock
        switch SyncInstanceLock.acquire(at: setup.lockURL) {
        case .acquired(let acquired):
            lock = acquired
        case .heldElsewhere:
            TickLog.sync.notice("another Tick on this Mac is syncing; this one will not")
            return nil
        case .unavailable(let reason):
            TickLog.sync.error("cannot open the sync lock at \(setup.lockURL.path, privacy: .public): \(reason, privacy: .public); not syncing")
            return nil
        }
        let identity = try database.loadIdentity()
        if identity == nil {
            // Before the first sync ever runs on this Mac.
            try database.backUp(to: setup.backupURL)
        }
        // A database Migration Assistant copied from another Mac keeps that Mac's id but
        // not its hardware: this Mac is then a new device.
        let device = identity.flatMap { $0.hardware == setup.hardware ? $0.device : nil } ?? SyncDeviceID.random()
        let clock = try database.loadClock()
        if let clock, clock.device != device {
            // A new device, or one replacing the id a failed first start left unsaved:
            // its queued ops carry the old id, which this device's folder must not hold;
            // the merged state, which the first snapshot publishes, already has them.
            try database.clearOutbox()
        }
        let replica = SyncReplica(
            device: device, clock: clock,
            state: try database.loadSyncState(), tagColors: try database.loadTagColors())
        try await store.startSync(replica, seedingTagColors: identity == nil)
        // Saved only once sync has started and its seed is on disk, so a start that fails
        // part way is a first sync again next launch: the colours from before sync still
        // become its choices.
        try await store.flush()
        try database.saveIdentity(device: device, hardware: setup.hardware)
        let engine = SyncEngine(
            store: store, database: database, folder: SyncFolder(root: setup.root, device: device),
            name: setup.name, hardware: setup.hardware, lock: lock)
        do {
            try await engine.bootstrap()
        } catch {
            // iCloud Drive off, or the folder not writable: the changes wait in the
            // outbox and the next publish tries again.
            TickLog.sync.error("could not publish at start: \(error, privacy: .public)")
        }
        return engine
    }

    /// Publish this Mac's device file, and a snapshot when the folder holds none of this
    /// Mac's: the first sync, or after someone deleted the sync folder.
    ///
    /// Logs left by earlier launches count towards the next snapshot, so a Mac that
    /// restarts often still compacts them; past the threshold already, it snapshots now.
    /// This Mac's own snapshot is read first: after a restore from a backup it holds what
    /// the database lost, and a new snapshot must not replace it unread.
    public func bootstrap() async throws {
        deviceFileUnpublished = true
        try await writeDeviceFile()
        await folder.countOwnLogs()
        let hasSnapshot = await folder.hasOwnSnapshot()
        if hasSnapshot {
            try await pull()
        }
        let logged = await folder.bytesSinceSnapshot
        if !hasSnapshot || logged > Self.snapshotThreshold {
            try await writeSnapshot()
        }
    }

    // MARK: - Publishing

    /// Write up to `limit` queued ops to this Mac's log. Returns the ops written.
    ///
    /// A missing snapshot of this Mac's means the folder was deleted: everything is
    /// published again first. After enough log, a new snapshot replaces what it covers,
    /// and a tag colour chosen since the last `device.json` is written to a new one.
    @discardableResult
    public func publish(limit: Int = .max) async throws -> [SyncOp] {
        try await store.flush()
        if !(await folder.hasOwnSnapshot()) {
            try await writeSnapshot()
        }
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
        let published = try await next.value
        if await folder.bytesSinceSnapshot > Self.snapshotThreshold {
            try await writeSnapshot()
        }
        if deviceFileUnpublished || store.syncReplica?.tagColorsUnpublished == true {
            try await writeDeviceFile()
        }
        return published
    }

    /// Write this Mac's whole merged state as its snapshot, and let the folder delete the
    /// log files it covers.
    ///
    /// Waits, writing nothing, while this Mac's snapshot in the folder has not been read
    /// this launch, or changes read from the folder are held: either may hold what the
    /// merged state does not have yet. A later publish tries again.
    public func writeSnapshot() async throws {
        guard await folder.mayReplaceOwnSnapshot(), store.heldIncoming == nil else { return }
        try await store.flush()
        let database = database
        let me = folder.device
        // How far the snapshot reaches is read before the state is copied: every op up to
        // it was folded into the state before it was written, so the snapshot holds all
        // it claims to.
        let current = (generation: folder.generation, seq: await folder.lastSeq)
        var covers = try await _Concurrency.Task.detached(priority: .utility) {
            try database.loadPositions()
        }.value.reduce(into: [String: Int64]()) { covers, entry in
            if entry.key.device == me { covers[entry.key.generation] = entry.value }
        }
        if current.seq > 0 { covers[current.generation] = current.seq }
        guard let state = store.syncReplica?.state else { return }
        try await folder.writeSnapshot(SyncSnapshot(device: me, covers: covers, records: state.records))
    }

    /// Write this Mac's `device.json`: its name, hardware, tag colours and a heartbeat.
    public func writeDeviceFile() async throws {
        guard let replica = store.syncReplica else { return }
        let info = SyncDeviceInfo(
            device: folder.device, name: name, hardware: hardware,
            tagColors: replica.tagColors, heartbeat: HybridLogicalClock.milliseconds(store.now))
        try await folder.writeDevice(info)
        replica.markTagColorsPublished(info.tagColors)
        deviceFileUnpublished = false
    }

    // MARK: - Pulling

    /// Read the other Macs' snapshots and logs past the saved positions, and their device
    /// files, and hand the store what is new.
    ///
    /// A device whose snapshot or `device.json` holds something only a newer Tick reads is
    /// not read at all: neither its snapshot, its tag colours nor its logs, and its
    /// positions stay where they were, so all of it is read once this build can.
    ///
    /// - Parameter fromTheStart: Read every log from the beginning, as a re-delivered or
    ///   replaced file would make the store see it all again. For tests.
    @discardableResult
    public func pull(fromTheStart: Bool = false) async throws -> SyncFolderRead {
        try await store.flush()
        let database = database
        var positions = fromTheStart ? [:] : try await _Concurrency.Task.detached(priority: .utility) {
            try database.loadPositions()
        }.value

        var unreadable: [SyncDeviceID: String] = [:]
        let deviceFiles = await folder.readDevices().filter { $0.key != folder.device }
        for (owner, decoded) in deviceFiles {
            if case .unsupported(let reason) = decoded { unreadable[owner] = reason }
        }
        let snapshots = await folder.readSnapshots(stopped: Set(unreadable.keys))
        for (owner, decoded) in snapshots {
            if case .unsupported(let reason) = decoded { unreadable[owner] = reason }
        }

        var incoming = SyncIncoming()
        for (owner, decoded) in snapshots where unreadable[owner] == nil {
            switch decoded {
            case .value(let snapshot):
                for (id, record) in snapshot.records {
                    incoming.records[id, default: SyncRecord()].merge(record)
                }
                for (generation, seq) in snapshot.covers {
                    let position = SyncLogPosition(device: owner, generation: generation)
                    incoming.positions[position] = max(incoming.positions[position] ?? 0, seq)
                    positions[position] = max(positions[position] ?? 0, seq)
                }
            case .unsupported:
                continue
            case .malformed(let reason):
                TickLog.sync.error("skipped \(owner.rawValue, privacy: .public)'s snapshot: \(reason, privacy: .public)")
            }
        }

        let read = await folder.read(after: positions, stopped: Set(unreadable.keys))
        incoming.ops = read.ops
        incoming.positions.merge(read.positions) { max($0, $1) }
        for problem in read.problems {
            TickLog.sync.error("skipped in the sync folder: \(problem, privacy: .public)")
        }

        for (owner, decoded) in deviceFiles where unreadable[owner] == nil {
            switch decoded {
            case .value(let info):
                devices[owner] = info
                incoming.tagColors.merge(info.tagColors) { current, newer in newer.stamp > current.stamp ? newer : current }
            case .unsupported:
                continue
            case .malformed(let reason):
                TickLog.sync.error("skipped \(owner.rawValue, privacy: .public)'s device file: \(reason, privacy: .public)")
            }
        }

        stopped = unreadable.merging(read.stopped) { files, _ in files }
        for (device, reason) in stopped {
            TickLog.sync.notice("stopped reading \(device.rawValue, privacy: .public): \(reason, privacy: .public)")
        }

        // Conflict versions are the only copy of what they hold until the store has saved
        // it, so they are resolved only after an applied batch reaches the disk.
        if store.receive(incoming), !read.resolvable.isEmpty {
            try await store.flush()
            await folder.resolveConflicts(in: read.resolvable)
        }
        // A snapshot put off while changes were held, or until this Mac's own was read,
        // is written as soon as a pull finds it due, rather than waiting for a local edit.
        let hasSnapshot = await folder.hasOwnSnapshot()
        let logged = await folder.bytesSinceSnapshot
        if !hasSnapshot || logged > Self.snapshotThreshold {
            do {
                try await writeSnapshot()
            } catch {
                TickLog.sync.error("could not write the snapshot after a pull: \(error, privacy: .public)")
            }
        }
        return read
    }
}
