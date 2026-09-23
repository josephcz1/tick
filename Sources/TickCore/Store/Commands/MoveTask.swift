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
        fatalError("unimplemented")
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        fatalError("unimplemented")
    }
}
