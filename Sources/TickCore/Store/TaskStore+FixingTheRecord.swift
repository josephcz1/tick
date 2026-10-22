import Foundation

/// Why an edit to a study session, or time added after the fact, was refused: nothing was
/// changed or recorded.
public enum SessionRefusal: Error, Hashable, Sendable {
    /// The session is no longer here: it was deleted, on this Mac or the other.
    case gone

    /// The saved sessions are still loading, so the session this Mac is running may not be
    /// in memory yet to check against.
    case loading

    /// The class is not a tag.
    case notAClass

    /// The end would come before the start.
    case endsBeforeStart

    /// The session would be shorter than ``StudySession/shortest``, which the timer
    /// discards when a session ends, so neither an edit nor Add Time keeps one.
    case tooShort

    /// A running session's start would be later than now.
    case startsAfterNow

    /// The end would be later than now: only time that has passed is recorded.
    case endsAfterNow

    /// The edit would end the session this Mac's timer is running, which only the timer
    /// ends, with Pause or Stop.
    case endsTheRunningSession

    /// The edit would take an ended session's end away and set it running again, which only
    /// the timer starts.
    case reopens

    /// The session would overlap this session, or overlap it more than it already did:
    /// the session this Mac's timer is running, or, for an edit of that one, any other.
    case overlaps(StudySession)
}

/// Fixing the record: a session's class, kind, start and end changed, a session deleted,
/// and time added after the fact, each one undo step sent to the other Mac.
///
/// The rules, which hold however the change is asked for:
/// - an end never comes before its start, and a session with an end is never shorter than
///   ``StudySession/shortest``, as the timer discards one;
/// - only time that has passed is recorded: an end is never later than now, nor a running
///   session's start;
/// - a session never comes to overlap the one this Mac's timer is running, or overlap it
///   more than it already did, so time is not counted twice on this Mac; sessions that
///   already overlap, as when both Macs timed at once, which the plan allows, keep doing so;
/// - only the timer ends the session this Mac is running, or starts one, so an edit never
///   gives that session an end nor takes an end away. A session running with no end that
///   this Mac is not timing can be given one: it is either the other Mac's, left running
///   there, or one no Mac is timing (``isTimedByNoMac(_:)``), and an end is how either is
///   put right.
///
/// The time rules apply only when the start or the end changes, so a session's class or
/// kind can always be changed, whatever its times.
extension TaskStore {
    /// Why `edited`, a change to a session here, would be refused, or `nil` when
    /// ``editSession(_:undoName:)`` would make it. Changes nothing.
    public func refusal(forEditing edited: StudySession) -> SessionRefusal? {
        guard !isHydrating else { return .loading }
        guard let current = sessions[edited.id] else { return .gone }
        return refusal(edited, replacing: current)
    }

    /// Why `session`, time to add after the fact, would be refused, or `nil` when
    /// ``addSession(page:kind:start:end:)`` would record it. Changes nothing.
    public func refusal(forAdding session: StudySession) -> SessionRefusal? {
        guard !isHydrating else { return .loading }
        // Only time that has passed is added, so a session added has an end.
        guard session.endedAt != nil else { return .endsAfterNow }
        return refusal(session, replacing: nil)
    }

    /// Change a session's class, kind, start or end, as one undo step that sends only the
    /// fields that changed, a start or an end sending both (``SessionField/interval``), and
    /// return `nil`; or return why not, changing nothing.
    ///
    /// `edited.updatedAt`, `createdAt` and `timedHere` are ignored: the store keeps its own.
    @discardableResult
    public func editSession(_ edited: StudySession, undoName: String = "Edit Session") -> SessionRefusal? {
        var edited = edited
        let before = sessions[edited.id]?.startedAt
        followClockSetting()
        // A start the user left alone, which the clock follow has just moved, is not a change.
        if edited.startedAt == before, let moved = sessions[edited.id]?.startedAt { edited.startedAt = moved }
        if let refusal = refusal(forEditing: edited) { return refusal }
        guard let current = sessions[edited.id] else { return .gone }
        let fields = Set(SessionField.allCases.filter { $0 != .createdAt && $0.value(of: edited) != $0.value(of: current) })
        guard !fields.isEmpty else { return nil }
        var new = current
        for field in fields {
            field.assign(field.value(of: edited), to: &new)
        }
        new.updatedAt = now
        perform(EditSession(id: current.id, previous: current, new: new, fields: fields, undoName: undoName),
                undoTarget: undoTarget(touching: current))
        return nil
    }

    /// Where a change to `session` is filed on the undo stacks: with the study timer's own
    /// steps while it is running, this Mac's timer's or any other, so a timer reaching zero
    /// takes it off the stacks with them (``timerUndo``) and no undo can reopen time after
    /// a zero; with the store, keeping its undo, for a session already ended.
    ///
    /// A guard that refused every revert giving an ended session no end was weighed and
    /// rejected: undoing a Stop must do exactly that, so the guard would need to tell the
    /// timer's reverts from every other, where filing them together needs no exception.
    private func undoTarget(touching session: StudySession) -> TimerUndo? {
        session.isRunning ? timerUndo : nil
    }

