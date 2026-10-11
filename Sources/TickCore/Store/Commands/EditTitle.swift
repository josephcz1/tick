import Foundation

/// Change one task's title, or its notes, or both.
///
/// An inline edit whose re-parse also moves the date is a ``CompositeCommand`` of this
/// plus ``Reschedule``.
public struct EditTitle: Command {
    public let taskID: UUID
    public let previousTitle: String
    public let newTitle: String

    /// `nil` on both sides means the edit did not touch notes.
    public let previousNotes: String?
    public let newNotes: String?

    /// `true` when this edit changed notes rather than only the title, which selects
    /// the undo name.
    public let touchesNotes: Bool

    public let previousUpdatedAt: Date
    public let newUpdatedAt: Date

    public init(
        taskID: UUID,
        previousTitle: String,
        newTitle: String,
        previousNotes: String? = nil,
        newNotes: String? = nil,
        touchesNotes: Bool = false,
        previousUpdatedAt: Date,
        newUpdatedAt: Date
    ) {
        self.taskID = taskID
        self.previousTitle = previousTitle
        self.newTitle = newTitle
        self.previousNotes = previousNotes
        self.newNotes = newNotes
        self.touchesNotes = touchesNotes
        self.previousUpdatedAt = previousUpdatedAt
        self.newUpdatedAt = newUpdatedAt
    }

    public var undoName: String { touchesNotes ? "Edit Notes" : "Edit Title" }

    /// The title when it changes and the notes when this edit is about them.
    ///
    /// A notes edit carries the title along unchanged, and sending it would overwrite a
    /// rename made on the other Mac meanwhile, so an unchanged title is not sent.
    var touched: SyncProvenance {
        var fields: Set<SyncField> = []
        if previousTitle != newTitle { fields.insert(.title) }
        if touchesNotes { fields.insert(.notes) }
        return .user(fields)
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.changes(mutating: taskID, sync: touched) { task in
            task.title = newTitle
            if touchesNotes { task.notes = newNotes }
            task.updatedAt = newUpdatedAt
        }
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.changes(mutating: taskID, sync: touched) { task in
            task.title = previousTitle
            if touchesNotes { task.notes = previousNotes }
            task.updatedAt = previousUpdatedAt
        }
    }
}
