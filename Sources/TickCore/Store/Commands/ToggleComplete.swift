import Foundation

/// Set or clear one task's `completedAt`.
///
/// The row dims, strikes through and sorts below the open rows of its section until the
/// next day boundary sweeps it into ``Section/done``. Its `sortKey` is left alone, so
/// reopening it restores its old place.
public struct ToggleComplete: Command {
    public let taskID: UUID

    /// `completedAt` before the toggle.
    public let previousCompletedAt: Date?

    /// `completedAt` after the toggle: `now` when completing, `nil` when reopening.
    public let newCompletedAt: Date?

    /// `updatedAt` before the toggle, so revert restores the original stamp.
    public let previousUpdatedAt: Date

    /// `updatedAt` after the toggle.
    public let newUpdatedAt: Date

    public init(
        taskID: UUID,
        previousCompletedAt: Date?,
        newCompletedAt: Date?,
        previousUpdatedAt: Date,
        newUpdatedAt: Date
    ) {
        self.taskID = taskID
        self.previousCompletedAt = previousCompletedAt
        self.newCompletedAt = newCompletedAt
        self.previousUpdatedAt = previousUpdatedAt
        self.newUpdatedAt = newUpdatedAt
    }

    public var undoName: String { newCompletedAt == nil ? "Reopen Task" : "Complete Task" }

    /// Ticking a task off sends its completion and nothing else, so a rename made on the
    /// other Mac at the same moment survives.
    static let touched = SyncProvenance.user([.completedAt])

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.changes(mutating: taskID, sync: Self.touched) { task in
            task.completedAt = newCompletedAt
            task.updatedAt = newUpdatedAt
        }
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.changes(mutating: taskID, sync: Self.touched) { task in
            task.completedAt = previousCompletedAt
            task.updatedAt = previousUpdatedAt
        }
    }
}
