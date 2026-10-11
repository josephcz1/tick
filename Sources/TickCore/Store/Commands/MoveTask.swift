import Foundation

/// Reorder one task within its section by rewriting exactly one `sortKey`.
///
/// When the neighbours were too close to bisect, ``rebalance`` carries fresh keys for
/// the whole section and ``previousKeys`` carries the keys it replaced, so the revert
/// is exact. Both are empty in the common case.
///
/// A move that also changes the date is a ``CompositeCommand`` of this plus
/// ``Reschedule``, never a special case here.
public struct MoveTask: Command {
    public let taskID: UUID
    public let previousSortKey: Double
    public let newSortKey: Double

    /// Fresh keys applied to the whole section, keyed by task id. Empty unless a
    /// rebalance was needed.
    public let rebalance: [UUID: Double]

    /// The keys ``rebalance`` replaced, keyed by task id. Empty unless a rebalance was needed.
    public let previousKeys: [UUID: Double]

    public let previousUpdatedAt: Date
    public let newUpdatedAt: Date

    public init(
        taskID: UUID,
        previousSortKey: Double,
        newSortKey: Double,
        rebalance: [UUID: Double] = [:],
        previousKeys: [UUID: Double] = [:],
        previousUpdatedAt: Date,
        newUpdatedAt: Date
    ) {
        self.taskID = taskID
        self.previousSortKey = previousSortKey
        self.newSortKey = newSortKey
        self.rebalance = rebalance
        self.previousKeys = previousKeys
        self.previousUpdatedAt = previousUpdatedAt
        self.newUpdatedAt = newUpdatedAt
    }

    public var undoName: String { "Move Task" }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        move(in: store, to: newSortKey, keys: rebalance, updatedAt: newUpdatedAt)
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        move(in: store, to: previousSortKey, keys: previousKeys, updatedAt: previousUpdatedAt)
    }

    /// Write `keys` to the section, then put the moved row at `key`.
    ///
    /// The moved row is written last so its own key wins even when the rebalance map
    /// also covers it. Peers renumbered by a rebalance keep their `updatedAt`: their
    /// position changed, nothing the user typed did, and the revert restores the keys
    /// exactly from ``previousKeys``.
    @MainActor
    private func move(
        in store: TaskStore,
        to key: Double,
        keys: [UUID: Double],
        updatedAt: Date
    ) -> [TaskChange] {
        var changes: [TaskChange] = []
        for id in keys.keys.sorted(by: { $0.uuidString < $1.uuidString }) where id != taskID {
            guard let renumbered = keys[id] else { continue }
            changes += store.changes(mutating: id, sync: .user([.sortKey])) { $0.sortKey = renumbered }
        }
        changes += store.changes(mutating: taskID, sync: .user([.sortKey])) { task in
            task.sortKey = key
            task.updatedAt = updatedAt
        }
        return changes
    }
}
