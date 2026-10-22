import Foundation
import XCTest
@testable import TickCore

/// The quick start card's runs: a stopwatch that shows its run's total across breaks, and a
/// timer that counts down only the time worked and ends its session at the very instant it
/// reaches zero, however late that is noticed; the setup remembered on this Mac; and
/// nothing about either reaching the other Mac. Every clock is injected; nothing waits.
@MainActor
final class StudyRunTests: XCTestCase {
    /// The store holds its undo manager weakly; the test keeps it.
    private let undo: UndoManager = {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }()

    private func makeStore(
        clock: FixedClock = Fixtures.clock,
        database: TaskDatabase? = nil,
        session: RememberedSession? = nil
    ) async throws -> TaskStore {
        let database = try database ?? TaskDatabase.inMemory()
        let store = TaskStore(clock: clock, database: database, writeQueue: WriteQueue(database: database), session: session)
        store.undoManager = undo
        try await store.load()
        return store
    }

    /// Time passing, sleep included: the wall clock and the clock that is never set move
    /// together.
    private func advance(_ store: TaskStore, by interval: TimeInterval) {
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = clock.advanced(by: interval)
    }

    private func minutes(_ count: Double) -> TimeInterval { count * 60 }

    private func timer(_ length: Double, page: String? = "history", kind: StudySession.Kind = .homework) -> StudySetup {
        StudySetup(pageTag: page, kind: kind, mode: .timer, length: minutes(length))
    }

    // MARK: - The stopwatch

    /// The stopwatch shows its run's total: every stretch so far, the running one up to
    /// now, and on a break it holds still, as no time is worked.
    func testTheStopwatchShowsTheRunsTotalAndHoldsStillOnABreak() async throws {
        let store = try await makeStore()
        let first = try XCTUnwrap(store.startStudy(StudySetup(pageTag: "history", kind: .study)))
        XCTAssertEqual(store.currentStudyRun, StudyRun(sessionIDs: [first.id]))
        advance(store, by: minutes(20))
        XCTAssertEqual(store.timeWorked(in: try XCTUnwrap(store.currentStudyRun)), minutes(20))
        XCTAssertNil(store.timeLeft(in: try XCTUnwrap(store.currentStudyRun)), "a stopwatch has no end")

        store.pauseTimer()
        for _ in 0..<3 {
            advance(store, by: minutes(5))
            XCTAssertEqual(store.timeWorked(in: try XCTUnwrap(store.currentStudyRun)), minutes(20), "held on the break")
        }
        let second = try XCTUnwrap(store.resumeTimer())
        XCTAssertEqual(store.currentStudyRun?.sessionIDs, [first.id, second.id], "one run across the break")
        advance(store, by: minutes(7.5))
        XCTAssertEqual(store.timeWorked(in: try XCTUnwrap(store.currentStudyRun)), minutes(27.5), "the run's total")
        XCTAssertEqual(store.studyTime(in: .allTime), minutes(27.5), "as the sessions record it")

        store.stopTimer()
        XCTAssertNil(store.currentStudyRun, "Stop ends the run")
        XCTAssertNil(store.studyRun)
        store.undo()
        XCTAssertEqual(store.currentStudyRun?.sessionIDs, [first.id, second.id], "undo brings the run back")
    }

    /// The run's total is read from its sessions, so a stretch since deleted or discarded
    /// counts for nothing, and the run cannot disagree with the record.
    func testTheRunsTotalIsItsSessionsAsTheyAre() async throws {
        let store = try await makeStore()
        let first = try XCTUnwrap(store.startStudy(StudySetup(kind: .study)))
        advance(store, by: minutes(10))
        store.pauseTimer()
        store.resumeTimer()
        advance(store, by: minutes(5))
        store.deleteSession(first.id)
        XCTAssertEqual(store.timeWorked(in: try XCTUnwrap(store.currentStudyRun)), minutes(5))
    }

    // MARK: - The timer

