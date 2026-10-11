import Foundation

/// Everything one batch of row changes means for sync, written in the same SQLite
/// transaction as the rows themselves.
///
/// That shared transaction is the point: a crash can never save a change without
/// queuing its ops for the other Mac, or queue ops for a change that was never saved.
public struct SyncWrite: Hashable, Sendable {
    /// New ops for the outbox, in the order they were made. Never coalesced: each is a
    /// separate fact the other Mac must hear.
    public var ops: [SyncOp] = []

    /// The merged record of every task the ops touched, after them.
    public var records: [UUID: SyncRecord] = [:]

    /// The clock after stamping the ops, so a restart never reuses a stamp.
    public var clock: HybridLogicalClock?

    /// How far other devices' logs have been read, saved with what was read from them.
    public var positions: [SyncLogPosition: Int64] = [:]

    /// Tasks where an op just made here lost to one the merged state already held - a
    /// stamp from a Mac whose clock runs days ahead - so the row this Mac wrote is not
    /// what sync says and must be rebuilt from the merged state. Not saved.
    public var overruled: Set<UUID> = []

    public init(
        ops: [SyncOp] = [],
        records: [UUID: SyncRecord] = [:],
        clock: HybridLogicalClock? = nil,
        positions: [SyncLogPosition: Int64] = [:]
    ) {
        self.ops = ops
        self.records = records
        self.clock = clock
        self.positions = positions
    }

    /// `true` when there is nothing to write.
    public var isEmpty: Bool {
        ops.isEmpty && records.isEmpty && clock == nil && positions.isEmpty
    }

    /// Fold a later write in: its ops follow these, its records and clock replace these,
    /// since they were computed after them, and positions only move forward.
    public mutating func absorb(_ later: SyncWrite) {
        ops += later.ops
        records.merge(later.records) { _, newer in newer }
        if let clock = later.clock { self.clock = clock }
        positions.merge(later.positions) { max($0, $1) }
        overruled.formUnion(later.overruled)
    }
}

/// This Mac's side of sync: its device id, its clock, and the merged state of every
/// task it has heard of.
///
/// Every row change the store makes passes through ``export(_:now:)``, which turns the
/// change's ``SyncProvenance`` into ops, folds them into ``state``, and returns the
/// ``SyncWrite`` to save with the rows. Nothing here reads a file or the database; the
/// store and the write queue own those.
@MainActor
public final class SyncReplica {
    /// This Mac.
    public let device: SyncDeviceID

    /// The clock that stamps this Mac's changes.
    public private(set) var clock: HybridLogicalClock

    /// The merged state of every task, deleted ones included.
    public private(set) var state: SyncState

    public init(device: SyncDeviceID, clock: HybridLogicalClock? = nil, state: SyncState = SyncState()) {
        self.device = device
        self.clock = clock ?? HybridLogicalClock(device: device)
        self.state = state
    }

    /// The ops a batch of row changes means, stamped at `now` and already folded into
    /// ``state``.
    ///
    /// - A user change sends the new value of each field it touched, and only those.
    /// - A local change, such as the day roll, sends nothing.
    /// - A reinsert sends an `undelete` only when this Mac made the newest delete, so a
    ///   delete made on the other Mac still wins.
    /// - A user change or a reinsert of a task whose record lacks any field, such as one
    ///   made before sync was on, first sends every field's current value, so the other
    ///   Mac never holds a task it knows only part of. A user change then has nothing
    ///   more to send: its touched fields went with the rest.
    /// - A delete sends a `delete`.
    ///
    /// Each op is folded into ``state`` as it is made, so a later change in the same
    /// batch sees what the earlier ones sent.
    public func export(_ changes: [TaskChange], now: Date) -> SyncWrite {
        var ops: [SyncOp] = []
        var overruled: Set<UUID> = []
        func send(_ taskID: UUID, _ action: SyncOp.Action) {
            let op = stamp(taskID, action, now: now)
            // Folding an op in that changes nothing means a newer stamp already holds
            // the field: the row this Mac just wrote is not what sync says.
            if !state.apply(op) { overruled.insert(taskID) }
            ops.append(op)
        }
        func sendEveryField(of task: Task) {
            for field in SyncField.allCases {
                send(task.id, .set(field, field.value(of: task)))
            }
        }

        for change in changes {
            switch change {
            case .upsert(let task, .user(let fields)):
                guard hasEveryField(task.id) else {
                    sendEveryField(of: task)
                    continue
                }
                for field in SyncField.allCases where fields.contains(field) {
                    send(task.id, .set(field, field.value(of: task)))
                }
            case .upsert(_, .local):
                continue
            case .upsert(let task, .reinsert):
                if !hasEveryField(task.id) {
                    sendEveryField(of: task)
                }
                if let deletion = state[task.id]?.deletion, deletion.value, deletion.stamp.device == device {
                    send(task.id, .undelete)
                }
            case .delete(let id):
                send(id, .delete)
            }
        }
        guard !ops.isEmpty else { return SyncWrite() }

        var records: [UUID: SyncRecord] = [:]
        for op in ops {
            records[op.taskID] = state[op.taskID]
        }
        var write = SyncWrite(ops: ops, records: records, clock: clock)
        write.overruled = overruled
        return write
    }

    /// Fold a batch from other Macs into ``state`` and move the clock past every stamp in
    /// it, so this Mac's next edit is later than everything it has seen. Returns the tasks
    /// whose records changed.
    public func receive(_ incoming: SyncIncoming, now: Date) -> Set<UUID> {
        var changed = state.apply(incoming.ops)
        for (id, record) in incoming.records where state.merge(record, for: id) {
            changed.insert(id)
        }
        let stamps = incoming.ops.map(\.stamp) + incoming.records.values.compactMap(\.newestStamp)
        if let newest = stamps.max() {
            clock.observe(newest, now: now)
        }
        return changed
    }

    /// Give every task sync has not heard in full a record of its current values, stamped
    /// now: what turning sync on does with the tasks already on this Mac, hidden Done
    /// history included.
    ///
    /// Records only, no ops: the first snapshot carries them to the other Mac. A field
    /// sync already holds keeps its value and stamp.
    public func seed(_ tasks: [Task], now: Date) -> SyncWrite {
        var records: [UUID: SyncRecord] = [:]
        for task in tasks where !(state[task.id]?.isComplete ?? false) {
            for field in SyncField.allCases where state[task.id]?.fields[field] == nil {
                state.apply(stamp(task.id, .set(field, field.value(of: task)), now: now))
            }
            records[task.id] = state[task.id]
        }
        guard !records.isEmpty else { return SyncWrite() }
        return SyncWrite(records: records, clock: clock)
    }

    /// `true` when sync holds a value for every field of this task.
    private func hasEveryField(_ taskID: UUID) -> Bool {
        state[taskID]?.fields.count == SyncField.allCases.count
    }

    /// One op, stamped with a fresh reading, so two ops in one batch never share a stamp
    /// and the later one wins a field they both set.
    private func stamp(_ taskID: UUID, _ action: SyncOp.Action, now: Date) -> SyncOp {
        SyncOp(taskID: taskID, action: action, stamp: clock.tick(now: now))
    }
}
