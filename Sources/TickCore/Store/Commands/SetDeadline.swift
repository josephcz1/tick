import Foundation

/// Set or clear a task's deadline: the date popover's Due mode, the row menu's Set
/// Deadline and Clear Deadline, and a title edited to say `by friday`.
///
/// A deadline is separate from the day to do the task: nothing here touches `dueAt`,
/// `plannedFor` or the carry counter, and the day boundary never moves a deadline. Sync
/// sends only the two deadline fields.
public struct SetDeadline: Command {
    public let taskID: UUID
    public let before: ResolvedDate?
    public let after: ResolvedDate?
    public let previousUpdatedAt: Date
    public let newUpdatedAt: Date
    public let undoName: String

    public init(
        taskID: UUID,
        before: ResolvedDate?,
        after: ResolvedDate?,
        previousUpdatedAt: Date,
        newUpdatedAt: Date,
        undoName: String? = nil
    ) {
        self.taskID = taskID
        self.before = before
        self.after = after
        self.previousUpdatedAt = previousUpdatedAt
        self.newUpdatedAt = newUpdatedAt
        self.undoName = undoName ?? (after == nil ? "Clear Deadline" : "Set Deadline")
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        set(after, updatedAt: newUpdatedAt, in: store)
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        set(before, updatedAt: previousUpdatedAt, in: store)
    }

    @MainActor
    private func set(_ deadline: ResolvedDate?, updatedAt: Date, in store: TaskStore) -> [TaskChange] {
        store.changes(mutating: taskID, sync: .user([.deadlineAt, .deadlineHasTime])) { task in
            task.deadlineAt = deadline?.date
            task.deadlineHasTime = deadline?.hasTime ?? false
            task.updatedAt = updatedAt
        }
    }
}