    /// A timer counts down the time worked, and its session ends at its start plus its
    /// length, at the very instant of zero, though the beat that notices comes later; the
    /// run is done, and what was done is told once.
    func testATimersSessionEndsAtItsStartPlusItsLength() async throws {
        let store = try await makeStore()
        var told: [StudyCountdownDone] = []
        store.didFinishCountdown = { told.append($0) }
        let session = try XCTUnwrap(store.startStudy(timer(45)))
        let run = try XCTUnwrap(store.currentStudyRun)
        XCTAssertEqual(run.countdown, minutes(45))
        XCTAssertEqual(store.countdownZero(of: run), Fixtures.now + minutes(45))
        advance(store, by: minutes(44) + 59.5)
        XCTAssertNil(store.finishCountdownIfDue(), "not yet")
        XCTAssertEqual(store.timeLeft(in: run) ?? 0, 0.5, accuracy: 1e-9)

        advance(store, by: 1.7)
        let done = try XCTUnwrap(store.finishCountdownIfDue())
        XCTAssertEqual(store.sessions[session.id]?.endedAt, Fixtures.now + minutes(45), "ended at zero, not when noticed")
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(store.currentStudyRun?.isDone, true, "the card says Done")
        XCTAssertEqual(done, StudyCountdownDone(length: minutes(45), pageTag: "history", kind: .homework, at: Fixtures.now + minutes(45)))
        XCTAssertEqual(told, [done])
        XCTAssertNil(store.finishCountdownIfDue(), "once")
        XCTAssertEqual(told.count, 1)

        // The next start is a run of its own.
        let next = try XCTUnwrap(store.startStudy(timer(25)))
        XCTAssertEqual(store.currentStudyRun, StudyRun(countdown: minutes(25), sessionIDs: [next.id]))
    }

    /// A break uses none of a timer's length: the countdown holds still on it, and the run
    /// ends once the stretches add up to the length, at the start of the last plus what was
    /// left when it began.
    func testABreakUsesNoneOfATimersLength() async throws {
        let store = try await makeStore()
        store.startStudy(timer(45))
        advance(store, by: minutes(20))
        store.pauseTimer()
        let left = try XCTUnwrap(store.timeLeft(in: try XCTUnwrap(store.currentStudyRun)))
        XCTAssertEqual(left, minutes(25))
        advance(store, by: minutes(90))
        XCTAssertEqual(store.timeLeft(in: try XCTUnwrap(store.currentStudyRun)), minutes(25), "the break used none of it")
        XCTAssertNil(store.finishCountdownIfDue())

        let resumed = try XCTUnwrap(store.resumeTimer())
        XCTAssertEqual(store.countdownZero(of: try XCTUnwrap(store.currentStudyRun)), resumed.startedAt + minutes(25))
        advance(store, by: minutes(26))
        store.finishCountdownIfDue()
        XCTAssertEqual(store.sessions[resumed.id]?.endedAt, resumed.startedAt + minutes(25))
        XCTAssertEqual(store.studyTime(in: .allTime), minutes(45), "exactly the timer's length was worked")
    }

    /// The Mac slept through zero: on waking, the first beat or timer action ends the
    /// session at zero, and an action meant for the running session, here Pause, finds it
    /// already done rather than recording the night.
    func testZeroPassedWhileTheMacSlept() async throws {
        let store = try await makeStore()
        let session = try XCTUnwrap(store.startStudy(timer(60, kind: .study)))
        advance(store, by: minutes(10))
        // Asleep for eight hours; the clock that counts sleep moves with the wall clock.
        advance(store, by: 8 * 3_600)
        store.pauseTimer()
        XCTAssertEqual(store.sessions[session.id]?.endedAt, session.startedAt + minutes(60))
        XCTAssertEqual(store.studyTimer, .idle, "no break: the run was over before the Pause")
        XCTAssertEqual(store.currentStudyRun?.isDone, true)
        XCTAssertEqual(store.studyTime(in: .allTime), minutes(60))
    }

    /// Tick was not running when zero passed: the launch ends the session at zero, and says
    /// so, from the run this Mac remembered.
    func testZeroPassedWhileTickWasNotRunning() async throws {
        let remembered = RememberedSession()
        let database = try TaskDatabase.inMemory()
        var store = try await makeStore(database: database, session: remembered)
        let session = try XCTUnwrap(store.startStudy(timer(25, page: nil, kind: .study)))
        advance(store, by: minutes(5))
        store.markSeen()
        try await store.flush()
        XCTAssertEqual(remembered.studyRun, StudyRun(countdown: minutes(25), sessionIDs: [session.id]), "written through")

        // Tick quits, and opens again three hours later.
        store = TaskStore(clock: Fixtures.clock.advanced(by: 3 * 3_600), database: database,
                          writeQueue: WriteQueue(database: database), session: remembered)
        store.undoManager = undo
        var told: [StudyCountdownDone] = []
        store.didFinishCountdown = { told.append($0) }
        try await store.load()
        XCTAssertEqual(store.sessions[session.id]?.endedAt, Fixtures.now + minutes(25))
        XCTAssertEqual(told.map(\.at), [Fixtures.now + minutes(25)])
        XCTAssertEqual(store.currentStudyRun?.isDone, true)
        XCTAssertEqual(remembered.studyRun?.isDone, true)
        try await store.flush()
        XCTAssertEqual(try database.loadSessions().first?.endedAt, Fixtures.now + minutes(25), "saved")
    }

