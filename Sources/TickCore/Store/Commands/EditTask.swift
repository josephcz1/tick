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

    /// The synced fields that differ between the two versions.
    var touched: SyncProvenance {
        .user(Set(SyncField.allCases.filter { $0.value(of: before) != $0.value(of: after) }))
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.changes(mutating: after.id, sync: touched) { $0 = after }
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.changes(mutating: before.id, sync: touched) { $0 = before }
    }
}
