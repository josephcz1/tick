import Foundation

/// Remove one task. The full snapshot is kept so one Cmd-Z restores the row exactly,
/// including its `sortKey` and its stamps. A task that is already gone changes nothing.
public struct DeleteTask: Command {
    public let task: Task

    public init(task: Task) {
        self.task = task
    }

    public var undoName: String { "Delete Task" }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        guard store.remove(id: task.id) != nil else { return [] }
        return [.delete(id: task.id)]
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.upsert(task)
        return [.upsert(task, .reinsert)]
    }
}
