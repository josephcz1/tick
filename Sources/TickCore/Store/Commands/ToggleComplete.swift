import Foundation

/// Set or clear one task's `completedAt`.
///
/// The row dims, strikes through and sorts below the open rows of its section until the
/// next day boundary sweeps it into ``Section/done``. Its `sortKey` is left alone, so
/// reopening it restores its old place.
///
/// A task that comes back open, by a reopen or by undoing a completion, takes the carry
/// rule at once: due before today, it moves to today, all-day, as the other Mac shows it.
/// That move is this Mac's own and is never sent; undoing it puts the old date back.
public struct ToggleComplete: Command {
    public let taskID: UUID

    /// `completedAt` before the toggle.
    public let previousCompletedAt: Date?

    /// `completedAt` after the toggle: `now` when completing, `nil` when reopening.
    public let newCompletedAt: Date?

    /// `dueAt` before the toggle, so a carry the toggle makes can be undone exactly.
    public let previousDueAt: Date?

    /// `dueHasTime` before the toggle, for the same reason.
    public let previousDueHasTime: Bool

    /// The stamp sync held for the task's `dueAt` when the toggle was made, or `nil` with
    /// sync off, so undo and redo can tell whether the other Mac has rescheduled it since.
    public let syncedDueAtStamp: SyncStamp?

    /// `updatedAt` before the toggle, so revert restores the original stamp.
    public let previousUpdatedAt: Date

    /// `updatedAt` after the toggle.
    public let newUpdatedAt: Date

    public init(
        taskID: UUID,
        previousCompletedAt: Date?,
        newCompletedAt: Date?,
        previousDueAt: Date?,
        previousDueHasTime: Bool,
        syncedDueAtStamp: SyncStamp? = nil,
        previousUpdatedAt: Date,
        newUpdatedAt: Date
    ) {
        self.taskID = taskID
        self.previousCompletedAt = previousCompletedAt
        self.newCompletedAt = newCompletedAt
        self.previousDueAt = previousDueAt
        self.previousDueHasTime = previousDueHasTime
        self.syncedDueAtStamp = syncedDueAtStamp
        self.previousUpdatedAt = previousUpdatedAt
        self.newUpdatedAt = newUpdatedAt
    }

    public var undoName: String { newCompletedAt == nil ? "Reopen Task" : "Complete Task" }

    /// Ticking a task off sends its completion and nothing else, so a rename made on the
    /// other Mac at the same moment survives. The carry a reopen makes is local.
    static let touched = SyncProvenance.user([.completedAt])

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.changes(mutating: taskID, sync: Self.touched) { task in
            task.completedAt = newCompletedAt
            task.updatedAt = newUpdatedAt
            store.showDue(of: &task, dueAt: previousDueAt, dueHasTime: previousDueHasTime, captured: syncedDueAtStamp)
        }
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.changes(mutating: taskID, sync: Self.touched) { task in
            task.completedAt = previousCompletedAt
            task.updatedAt = previousUpdatedAt
            store.showDue(of: &task, dueAt: previousDueAt, dueHasTime: previousDueHasTime, captured: syncedDueAtStamp)
        }
    }
}
