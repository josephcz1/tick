import Foundation

/// The study timer and the session intents: each builds its commands, applies them,
/// registers their undo and enqueues their writes, as the task and page intents do.
///
/// The timer is the only way a session starts running, and the only way the session this
/// Mac is timing ends: Start and Stop, each one undo step named after it. Stop ends the
/// run, and the next Start begins a new session.
/// Fixing the record afterwards is `TaskStore+FixingTheRecord`.
/// At most one session runs on this Mac at a time: the one its timer started, which is
/// this Mac's alone to end. A session the other Mac is timing runs beside it, since each
/// Mac times its own work, and both count.
/// The timer never stops by itself, on sleep, idle or after any time at all, unless it
/// is a countdown reaching zero.
extension TaskStore {
    /// The session this Mac's timer is running, or `nil`. It survives a quit, a crash and
    /// a relaunch, running from the same start, since it is a row like any other.
    ///
    /// Read from ``runningHereIDs``, not by walking every session, since the menu bar
    /// reads it once a second. Should more than one run here, the newest is the one.
    public var runningSession: StudySession? {
        runningHereIDs.lazy.compactMap { self.sessions[$0] }.max { $0.startedAt < $1.startedAt }
    }

    /// What this Mac's timer is doing: running its session, else idle.
    public var studyTimer: StudyTimer {
        if let runningSession { return .running(runningSession) }
        return .idle
    }

    // MARK: - The timer

    /// Start a stopwatch now, in `page`'s class (a page's tag, or `nil` for none), and
    /// return its session: what the menu bar's Start and a page's play button do. As
    /// ``startStudy(_:)``, keeping the timer's remembered length.
    @discardableResult
    public func startTimer(page: String?) -> StudySession? {
        startStudy(StudySetup(pageTag: page, mode: .stopwatch, length: studySetup.length))
    }

    /// Start a run of `setup` now, a stopwatch or a countdown of its length, and return its
    /// session. A session this Mac is running ends first, as Stop would end it, in one undo
    /// step, `Start Timer`.
    ///
    /// The setup is remembered (``studySetup``), so the quick start card starts it again;
    /// a countdown's length lives in the run, never in the session, so nothing about it is
    /// synced.
    ///
    /// Returns `nil`, starting nothing, when its class is not a tag or its length is none or
    /// longer than ``StudyLength/longest``, and while the saved sessions are still loading:
    /// the one this Mac is running may not be in memory yet, and would run on beside the
    /// new one.
    @discardableResult
    public func startStudy(_ setup: StudySetup) -> StudySession? {
        guard !isHydrating else { return nil }
        if let page = setup.pageTag, !Tags.isName(page) { return nil }
        if setup.mode == .timer, !(setup.length > 0 && setup.length <= StudyLength.longest) { return nil }
        settleTheClock()
        let undoName = "Start Timer"
        let session = StudySession(pageTag: setup.pageTag, startedAt: now, createdAt: now, updatedAt: now, timedHere: true)
        var commands: [any Command] = []
        if let running = runningSession { commands.append(ending(running, at: now, undoName: undoName)) }
        commands.append(EditSession(id: session.id, previous: nil, new: session, fields: Set(SessionField.allCases), undoName: undoName))
        let run = StudyRun(countdown: setup.mode == .timer ? setup.length : nil, sessionID: session.id)
        commands.append(SetStudyRun(previous: studyRun, new: run, undoName: undoName))
        perform(CompositeCommand(undoName: undoName, commands), undoTarget: timerUndo)
        studySetup = setup
        return session
    }

    /// End the running session and go idle, as one undo step, `Stop Timer`. A session
    /// shorter than ``StudySession/shortest`` is discarded instead, so a mis-click leaves
    /// no trace; undo brings it back running, from the same start. The run is over.
    ///
    /// Does nothing while the timer is idle, and while the saved sessions are still loading:
    /// the session running since the last launch may not be in memory yet, and would run on.
    public func stopTimer() {
        guard !isHydrating else { return }
        settleTheClock()
        guard let running = runningSession else { return }
        var commands: [any Command] = [ending(running, at: now, undoName: "Stop Timer")]
        if studyRun != nil { commands.append(SetStudyRun(previous: studyRun, new: nil, undoName: "Stop Timer")) }
        perform(CompositeCommand(undoName: "Stop Timer", commands), undoTarget: timerUndo)
    }

    /// The command that ends `session` at `end`, or discards it when it ran for less than
    /// ``StudySession/shortest`` by then; with `keepingShort`, only when it ran for no time
    /// at all, as a timer's session at zero is kept whatever its length.
    private func ending(_ session: StudySession, at end: Date, undoName: String, keepingShort: Bool = false) -> EditSession {
        let shortest = keepingShort ? .ulpOfOne : StudySession.shortest
        guard end.timeIntervalSince(session.startedAt) >= shortest else {
            return EditSession(id: session.id, previous: session, new: nil, fields: [], undoName: undoName)
        }
        var ended = session
        ended.endedAt = end
        ended.updatedAt = now
        return EditSession(id: session.id, previous: session, new: ended, fields: [.endedAt], undoName: undoName)
    }

    /// Before every timer action: follow a clock that was set, then end a countdown whose
    /// zero has passed, so an action never acts on time after zero.
    private func settleTheClock() {
        followClockSetting()
        finishCountdownIfDue()
    }

