import Foundation
import GRDB
import XCTest
@testable import TickCore

/// One Mac in a sync test: its own database, store, undo manager and clock, and the log
/// of ops it has published so far.
///
/// Until slice 3a's folder transport exists, "publishing" moves the outbox into
/// ``log`` and "delivering" hands a slice of another Mac's log to ``TaskStore/receive(_:)``,
/// which is the boundary the real transport will cross.
@MainActor
final class SimulatedMac {
    let name: String
    let device: SyncDeviceID
    let database: TaskDatabase
    let store: TaskStore
    let undo = UndoManager()

    /// Every op this Mac has published, in order.
    private(set) var log: [SyncOp] = []

    /// - Parameter rows: Rows already on this Mac's disk before Tick launches, such as
    ///   completed history the Done section no longer shows.
    init(_ name: String, clock: FixedClock = Fixtures.clock, rows: [TickTask] = []) async throws {
        self.name = name
        self.device = SyncDeviceID(rawValue: name)
        database = try TaskDatabase.inMemory()
        if !rows.isEmpty { try database.apply(rows.map { .upsert($0, .created) }) }
        store = TaskStore(clock: clock, database: database, writeQueue: WriteQueue(database: database))
        undo.groupsByEvent = false
        store.undoManager = undo
        try await store.load()
        try await store.startSync(SyncReplica(device: device))
        try await store.flush()
    }

    var replica: SyncReplica {
        guard let replica = store.syncReplica else {
            preconditionFailure("\(name) has sync off")
        }
        return replica
    }

    /// Move everything in the outbox to the published log.
    func publish() async throws {
        try await store.flush()
        log += try database.loadOutbox()
        try clearOutbox()
    }

    private func clearOutbox() throws {
        try database.writer.write { try $0.execute(sql: "DELETE FROM \(Migrations.Sync.outboxTable)") }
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

    static func make(clockA: FixedClock = Fixtures.clock, clockB: FixedClock = Fixtures.clock) async throws -> TwoMacs {
        TwoMacs(a: try await SimulatedMac("mac-a", clock: clockA), b: try await SimulatedMac("mac-b", clock: clockB))
    }

    /// Hand `receiver` the next `count` ops of `sender`'s log, or all it has not had yet.
    func deliver(from sender: SimulatedMac, to receiver: SimulatedMac, count: Int? = nil) async throws {
        try await sender.publish()
        let key = "\(sender.name)>\(receiver.name)"
        let start = received[key, default: 0]
        let end = min(sender.log.count, start + (count ?? sender.log.count))
        guard end > start else { return }
        receiver.store.receive(SyncIncoming(ops: Array(sender.log[start..<end])))
        received[key] = end
        try await receiver.store.flush()
    }

    /// Hand `receiver` everything `sender` has published so far again, as a duplicated or
    /// replaced file would.
    func redeliverEverything(from sender: SimulatedMac, to receiver: SimulatedMac) async throws {
        try await sender.publish()
        receiver.store.receive(SyncIncoming(ops: sender.log))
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