    /// Record time studied without the timer, `Add Time…`: a session in `page`'s class (a
    /// page's tag, or `nil` for none) as `kind`, from `start` to `end`, as one undo step,
    /// `Add Time`, sent to the other Mac whole. Returns the session, or why it was refused.
    ///
    /// No Mac's timer timed it, so it is never this Mac's running session.
    @discardableResult
    public func addSession(page: String?, kind: StudySession.Kind, start: Date, end: Date) -> Result<StudySession, SessionRefusal> {
        followClockSetting()
        let session = StudySession(pageTag: page, kind: kind, startedAt: start, endedAt: end,
                                   createdAt: now, updatedAt: now, timedHere: false)
        if let refusal = refusal(forAdding: session) { return .failure(refusal) }
        perform(EditSession(id: session.id, previous: nil, new: session, fields: Set(SessionField.allCases), undoName: "Add Time"))
        return .success(session)
    }

    /// Delete a session, running or not, as one undo step. Deleting the session this Mac's
    /// timer is running leaves the timer idle, as Stop would, and its undo brings the
    /// session back running from the same start.
    public func deleteSession(_ id: UUID, undoName: String = "Delete Session") {
        guard let session = sessions[id] else { return }
        perform(EditSession(id: id, previous: session, new: nil, fields: [], undoName: undoName),
                undoTarget: undoTarget(touching: session))
    }

    /// `true` while `session` is the one this Mac's timer is running, which only the timer
    /// ends.
    public func isRunningHere(_ session: StudySession) -> Bool {
        runningHereIDs.contains(session.id)
    }

    /// `true` for a session running with no Mac timing it: no end, not this Mac's timer's,
    /// and made by this Mac's timer, so not the other Mac's either.
    ///
    /// It happens when the other Mac deletes the session this Mac is timing, this Mac's timer
    /// goes idle, and the other Mac then undoes the delete: the session comes back running,
    /// and no timer will ever end it. Without sync every session was made here, so any
    /// running session this Mac is not timing is such a one.
    /// Who made a session is the Mac that stamped its `createdAt`, which no edit changes.
    ///
    /// The other Mac cannot see this: to it the session is one this Mac made, so it shows as
    /// running there. Either Mac can end it by giving it an end (``editSession(_:undoName:)``).
    public func isTimedByNoMac(_ session: StudySession) -> Bool {
        guard session.isRunning, !runningHereIDs.contains(session.id) else { return false }
        guard let replica = syncReplica else { return true }
        guard let maker = replica.state[session: session.id]?.fields[.createdAt]?.stamp.device else { return false }
        return maker == replica.device
    }

    // MARK: - The rules

    /// Why `edited` would be refused in place of `current`, or as a new session when
    /// `current` is `nil`.
    private func refusal(_ edited: StudySession, replacing current: StudySession?) -> SessionRefusal? {
        if let tag = edited.pageTag, !Tags.isName(tag) { return .notAClass }
        if let current {
            if !current.isRunning, edited.isRunning { return .reopens }
            if runningHereIDs.contains(current.id), !edited.isRunning { return .endsTheRunningSession }
        }
        let startChanged = current?.startedAt != edited.startedAt
        let endChanged = current?.endedAt != edited.endedAt
        guard startChanged || endChanged else { return nil }
        if let end = edited.endedAt {
            if end < edited.startedAt { return .endsBeforeStart }
            if endChanged, end > now { return .endsAfterNow }
            if end.timeIntervalSince(edited.startedAt) < StudySession.shortest { return .tooShort }
        } else if startChanged, edited.startedAt > now {
            return .startsAfterNow
        }
        return newOverlap(of: edited, replacing: current).map(SessionRefusal.overlaps)
    }

    /// The session `edited` would overlap more than `current` did: the one this Mac's timer
    /// is running, or, when `edited` is that one, the earliest other it would.
    private func newOverlap(of edited: StudySession, replacing current: StudySession?) -> StudySession? {
        guard let running = runningSession else { return nil }
        let others = running.id == edited.id
            ? sessions.values.filter { $0.id != edited.id }.sorted { ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString) }
            : [running]
        return others.first { other in
            overlap(edited, other) > (current.map { overlap($0, other) } ?? 0)
        }
    }

    /// How long two sessions run at once, a running one counting up to now. Sessions that
    /// meet, one ending as the other begins, do not overlap.
    private func overlap(_ first: StudySession, _ second: StudySession) -> TimeInterval {
        let start = max(first.startedAt, second.startedAt)
        let end = min(first.endedAt ?? max(now, first.startedAt), second.endedAt ?? max(now, second.startedAt))
        return max(0, end.timeIntervalSince(start))
    }
}