    /// A clock set while a timer runs moves its start, so the zero stays the time worked
    /// away, and the session still lasts exactly its length.
    func testAClockSetWhileATimerRunsKeepsItsLength() async throws {
        let store = try await makeStore()
        let session = try XCTUnwrap(store.startStudy(timer(45)))
        advance(store, by: minutes(15))
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = clock.settingTime(by: -2 * 3_600)
        store.followClockSetting()
        advance(store, by: minutes(31))
        store.finishCountdownIfDue()
        let ended = try XCTUnwrap(store.sessions[session.id])
        XCTAssertEqual(ended.length(now: store.now), minutes(45))
    }

    /// A finished timer is a record: zero is no undo step, and it takes the run's own steps,
    /// its Start, Pause and Resume, off both stacks, so no `Cmd-Z` deletes the time it
    /// recorded and no redo brings it back running past zero, to end and be told again.
    /// What was done before the run stays undoable, and `Cmd-Z` reaches it next.
    func testAFinishedTimerIsARecordNoUndoOrRedoTouches() async throws {
        let store = try await makeStore()
        var told = 0
        store.didFinishCountdown = { _ in told += 1 }
        let task = store.add(title: "read chapter 5")
        let undoBefore = undo.undoActionName
        let first = try XCTUnwrap(store.startStudy(timer(25)))
        advance(store, by: minutes(10))
        store.pauseTimer()
        advance(store, by: minutes(5))
        let second = try XCTUnwrap(store.resumeTimer())
        // A step undone during the run waits on the redo stack: an undone Pause.
        advance(store, by: minutes(5))
        store.pauseTimer()
        store.undo()
        XCTAssertTrue(undo.canRedo)
        advance(store, by: minutes(20))
        store.finishCountdownIfDue()
        XCTAssertEqual(told, 1)
        let recorded = store.sessions
        XCTAssertEqual(store.studyTime(in: .allTime), minutes(25))

        XCTAssertFalse(undo.canRedo, "no redo brings the run back running")
        XCTAssertEqual(undo.undoActionName, undoBefore, "the run's own steps are gone")
        store.undo()
        XCTAssertNil(store.task(id: task.id), "Cmd-Z reaches what came before the run")
        XCTAssertEqual(store.sessions, recorded, "and deletes no recorded time")
        store.redo()
        XCTAssertNotNil(store.task(id: task.id))
        for _ in 0..<3 {
            store.undo()
            store.redo()
        }
        advance(store, by: minutes(60))
        store.finishCountdownIfDue()
        XCTAssertEqual(store.sessions, recorded)
        XCTAssertEqual(store.sessions[first.id]?.endedAt, Fixtures.now + minutes(10))
        XCTAssertEqual(store.sessions[second.id]?.endedAt, Fixtures.now + minutes(30))
        XCTAssertEqual(told, 1, "told once per run")
    }

    /// The run before a timer's is no more within reach of `Cmd-Z` after zero than the
    /// timer's own, however it ended: replaced by the timer's Start while it ran, stopped by
    /// hand, or left on a break. `Cmd-Z` after zero keeps both runs' sessions and the timer's
    /// `Done`, and undoes the task edit made before them.
    func testCmdZAfterZeroTouchesNoRunBeforeIt() async throws {
        enum Before: CaseIterable { case replaced, stopped, paused }
        for before in Before.allCases {
            let store = try await makeStore()
            undo.removeAllActions()
            let task = store.add(title: "read chapter 5")
            let first = try XCTUnwrap(store.startStudy(StudySetup(pageTag: "history", kind: .study)))
            advance(store, by: minutes(20))
            switch before {
            case .replaced: break
            case .stopped: store.stopTimer()
            case .paused: store.pauseTimer()
            }
            let second = try XCTUnwrap(store.startStudy(timer(25)))
            advance(store, by: minutes(30))
            store.finishCountdownIfDue()
            let recorded = store.sessions
            XCTAssertEqual(recorded[first.id]?.length(now: store.now), minutes(20), "\(before)")
            XCTAssertEqual(recorded[second.id]?.length(now: store.now), minutes(25), "\(before)")

            store.undo()
            XCTAssertNil(store.task(id: task.id), "\(before): Cmd-Z undoes the task edit before the runs")
            XCTAssertEqual(store.sessions, recorded, "\(before): no recorded time is touched")
            XCTAssertEqual(store.currentStudyRun?.isDone, true, "\(before): still Done")
            XCTAssertEqual(store.studyTimer, .idle, "\(before)")
            XCTAssertFalse(undo.canUndo, "\(before)")
        }
    }

