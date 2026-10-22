import Foundation

/// The study timer and the session intents: each builds its commands, applies them,
/// registers their undo and enqueues their writes, as the task and page intents do.
///
/// The timer is the only way a session starts or ends: Start, Pause, Resume and Stop,
/// each one undo step named after it.
/// At most one session runs on this Mac at a time: the one its timer started, which is
/// this Mac's alone to end. A session the other Mac is timing runs beside it, since each
/// Mac times its own work, and both count.
/// The timer never pauses or stops by itself, on sleep, idle or after any time at all.
extension TaskStore {
    /// The session this Mac's timer is running, or `nil`. It survives a quit, a crash and
    /// a relaunch, running from the same start, since it is a row like any other.
    ///
    /// Read from ``runningHereIDs``, not by walking every session, since the menu bar
    /// reads it once a second. Should more than one run here, the newest is the one.
    public var runningSession: StudySession? {
        runningHereIDs.lazy.compactMap { self.sessions[$0] }.max { $0.startedAt < $1.startedAt }
    }

    /// What this Mac's timer is doing: running its session, else on its break, else idle.
    ///
    /// A running session wins over a break, so the two can never both show: should a crash
    /// have kept a break beside a running session, the break is simply never seen, and the
    /// next Pause, Start or Stop replaces or clears it.
    public var studyTimer: StudyTimer {
        if let runningSession { return .running(runningSession) }
        if let studyBreak { return .onBreak(studyBreak) }
        return .idle
    }

    // MARK: - The timer

    /// Start a session now, in `page`'s class (a page's tag, or `nil` for none) as `kind`,
    /// and return it. A session this Mac is running ends first, as Stop would end it, and
    /// a break is over, all in one undo step, `Start Timer`.
    ///
    /// Returns `nil`, starting nothing, when `page` is not a tag, and while the saved
    /// sessions are still loading: the one this Mac is running may not be in memory yet,
    /// and would run on beside the new one.
    @discardableResult
    public func startTimer(page: String?, kind: StudySession.Kind) -> StudySession? {
        guard !isHydrating else { return nil }
        if let page, !Tags.isName(page) { return nil }
        followClockSetting()
        return start(page: page, kind: kind, undoName: "Start Timer")
    }

    /// End the running session and go on a break that keeps its class and kind for Resume,
    /// as one undo step, `Pause Timer`. A session shorter than ``StudySession/shortest``
    /// is discarded, as Stop discards it, and the break still begins.
    ///
    /// Does nothing unless this Mac's timer is running, and while the saved sessions are
    /// still loading.
    public func pauseTimer() {
        guard !isHydrating else { return }
        followClockSetting()
        guard let running = runningSession else { return }
        let onBreak = StudyBreak(pageTag: running.pageTag, kind: running.kind, since: now)
        perform(CompositeCommand(undoName: "Pause Timer", [
            ending(running, undoName: "Pause Timer"),
            SetStudyBreak(previous: studyBreak, new: onBreak, undoName: "Pause Timer"),
        ]))
    }

    /// End the break and start a new session now with its class and kind, as one undo
    /// step, `Resume Timer`, and return the session. The time on the break counts for
    /// nothing: it is between two sessions.
    ///
    /// Returns `nil`, doing nothing, unless the timer is on a break, and while the saved
    /// sessions are still loading.
    @discardableResult
    public func resumeTimer() -> StudySession? {
        guard !isHydrating else { return nil }
        followClockSetting()
        guard case .onBreak(let onBreak) = studyTimer else { return nil }
        return start(page: onBreak.pageTag, kind: onBreak.kind, undoName: "Resume Timer")
    }

    /// End the running session, or the break, and go idle, as one undo step, `Stop Timer`.
    /// A session shorter than ``StudySession/shortest`` is discarded instead, so a
    /// mis-click leaves no trace; undo brings it back running, from the same start.
    ///
    /// Does nothing while the timer is idle, and while the saved sessions are still loading:
    /// the session running since the last launch may not be in memory yet, and would run on
    /// with its break gone.
    public func stopTimer() {
        guard !isHydrating else { return }
        followClockSetting()
        var commands: [any Command] = []
        if let running = runningSession { commands.append(ending(running, undoName: "Stop Timer")) }
        if studyBreak != nil { commands.append(SetStudyBreak(previous: studyBreak, new: nil, undoName: "Stop Timer")) }
        guard !commands.isEmpty else { return }
        perform(CompositeCommand(undoName: "Stop Timer", commands))
    }

