import Foundation

/// Remove one task. The full snapshot is kept so one Cmd-Z restores the row exactly,
/// including its `sortKey` and its stamps. A task sync already holds as deleted by a
/// newer delete changes nothing; see `TaskStore.changes(deleting:)`.
public struct DeleteTask: Command {
    public let task: Task

    public init(task: Task) {
        self.task = task
    }

    public var undoName: String { "Delete Task" }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.changes(deleting: task.id)
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.upsert(task)
        return [.upsert(task, .reinsert)]
    }
}