    /// The app's undo manager groups by event: a task edit and a timer's Start made in one
    /// event share a `Cmd-Z`, and zero takes only the Start out of it; zero settling while
    /// an event's group is open, beside a task edit of that event, leaves that edit undoable.
    func testZeroUnderAGroupingByEventUndoManagerKeepsTaskEdits() async throws {
        let store = try await makeStore()
        let manager = UndoManager()
        manager.groupsByEvent = true
        store.undoManager = manager
        func endOfEvent() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        // One event: a task added and a timer started.
        let first = store.add(title: "read chapter 5")
        let session = try XCTUnwrap(store.startStudy(timer(25)))
        await endOfEvent()
        XCTAssertEqual(manager.groupingLevel, 0)
        advance(store, by: minutes(30))

        // Another event, its group still open as zero settles in it.
        let second = store.add(title: "problem set 4")
        XCTAssertEqual(manager.groupingLevel, 1)
        store.finishCountdownIfDue()
        await endOfEvent()
        let recorded = store.sessions
        XCTAssertEqual(recorded[session.id]?.endedAt, Fixtures.now + minutes(25))

        manager.undo()
        XCTAssertNil(store.task(id: second.id), "the edit beside zero is undone")
        XCTAssertNotNil(store.task(id: first.id))
        manager.undo()
        XCTAssertNil(store.task(id: first.id), "the edit that shared the Start's event is undone")
        XCTAssertEqual(store.sessions, recorded, "and the timer's session is kept")
        XCTAssertFalse(manager.canUndo)
        store.undoManager = undo
    }

    /// An edit of the timer's running session is a timer step too: after zero, `Cmd-Z` does
    /// not take the edit back, which would put the old start before an end it never had and
    /// reopen the finished session, but the task edit before it.
    func testAfterZeroUndoingAnEditOfTheRunningSessionReopensNothing() async throws {
        let store = try await makeStore()
        undo.removeAllActions()
        let task = store.add(title: "read chapter 5")
        let session = try XCTUnwrap(store.startStudy(timer(25)))
        advance(store, by: minutes(1))
        var earlier = session
        earlier.startedAt = Fixtures.now - minutes(60)
        XCTAssertNil(store.editSession(earlier))
        store.finishCountdownIfDue()
        XCTAssertEqual(store.sessions[session.id]?.endedAt, Fixtures.now - minutes(35), "ended at its zero")
        let recorded = store.sessions

        store.undo()
        XCTAssertNil(store.task(id: task.id), "Cmd-Z undoes the task edit before")
        XCTAssertEqual(store.sessions, recorded, "the finished session is not reopened")
        XCTAssertFalse(undo.canUndo)
    }

    /// Deleting a running session is a timer step too: after a later timer's zero, `Cmd-Z`
    /// does not bring the deleted session back running.
    func testAfterZeroUndoingTheDeleteOfARunningSessionRevivesNothing() async throws {
        let store = try await makeStore()
        undo.removeAllActions()
        let task = store.add(title: "read chapter 5")
        let first = try XCTUnwrap(store.startStudy(StudySetup(pageTag: "history", kind: .study)))
        advance(store, by: minutes(20))
        store.deleteSession(first.id)
        store.startStudy(timer(25))
        advance(store, by: minutes(30))
        store.finishCountdownIfDue()
        let recorded = store.sessions

        store.undo()
        XCTAssertNil(store.task(id: task.id), "Cmd-Z undoes the task edit before")
        XCTAssertNil(store.sessions[first.id], "the deleted session stays deleted")
        XCTAssertEqual(store.sessions, recorded)
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(store.currentStudyRun?.isDone, true)
    }