    /// Start a session now, ending the one running here and any break, as one undo step.
    private func start(page: String?, kind: StudySession.Kind, undoName: String) -> StudySession {
        let session = StudySession(
            pageTag: page, kind: kind, startedAt: now, createdAt: now, updatedAt: now, timedHere: true)
        var commands: [any Command] = []
        if let running = runningSession { commands.append(ending(running, undoName: undoName)) }
        commands.append(EditSession(id: session.id, previous: nil, new: session, fields: Set(SessionField.allCases), undoName: undoName))
        if studyBreak != nil { commands.append(SetStudyBreak(previous: studyBreak, new: nil, undoName: undoName)) }
        perform(CompositeCommand(undoName: undoName, commands))
        return session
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

    // MARK: - The clock being set

    /// Readings of the two clocks further apart than this mean the Mac's clock was set; any
    /// closer is the clock being kept in time, which moves both alike.
    static let clockSettingTolerance: TimeInterval = 2

    /// Keep this Mac's running session and its break true to the time that really passed
    /// when the Mac's clock has been set since the last look: each start moves by as much as
    /// the clock did, so the length shown, and kept when it ends, is the time that passed.
    ///
    /// Without this, a clock set back an hour would take an hour off the running session,
    /// and one set back past its start would have its end come before its start; set
    /// forward, it would add time nobody studied.
    /// The time that passed is read from ``TickClock/uptime``, which counts the time the Mac
    /// sleeps, so sleep is never mistaken for the clock being set: the timer never pauses
    /// on sleep.
    ///
    /// The move is not an undo step, since the user did not make it, and is sent to the
    /// other Mac like any change of a start. Sessions already ended stay where they were
    /// recorded, and the other Mac's are its own.
    /// Runs before every timer intent and whenever the day roll is asked for, which the
    /// app does when the Mac's clock, timezone or day changes and when it wakes.
    public func followClockSetting() {
        guard !isHydrating else { return }
        let reading = (wall: now, uptime: clock.uptime)
        let setting = reading.wall.timeIntervalSince(clockReading.wall) - (reading.uptime - clockReading.uptime)
        clockReading = reading
        guard abs(setting) >= Self.clockSettingTolerance else { return }
        TickLog.store.info("the clock was set by \(setting, privacy: .public) s; the study timer follows it")
        for running in runningHereIDs.compactMap({ sessions[$0] }) {
            move(running, startingAt: running.startedAt.addingTimeInterval(setting))
        }
        if var onBreak = studyBreak {
            onBreak.since = onBreak.since.addingTimeInterval(setting)
            setStudyBreak(onBreak)
        }
    }

    /// At launch, a session this Mac is running that starts after now had the clock set
    /// back past its start while Tick was not running to see it.
    /// How long it ran while Tick was away cannot be known, so it keeps the time it had run
    /// when Tick was last seen running, and counts on from now: its start moves to now less
    /// that time, never less than none.
    ///
    /// Tick was last seen at the later of ``lastSeenAt``, which a quit writes, and the
    /// timer's own sighting of this session (``timerSeen``), which the menu bar writes once
    /// a minute while it runs, so a crash keeps the time to within a minute.
    func settleClockSetBackWhileAway() {
        for running in runningHereIDs.compactMap({ sessions[$0] }) where running.startedAt > now {
            let sighting = timerSeen.flatMap { $0.sessionID == running.id ? $0.at : nil }
            let seen = [lastSeenAt, sighting].compactMap { $0 }.max() ?? running.startedAt
            let ranBefore = max(0, seen.timeIntervalSince(running.startedAt))
            TickLog.store.info("the clock was set back past the running session while Tick was away")
            move(running, startingAt: now.addingTimeInterval(-ranBefore))
        }
    }

    /// How often ``noteTimerSeen()`` writes, at most.
    static let timerSeenInterval: TimeInterval = 60

    /// Remember that this Mac's timer is running its session now, so a crash followed by
    /// the clock being set back past its start still keeps the time it had run (see
    /// ``settleClockSetBackWhileAway()``).
    ///
    /// Cheap to call every second, as the menu bar's clock does: it writes only for a
    /// session it has not seen yet, once ``timerSeenInterval`` has passed since the last
    /// sighting, or when the clock reads before that sighting, so the defaults are written
    /// at most once a minute. Does nothing while no session runs here.
    public func noteTimerSeen() {
        guard let running = runningSession else { return }
        if let seen = timerSeen, seen.sessionID == running.id,
           (0..<Self.timerSeenInterval).contains(now.timeIntervalSince(seen.at)) { return }
        timerSeen = TimerSeen(sessionID: running.id, at: now)
    }

    /// Move a session's start without an undo step, sending the new start to the other Mac.
    private func move(_ session: StudySession, startingAt start: Date) {
        var moved = session
        moved.startedAt = start
        moved.updatedAt = now
        enqueue(EditSession(id: session.id, previous: session, new: moved, fields: [.startedAt], undoName: "").apply(to: self))
    }

    // MARK: - Fixing the record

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

    /// Delete a session, running or not, as one undo step. Deleting the running session
    /// leaves the timer idle.
    public func deleteSession(_ id: UUID, undoName: String = "Delete Session") {
        guard let session = sessions[id] else { return }
        perform(EditSession(id: id, previous: session, new: nil, fields: [], undoName: undoName))
    }
}
