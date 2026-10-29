import Foundation
import XCTest
@testable import TickCore

/// The study timer: Start and Stop, each one undo step; Stop ends the run and the next
/// Start makes a new session, with no break to resume, before or after a relaunch; a timer
/// that never stops by itself; and a running session that keeps its true length when the
/// Mac's clock is set. Every clock is injected; nothing
/// waits for real time to pass.
@MainActor
final class StudyTimerTests: XCTestCase {
    /// The store holds its undo manager weakly; the test keeps it.
    private let undo: UndoManager = {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }()

    private func makeStore(
        clock: FixedClock = Fixtures.clock,
        database: TaskDatabase? = nil,
        session: (any SessionState)? = nil
    ) async throws -> TaskStore {
        let database = try database ?? TaskDatabase.inMemory()
        let store = TaskStore(clock: clock, database: database, writeQueue: WriteQueue(database: database), session: session)
        store.undoManager = undo
        try await store.load()
        return store
    }

    private func advance(_ store: TaskStore, by interval: TimeInterval) {
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = clock.advanced(by: interval)
    }

    /// Set the Mac's clock by `offset` while no time passes.
    private func setTime(_ store: TaskStore, by offset: TimeInterval) {
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = clock.settingTime(by: offset)
    }

    private func minutes(_ count: Double) -> TimeInterval { count * 60 }

    private var today: StudyPeriod { .day(containing: Fixtures.now) }

    // MARK: - Start

    func testStartRunsTheTimerInItsClass() async throws {
        let store = try await makeStore()
        XCTAssertEqual(store.studyTimer, .idle)
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        XCTAssertEqual(store.studyTimer, .running(started))
        XCTAssertEqual(started.pageTag, "history")
        XCTAssertEqual(started.startedAt, Fixtures.now)
        XCTAssertEqual(store.undoManager?.undoActionName, "Start Timer")
        store.undo()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(store.sessions, [:])
    }

    // MARK: - Stop ends the run, Start makes a new session

    /// Joseph: "When it stops it should just stop ... Just simple start and stop and then it
    /// logs from what time to what time and then for how long." A run is one session.
    func testStopEndsTheRunAndStartMakesANewSession() async throws {
        let store = try await makeStore()
        let first = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: minutes(45))
        store.stopTimer()

        let stoppedAt = Fixtures.now.addingTimeInterval(minutes(45))
        XCTAssertEqual(store.studyTimer, .idle, "Stop ends the run: nothing is left to resume")
        XCTAssertNil(store.runningSession)
        XCTAssertNil(store.currentStudyRun)
        XCTAssertEqual(store.sessions[first.id]?.startedAt, Fixtures.now)
        XCTAssertEqual(store.sessions[first.id]?.endedAt, stoppedAt, "logged from when to when")
        XCTAssertEqual(store.sessions[first.id]?.length(now: store.now), minutes(45), "and for how long")
        XCTAssertEqual(store.undoManager?.undoActionName, "Stop Timer")

        advance(store, by: minutes(15))
        let second = try XCTUnwrap(store.startTimer(page: "history"))
        XCTAssertNotEqual(second.id, first.id, "a new session")
        XCTAssertEqual(second.startedAt, stoppedAt.addingTimeInterval(minutes(15)))
        XCTAssertEqual(store.studyTimer, .running(second))
        XCTAssertEqual(store.currentStudyRun?.sessionID, second.id, "the run is the new session alone")
        XCTAssertEqual(store.timeWorked(in: try XCTUnwrap(store.currentStudyRun)), 0, "counting from nothing")
        XCTAssertEqual(store.sessions[first.id]?.endedAt, stoppedAt, "the first session is left as it was")
        XCTAssertEqual(store.sessions.count, 2)

        advance(store, by: minutes(10))
        XCTAssertEqual(store.studyTime(in: today), minutes(55), "the time between the two counts for nothing")