    /// Set End on a session running with no timer here is a timer step too: after a timer's
    /// zero, `Cmd-Z` does not take the end away and leave it counting for ever.
    func testAfterZeroUndoingASetEndReopensNothing() async throws {
        let store = try await makeStore()
        undo.removeAllActions()
        let orphan = StudySession(pageTag: "math", kind: .study, startedAt: Fixtures.now - minutes(90),
                                  createdAt: Fixtures.now - minutes(90), updatedAt: Fixtures.now - minutes(90))
        store.upsertSession(orphan)
        let task = store.add(title: "read chapter 5")
        var ended = orphan
        ended.endedAt = Fixtures.now - minutes(30)
        XCTAssertNil(store.editSession(ended, undoName: "Set End"))
        store.startStudy(timer(25))
        advance(store, by: minutes(30))
        store.finishCountdownIfDue()

        store.undo()
        XCTAssertNil(store.task(id: task.id))
        XCTAssertEqual(store.sessions[orphan.id]?.endedAt, Fixtures.now - minutes(30), "its end is kept")
    }

    /// A run stopped by hand keeps its steps: `Cmd-Z` undoes the Stop as always.
    func testAStoppedRunKeepsItsUndo() async throws {
        let store = try await makeStore()
        let session = try XCTUnwrap(store.startStudy(timer(25)))
        advance(store, by: minutes(10))
        store.stopTimer()
        XCTAssertEqual(undo.undoActionName, "Stop Timer")
        store.undo()
        XCTAssertEqual(store.runningSession?.id, session.id)
        XCTAssertEqual(store.currentStudyRun?.countdown, minutes(25))
    }

    /// The last stretch is kept at zero however short, so a timer paused with ten seconds
    /// left and resumed records the whole length its notification names.
    func testTheLastStretchIsKeptAtZeroHoweverShort() async throws {
        let store = try await makeStore()
        store.startStudy(timer(25))
        advance(store, by: minutes(25) - 10)
        store.pauseTimer()
        let last = try XCTUnwrap(store.resumeTimer())
        advance(store, by: 60)
        store.finishCountdownIfDue()
        XCTAssertEqual(store.sessions[last.id]?.length(now: store.now), 10, "ten seconds, kept")
        XCTAssertEqual(store.studyTime(in: .allTime), minutes(25))
        XCTAssertEqual(store.currentStudyRun?.isDone, true)
    }

    /// A start that is no length, or longer than a day, starts nothing.
    func testATimerTakesOnlyALengthItCanRun() async throws {
        let store = try await makeStore()
        XCTAssertNil(store.startStudy(StudySetup(mode: .timer, length: 0)))
        XCTAssertNil(store.startStudy(StudySetup(mode: .timer, length: StudyLength.longest + 60)))
        XCTAssertNil(store.startStudy(StudySetup(pageTag: "not a tag!", mode: .stopwatch)))
        XCTAssertEqual(store.studyTimer, .idle)
    }

    // MARK: - The setup is remembered on this Mac

    /// Every start records its class, kind and mode, and a timer its length; a stopwatch
    /// started from a page keeps the timer's length for the next timer.
    func testTheSetupRemembersTheLastStart() async throws {
        let remembered = RememberedSession()
        let store = try await makeStore(session: remembered)
        XCTAssertEqual(store.studySetup, .standard)
        store.startStudy(timer(50, page: "chem", kind: .homework))
        XCTAssertEqual(store.studySetup, timer(50, page: "chem", kind: .homework))
        XCTAssertEqual(remembered.studySetup, store.studySetup, "written through")
        store.stopTimer()
        store.startTimer(page: "history", kind: .study)
        XCTAssertEqual(store.studySetup, StudySetup(pageTag: "history", kind: .study, mode: .stopwatch, length: minutes(50)))

        let relaunched = TaskStore(clock: Fixtures.clock, session: remembered)
        XCTAssertEqual(relaunched.studySetup, store.studySetup, "and read back at launch")
    }

