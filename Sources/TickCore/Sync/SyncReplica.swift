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

    /// Every tag's chosen colour, when it changed: saved whole, it is small.
    public var tagColors: [String: Stamped<Int>]?

    /// Tasks where an op just made here lost to one the merged state already held - a
    /// stamp from a Mac whose clock runs days ahead - so the row this Mac wrote is not
    /// what sync says and must be rebuilt from the merged state. Not saved.
    public var overruled: Set<UUID> = []

    public init(
        ops: [SyncOp] = [],
        records: [UUID: SyncRecord] = [:],
        clock: HybridLogicalClock? = nil,
        positions: [SyncLogPosition: Int64] = [:],
        tagColors: [String: Stamped<Int>]? = nil
    ) {
        self.ops = ops
        self.records = records
        self.clock = clock
        self.positions = positions
        self.tagColors = tagColors
    }

    /// `true` when there is nothing to write.
    public var isEmpty: Bool {
        ops.isEmpty && records.isEmpty && clock == nil && positions.isEmpty && tagColors == nil
    }

    /// Fold a later write in: its ops follow these, its records and clock replace these,
    /// since they were computed after them, and positions only move forward.
    public mutating func absorb(_ later: SyncWrite) {
        ops += later.ops
        records.merge(later.records) { _, newer in newer }
        if let clock = later.clock { self.clock = clock }
        positions.merge(later.positions) { max($0, $1) }
        if let tagColors = later.tagColors { self.tagColors = tagColors }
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

    /// Each tag's colour slot as chosen on some Mac, with the stamp it was chosen under.
    /// The latest choice wins, as for a field; ``TagColors/resolving(_:live:)`` turns it
    /// into the colours shown.
    public private(set) var tagColors: [String: Stamped<Int>]

    /// `true` when ``tagColors`` changed since this Mac last wrote its `device.json`.
    public private(set) var tagColorsUnpublished = false

    public init(
        device: SyncDeviceID,
        clock: HybridLogicalClock? = nil,
        state: SyncState = SyncState(),
        tagColors: [String: Stamped<Int>] = [:]
    ) {
        self.device = device
        // A clock saved under another device id - a database Migration Assistant copied
        // to a new Mac - keeps its reading but stamps for this device.
        self.clock = clock.map { HybridLogicalClock(device: device, wall: $0.wall, counter: $0.counter) } ?? HybridLogicalClock(device: device)
        self.state = state
        self.tagColors = tagColors
    }

    /// Record the colour slots this Mac just chose for new tags, stamped now. Returns the
    /// write that saves them.
    public func chooseTagColors(_ slots: [String: Int], now: Date) -> SyncWrite {
        guard !slots.isEmpty else { return SyncWrite() }
        for (tag, slot) in slots.sorted(by: { $0.key < $1.key }) where tagColors[tag]?.value != slot {
            tagColors[tag] = Stamped(slot, stamp: clock.tick(now: now))
            tagColorsUnpublished = true
        }
        return SyncWrite(clock: clock, tagColors: tagColors)
    }

    /// Note that this Mac's `device.json` now carries `published`, the colours copied for
    /// the write. A colour chosen while the file was being written is not in it, so the
    /// colours stay unpublished until a later write carries them too.
    public func markTagColorsPublished(_ published: [String: Stamped<Int>]) {
        guard published == tagColors else { return }
        tagColorsUnpublished = false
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
            for field in SyncField.sendOrder {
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
        for (tag, choice) in incoming.tagColors {
            if let current = tagColors[tag] {
                guard choice.stamp > current.stamp || (choice.stamp == current.stamp && choice.value > current.value) else { continue }
            }
            tagColors[tag] = choice
        }
        let stamps = incoming.ops.map(\.stamp) + incoming.records.values.compactMap(\.newestStamp)
            + incoming.tagColors.values.map(\.stamp)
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
        state[taskID]?.isComplete == true
    }

    /// One op, stamped with a fresh reading, so two ops in one batch never share a stamp
    /// and the later one wins a field they both set.
    private func stamp(_ taskID: UUID, _ action: SyncOp.Action, now: Date) -> SyncOp {
        SyncOp(taskID: taskID, action: action, stamp: clock.tick(now: now))
    }
}
