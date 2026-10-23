import Foundation
import GRDB
import XCTest
@testable import TickCore

/// Study sessions on one Mac: starting, ending, editing and deleting them through
/// commands with undo, at most one running on this Mac, a session shorter than 30 seconds
/// discarded when it ends, and a running session surviving a relaunch from the same
/// start. Every clock is injected; nothing waits for real time to pass.
@MainActor
final class StudySessionTests: XCTestCase {
    /// The store holds its undo manager weakly; the test keeps it.
    private let undo: UndoManager = {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }()

    private func makeStore(clock: FixedClock = Fixtures.clock) throws -> (TaskStore, TaskDatabase) {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: clock, database: database, writeQueue: WriteQueue(database: database))
        store.undoManager = undo
        return (store, database)
    }

    private func advance(_ store: TaskStore, by interval: TimeInterval) {
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = clock.advanced(by: interval)
    }

    private func onDisk(_ database: TaskDatabase) throws -> [UUID: StudySession] {
        Dictionary(uniqueKeysWithValues: try database.loadSessions().map { ($0.id, $0) })
    }

    // MARK: - Starting

    func testStartingRecordsASessionRunningFromNowAsThisMacs() async throws {
        let (store, database) = try makeStore()
        try await store.load()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        XCTAssertEqual(started.pageTag, "history")
        XCTAssertEqual(started.startedAt, Fixtures.now)
        XCTAssertNil(started.endedAt)
        XCTAssertTrue(started.timedHere)
        XCTAssertEqual(store.runningSession, started)
        XCTAssertEqual(store.sessions, [started.id: started])
        try await store.flush()
        XCTAssertEqual(try onDisk(database), [started.id: started])

        XCTAssertNil(store.startTimer(page: "History"), "a class is a page's tag")
        XCTAssertNil(store.startTimer(page: "#history"))
        XCTAssertEqual(store.sessions.count, 1)
        let unfiled = try XCTUnwrap(store.startTimer(page: nil))
        XCTAssertNil(unfiled.pageTag, "no class")
    }

    // MARK: - One running session per Mac

    func testStartingWhileOneRunsEndsItFirstAsOneUndoStep() async throws {
        let (store, database) = try makeStore()
        try await store.load()
        let first = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: 25 * 60)
        let second = try XCTUnwrap(store.startTimer(page: "math"))

        XCTAssertEqual(store.sessions[first.id]?.endedAt, Fixtures.now.addingTimeInterval(25 * 60), "ended where the next began")
        XCTAssertEqual(store.runningSession?.id, second.id)
        XCTAssertEqual(store.sessions.values.filter(\.isRunning).map(\.id), [second.id], "one running")
        XCTAssertEqual(store.undoManager?.undoActionName, "Start Timer")

        store.undo()
        XCTAssertNil(store.sessions[second.id])
        XCTAssertEqual(store.sessions[first.id], first, "running again, from its own start, in one undo")
        XCTAssertEqual(store.runningSession?.id, first.id)

        store.redo()
        XCTAssertEqual(store.sessions[first.id]?.endedAt, Fixtures.now.addingTimeInterval(25 * 60))
        XCTAssertEqual(store.runningSession?.id, second.id)
        XCTAssertEqual(store.runningSession?.startedAt, second.startedAt)
        try await store.flush()
        XCTAssertEqual(try onDisk(database), store.sessions)
    }

    func testNothingStartsBeforeTheSessionRunningSinceLastLaunchHasLoaded() async throws {
        let database = try TaskDatabase.inMemory()
        let earlier = StudySession(pageTag: "history", startedAt: Fixtures.now.addingTimeInterval(-3_600),
                                   createdAt: Fixtures.now.addingTimeInterval(-3_600), updatedAt: Fixtures.now.addingTimeInterval(-3_600),
                                   timedHere: true)
        try database.apply([.upsertSession(earlier, .local)])
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        XCTAssertNil(store.startTimer(page: "math"), "the running session is not in memory yet")

        try await store.load()
        let next = try XCTUnwrap(store.startTimer(page: "math"))
        XCTAssertEqual(store.sessions[earlier.id]?.endedAt, Fixtures.now, "the one running since last launch ends first")
        XCTAssertEqual(store.sessions.values.filter(\.isRunning).map(\.id), [next.id])
    }

    func testAnotherMacsRunningSessionIsNeverEndedHere() async throws {
        let (store, _) = try makeStore()
        try await store.load()
        let theirs = StudySession(pageTag: "history", startedAt: Fixtures.now.addingTimeInterval(-3_600),
                                  createdAt: Fixtures.now.addingTimeInterval(-3_600), updatedAt: Fixtures.now)
        store.upsertSession(theirs)
        XCTAssertNil(store.runningSession, "the other Mac's timer, not this one's")

        let mine = try XCTUnwrap(store.startTimer(page: "math"))
        advance(store, by: 600)
        XCTAssertEqual(store.sessions[theirs.id], theirs, "both run: each Mac times its own work")
        store.stopTimer()
        XCTAssertNotNil(store.sessions[mine.id]?.endedAt)
        XCTAssertEqual(store.sessions[theirs.id], theirs)
    }

    /// The menu bar shows ``TaskStore/runningSession``, and must hear a session start when
    /// none was running and hear it stop.
    func testAViewReadingTheRunningSessionHearsItStartAndStop() async throws {
        let (store, _) = try makeStore()
        try await store.load()
        XCTAssertTrue(heardChange(to: store) { _ = store.startTimer(page: "history") }, "a start")
        advance(store, by: 600)
        XCTAssertTrue(heardChange(to: store) { store.stopTimer() }, "an end")
    }

    /// Whether `work` changed something a read of `store.runningSession` depends on.
    private func heardChange(to store: TaskStore, _ work: () -> Void) -> Bool {
        let heard = Heard()
        withObservationTracking {
            _ = store.runningSession
        } onChange: {
            heard.value = true
        }
        work()
        return heard.value
    }

    // MARK: - A short session is discarded

    func testASessionShorterThanThirtySecondsIsDiscardedWhenItEnds() async throws {
        let (store, database) = try makeStore()
        try await store.load()
        let misClick = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: 29.9)
        store.stopTimer()
        XCTAssertEqual(store.sessions, [:], "no trace")
        try await store.flush()
        XCTAssertEqual(try onDisk(database), [:])

        store.undo()
        XCTAssertEqual(store.sessions, [misClick.id: misClick], "undo brings it back running from its start")
        XCTAssertEqual(store.runningSession, misClick)
        store.redo()
        XCTAssertEqual(store.sessions, [:])
    }

    func testASessionOfThirtySecondsIsKept() async throws {
        let (store, _) = try makeStore()
        try await store.load()
        let session = try XCTUnwrap(store.startTimer(page: nil))
        advance(store, by: StudySession.shortest)
        store.stopTimer()
        XCTAssertEqual(store.sessions[session.id]?.endedAt, Fixtures.now.addingTimeInterval(30))
        XCTAssertNil(store.runningSession)
        XCTAssertEqual(store.undoManager?.undoActionName, "Stop Timer")
    }

    func testStartingAgainWithinSecondsDiscardsTheSessionItEnds() async throws {
        let (store, _) = try makeStore()
        try await store.load()
        let misClick = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: 5)
        let meant = try XCTUnwrap(store.startTimer(page: "history"))
        XCTAssertEqual(Array(store.sessions.keys), [meant.id])
        store.undo()
        XCTAssertEqual(store.sessions, [misClick.id: misClick])
    }

    // MARK: - A running session survives a relaunch

    func testARunningSessionSurvivesARelaunchWithItsStartUnchanged() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tick-sessions-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("tasks.sqlite")

        // Started late in the evening, then Tick quits.
        let evening = Fixtures.date(2026, 9, 22, 23, 40)
        var database = try TaskDatabase.open(at: url, now: evening)
        var store = TaskStore(clock: FixedClock(now: evening, calendar: Fixtures.calendar), database: database,
                              writeQueue: WriteQueue(database: database))
        try await store.load()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        try await store.flush()
        try database.close()

        // Relaunched after midnight, in another timezone.
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        let later = evening.addingTimeInterval(2 * 3_600 + 5 * 60)
        database = try TaskDatabase.open(at: url, now: later)
        defer { try? database.close() }
        store = TaskStore(clock: FixedClock(now: later, calendar: berlin), database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        let running = try XCTUnwrap(store.runningSession, "still running")
        XCTAssertEqual(running, started, "the same session, from the same start")

        store.stopTimer()
        let ended = try XCTUnwrap(store.sessions[started.id])
        XCTAssertEqual(ended.endedAt, later)
        XCTAssertEqual(ended.endedAt?.timeIntervalSince(ended.startedAt), 2 * 3_600 + 5 * 60, "every second of it, across midnight")
        try await store.flush()
        XCTAssertEqual(try database.loadSessions(), [ended])
    }

    // MARK: - Editing and deleting

    func testAnEditChangesOnlyWhatChangedAsOneUndoStep() async throws {
        let (store, database) = try makeStore()
        try await store.load()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: 45 * 60)
        store.stopTimer()
        let ended = try XCTUnwrap(store.sessions[started.id])

        var edited = ended
        edited.pageTag = "math"
        edited.startedAt = ended.startedAt.addingTimeInterval(-15 * 60)
        XCTAssertNil(store.editSession(edited))
        let shown = try XCTUnwrap(store.sessions[started.id])
        XCTAssertEqual(shown.pageTag, "math")
        XCTAssertEqual(shown.startedAt, ended.startedAt.addingTimeInterval(-15 * 60))
        XCTAssertEqual(shown.endedAt, ended.endedAt)
        XCTAssertTrue(shown.timedHere, "an edit never changes whose timer it was")
        XCTAssertEqual(store.undoManager?.undoActionName, "Edit Session")

        store.undo()
        XCTAssertEqual(store.sessions[started.id]?.pageTag, "history")
        XCTAssertEqual(store.sessions[started.id]?.startedAt, ended.startedAt)
        try await store.flush()
        XCTAssertEqual(try onDisk(database), store.sessions)
    }

    func testAnEditCannotEndBeforeItStartsNorStartOrEndASession() async throws {
        let (store, _) = try makeStore()
        try await store.load()
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: 3_600)
        store.stopTimer()
        let ended = try XCTUnwrap(store.sessions[started.id])
        let running = try XCTUnwrap(store.startTimer(page: nil))

        var backwards = ended
        backwards.endedAt = ended.startedAt.addingTimeInterval(-60)
        var reopened = ended
        reopened.endedAt = nil
        var stopped = running
        stopped.endedAt = Fixtures.now.addingTimeInterval(3_600 + 60)
        var notATag = ended
        notATag.pageTag = "Not a tag"
        let missing = StudySession(startedAt: Fixtures.now, createdAt: Fixtures.now, updatedAt: Fixtures.now)
        for edit in [backwards, reopened, stopped, notATag, missing] {
            XCTAssertNotNil(store.editSession(edit))
        }
        XCTAssertEqual(store.sessions[started.id], ended)
        XCTAssertEqual(store.runningSession, running)
        XCTAssertEqual(store.undoManager?.undoActionName, "Start Timer", "nothing recorded")
    }

    func testDeletingASessionIsOneUndoStepAndTheRunningOneComesBackRunning() async throws {
        let (store, database) = try makeStore()
        try await store.load()
        let running = try XCTUnwrap(store.startTimer(page: "history"))
        advance(store, by: 600)
        store.deleteSession(running.id)
        XCTAssertNil(store.runningSession)
        XCTAssertEqual(store.sessions, [:])
        XCTAssertEqual(store.undoManager?.undoActionName, "Delete Session")
        try await store.flush()
        XCTAssertEqual(try onDisk(database), [:])

        store.undo()
        XCTAssertEqual(store.runningSession, running, "back, running from the same start")
        try await store.flush()
        XCTAssertEqual(try onDisk(database), [running.id: running])
    }

    // MARK: - Storage

    func testEverySessionColumnSurvivesTheDatabase() throws {
        let database = try TaskDatabase.inMemory()
        let ended = StudySession(pageTag: "japan-trip", startedAt: Date(timeIntervalSince1970: 1_790_000_000.25),
                                 endedAt: Date(timeIntervalSince1970: 1_790_002_700.5), createdAt: Date(timeIntervalSince1970: 1_790_000_000.25),
                                 updatedAt: Date(timeIntervalSince1970: 1_790_002_701), timedHere: true)
        let running = StudySession(startedAt: Date(timeIntervalSince1970: 1_790_009_000),
                                   createdAt: Date(timeIntervalSince1970: 1_790_009_000), updatedAt: Date(timeIntervalSince1970: 1_790_009_000))
        try database.apply([.upsertSession(ended, .created), .upsertSession(running, .local)])
        XCTAssertEqual(Set(try database.loadSessions()), [ended, running])
        try database.apply([.deleteSession(id: ended.id)])
        XCTAssertEqual(try database.loadSessions(), [running])
    }

    /// Joseph: "it'll just be a timer for length of time spent on a class". A session is a
    /// class, a start and an end: no kind in the model, the table or the sync fields, beside
    /// only the bookkeeping every row has.
    func testASessionHoldsOnlyAClassAStartAndAnEnd() throws {
        let session = StudySession(pageTag: "history", startedAt: Fixtures.now, endedAt: Fixtures.now.addingTimeInterval(600),
                                   createdAt: Fixtures.now, updatedAt: Fixtures.now)
        XCTAssertEqual(Mirror(reflecting: session).children.map(\.label),
                       ["id", "pageTag", "startedAt", "endedAt", "createdAt", "updatedAt", "timedHere"])
        XCTAssertEqual(SessionField.allCases, [.page, .startedAt, .endedAt, .createdAt], "what syncs")

        let database = try TaskDatabase.inMemory()
        let columns = try database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('study_session') ORDER BY cid")
        }
        XCTAssertEqual(columns, ["id", "page_tag", "started_at", "ended_at", "created_at", "updated_at", "timed_here"])
    }

    /// A database an earlier, unreleased build of this branch wrote has `v4_sessions`
    /// applied with a `kind TEXT NOT NULL` column this build never fills, so every session
    /// it saved would fail, and take the task edits written beside it down with it. Such a
    /// database is refused at open, with a reason, and nothing is written to it: no
    /// migration, no backup, no row.
    func testADatabaseWhoseSessionsHaveAKindIsRefusedAndLeftUntouched() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tick-stale-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("tasks.sqlite")
        do {
            let database = try TaskDatabase.open(at: url, now: Fixtures.now)
            try database.apply([.upsert(Fixtures.task(title: "read chapter 5"), .created)])
            // The shape the earlier build wrote, with a session in it.
            try database.writer.write { db in
                try db.execute(sql: "DROP TABLE study_session")
                try db.execute(sql: """
                    CREATE TABLE study_session (
                        id TEXT PRIMARY KEY NOT NULL, page_tag TEXT, kind TEXT NOT NULL, started_at REAL NOT NULL,
                        ended_at REAL, created_at REAL NOT NULL, updated_at REAL NOT NULL, timed_here INTEGER NOT NULL DEFAULT 0
                    ) STRICT
                    """)
                try db.execute(sql: "INSERT INTO study_session VALUES ('x', NULL, 'homework', 1, 2, 1, 2, 0)")
            }
        }
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        func schema() throws -> [String] {
            try DatabaseQueue(path: url.path).read {
                try String.fetchAll($0, sql: "SELECT type || ' ' || name FROM sqlite_master ORDER BY name")
                    + String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
            }
        }
        let schemaBefore = try schema()

        XCTAssertThrowsError(try TaskDatabase.open(at: url, now: Fixtures.now)) { error in
            XCTAssertEqual(error as? TaskDatabaseError, .staleStudySessions)
            XCTAssertTrue("\(error)".contains("earlier build"), "\(error)")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), before, "no backup or other file")
        XCTAssertEqual(try schema(), schemaBefore, "no table, index or migration changed")
        let queue = try DatabaseQueue(path: url.path)
        let kinds = try queue.read { try String.fetchAll($0, sql: "SELECT kind FROM study_session") }
        XCTAssertEqual(kinds, ["homework"], "the session is left as it was")
        XCTAssertEqual(try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM tasks") }, 1, "and the tasks too")
    }

    func testTheSessionTableIsStrict() throws {
        let database = try TaskDatabase.inMemory()
        XCTAssertThrowsError(try database.writer.write { db in
            try db.execute(sql: """
                INSERT INTO study_session (id, started_at, created_at, updated_at) VALUES ('x', 'noon', 1, 1)
                """)
        })
    }
}

/// What an observation callback heard.
private final class Heard: @unchecked Sendable {
    var value = false
}