    // MARK: - The run

    /// The run the study clock is on now, as the card and the menu bar count it: the
    /// stored run while it holds the session running here; once a timer is done, that run
    /// until the next start. A running session the run does not know, such as one from
    /// before runs were kept, counts as a stopwatch of its own. `nil` while idle with
    /// nothing done.
    public var currentStudyRun: StudyRun? {
        switch studyTimer {
        case .running(let session):
            if let run = studyRun, !run.isDone, run.sessionID == session.id { return run }
            return StudyRun(sessionID: session.id)
        case .idle:
            return studyRun.flatMap { $0.isDone ? $0 : nil }
        }
    }

    /// Let go of a timer's `Done`, as a change of the clock's setup after zero does, so the
    /// clock shows the setup it will start. No undo step, as reaching zero was none, and
    /// nothing while a run goes on or no timer is done.
    public func clearFinishedRun() {
        guard runningSession == nil, studyRun?.isDone == true else { return }
        setStudyRun(nil)
    }

    /// The time `run` has worked by now: its session's length, up to now while it runs.
    /// A session since deleted or discarded counts for nothing, and an edit to it counts as
    /// it now is.
    public func timeWorked(in run: StudyRun) -> TimeInterval {
        sessions[run.sessionID]?.length(now: now) ?? 0
    }

    /// What a countdown has left by now, never less than zero; `nil` for a stopwatch.
    public func timeLeft(in run: StudyRun) -> TimeInterval? {
        run.countdown.map { max(0, $0 - timeWorked(in: run)) }
    }

    /// The instant a countdown run reaches zero: its session's start plus its length.
    /// `nil` unless `run` is a countdown running here.
    public func countdownZero(of run: StudyRun) -> Date? {
        guard let countdown = run.countdown, !run.isDone, let running = runningSession,
              run.sessionID == running.id else { return nil }
        return running.startedAt.addingTimeInterval(countdown)
    }

    /// End a countdown whose zero has passed: its session ends at the very instant of zero,
    /// however late this is noticed, whether the Mac slept through it or Tick was not
    /// running, and the run is done. Then ``didFinishCountdown`` is told, once.
    ///
    /// No undo step, and every timer step is taken off the undo stacks (``timerUndo``), this
    /// run's and every run's before it: a finished timer is a record, so no `Cmd-Z` deletes
    /// time a run recorded, and no redo brings one back running past zero, to end and be
    /// told again. Task edits keep their undo.
    /// The session is kept however short, so the run records the whole length the
    /// notification names.
    ///
    /// Runs before every timer action, on every beat of the study clock and at launch.
    /// Returns what ended, or `nil` when nothing did.
    @discardableResult
    public func finishCountdownIfDue() -> StudyCountdownDone? {
        guard !isHydrating, let run = studyRun, let countdown = run.countdown, let running = runningSession,
              let zero = countdownZero(of: run), now >= zero else { return nil }
        var done = run
        done.isDone = true
        let finish = CompositeCommand(undoName: "Timer Done", [
            ending(running, at: zero, undoName: "Timer Done", keepingShort: true),
            SetStudyRun(previous: run, new: done, undoName: "Timer Done"),
        ])
        enqueue(finish.apply(to: self))
        forgetUndo(of: timerUndo)
        TickLog.store.info("the study timer reached zero")
        let finished = StudyCountdownDone(length: countdown, pageTag: running.pageTag, at: zero)
        didFinishCountdown?(finished)
        return finished
    }

    // MARK: - The clock being set

    /// Readings of the two clocks further apart than this mean the Mac's clock was set; any
    /// closer is the clock being kept in time, which moves both alike.
    static let clockSettingTolerance: TimeInterval = 2

    /// Keep this Mac's running session true to the time that really passed when the Mac's
    /// clock has been set since the last look: its start moves by as much as the clock did,
    /// so the length shown, and kept when it ends, is the time that passed.
    ///
    /// Without this, a clock set back an hour would take an hour off the running session,
    /// and one set back past its start would have its end come before its start; set
    /// forward, it would add time nobody studied.
    /// The time that passed is read from ``TickClock/uptime``, which counts the time the Mac
    /// sleeps, so sleep is never mistaken for the clock being set: the timer never stops
    /// on sleep.
    ///
    /// The move is not an undo step, since the user did not make it, and it is not sent on
    /// its own: it is saved here, and the session's next start and end this Mac sends, its
    /// Stop, an edit of its times or the end the timer gives it at zero, carries it
    /// (``SessionField/interval``). Sending it alone would send the session's interval as
    /// this Mac last saw it, running, under a new stamp, which would bring back running a
    /// session the other Mac had just given an end it has not heard yet. Until then the
    /// other Mac shows the start it last heard, and a start or end the other Mac sends
    /// meanwhile wins whole (``settleSessions(_:newIntervals:)``).
    /// Sessions already ended stay where they were recorded, and the other Mac's are its
    /// own.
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

    /// Move the start of a session this Mac's timer runs, without an undo step and without
    /// sending it: the session's next start and end sent from here carry it. A clock being
    /// set is no decision of the user's, so it never speaks over the other Mac's.
    private func move(_ session: StudySession, startingAt start: Date) {
        var moved = session
        moved.startedAt = start
        moved.updatedAt = now
        upsertSession(moved)
        enqueue([.upsertSession(moved, .local)])
    }
}
