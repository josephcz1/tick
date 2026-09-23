import Foundation

/// Insert one task. Reverting removes it again.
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
        fatalError("unimplemented")
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        fatalError("unimplemented")
    }
}