        // Each is one undo step.
        store.undo()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertNil(store.sessions[second.id])
        store.undo()
        XCTAssertEqual(store.studyTimer, .running(first), "running again, from its own start")
        store.redo()
        XCTAssertEqual(store.studyTimer, .idle)
        store.redo()
        XCTAssertEqual(store.runningSession?.id, second.id)
    }

    func testStopWithinSecondsDiscardsTheSession() async throws {
        let store = try await makeStore()
        store.startTimer(page: "math")
        advance(store, by: 10)
        store.stopTimer()
        XCTAssertEqual(store.sessions, [:], "a mis-click leaves no trace")
        XCTAssertEqual(store.studyTimer, .idle)
    }

    func testStopEndsTheSessionAndGoesIdle() async throws {
        let store = try await makeStore()
        let running = try XCTUnwrap(store.startTimer(page: nil))
        advance(store, by: minutes(30))
        store.stopTimer()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(store.sessions[running.id]?.endedAt, Fixtures.now.addingTimeInterval(minutes(30)))
        XCTAssertEqual(store.undoManager?.undoActionName, "Stop Timer")

        let sessions = store.sessions
        store.stopTimer()
        XCTAssertEqual(store.sessions, sessions, "Stop while idle does nothing")
        store.undo()
        XCTAssertEqual(store.studyTimer, .running(running), "and records nothing: the undo is still the last Stop's")
    }

    func testStopDoesNothingWhileIdle() async throws {
        let store = try await makeStore()
        store.stopTimer()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(store.sessions, [:])
        XCTAssertNil(store.undoManager?.undoActionName.nilIfEmpty, "nothing recorded while idle")
    }

    func testStartWhileRunningEndsTheRunningSessionInOneStep() async throws {
        let store = try await makeStore()
        let history = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: minutes(40))
        let math = try XCTUnwrap(store.startTimer(page: "math"))
        XCTAssertEqual(store.studyTimer, .running(math))
        XCTAssertEqual(store.sessions[history.id]?.endedAt, math.startedAt)
        store.undo()
        XCTAssertEqual(store.studyTimer, .running(history))
        XCTAssertNil(store.sessions[math.id])
    }

    func testNothingStopsBeforeTheSavedSessionsHaveLoaded() async throws {
        let database = try TaskDatabase.inMemory()
        let running = StudySession(pageTag: "history", startedAt: Fixtures.now.addingTimeInterval(-3_600),
                                   createdAt: Fixtures.now, updatedAt: Fixtures.now, timedHere: true)
        try database.apply([.upsertSession(running, .local)])
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database), session: RememberedSession())
        store.stopTimer()
        try await store.load()
        XCTAssertEqual(store.studyTimer, .running(running), "Stop waited for the running session to be in sight")
        store.stopTimer()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(store.sessions[running.id]?.endedAt, Fixtures.now)
    }

    // MARK: - No break survives a relaunch

    /// An earlier build of this branch kept a break, `tick.studyBreak`, and a run of several
    /// sessions, `tick.studyRun`, in the defaults. This build reads neither: Tick opens
    /// idle, with nothing to resume, and the next Start is a session of its own.
    func testNoBreakSurvivesARelaunch() async throws {
        let suite = "tick.tests.noBreak.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let earlier = UUID()
        defaults.set(Data(#"{"pageTag":"history","kind":"homework","since":812345678.25}"#.utf8), forKey: "tick.studyBreak")
        defaults.set(Data(#"{"countdown":2700,"sessionIDs":["\#(earlier.uuidString)"],"isDone":false}"#.utf8), forKey: "tick.studyRun")

        let store = try await makeStore(session: UserDefaultsSessionState(defaults: defaults))
        XCTAssertEqual(store.studyTimer, .idle, "no break to resume")
        XCTAssertNil(store.currentStudyRun, "and no run left over")

        let started = try XCTUnwrap(store.startTimer(page: "math"))
        XCTAssertEqual(store.studyTimer, .running(started))
        XCTAssertEqual(store.currentStudyRun, StudyRun(sessionID: started.id), "a stopwatch of its own")
        XCTAssertEqual(store.sessions.count, 1)
    }

    // MARK: - Never by itself

    func testTheTimerNeverStopsByItself() async throws {
        let store = try await makeStore()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        // The Mac sleeps through the night and wakes, crossing midnight: the wake and the
        // new day both ask for the roll.
        advance(store, by: 30 * 3_600)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.studyTimer, .running(started), "running from the same start")
        XCTAssertEqual(store.runningSession?.length(now: store.now), 30 * 3_600, "sleep counts")
    }

    // MARK: - The clock being set

    /// The slice 0 review's question: a clock set back past a running session's start
    /// used to have Stop discard it as shorter than 30 seconds.
    func testAClockSetBackPastTheStartKeepsTheTimeThatReallyPassed() async throws {
        let store = try await makeStore()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: minutes(45))
        setTime(store, by: -2 * 3_600)
        XCTAssertLessThan(store.now, started.startedAt, "the clock now reads before the start")

        store.stopTimer()
        let ended = try XCTUnwrap(store.sessions[started.id], "kept, not discarded")
        XCTAssertEqual(ended.length(now: store.now), minutes(45))
        XCTAssertEqual(ended.endedAt, store.now, "ends now, on the clock as it reads")
        XCTAssertEqual(ended.startedAt, Fixtures.now.addingTimeInterval(-2 * 3_600), "its start moved with the clock")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(ended.endedAt), ended.startedAt)

        store.undo()
        XCTAssertEqual(store.runningSession?.length(now: store.now), minutes(45), "undo brings it back running, true to the clock")
    }

    func testTheRunningSessionFollowsTheClockAsSoonAsItIsSet() async throws {
        let store = try await makeStore()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: minutes(45))
        setTime(store, by: -3_600)
        // The app hears the clock change and asks for the roll.
        store.rollDayForwardIfNeeded()
        let running = try XCTUnwrap(store.runningSession)
        XCTAssertEqual(running.id, started.id)
        XCTAssertEqual(running.length(now: store.now), minutes(45), "the length shown stays true")
        XCTAssertEqual(store.studyTime(in: .day(containing: store.now)), minutes(45))
        XCTAssertEqual(store.undoManager?.undoActionName, "Start Timer", "the move is not an undo step")

        advance(store, by: minutes(15))
        store.stopTimer()
        XCTAssertEqual(store.sessions[started.id]?.length(now: store.now), minutes(60))
    }

    func testAClockSetForwardAddsNoTime() async throws {
        let store = try await makeStore()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: minutes(45))
        setTime(store, by: 24 * 3_600)
        advance(store, by: minutes(10))
        store.stopTimer()
        XCTAssertEqual(store.sessions[started.id]?.length(now: store.now), minutes(55))
    }

    func testAClockSetBackAndForwardAgainLeavesTheSessionWhereItWas() async throws {
        let store = try await makeStore()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: minutes(20))
        setTime(store, by: -24 * 3_600)
        store.rollDayForwardIfNeeded()
        advance(store, by: minutes(20))
        setTime(store, by: 24 * 3_600)
        store.rollDayForwardIfNeeded()
        advance(store, by: minutes(20))
        store.stopTimer()
        let ended = try XCTUnwrap(store.sessions[started.id])
        XCTAssertEqual(ended.startedAt, started.startedAt)
        XCTAssertEqual(ended.length(now: store.now), minutes(60))
    }

    /// DST and a timezone hop move the clock's hours, never the instant, so neither reads
    /// as the clock being set.
    func testDSTAndATimezoneHopAreNotTheClockBeingSet() async throws {
        let spring = FixedClock(now: Fixtures.date(2026, 3, 8, 1, 30), calendar: Fixtures.calendar)
        let store = try await makeStore(clock: spring)
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: 3_600)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.runningSession?.startedAt, started.startedAt, "1:30 to 3:30 on the clock is one hour")

        // Flying west: the calendar changes, the instant does not.
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = FixedClock(now: clock.now, calendar: Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone),
                                 timeSetting: clock.timeSetting)
        store.rollDayForwardIfNeeded()
        store.clock = FixedClock(now: clock.now.addingTimeInterval(600), calendar: Fixtures.calendar, timeSetting: clock.timeSetting)
        store.rollDayForwardIfNeeded()
        store.stopTimer()
        XCTAssertEqual(store.sessions[started.id]?.startedAt, started.startedAt)
        XCTAssertEqual(store.sessions[started.id]?.length(now: store.now), 3_600 + 600)
    }

    /// The clock changed while Tick was not running, so no reading saw it: only a start
    /// after now gives it away. The session keeps what it had run when Tick was last seen.
    func testAClockSetBackPastTheStartWhileTickWasAwayKeepsTheTimeSeenBefore() async throws {
        let remembered = RememberedSession()
        let database = try TaskDatabase.inMemory()
        var store = try await makeStore(database: database, session: remembered)
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: minutes(30))
        store.markSeen()
        try await store.flush()

        // Relaunched with the clock set back three hours.
        let relaunch = FixedClock(now: Fixtures.now.addingTimeInterval(minutes(40) - 3 * 3_600), calendar: Fixtures.calendar)
        store = try await makeStore(clock: relaunch, database: database, session: remembered)
        let running = try XCTUnwrap(store.runningSession)
        XCTAssertEqual(running.id, started.id)
        XCTAssertEqual(running.startedAt, relaunch.now.addingTimeInterval(-minutes(30)))
        XCTAssertEqual(running.length(now: store.now), minutes(30))
        try await store.flush()
        XCTAssertEqual(try database.loadSessions().first?.startedAt, running.startedAt, "saved as moved")

        advance(store, by: minutes(15))
        store.stopTimer()
        XCTAssertEqual(store.sessions[started.id]?.length(now: store.now), minutes(45))
    }

    /// The clock being kept in time wobbles it by under a second; only a reading 2 seconds
    /// or more away from the time that passed is the clock being set.
    func testAClockWobbleOfASecondLeavesTheStartAndTwoSecondsMoveIt() async throws {
        let store = try await makeStore()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: minutes(10))
        setTime(store, by: -1)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.runningSession?.startedAt, started.startedAt, "a 1 s wobble leaves the start alone")
        setTime(store, by: 1.999)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.runningSession?.startedAt, started.startedAt, "nor does one just under 2 s")

        setTime(store, by: -2)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.runningSession?.startedAt, started.startedAt.addingTimeInterval(-2), "2 s moves it")
        setTime(store, by: 2)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.runningSession?.startedAt, started.startedAt, "and back")
    }

    /// Each Mac times its own work: the clock being set here moves only the session this
    /// Mac's timer runs, never the one the other Mac is timing, which that Mac follows.
    func testTheFollowLeavesASessionTheOtherMacIsTimingAlone() async throws {
        let macs = try await TwoMacs.make()
        let theirs = try XCTUnwrap(macs.b.store.startTimer(page: "math"))
        try await macs.sync()
        let ours = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        XCTAssertTrue(macs.a.store.sessions[theirs.id]?.isRunning ?? false, "B's session runs on A too")

        macs.a.advance(by: minutes(30))
        guard let clock = macs.a.store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        macs.a.store.clock = clock.settingTime(by: -3_600)
        macs.a.store.rollDayForwardIfNeeded()

        XCTAssertEqual(macs.a.store.runningSession?.startedAt, ours.startedAt.addingTimeInterval(-3_600), "A's own moves")
        XCTAssertEqual(macs.a.store.sessions[theirs.id]?.startedAt, theirs.startedAt, "B's is B's to follow")
        XCTAssertEqual(macs.a.store.sessions[theirs.id]?.isRunning, true)
        try await macs.sync()
        XCTAssertEqual(macs.b.store.sessions[theirs.id]?.startedAt, theirs.startedAt, "and B never hears of a move")
    }

    /// The slice 1 review: a crash writes no `lastSeenAt`, so a clock then set back past
    /// the running session's start would lose all it had run; the timer's own sighting,
    /// written once a minute as the menu bar's clock ticks, keeps it to within a minute.
    func testACrashThenAClockSetBackKeepsTheTimeTheTimerWasLastSeen() async throws {
        let remembered = RememberedSession()
        let database = try TaskDatabase.inMemory()
        var store = try await makeStore(database: database, session: remembered)
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        let writesBefore = remembered.timerSeenWrites
        // The menu bar's clock ticks once a second for a minute and a half.
        for _ in 0..<90 {
            advance(store, by: 1)
            store.noteTimerSeen()
        }
        XCTAssertEqual(remembered.timerSeenWrites - writesBefore, 2, "written once a minute, not every second")
        XCTAssertEqual(remembered.timerSeen, TimerSeen(sessionID: started.id, at: Fixtures.now.addingTimeInterval(61)))
        try await store.flush()

        // Tick crashes, so no quit marks it seen, and the clock is set back three hours.
        let relaunch = FixedClock(now: Fixtures.now.addingTimeInterval(95 - 3 * 3_600), calendar: Fixtures.calendar)
        store = try await makeStore(clock: relaunch, database: database, session: remembered)
        let running = try XCTUnwrap(store.runningSession)
        XCTAssertEqual(running.id, started.id)
        XCTAssertEqual(running.length(now: store.now), 61, "the time it had run when the timer was last seen")
        XCTAssertEqual(remembered.timerSeen, TimerSeen(sessionID: started.id, at: relaunch.now), "seen again at launch")
    }

    /// A sighting names its session, so one left from a session since ended never counts
    /// for the next; and it is written again as soon as the clock reads before it.
    func testATimerSightingBelongsToItsSession() async throws {
        let remembered = RememberedSession()
        let store = try await makeStore(session: remembered)
        store.noteTimerSeen()
        XCTAssertNil(remembered.timerSeen, "nothing runs, so nothing is seen")
        let first = try XCTUnwrap(store.startTimer(page: "history"))
        store.noteTimerSeen()
        XCTAssertEqual(remembered.timerSeen?.sessionID, first.id)
        advance(store, by: 10)
        let second = try XCTUnwrap(store.startTimer(page: "math"))
        store.noteTimerSeen()
        XCTAssertEqual(remembered.timerSeen, TimerSeen(sessionID: second.id, at: store.now), "a new session is seen at once")
        setTime(store, by: -3_600)
        store.noteTimerSeen()
        XCTAssertEqual(remembered.timerSeen?.at, store.now, "a clock behind the sighting writes it again")
    }

    func testTheTimerSightingIsRememberedInUserDefaults() throws {
        let suite = "tick.tests.timerSeen.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let seen = TimerSeen(sessionID: UUID(), at: Date(timeIntervalSinceReferenceDate: 812_345_678.25))

        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).timerSeen)
        UserDefaultsSessionState(defaults: defaults).timerSeen = seen
        XCTAssertEqual(UserDefaultsSessionState(defaults: defaults).timerSeen, seen)
        UserDefaultsSessionState(defaults: defaults).timerSeen = nil
        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).timerSeen)
        defaults.set(Data("not a sighting".utf8), forKey: "tick.timerSeen")
        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).timerSeen, "unreadable reads as none")
    }

    /// The app's monotonic clock: it never goes back, and it counts the time the Mac
    /// sleeps. The clock is read, never waited on.
    ///
    /// How long the Mac has slept since it started is `mach_continuous_time`, which counts
    /// sleep, less `mach_absolute_time`, which does not; the app's clock, read less the
    /// time awake, has to count most of it. Not all of it, nor to a rate: the clock is the
    /// wall clock less the time the Mac started, so it carries every correction made to
    /// the wall clock since, a fixed 6.4 s on Joseph's Mac at 2 days of uptime and at 4,
    /// which would be 1,800 parts per million an hour after starting. On a Mac that has
    /// slept for a minute since it started, a clock that stops during sleep, such as
    /// `CLOCK_UPTIME_RAW`, fails; on one that has not, there is no sleep to count.
    func testTheSystemClocksUptimeCountsSleepAndNeverGoesBack() {
        let clock = SystemClock()
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func seconds(_ ticks: UInt64) -> TimeInterval { Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9 }
        let awake = seconds(mach_absolute_time())
        let first = clock.uptime
        let asleep = seconds(mach_continuous_time()) - awake
        let second = clock.uptime
        XCTAssertGreaterThanOrEqual(second, first, "never goes back")
        if asleep >= 60 {
            XCTAssertGreaterThan(first - awake, asleep / 2, "counts the time asleep")
        }
    }

    /// The moved start is this Mac's own until the session's next start and end go out:
    /// the other Mac shows the start it heard until the Stop, which carries the moved one.
    func testTheMovedStartReachesTheOtherMacWithTheStop() async throws {
        let macs = try await TwoMacs.make()
        let started = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        macs.a.advance(by: minutes(30))
        guard let clock = macs.a.store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        macs.a.store.clock = clock.settingTime(by: -3_600)
        macs.a.store.rollDayForwardIfNeeded()
        try await macs.sync()
        let moved = try XCTUnwrap(macs.a.store.runningSession)
        XCTAssertEqual(moved.startedAt, started.startedAt.addingTimeInterval(-3_600))
        XCTAssertEqual(macs.b.store.sessions[started.id]?.startedAt, started.startedAt, "not sent on its own")
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)

        macs.a.advance(by: minutes(15))
        macs.a.store.stopTimer()
        try await macs.sync()
        XCTAssertEqual(macs.b.store.sessions[started.id]?.startedAt, moved.startedAt, "the Stop carries it")
        XCTAssertEqual(macs.b.store.sessions[started.id]?.length(now: macs.b.store.now), minutes(45), "the time that passed")
        XCTAssertEqual(macs.a.store.sessions[started.id]?.startedAt, moved.startedAt)
        XCTAssertEqual(macs.a.store.sessions[started.id]?.endedAt, macs.b.store.sessions[started.id]?.endedAt)
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
