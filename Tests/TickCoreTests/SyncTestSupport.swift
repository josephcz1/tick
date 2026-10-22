import Foundation
import GRDB
import XCTest
@testable import TickCore

/// One Mac in a sync test: its own database, store, undo manager and clock, and the log
/// of ops it has published so far.
///
/// With a `folder`, publishing writes this Mac's log into that shared folder through a
/// real ``SyncEngine`` and delivering reads it back, exactly as the app will. Without
/// one, publishing moves the outbox into ``log`` and delivering hands a slice of it to
/// ``TaskStore/receive(_:)``, the boundary the folder transport crosses.
@MainActor
final class SimulatedMac {
    let name: String
    let device: SyncDeviceID
    let database: TaskDatabase
    let store: TaskStore
    let undo = UndoManager()

    /// The real transport, when this Mac shares a folder.
    let engine: SyncEngine?

    /// Every op this Mac has published, in order.
    private(set) var log: [SyncEntry] = []

    /// - Parameters:
    ///   - rows: Rows already on this Mac's disk before Tick launches, such as completed
    ///     history the Done section no longer shows.
    ///   - folder: The shared `Tick Sync` folder, or `nil` to hand ops across in memory.
    ///   - database: An existing database, for a Mac relaunched on the same disk.
    init(
        _ name: String,
        clock: FixedClock = Fixtures.clock,
        rows: [TickTask] = [],
        folder: URL? = nil,
        database: TaskDatabase? = nil
    ) async throws {
        self.name = name
        self.device = SyncDeviceID(rawValue: name)
        let database = try database ?? TaskDatabase.inMemory()
        self.database = database
        if !rows.isEmpty { try database.apply(rows.map { .upsert($0, .created) }) }
        let store = TaskStore(clock: clock, database: database, writeQueue: WriteQueue(database: database))
        self.store = store
        engine = folder.map { SyncEngine(store: store, database: database, folder: SyncFolder(root: $0, device: SyncDeviceID(rawValue: name))) }
        undo.groupsByEvent = false
        store.undoManager = undo
        try await store.load()
        let replica = SyncReplica(device: device, clock: try database.loadClock(), state: try database.loadSyncState())
        try await store.startSync(replica)
        try await store.flush()
    }

    var replica: SyncReplica {
        guard let replica = store.syncReplica else {
            preconditionFailure("\(name) has sync off")
        }
        return replica
    }

    /// Publish up to `limit` ops from the outbox: into the shared folder, or into ``log``.
    @discardableResult
    func publish(limit: Int = .max) async throws -> [SyncEntry] {
        if let engine {
            let ops = try await engine.publish(limit: limit)
            log += ops
            return ops
        }
        try await store.flush()
        let ops = try database.loadOutbox(limit: limit)
        log += ops.map(\.op)
        if let last = ops.last { try database.removeOutbox(through: last.id) }
        return ops.map(\.op)
    }

    /// Move the clock, and run the day roll if the move crossed midnight, as a wake does.
    func advance(by interval: TimeInterval) {
        guard let clock = store.clock as? FixedClock else { return }
        store.clock = clock.advanced(by: interval)
        store.rollDayForwardIfNeeded()
    }

    /// The task with this title, or `nil`.
    func task(_ title: String) -> TickTask? {
        store.tasks.first { $0.title == title }
    }

    /// Every row on this Mac's disk, by id.
    func rowsOnDisk() throws -> [UUID: TickTask] {
        Dictionary(uniqueKeysWithValues: try database.loadAll().map { ($0.id, $0) })
    }
}

/// Two Macs and what each has received of the other's log.
@MainActor
final class TwoMacs {
    let a: SimulatedMac
    let b: SimulatedMac
    private var received: [String: Int] = [:]

    init(a: SimulatedMac, b: SimulatedMac) {
        self.a = a
        self.b = b
    }

    /// Two Macs handing ops across in memory, or, with `folder`, through that shared
    /// `Tick Sync` folder.
    static func make(
        clockA: FixedClock = Fixtures.clock,
        clockB: FixedClock = Fixtures.clock,
        folder: URL? = nil
    ) async throws -> TwoMacs {
        TwoMacs(
            a: try await SimulatedMac("mac-a", clock: clockA, folder: folder),
            b: try await SimulatedMac("mac-b", clock: clockB, folder: folder)
        )
    }

    /// Hand `receiver` up to `count` more of `sender`'s ops, or all of them.
    ///
    /// Through a folder, `sender` publishes that many more and `receiver` reads whatever
    /// the folder now holds; in memory, `receiver` gets the next `count` already published.
    func deliver(from sender: SimulatedMac, to receiver: SimulatedMac, count: Int? = nil) async throws {
        if let engine = receiver.engine {
            try await sender.publish(limit: count ?? .max)
            try await engine.pull()
            try await receiver.store.flush()
            return
        }
        try await sender.publish()
        let key = "\(sender.name)>\(receiver.name)"
        let start = received[key, default: 0]
        let end = min(sender.log.count, start + (count ?? sender.log.count))
        guard end > start else { return }
        receiver.store.receive(SyncIncoming(entries: Array(sender.log[start..<end])))
        received[key] = end
        try await receiver.store.flush()
    }

    /// Hand `receiver` everything `sender` has published so far again, as a duplicated or
    /// replaced file would.
    func redeliverEverything(from sender: SimulatedMac, to receiver: SimulatedMac) async throws {
        try await sender.publish()
        if let engine = receiver.engine {
            try await engine.pull(fromTheStart: true)
        } else {
            receiver.store.receive(SyncIncoming(entries: sender.log))
        }
        try await receiver.store.flush()
    }

    /// `sender`'s whole merged state, as its snapshot would carry it.
    func deliverSnapshot(from sender: SimulatedMac, to receiver: SimulatedMac) async throws {
        try await sender.publish()
        receiver.store.receive(SyncIncoming(records: sender.replica.state.records))
        try await receiver.store.flush()
    }

    /// Both ways until neither has anything new.
    func sync() async throws {
        try await deliver(from: a, to: b)
        try await deliver(from: b, to: a)
    }
}

/// A fresh temporary folder standing in for iCloud Drive's own, removed by the test's
/// teardown; its `Tick Sync` child is the sync root.
@MainActor
func makeTemporaryCloudDrive(for test: XCTestCase) throws -> URL {
    let container = FileManager.default.temporaryDirectory
        .appendingPathComponent("tick-sync-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    test.addTeardownBlock {
        try? FileManager.default.removeItem(at: container)
    }
    return container
}

extension Array where Element == SyncEntry {
    /// The task ops among these, in order.
    var taskOps: [SyncOp] { compactMap(\.taskOp) }
}

extension TaskChange {
    /// The task this change is about, or `nil` for a page's.
    var taskID: UUID? {
        if case .task(let id) = key { return id }
        return nil
    }
}

/// A sync format newer than this build's: what a file a newer Tick wrote says.
let newerSyncFormat = SyncWire.version + 1
