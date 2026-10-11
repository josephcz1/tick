import Foundation

/// Insert one task. Reverting removes it again, and changes nothing when sync already
/// holds a newer delete for it, so a delete made on the other Mac stays the newest; see
/// `TaskStore.changes(deleting:)`.
public struct AddTask: Command {
    /// The task exactly as it should be inserted, `sortKey` and stamps already set.
    public let task: Task

    public init(task: Task) {
        self.task = task
    }

    public var undoName: String { "Add Task" }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.upsert(task)
        return [.upsert(task, .created)]
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.changes(deleting: task.id)
    }

    /// Redoing an add brings back the task the undo deleted: a reinsert, not a new task,
    /// so a delete made on the other Mac meanwhile still wins.
    @MainActor
    @discardableResult
    public func reapply(to store: TaskStore) -> [TaskChange] {
        store.upsert(task)
        return [.upsert(task, .reinsert)]
    }
}
