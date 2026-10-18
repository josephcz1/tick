import Foundation

/// Replace one task's fields with another version of it: what Turn into Page does to a
/// task and its steps, whose titles gain a tag and whose steps lose their parent.
///
/// Sync sends exactly the fields that differ, so a field this edit did not touch never
/// overwrites a change the other Mac made to it.
public struct EditTask: Command {
    public let before: Task
    public let after: Task
    public let undoName: String

    public init(before: Task, after: Task, undoName: String) {
        self.before = before
        self.after = after
        self.undoName = undoName
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        set(after, updatedAt: after.updatedAt, in: store)
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        set(before, updatedAt: before.updatedAt, in: store)
    }

    /// Only the fields this edit changes, here as on the other Mac: a field it left alone
    /// keeps whatever the other Mac has made of it since, undo included.
    @MainActor
    private func set(_ version: Task, updatedAt: Date, in store: TaskStore) -> [TaskChange] {
        let fields = SyncField.allCases.filter { $0.value(of: before) != $0.value(of: after) }
        return store.changes(mutating: version.id, sync: .user(Set(fields))) { task in
            for field in fields { field.assign(field.value(of: version), to: &task) }
            task.updatedAt = updatedAt
        }
    }
}