    func testTheSetupAndTheRunAreRememberedInUserDefaults() throws {
        let suite = "tick.tests.studyRun.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let setup = StudySetup(pageTag: "chem", kind: .homework, mode: .timer, length: minutes(75))
        let run = StudyRun(countdown: minutes(75), sessionIDs: [UUID(), UUID()], isDone: false)

        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).studySetup)
        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).studyRun)
        UserDefaultsSessionState(defaults: defaults).studySetup = setup
        UserDefaultsSessionState(defaults: defaults).studyRun = run
        XCTAssertEqual(UserDefaultsSessionState(defaults: defaults).studySetup, setup)
        XCTAssertEqual(UserDefaultsSessionState(defaults: defaults).studyRun, run)
        UserDefaultsSessionState(defaults: defaults).studyRun = nil
        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).studyRun)

        defaults.set(Data("not a setup".utf8), forKey: "tick.studySetup")
        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).studySetup, "unreadable reads as none")
    }

    // MARK: - Nothing about the countdown reaches the other Mac

    /// A timer run to zero sends the other Mac exactly what a stopwatch stopped at the same
    /// instants sends: the sessions, and nothing of the length or the run. The format is
    /// still 3, and the other Mac shows the sessions as before.
    func testNothingAboutTheCountdownReachesTheOutbox() async throws {
        func run(_ setup: StudySetup, endingBy stop: Bool) async throws -> (ops: [String], macs: TwoMacs) {
            let macs = try await TwoMacs.make()
            let mac = macs.a
            try await mac.publish()
            XCTAssertNotNil(mac.store.startStudy(setup))
            mac.advance(by: minutes(20))
            mac.store.pauseTimer()
            mac.advance(by: minutes(10))
            mac.store.resumeTimer()
            mac.advance(by: minutes(25))
            if stop {
                mac.store.stopTimer()
            } else {
                XCTAssertNotNil(mac.store.finishCountdownIfDue())
            }
            try await mac.store.flush()
            let ops = try mac.database.loadOutbox().map { entry -> String in
                guard let op = entry.sessionOp else { return "not a session: \(entry)" }
                switch op.action {
                case .set(let field, let value): return "set \(field) \(value)"
                case .delete: return "delete"
                case .undelete: return "undelete"
                }
            }
            return (ops, macs)
        }
        let (countdown, macs) = try await run(timer(45), endingBy: false)
        let (stopwatch, _) = try await run(StudySetup(pageTag: "history", kind: .homework, mode: .stopwatch), endingBy: true)
        XCTAssertFalse(countdown.isEmpty)
        XCTAssertEqual(countdown, stopwatch, "the same ops, field for field")
        XCTAssertFalse(countdown.contains { $0.hasPrefix("not a session") })
        XCTAssertEqual(SyncWire.version, 3, "no format change")

        try await macs.sync()
        XCTAssertEqual(macs.b.store.studyTime(in: .allTime), minutes(45))
        XCTAssertNil(macs.b.store.studyRun, "the run is this Mac's alone")
        XCTAssertEqual(macs.b.store.studyTimer, .idle)
    }

    // MARK: - Lengths as typed

    func testTheLengthFieldReadsMinutesHoursAndAClock() {
        let read: [(String, Double?)] = [
            ("50", 50), ("50m", 50), ("50 m", 50), ("50 min", 50), ("50mins", 50), ("1h", 60), ("2 hr", 120),
            ("1h 15m", 75), ("1h15m", 75), ("1h15", 75), ("1 H 15 M", 75), ("1:15", 75), ("0:45", 45), (" 90 ", 90),
            ("", nil), ("0", nil), ("0:00", nil), ("abc", nil), ("1:5", nil), ("1:75", nil), ("15m 1h", nil),
            ("1h 1h", nil), ("-5", nil), ("5.5", nil), ("1441", nil), ("24h", 1_440), ("24:01", nil), ("99999", nil),
            ("１５", nil),
        ]
        for (text, expected) in read {
            XCTAssertEqual(StudyLength.parse(text), expected.map { $0 * 60 }, "\(text)")
        }
    }

    func testTheDialShowsHoursMinutesAndSeconds() {
        XCTAssertEqual(StudyTime.dial(0), "0:00:00")
        XCTAssertEqual(StudyTime.dial(59.9), "0:00:59")
        XCTAssertEqual(StudyTime.dial(minutes(45)), "0:45:00")
        XCTAssertEqual(StudyTime.dial(minutes(75) + 30), "1:15:30")
        XCTAssertEqual(StudyTime.dial(minutes(45) - 0.4, roundingUp: true), "0:45:00", "a countdown shows a second until it has gone")
        XCTAssertEqual(StudyTime.dial(0.2, roundingUp: true), "0:00:01")
        XCTAssertEqual(StudyTime.dial(-5), "0:00:00")
    }
}
