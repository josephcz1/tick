import Foundation

/// Start, change or delete one study session.
///
/// Carries the session before and after: `previous == nil` starts it, `new == nil`
/// deletes it, and both set changes the fields in ``fields``, which is also how a running
/// session ends. A start sends every field; a change sends only ``fields``, except that a
/// session's start and end always go together (``SessionField/interval``).
public struct EditSession: Command {
    public let id: UUID
    public let previous: StudySession?
    public let new: StudySession?

    /// The fields the user changed, which are all sync sends for a change, the start and the
    /// end counting as one.
    public let fields: Set<SessionField>

    public let undoName: String

    public init(id: UUID, previous: StudySession?, new: StudySession?, fields: Set<SessionField>, undoName: String) {
        self.id = id
        self.previous = previous
        self.new = new
        self.fields = fields
        self.undoName = undoName
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        move(store, from: previous, to: new, creating: .user(fields))
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        move(store, from: new, to: previous, creating: nil)
    }

    /// Redoing a start brings back the session its undo deleted.
    @MainActor
    @discardableResult
    public func reapply(to store: TaskStore) -> [TaskChange] {
        move(store, from: previous, to: new, creating: nil)
    }

    /// - Parameter creating: What a session coming into being sends: the fields of a new
    ///   session, or `nil` for a session coming back, a reinsert.
    @MainActor
    private func move(_ store: TaskStore, from before: StudySession?, to after: StudySession?, creating: SessionProvenance?) -> [TaskChange] {
        switch (before, after) {
        case (_, nil):
            return store.changes(deletingSession: id)
        case (nil, let session?):
            guard let creating else { return store.changes(reinsertingSession: session) }
            store.upsertSession(session)
            return [.upsertSession(session, creating)]
        case (_?, let session?):
            // A session the other Mac deleted meanwhile is not brought back by an edit.
            guard var current = store.sessions[id] else { return [] }
            for field in fields {
                field.assign(field.value(of: session), to: &current)
            }
            // The other Mac may have moved the other end since, as when it moved the start
            // of a session whose Stop is redone here: should the two no longer fit, the
            // interval this command saw goes back whole, so no undo or redo ever ends a
            // session before it starts.
            if !fields.isDisjoint(with: SessionField.interval), current.hasConflictingTimes, !session.hasConflictingTimes {
                for field in SessionField.interval {
                    field.assign(field.value(of: session), to: &current)
                }
            }
            // Undoing the Stop of a session the other Mac has since brought back running,
            // after this Mac's timer moved on, gives it back to the timer once that is free,
            // as a session brought back while the timer is free is taken back. Only the
            // undone end of a session this Mac's timer ran does: any other undo or redo,
            // such as of a change of class, leaves a session running with no Mac timing it
            // as it is, marked for an end.
            if fields.contains(.endedAt), session.endedAt == nil, session.timedHere, current.isRunning, !current.timedHere,
               store.runningHereIDs.subtracting([id]).isEmpty {
                current.timedHere = true
            }
            current.updatedAt = session.updatedAt
            store.upsertSession(current)
            return [.upsertSession(current, .user(fields))]
        }
    }
}
