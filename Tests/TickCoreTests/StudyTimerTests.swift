import Foundation
import XCTest
@testable import TickCore

/// The study timer: Start, Pause, Resume and Stop, each one undo step; a break that keeps
/// the class and kind for Resume, counts for nothing, survives a relaunch and is this
/// Mac's alone; a timer that never pauses or stops by itself; and a running session that
/// keeps its true length when the Mac's clock is set. Every clock is injected; nothing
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
        session: RememberedSession? = nil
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

    func testStartRunsTheTimerInItsClassAndKind() async throws {
        let store = try await makeStore()
        XCTAssertEqual(store.studyTimer, .idle)
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .homework))
        XCTAssertEqual(store.studyTimer, .running(started))
        XCTAssertEqual(started.pageTag, "history")
        XCTAssertEqual(started.kind, .homework)
        XCTAssertEqual(started.startedAt, Fixtures.now)
        XCTAssertEqual(store.undoManager?.undoActionName, "Start Timer")
        store.undo()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(store.sessions, [:])
    }

    // MARK: - Pause and Resume

    func testPauseEndsTheSessionAndResumeStartsANewOneWithTheSameClassAndKind() async throws {
        let store = try await makeStore()
        let first = try XCTUnwrap(store.startTimer(page: "history", kind: .homework))
        advance(store, by: minutes(45))
        store.pauseTimer()

        let pausedAt = Fixtures.now.addingTimeInterval(minutes(45))
        let onBreak = StudyBreak(pageTag: "history", kind: .homework, since: pausedAt)
        XCTAssertEqual(store.studyTimer, .onBreak(onBreak))
        XCTAssertNil(store.runningSession)
        XCTAssertEqual(store.sessions[first.id]?.endedAt, pausedAt, "Pause ends the session")
        XCTAssertEqual(store.undoManager?.undoActionName, "Pause Timer")

        advance(store, by: minutes(15))
        let second = try XCTUnwrap(store.resumeTimer())
        XCTAssertNotEqual(second.id, first.id, "a new session")
        XCTAssertEqual(second.pageTag, "history")
        XCTAssertEqual(second.kind, .homework)
        XCTAssertEqual(second.startedAt, pausedAt.addingTimeInterval(minutes(15)))
        XCTAssertEqual(store.studyTimer, .running(second))
        XCTAssertNil(store.studyBreak)
        XCTAssertEqual(store.undoManager?.undoActionName, "Resume Timer")

        // Each is one undo step.
        store.undo()
        XCTAssertEqual(store.studyTimer, .onBreak(onBreak), "back on the same break")
        XCTAssertNil(store.sessions[second.id])
        store.undo()
        XCTAssertEqual(store.studyTimer, .running(first), "running again, from its own start")
        XCTAssertNil(store.studyBreak)
        store.redo()
        XCTAssertEqual(store.studyTimer, .onBreak(onBreak))
        store.redo()
        XCTAssertEqual(store.runningSession?.id, second.id)
        XCTAssertNil(store.studyBreak)
    }

    func testABreakCountsForNothing() async throws {
        let store = try await makeStore()
        store.startTimer(page: "history", kind: .study)
        advance(store, by: minutes(45))
        store.pauseTimer()
        XCTAssertEqual(store.studyTime(in: today), minutes(45))

        advance(store, by: minutes(10))
        XCTAssertEqual(store.studyTime(in: today), minutes(45), "the break adds nothing as it goes on")
        advance(store, by: minutes(5))
        store.resumeTimer()
        advance(store, by: minutes(10))
        XCTAssertEqual(store.studyTime(in: today), minutes(55), "the running session counts live")
        advance(store, by: minutes(20))
        store.stopTimer()

        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.studyTime(in: today), minutes(75), "45 + 30, not the 90 on the clock")
        XCTAssertEqual(store.studyTotals().allTime, minutes(75))
    }

    func testPausingWithinSecondsDiscardsTheSessionAndStillBreaks() async throws {
        let store = try await makeStore()
        store.startTimer(page: "math", kind: .study)
        advance(store, by: 10)
        store.pauseTimer()
        XCTAssertEqual(store.sessions, [:], "a mis-click leaves no trace")
        XCTAssertEqual(store.studyTimer, .onBreak(StudyBreak(pageTag: "math", kind: .study, since: Fixtures.now.addingTimeInterval(10))))
        let resumed = try XCTUnwrap(store.resumeTimer())
        XCTAssertEqual(resumed.pageTag, "math")
    }

    // MARK: - Stop

    func testStopEndsTheSessionOrTheBreakAndGoesIdle() async throws {
        let store = try await makeStore()
        let running = try XCTUnwrap(store.startTimer(page: nil, kind: .study))
        advance(store, by: minutes(30))
        store.stopTimer()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(store.sessions[running.id]?.endedAt, Fixtures.now.addingTimeInterval(minutes(30)))
        XCTAssertEqual(store.undoManager?.undoActionName, "Stop Timer")

        store.startTimer(page: "history", kind: .homework)
        advance(store, by: minutes(30))
        store.pauseTimer()
        let onBreak = try XCTUnwrap(store.studyBreak)
        advance(store, by: minutes(5))
        store.stopTimer()
        XCTAssertEqual(store.studyTimer, .idle, "Stop from a break clears it")
        XCTAssertNil(store.resumeTimer(), "nothing to resume")
        XCTAssertEqual(store.undoManager?.undoActionName, "Stop Timer")
        store.undo()
        XCTAssertEqual(store.studyTimer, .onBreak(onBreak))
        store.redo()
        XCTAssertEqual(store.studyTimer, .idle)

        let sessions = store.sessions
        store.stopTimer()
        XCTAssertEqual(store.sessions, sessions, "Stop while idle does nothing")
        store.undo()
        XCTAssertEqual(store.studyTimer, .onBreak(onBreak), "and records nothing: the undo is still the last Stop's")
    }

    func testEachIntentDoesNothingWhereTheTimerCannotTakeIt() async throws {
        let store = try await makeStore()
        store.pauseTimer()
        XCTAssertNil(store.resumeTimer())
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertNil(store.undoManager?.undoActionName.nilIfEmpty, "nothing recorded while idle")

        let running = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
        XCTAssertNil(store.resumeTimer(), "Resume while running")
        XCTAssertEqual(store.studyTimer, .running(running))

        advance(store, by: minutes(40))
        store.pauseTimer()
        let onBreak = try XCTUnwrap(store.studyBreak)
        advance(store, by: minutes(1))
        store.pauseTimer()
        XCTAssertEqual(store.studyTimer, .onBreak(onBreak), "Pause on a break")
        XCTAssertEqual(store.sessions.count, 1)
    }

    func testStartOnABreakStartsAfreshAndEndsTheBreakInOneStep() async throws {
        let store = try await makeStore()
        store.startTimer(page: "history", kind: .study)
        advance(store, by: minutes(40))
        store.pauseTimer()
        let onBreak = try XCTUnwrap(store.studyBreak)
        advance(store, by: minutes(5))
        let math = try XCTUnwrap(store.startTimer(page: "math", kind: .homework))
        XCTAssertEqual(store.studyTimer, .running(math))
        XCTAssertNil(store.studyBreak)
        store.undo()
        XCTAssertEqual(store.studyTimer, .onBreak(onBreak))
        XCTAssertNil(store.sessions[math.id])
    }

    /// Should a crash keep a break beside a running session, the running one is what shows,
    /// and the break never comes back once the session ends.
    func testARunningSessionWinsOverABreakLeftBesideIt() async throws {
        let remembered = RememberedSession()
        remembered.studyBreak = StudyBreak(pageTag: "math", kind: .study, since: Fixtures.now.addingTimeInterval(-60))
        let database = try TaskDatabase.inMemory()
        let running = StudySession(pageTag: "history", kind: .study, startedAt: Fixtures.now.addingTimeInterval(-3_600),
                                   createdAt: Fixtures.now, updatedAt: Fixtures.now, timedHere: true)
        try database.apply([.upsertSession(running, .local)])
        let store = try await makeStore(database: database, session: remembered)
        XCTAssertEqual(store.studyTimer, .running(running))
        store.stopTimer()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertNil(remembered.studyBreak)
    }

    func testNothingStopsOrPausesBeforeTheSavedSessionsHaveLoaded() async throws {
        let remembered = RememberedSession()
        let onBreak = StudyBreak(pageTag: "math", kind: .study, since: Fixtures.now.addingTimeInterval(-600))
        remembered.studyBreak = onBreak
        let database = try TaskDatabase.inMemory()
        let running = StudySession(pageTag: "history", kind: .study, startedAt: Fixtures.now.addingTimeInterval(-3_600),
                                   createdAt: Fixtures.now, updatedAt: Fixtures.now, timedHere: true)
        try database.apply([.upsertSession(running, .local)])
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database), session: remembered)
        store.stopTimer()
        store.pauseTimer()
        XCTAssertEqual(store.studyBreak, onBreak, "the break is not cleared while the running session is out of sight")
        try await store.load()
        XCTAssertEqual(store.studyTimer, .running(running))
        store.pauseTimer()
        XCTAssertEqual(store.studyTimer, .onBreak(StudyBreak(pageTag: "history", kind: .study, since: Fixtures.now)))
    }

    // MARK: - The break survives a relaunch, and is this Mac's alone

    func testABreakSurvivesARelaunch() async throws {
        let remembered = RememberedSession()
        let database = try TaskDatabase.inMemory()
        var store = try await makeStore(database: database, session: remembered)
        store.startTimer(page: "history", kind: .homework)
        advance(store, by: minutes(50))
        store.pauseTimer()
        let onBreak = try XCTUnwrap(store.studyBreak)
        XCTAssertEqual(remembered.studyBreak, onBreak, "written through as it begins")
        try await store.flush()

        // Tick quits and opens again, later.
        let later = Fixtures.clock.advanced(by: minutes(70))
        store = TaskStore(clock: later, database: database, writeQueue: WriteQueue(database: database), session: remembered)
        XCTAssertEqual(store.studyTimer, .onBreak(onBreak))
        try await store.load()
        XCTAssertEqual(store.studyTimer, .onBreak(onBreak), "still on the same break, from the same moment")
        XCTAssertEqual(onBreak.length(now: store.now), minutes(20))
        let resumed = try XCTUnwrap(store.resumeTimer())
        XCTAssertEqual(resumed.pageTag, "history")
        XCTAssertEqual(resumed.kind, .homework)
        XCTAssertNil(remembered.studyBreak)
    }

    func testTheBreakIsRememberedInUserDefaults() throws {
        let suite = "tick.tests.studyBreak.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let onBreak = StudyBreak(pageTag: nil, kind: .study, since: Date(timeIntervalSinceReferenceDate: 812_345_678.25))

        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).studyBreak)
        UserDefaultsSessionState(defaults: defaults).studyBreak = onBreak
        XCTAssertEqual(UserDefaultsSessionState(defaults: defaults).studyBreak, onBreak)
        UserDefaultsSessionState(defaults: defaults).studyBreak = nil
        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).studyBreak)

        defaults.set(Data("not a break".utf8), forKey: "tick.studyBreak")
        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).studyBreak, "unreadable reads as no break")
    }

    func testABreakIsThisMacsAlone() async throws {
        let macs = try await TwoMacs.make()
        let history = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
        macs.a.advance(by: minutes(40))
        macs.a.store.pauseTimer()
        try await macs.sync()

        XCTAssertEqual(macs.b.store.sessions[history.id]?.endedAt, Fixtures.now.addingTimeInterval(minutes(40)), "the session syncs")
        XCTAssertEqual(macs.b.store.studyTimer, .idle, "the break does not")
        XCTAssertNil(macs.b.store.resumeTimer())

        // The other Mac timing its own work leaves this Mac's break as it is.
        let math = try XCTUnwrap(macs.b.store.startTimer(page: "math", kind: .homework))
        try await macs.sync()
        XCTAssertTrue(macs.a.store.sessions[math.id]?.isRunning ?? false)
        guard case .onBreak = macs.a.store.studyTimer else { return XCTFail("A is still on its break") }
        XCTAssertEqual(macs.b.store.studyTimer, .running(math))
    }

    // MARK: - Never by itself

    func testTheTimerNeverPausesOrStopsByItself() async throws {
        let store = try await makeStore()
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
        // The Mac sleeps through the night and wakes, crossing midnight: the wake and the
        // new day both ask for the roll.
        advance(store, by: 30 * 3_600)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.studyTimer, .running(started), "running from the same start")
        XCTAssertEqual(store.runningSession?.length(now: store.now), 30 * 3_600, "sleep counts")

        store.pauseTimer()
        advance(store, by: 3 * 24 * 3_600)
        store.rollDayForwardIfNeeded()
        guard case .onBreak = store.studyTimer else { return XCTFail("a break never ends by itself") }
    }

    // MARK: - The clock being set

    /// The slice 0 review's question: a clock set back past a running session's start
    /// used to have Stop discard it as shorter than 30 seconds.
    func testAClockSetBackPastTheStartKeepsTheTimeThatReallyPassed() async throws {
        let store = try await makeStore()
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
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
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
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
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
        advance(store, by: minutes(45))
        setTime(store, by: 24 * 3_600)
        advance(store, by: minutes(10))
        store.stopTimer()
        XCTAssertEqual(store.sessions[started.id]?.length(now: store.now), minutes(55))
    }

    func testAClockSetBackAndForwardAgainLeavesTheSessionWhereItWas() async throws {
        let store = try await makeStore()
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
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
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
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

    func testABreakFollowsTheClockToo() async throws {
        let store = try await makeStore()
        store.startTimer(page: "history", kind: .study)
        advance(store, by: minutes(45))
        store.pauseTimer()
        advance(store, by: minutes(5))
        setTime(store, by: -3_600)
        store.rollDayForwardIfNeeded()
        XCTAssertEqual(store.studyBreak?.length(now: store.now), minutes(5))
    }

    /// The clock changed while Tick was not running, so no reading saw it: only a start
    /// after now gives it away. The session keeps what it had run when Tick was last seen.
    func testAClockSetBackPastTheStartWhileTickWasAwayKeepsTheTimeSeenBefore() async throws {
        let remembered = RememberedSession()
        let database = try TaskDatabase.inMemory()
        var store = try await makeStore(database: database, session: remembered)
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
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
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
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
        let theirs = try XCTUnwrap(macs.b.store.startTimer(page: "math", kind: .homework))
        try await macs.sync()
        let ours = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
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
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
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
        let first = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
        store.noteTimerSeen()
        XCTAssertEqual(remembered.timerSeen?.sessionID, first.id)
        advance(store, by: 10)
        let second = try XCTUnwrap(store.startTimer(page: "math", kind: .study))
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
    /// sleeps, so it never reads less than the uptime that stops while the Mac sleeps, and
    /// agrees with `mach_continuous_time`, which counts sleep too, to within the few parts
    /// per million by which `CLOCK_MONOTONIC` keeps the wall clock's corrected rate (6 s in
    /// 18 days on this Mac). The clock is read, never waited on.
    ///
    /// On a Mac that has slept longer than that allowance since it started, a clock that
    /// stops during sleep, such as `CLOCK_UPTIME_RAW`, fails the last check.
    func testTheSystemClocksUptimeCountsSleepAndNeverGoesBack() {
        let clock = SystemClock()
        let awake = ProcessInfo.processInfo.systemUptime
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let first = clock.uptime
        let continuous = Double(mach_continuous_time()) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        let second = clock.uptime
        XCTAssertGreaterThanOrEqual(second, first, "never goes back")
        XCTAssertGreaterThanOrEqual(first, awake, "counts at least the time awake")
        XCTAssertEqual(first, continuous, accuracy: max(1, continuous * 1e-5), "counts the time asleep too, as mach_continuous_time does")
    }

    /// The moved start is this Mac's own until the session's next start and end go out:
    /// the other Mac shows the start it heard until the Stop, which carries the moved one.
    func testTheMovedStartReachesTheOtherMacWithTheStop() async throws {
        let macs = try await TwoMacs.make()
        let started = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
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
