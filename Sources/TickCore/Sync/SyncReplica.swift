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

    public init(ops: [SyncOp] = [], records: [UUID: SyncRecord] = [:], clock: HybridLogicalClock? = nil) {
        self.ops = ops
        self.records = records
        self.clock = clock
    }

    /// `true` when there is nothing to write.
    public var isEmpty: Bool {
        ops.isEmpty && records.isEmpty && clock == nil
    }

    /// Fold a later write in: its ops follow these, and its records and clock replace
    /// these, since they were computed after them.
    public mutating func absorb(_ later: SyncWrite) {
        ops += later.ops
        records.merge(later.records) { _, newer in newer }
        if let clock = later.clock { self.clock = clock }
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
        func send(_ taskID: UUID, _ action: SyncOp.Action) {
            let op = stamp(taskID, action, now: now)
            state.apply(op)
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
        return SyncWrite(ops: ops, records: records, clock: clock)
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
