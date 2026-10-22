import Foundation
import XCTest
@testable import TickCore

/// Fixing the record on one Mac: a session's class, kind, start and end changed, a session
/// deleted, and time added after the fact, each one undo step, and the rules every one of
/// them keeps (``TaskStore`` `+FixingTheRecord`). Every clock is injected.
@MainActor
final class FixingTheRecordTests: XCTestCase {
    private let undo: UndoManager = {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }()

    private func makeStore(clock: FixedClock = Fixtures.clock) async throws -> (TaskStore, TaskDatabase) {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: clock, database: database, writeQueue: WriteQueue(database: database))
        store.undoManager = undo
        try await store.load()
        return (store, database)
    }

    private func advance(_ store: TaskStore, by interval: TimeInterval) {
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = clock.advanced(by: interval)
    }

    /// `minutes` of study starting `start` minutes from now, already ended and synced in,
    /// as the other Mac's or an earlier day's: no undo step.
    @discardableResult
    private func ended(_ store: TaskStore, from start: Double, minutes: Double, page: String? = "history",
                       timedHere: Bool = true) -> StudySession {
        let begin = store.now.addingTimeInterval(start * 60)
        let session = StudySession(pageTag: page, kind: .study, startedAt: begin, endedAt: begin.addingTimeInterval(minutes * 60),
                                   createdAt: begin, updatedAt: begin, timedHere: timedHere)
        store.upsertSession(session)
        return session
    }

    /// The timer started `minutesAgo` minutes ago and running now, with the history cleared.
    private func running(_ store: TaskStore, since minutesAgo: Double) throws -> StudySession {
        advance(store, by: -minutesAgo * 60)
        let session = try XCTUnwrap(store.startTimer(page: "math", kind: .homework))
        advance(store, by: minutesAgo * 60)
        undo.removeAllActions()
        return session
    }

    // MARK: - An end never before its start

    func testAnEditNeverMakesASessionEndBeforeItStarts() async throws {
        let (store, _) = try await makeStore()
        let session = ended(store, from: -120, minutes: 45)
        var backwards = session
        backwards.endedAt = session.startedAt.addingTimeInterval(-60)
        XCTAssertEqual(store.refusal(forEditing: backwards), .endsBeforeStart)
        XCTAssertEqual(store.editSession(backwards), .endsBeforeStart)
        var late = session
        late.startedAt = try XCTUnwrap(session.endedAt).addingTimeInterval(60)
        XCTAssertEqual(store.editSession(late), .endsBeforeStart, "nor by moving its start past its end")
        XCTAssertEqual(store.sessions[session.id], session, "nothing changed")
        XCTAssertFalse(store.canUndo, "and nothing was recorded")
        XCTAssertEqual(store.addSession(page: nil, kind: .study, start: store.now.addingTimeInterval(-60),
                                        end: store.now.addingTimeInterval(-120)), .failure(.endsBeforeStart))
        XCTAssertEqual(store.sessions.count, 1)
    }

    // MARK: - A session whose times conflict

    /// A session whose end is not after its start, which no edit makes, is still found:
    /// one saved before a session's start and end synced as one unit, when two Macs'
    /// edits merged into one, or from a damaged line. Its day lists it by its start, it
    /// counts for no time, and it can be picked, given a class, given times that fit, and
    /// deleted, each one undo step.
    func testASessionWhoseTimesConflictIsListedCountsNothingAndCanBeFixedOrDeleted() async throws {
        let database = try TaskDatabase.inMemory()
        let tenForty = Fixtures.now.addingTimeInterval(-3 * 3_600)
        let inverted = StudySession(pageTag: "history", kind: .study, startedAt: tenForty,
                                    endedAt: tenForty.addingTimeInterval(-20 * 60), createdAt: tenForty, updatedAt: tenForty)
        let noLength = StudySession(pageTag: "math", kind: .homework, startedAt: tenForty.addingTimeInterval(-3_600),
                                    endedAt: tenForty.addingTimeInterval(-3_600), createdAt: tenForty, updatedAt: tenForty)
        try database.apply([.upsertSession(inverted, .local), .upsertSession(noLength, .local)])
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        store.undoManager = undo
        try await store.load()

        for session in [inverted, noLength] {
            XCTAssertTrue(session.hasConflictingTimes)
            XCTAssertTrue(store.studySessions(on: tenForty).contains { $0.id == session.id }, "listed on the day of its start")
            XCTAssertEqual(session.length(now: store.now), 0)
        }
        XCTAssertEqual(store.studyTime(in: .day(containing: tenForty)), 0, "it counts for no time")
        XCTAssertEqual(store.studyTime(in: .allTime), 0)
        XCTAssertFalse(store.studySessions(on: tenForty.addingTimeInterval(-86_400)).contains { $0.id == inverted.id },
                       "and on no other day")

        // Its class changes, the times left alone.
        var renamed = inverted
        renamed.pageTag = "chem"
        XCTAssertNil(store.editSession(renamed))
        XCTAssertEqual(store.sessions[inverted.id]?.pageTag, "chem")
        XCTAssertTrue(store.sessions[inverted.id]?.hasConflictingTimes ?? false, "a class change never moves its times")
        // Its end moved after its start fixes it, as one undo step.
        var fixed = try XCTUnwrap(store.sessions[inverted.id])
        fixed.endedAt = tenForty.addingTimeInterval(20 * 60)
        XCTAssertNil(store.editSession(fixed))
        XCTAssertEqual(undo.undoActionName, "Edit Session")
        XCTAssertEqual(store.studyTime(in: .day(containing: tenForty)), 20 * 60)
        store.undo()
        XCTAssertTrue(store.sessions[inverted.id]?.hasConflictingTimes ?? false)
        // A move that keeps it backwards is refused, as any edit that ends before it starts.
        var stillBackwards = try XCTUnwrap(store.sessions[inverted.id])
        stillBackwards.endedAt = tenForty.addingTimeInterval(-10 * 60)
        XCTAssertEqual(store.editSession(stillBackwards), .endsBeforeStart)

        store.deleteSession(noLength.id)
        XCTAssertNil(store.sessions[noLength.id])
        XCTAssertEqual(undo.undoActionName, "Delete Session")
        store.undo()
        XCTAssertEqual(store.sessions[noLength.id], noLength)
        store.redo()
        try await store.flush()
        XCTAssertEqual(Set(try database.loadSessions().map(\.id)), [inverted.id], "deleted on disk too")
    }

    // MARK: - Never overlapping the running session

    func testAnEditOrAddedTimeNeverOverlapsTheRunningSession() async throws {
        let (store, _) = try await makeStore()
        let timer = try running(store, since: 40)
        let earlier = ended(store, from: -120, minutes: 45)

        var onto = earlier
        onto.endedAt = timer.startedAt.addingTimeInterval(60)
        XCTAssertEqual(store.editSession(onto), .overlaps(timer))
        var moved = earlier
        moved.startedAt = store.now.addingTimeInterval(-30 * 60)
        moved.endedAt = store.now.addingTimeInterval(-10 * 60)
        XCTAssertEqual(store.editSession(moved), .overlaps(timer), "nor moved inside it")
        XCTAssertEqual(store.addSession(page: nil, kind: .study, start: timer.startedAt.addingTimeInterval(-600),
                                        end: timer.startedAt.addingTimeInterval(300)), .failure(.overlaps(timer)))
        XCTAssertEqual(store.sessions[earlier.id], earlier)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertFalse(store.canUndo)

        // Ending as it starts is no overlap, as a Pause and a Resume meet.
        var meets = earlier
        meets.endedAt = timer.startedAt
        XCTAssertNil(store.editSession(meets))
        XCTAssertEqual(store.sessions[earlier.id]?.endedAt, timer.startedAt)
        if case .failure(let refusal) = store.addSession(page: nil, kind: .study, start: timer.startedAt.addingTimeInterval(-3 * 3_600),
                                                         end: timer.startedAt.addingTimeInterval(-2 * 3_600)) {
            XCTFail("time before the running session is added: \(refusal)")
        }
    }

    /// Moving the running session's start back over another session counts that time twice
    /// on this Mac, so it is refused too, naming the session it would overlap.
    func testTheRunningSessionsStartIsNeverMovedOntoAnotherSession() async throws {
        let (store, _) = try await makeStore()
        let timer = try running(store, since: 40)
        let before = ended(store, from: -90, minutes: 30)
        var back = timer
        back.startedAt = store.now.addingTimeInterval(-75 * 60)
        XCTAssertEqual(store.editSession(back), .overlaps(before))
        back.startedAt = try XCTUnwrap(before.endedAt)
        XCTAssertNil(store.editSession(back), "to where the other ends is fine")
        XCTAssertEqual(store.runningSession?.startedAt, before.endedAt)
        XCTAssertTrue(store.runningSession?.isRunning ?? false)
    }

    /// Sessions that already overlap, as when both Macs timed at once, which the plan
    /// allows, may keep doing so: their class and kind change, and they may overlap less,
    /// but an edit never makes them overlap more.
    func testSessionsThatAlreadyOverlapMayStaySoButNeverOverlapMore() async throws {
        let (store, _) = try await makeStore()
        let timer = try running(store, since: 40)
        let otherMac = ended(store, from: -60, minutes: 30, page: "chem", timedHere: false)

        var renamed = otherMac
        renamed.pageTag = "biology"
        renamed.kind = .homework
        XCTAssertNil(store.editSession(renamed))
        var more = try XCTUnwrap(store.sessions[otherMac.id])
        more.endedAt = timer.startedAt.addingTimeInterval(20 * 60)
        XCTAssertEqual(store.editSession(more), .overlaps(timer))
        var less = try XCTUnwrap(store.sessions[otherMac.id])
        less.endedAt = timer.startedAt.addingTimeInterval(5 * 60)
        XCTAssertNil(store.editSession(less))
        XCTAssertEqual(store.sessions[otherMac.id]?.endedAt, timer.startedAt.addingTimeInterval(5 * 60))
    }

    // MARK: - The running session

    func testTheRunningSessionsStartClassAndKindChangeButOnlyTheTimerEndsIt() async throws {
        let (store, _) = try await makeStore()
        let timer = try running(store, since: 40)
        var edited = timer
        edited.pageTag = "history"
        edited.kind = .study
        edited.startedAt = store.now.addingTimeInterval(-55 * 60)
        XCTAssertNil(store.editSession(edited))
        let shown = try XCTUnwrap(store.runningSession, "still running here")
        XCTAssertEqual(shown.id, timer.id)
        XCTAssertEqual(shown.pageTag, "history")
        XCTAssertEqual(shown.startedAt, store.now.addingTimeInterval(-55 * 60))

        var stopped = shown
        stopped.endedAt = store.now
        XCTAssertEqual(store.editSession(stopped), .endsTheRunningSession)
        var later = shown
        later.startedAt = store.now.addingTimeInterval(60)
        XCTAssertEqual(store.editSession(later), .startsAfterNow)
        XCTAssertEqual(store.runningSession, shown)

        // An ended session never runs again.
        store.stopTimer()
        var reopened = try XCTUnwrap(store.sessions[timer.id])
        reopened.endedAt = nil
        XCTAssertEqual(store.editSession(reopened), .reopens)
    }

    // MARK: - Too short, and only time that has passed

    func testAnEditOrAddedTimeShorterThanThirtySecondsIsRefusedAndThirtyIsKept() async throws {
        let (store, _) = try await makeStore()
        let session = ended(store, from: -120, minutes: 45)
        var short = session
        short.endedAt = session.startedAt.addingTimeInterval(29)
        XCTAssertEqual(store.editSession(short), .tooShort)
        short.endedAt = session.startedAt
        XCTAssertEqual(store.editSession(short), .tooShort, "a session of no length is too short")
        short.endedAt = session.startedAt.addingTimeInterval(StudySession.shortest)
        XCTAssertNil(store.editSession(short), "30 seconds is kept, as when the timer ends one")
        let start = store.now.addingTimeInterval(-600)
        XCTAssertEqual(store.addSession(page: nil, kind: .study, start: start, end: start.addingTimeInterval(29)), .failure(.tooShort))
    }

    func testOnlyTimeThatHasPassedIsRecorded() async throws {
        let (store, _) = try await makeStore()
        let session = ended(store, from: -60, minutes: 30)
        var future = session
        future.endedAt = store.now.addingTimeInterval(60)
        XCTAssertEqual(store.editSession(future), .endsAfterNow)
        XCTAssertEqual(store.addSession(page: nil, kind: .study, start: store.now.addingTimeInterval(-600),
                                        end: store.now.addingTimeInterval(60)), .failure(.endsAfterNow))
        future.endedAt = store.now
        XCTAssertNil(store.editSession(future), "up to now is fine")
    }

    /// A session's class and kind can always be changed: the time rules look only at a
    /// start or an end that changes, so one the other Mac recorded with its clock ahead
    /// takes a new class.
    func testAClassOrKindChangeIsNeverRefusedForTheTimesItLeavesAlone() async throws {
        let (store, _) = try await makeStore()
        let ahead = ended(store, from: 10, minutes: 0.25, timedHere: false)
        var renamed = ahead
        renamed.pageTag = "math"
        renamed.kind = .homework
        XCTAssertNil(store.editSession(renamed))
        XCTAssertEqual(store.sessions[ahead.id]?.pageTag, "math")
        var notATag = ahead
        notATag.pageTag = "Not a tag"
        XCTAssertEqual(store.editSession(notATag), .notAClass)
        let missing = StudySession(kind: .study, startedAt: Fixtures.now, createdAt: Fixtures.now, updatedAt: Fixtures.now)
        XCTAssertEqual(store.editSession(missing), .gone)
    }

    // MARK: - One undo step each

    func testEachEditAddAndDeleteIsOneUndoStep() async throws {
        let (store, database) = try await makeStore()
        let session = ended(store, from: -120, minutes: 45)
        var edited = session
        edited.pageTag = "math"
        edited.kind = .homework
        edited.startedAt = session.startedAt.addingTimeInterval(-15 * 60)
        edited.endedAt = session.endedAt?.addingTimeInterval(10 * 60)
        XCTAssertNil(store.editSession(edited))
        XCTAssertEqual(undo.undoActionName, "Edit Session")
        store.undo()
        XCTAssertEqual(store.sessions[session.id], session, "one undo puts every field back")
        XCTAssertFalse(store.canUndo)
        store.redo()
        XCTAssertEqual(store.sessions[session.id]?.endedAt, edited.endedAt)
        XCTAssertEqual(store.sessions[session.id]?.pageTag, "math")

        let start = store.now.addingTimeInterval(-6 * 3_600)
        let added = try store.addSession(page: "chem", kind: .study, start: start, end: start.addingTimeInterval(50 * 60)).get()
        XCTAssertEqual(undo.undoActionName, "Add Time")
        XCTAssertFalse(added.timedHere, "no Mac's timer timed it")
        XCTAssertNil(store.runningSession)
        store.undo()
        XCTAssertNil(store.sessions[added.id])
        store.redo()
        XCTAssertEqual(store.sessions[added.id], added)

        store.deleteSession(added.id)
        XCTAssertEqual(undo.undoActionName, "Delete Session")
        store.undo()
        XCTAssertEqual(store.sessions[added.id], added)
        try await store.flush()
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: try database.loadSessions().map { ($0.id, $0) }), store.sessions)
    }

    /// Time added across midnight counts on both days, as a timed session does.
    func testTimeAddedAcrossMidnightCountsOnBothDays() async throws {
        let (store, _) = try await makeStore()
        let calendar = Fixtures.calendar
        let monday = calendar.startOfDay(for: Fixtures.date(2026, 9, 21))
        let start = monday.addingTimeInterval(-30 * 60)
        guard case .success = store.addSession(page: "history", kind: .homework, start: start, end: monday.addingTimeInterval(40 * 60))
        else { return XCTFail("Sunday 11:30 PM to Monday 12:40 AM is added") }
        XCTAssertEqual(store.studyTime(in: .day(containing: start)), 30 * 60)
        XCTAssertEqual(store.studyTime(in: .day(containing: monday)), 40 * 60)
    }

    // MARK: - Deleting the running session

    func testDeletingTheRunningSessionLeavesTheTimerIdleAndUndoBringsItBackRunning() async throws {
        let (store, _) = try await makeStore()
        let timer = try running(store, since: 40)
        store.deleteSession(timer.id)
        XCTAssertEqual(store.studyTimer, .idle)
        store.undo()
        XCTAssertEqual(store.studyTimer, .running(timer))
    }

    // MARK: - A session no Mac is timing

    /// Without sync every session was made here, so a running session this Mac is not
    /// timing, as from a database put back from a copy, is timed by no Mac; it counts on
    /// until it is given an end, which an edit may do, and then it is an ended session
    /// like any other.
    func testWithoutSyncARunningSessionThisMacIsNotTimingIsTimedByNoMacAndCanBeEnded() async throws {
        let (store, _) = try await makeStore()
        let start = store.now.addingTimeInterval(-3 * 3_600)
        let orphan = StudySession(pageTag: "history", kind: .study, startedAt: start, createdAt: start, updatedAt: start)
        store.upsertSession(orphan)
        XCTAssertTrue(store.isTimedByNoMac(orphan))
        XCTAssertEqual(store.studyTimer, .idle, "no timer here is running it")
        let timer = try XCTUnwrap(store.startTimer(page: nil, kind: .study))
        XCTAssertFalse(store.isTimedByNoMac(timer), "this Mac's timer times its own")
        XCTAssertTrue(store.isTimedByNoMac(orphan))

        var ended = orphan
        ended.endedAt = start.addingTimeInterval(2 * 3_600)
        XCTAssertNil(store.editSession(ended))
        XCTAssertFalse(store.isTimedByNoMac(try XCTUnwrap(store.sessions[orphan.id])))
        XCTAssertEqual(store.runningSession?.id, timer.id, "the timer's own session runs on")
        XCTAssertEqual(store.studyTime(in: .day(containing: start)), 2 * 3_600, "and the orphan counts only its two hours")
    }
}
