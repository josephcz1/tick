import Foundation

/// The study session intents: each builds an ``EditSession``, applies it, registers its
/// undo and enqueues its writes, as the task and page intents do.
///
/// At most one session runs on this Mac at a time: the one its timer started, which is
/// this Mac's alone to end. A session the other Mac is timing runs beside it, since each
/// Mac times its own work, and both count.
extension TaskStore {
    /// The session this Mac's timer is running, or `nil`. It survives a quit, a crash and
    /// a relaunch, running from the same start, since it is a row like any other.
    ///
    /// Read from ``runningHereIDs``, not by walking every session, since the menu bar
    /// reads it once a second. Should more than one run here, the newest is the one.
    public var runningSession: StudySession? {
        runningHereIDs.lazy.compactMap { self.sessions[$0] }.max { $0.startedAt < $1.startedAt }
    }

    /// Start a session now, in `page`'s class (a page's tag, or `nil` for none) as
    /// `kind`, and return it. A session this Mac is already running ends first, in the
    /// same undo step, as ``endRunningSession(undoName:)`` would end it.
    ///
    /// Returns `nil`, starting nothing, when `page` is not a tag, and while the saved
    /// sessions are still loading: the one this Mac is running may not be in memory yet,
    /// and would run on beside the new one.
    @discardableResult
    public func startSession(page: String?, kind: StudySession.Kind, undoName: String = "Start Timer") -> StudySession? {
        guard !isHydrating else { return nil }
        if let page, !Tags.isName(page) { return nil }
        let session = StudySession(
            pageTag: page, kind: kind, startedAt: now, createdAt: now, updatedAt: now, timedHere: true)
        let start = EditSession(id: session.id, previous: nil, new: session, fields: Set(SessionField.allCases), undoName: undoName)
        if let running = runningSession {
            perform(CompositeCommand(undoName: undoName, [ending(running, undoName: undoName), start]))
        } else {
            perform(start)
        }
        return session
    }

    /// End the session this Mac is running, now. One shorter than
    /// ``StudySession/shortest`` is discarded instead, so a mis-click leaves no trace.
    /// Undo brings it back running, from the same start.
    public func endRunningSession(undoName: String = "Stop Timer") {
        guard let running = runningSession else { return }
        perform(ending(running, undoName: undoName))
    }

    /// Change a session's class, kind, start or end, as one undo step that sends only the
    /// fields that changed. Returns `false`, changing nothing, for a session not here,
    /// a class that is not a tag, an end before the start, or a session the edit would
    /// start or end: the timer does those.
    @discardableResult
    public func editSession(_ edited: StudySession, undoName: String = "Edit Session") -> Bool {
        guard let current = sessions[edited.id],
              edited.pageTag.map(Tags.isName) ?? true,
              edited.isRunning == current.isRunning,
              edited.endedAt.map({ $0 >= edited.startedAt }) ?? true
        else { return false }
        let fields = Set(SessionField.allCases.filter { $0.value(of: edited) != $0.value(of: current) })
        guard !fields.isEmpty else { return true }
        var new = current
        for field in fields {
            field.assign(field.value(of: edited), to: &new)
        }
        new.updatedAt = now
        perform(EditSession(id: current.id, previous: current, new: new, fields: fields, undoName: undoName))
        return true
    }

    /// Delete a session, running or not, as one undo step.
    public func deleteSession(_ id: UUID, undoName: String = "Delete Session") {
        guard let session = sessions[id] else { return }
        perform(EditSession(id: id, previous: session, new: nil, fields: [], undoName: undoName))
    }

    /// The command that ends `session` now, or discards it when it ran for less than
    /// ``StudySession/shortest``.
    private func ending(_ session: StudySession, undoName: String) -> EditSession {
        guard now.timeIntervalSince(session.startedAt) >= StudySession.shortest else {
            return EditSession(id: session.id, previous: session, new: nil, fields: [], undoName: undoName)
        }
        var ended = session
        ended.endedAt = now
        ended.updatedAt = now
        return EditSession(id: session.id, previous: session, new: ended, fields: [.endedAt], undoName: undoName)
    }
}
