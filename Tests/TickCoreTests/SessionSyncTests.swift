import Foundation
import GRDB
import XCTest
@testable import TickCore

/// Study sessions as the third sync subject: their line and snapshot format, the outbox
/// and the records, undo and redo with sync on, and Joseph's rules for sessions on two
/// Macs: each Mac times its own work, and both count.
@MainActor
final class SessionSyncTests: XCTestCase {
    private let device = SyncDeviceID(rawValue: "mac-a")
    private let sessionID = UUID(uuidString: "3C1D0000-0000-4000-8000-000000000001") ?? UUID()

    private func stamp(_ wall: Int64) -> SyncStamp {
        SyncStamp(wall: wall, counter: 0, device: device)
    }

    private func line(_ entry: SyncEntry, seq: Int64 = 1) throws -> String {
        String(decoding: try SyncWire.encode(SyncEnvelope(entry: entry, generation: "g", seq: seq)), as: UTF8.self)
    }

    private func decode(_ line: String) -> SyncWire.Line {
        SyncWire.decode(Data(line.utf8))
    }

    private func advance(_ mac: SimulatedMac, by interval: TimeInterval) {
        mac.advance(by: interval)
    }

    // MARK: - The line format

    func testEverySessionOpSurvivesTheLineFormat() throws {
        let session = StudySession(id: sessionID, pageTag: "history", kind: .homework, startedAt: Fixtures.now,
                                   endedAt: Fixtures.now.addingTimeInterval(2_700), createdAt: Fixtures.now, updatedAt: Fixtures.now)
        var actions: [SessionOp.Action] = SessionField.allCases.map { .set($0, $0.value(of: session)) }
        actions += [.set(.page, .null), .set(.endedAt, .null), .set(.kind, .text("study")), .delete, .undelete]
        for (offset, action) in actions.enumerated() {
            let entry = SyncEntry.session(SessionOp(sessionID: sessionID, action: action, stamp: stamp(Int64(offset))))
            let encoded = try line(entry, seq: Int64(offset + 1))
            XCTAssertTrue(encoded.contains(#""subject":"session""#), encoded)
            XCTAssertTrue(encoded.contains(#""session":"3C1D0000-0000-4000-8000-000000000001""#), encoded)
            XCTAssertTrue(encoded.contains(#""v":3"#), encoded)
            XCTAssertFalse(encoded.contains(#""task""#), encoded)
            XCTAssertFalse(encoded.contains(#""page":""#), encoded)
            guard case .op(let decoded) = decode(String(encoded.dropLast())) else { return XCTFail("did not read: \(encoded)") }
            XCTAssertEqual(decoded.entry, entry)
        }
    }

    func testAnUnknownSessionFieldOrOpStopsTheReader() {
        let field = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"subject":"session","session":"3C1D0000-0000-4000-8000-000000000001","v":3,"wall":1,"field":"mood","value":"calm"}"#
        XCTAssertEqual(decode(field), .unsupported("field mood"))
        let op = #"{"count":0,"device":"d","gen":"g","op":"pause","seq":1,"subject":"session","session":"3C1D0000-0000-4000-8000-000000000001","v":3,"wall":1}"#
        XCTAssertEqual(decode(op), .unsupported("op pause"))
    }

    func testSessionLinesNoTickWroteAreSkipped() {
        let id = "3C1D0000-0000-4000-8000-000000000001"
        let lines = [
            // Sessions arrived with format 3.
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"session","session":"\#(id)","v":2,"wall":1}"#,
            // No id, not an id, or another subject's key too.
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"session","v":3,"wall":1}"#,
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"session","session":"history","v":3,"wall":1}"#,
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"session","session":"\#(id)","task":"\#(id)","v":3,"wall":1}"#,
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"session","session":"\#(id)","page":"history","v":3,"wall":1}"#,
            // A value its field cannot hold.
            #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"subject":"session","session":"\#(id)","v":3,"wall":1,"field":"kind","value":"reading"}"#,
            #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"subject":"session","session":"\#(id)","v":3,"wall":1,"field":"page","value":"History"}"#,
            #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"subject":"session","session":"\#(id)","v":3,"wall":1,"field":"startedAt","value":null}"#,
            // A task line naming a session.
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"session":"\#(id)","task":"\#(id)","v":3,"wall":1}"#,
        ]
        for line in lines {
            guard case .malformed = decode(line) else { return XCTFail("read as more than malformed: \(line)") }
        }
    }

    // MARK: - Snapshots

    func testASnapshotCarriesSessionsAndAFormatTwoSnapshotHasNone() throws {
        var state = SyncState()
        let session = StudySession(id: sessionID, pageTag: "history", kind: .study, startedAt: Fixtures.now,
                                   createdAt: Fixtures.now, updatedAt: Fixtures.now)
        for (offset, field) in SessionField.allCases.enumerated() {
            state.apply(SessionOp(sessionID: sessionID, action: .set(field, field.value(of: session)), stamp: stamp(Int64(offset))))
        }
        let gone = UUID()
        state.apply(SessionOp(sessionID: gone, action: .set(.kind, .text("study")), stamp: stamp(10)))
        state.apply(SessionOp(sessionID: gone, action: .delete, stamp: stamp(11)))
        let snapshot = SyncSnapshot(device: device, covers: [:], records: [:], sessions: state.sessions)
        let encoded = try SyncFiles.encode(snapshot)
        XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains(#""sessions":{"#))
        guard case .value(let back) = SyncFiles.decodeSnapshot(encoded) else { return XCTFail("did not read back") }
        XCTAssertEqual(back, snapshot)
        XCTAssertTrue(back.sessions[gone]?.isDeleted ?? false, "a deleted session keeps its record")
        XCTAssertEqual(back.sessions[sessionID]?.syncedSession(id: sessionID, updatedAt: Fixtures.now, timedHere: false), session)

        let none = try SyncFiles.encode(SyncSnapshot(device: device, covers: [:], records: [:]))
        XCTAssertFalse(String(decoding: none, as: UTF8.self).contains("sessions"), "left out when there are none")
        let formatTwo = Data(#"{"v":2,"device":"mac-b","covers":{},"records":{},"pages":{}}"#.utf8)
        guard case .value(let old) = SyncFiles.decodeSnapshot(formatTwo) else { return XCTFail("a format 2 snapshot did not read") }
        XCTAssertEqual(old.sessions, [:])

        let unknownField = Data(#"{"v":3,"device":"mac-b","covers":{},"records":{},"sessions":{"3C1D0000-0000-4000-8000-000000000001":{"fields":{"mood":{"value":"calm","wall":1,"count":0,"device":"mac-b"}}}}}"#.utf8)
        guard case .unsupported = SyncFiles.decodeSnapshot(unknownField) else { return XCTFail("an unknown session field must stop") }
        let notAnID = Data(#"{"v":3,"device":"mac-b","covers":{},"records":{},"sessions":{"history":{"fields":{}}}}"#.utf8)
        guard case .malformed = SyncFiles.decodeSnapshot(notAnID) else { return XCTFail("a session that is not an id must be skipped") }
    }

    // MARK: - The store, the outbox and the records

    private func syncingStore() async throws -> (TaskStore, TaskDatabase, UndoManager) {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        try await store.load()
        try await store.startSync(SyncReplica(device: device))
        try await store.flush()
        return (store, database, undo)
    }

    /// The outbox's session ops since `start`, as `field` or `delete` / `undelete`.
    private func sessionOps(_ database: TaskDatabase, from start: Int = 0) throws -> [String] {
        try database.loadOutbox().dropFirst(start).compactMap(\.sessionOp).map { op in
            switch op.action {
            case .set(let field, _): field.rawValue
            case .delete: "delete"
            case .undelete: "undelete"
            }
        }
    }

    func testEachIntentSendsExactlyWhatItChanged() async throws {
        let (store, database, undo) = try await syncingStore()
        defer { withExtendedLifetime(undo) {} }
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
        try await store.flush()
        XCTAssertEqual(try sessionOps(database), SessionField.sendOrder.map(\.rawValue), "a start sends the whole session")

        var mark = try database.loadOutbox().count
        store.clock = Fixtures.clock.advanced(by: 3_600)
        store.stopTimer()
        try await store.flush()
        XCTAssertEqual(try sessionOps(database, from: mark), ["endedAt"])

        mark = try database.loadOutbox().count
        var edited = try XCTUnwrap(store.sessions[started.id])
        edited.kind = .homework
        store.editSession(edited)
        try await store.flush()
        XCTAssertEqual(try sessionOps(database, from: mark), ["kind"])

        mark = try database.loadOutbox().count
        store.deleteSession(started.id)
        store.undo()
        try await store.flush()
        XCTAssertEqual(try sessionOps(database, from: mark), ["delete", "undelete"])

        // The records saved beside the rows are the merged state, and read back as it.
        XCTAssertEqual(try database.loadSyncState().sessions, store.syncReplica?.state.sessions)
        XCTAssertEqual(try recordSubjects(database), ["session"])
    }

    /// Synchronous, so GRDB's own async `read` is not picked inside an async test.
    private func recordSubjects(_ database: TaskDatabase) throws -> [String] {
        try database.writer.read { try String.fetchAll($0, sql: "SELECT DISTINCT subject FROM sync_record") }
    }

    func testStartingSyncSeedsTheSessionsAlreadyHere() async throws {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        let session = try XCTUnwrap(store.startTimer(page: "history", kind: .homework))
        try await store.flush()

        try await store.startSync(SyncReplica(device: device))
        try await store.flush()
        let record = try XCTUnwrap(try database.loadSyncState()[session: session.id])
        XCTAssertEqual(record.syncedSession(id: session.id, updatedAt: session.updatedAt, timedHere: true), session,
                       "the first snapshot carries it to the other Mac")
    }

    // MARK: - Two Macs

    func testEachMacTimesItsOwnWorkAndBothCount() async throws {
        let macs = try await TwoMacs.make()
        let history = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
        try await macs.sync()
        let seen = try XCTUnwrap(macs.b.store.sessions[history.id])
        XCTAssertTrue(seen.isRunning)
        XCTAssertFalse(seen.timedHere, "the other Mac's timer, not this one's")
        XCTAssertNil(macs.b.store.runningSession)

        // B starts its own while A's runs: A's is not B's to end.
        let math = try XCTUnwrap(macs.b.store.startTimer(page: "math", kind: .homework))
        try await macs.sync()
        for mac in [macs.a, macs.b] {
            XCTAssertEqual(Set(mac.store.sessions.values.filter(\.isRunning).map(\.id)), [history.id, math.id], "\(mac.name): both run")
        }
        XCTAssertEqual(macs.a.store.runningSession?.id, history.id)
        XCTAssertEqual(macs.b.store.runningSession?.id, math.id)

        advance(macs.a, by: 50 * 60)
        macs.a.store.stopTimer()
        try await macs.sync()
        XCTAssertEqual(macs.b.store.sessions[history.id]?.endedAt, Fixtures.now.addingTimeInterval(50 * 60))
        XCTAssertTrue(macs.b.store.sessions[math.id]?.isRunning ?? false)
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
    }

    func testAnEditFromTheOtherMacKeepsThisMacsSessionRunningHere() async throws {
        let macs = try await TwoMacs.make()
        let running = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
        try await macs.sync()
        var edited = try XCTUnwrap(macs.b.store.sessions[running.id])
        edited.kind = .homework
        XCTAssertNil(macs.b.store.editSession(edited))
        try await macs.sync()
        let shown = try XCTUnwrap(macs.a.store.runningSession, "still this Mac's to end")
        XCTAssertEqual(shown.kind, .homework)
        XCTAssertEqual(shown.startedAt, running.startedAt)
    }

    func testARunningSessionDeletedOnTheOtherMacStopsTheTimerAndStaysDeleted() async throws {
        let macs = try await TwoMacs.make()
        let running = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
        try await macs.sync()
        macs.b.store.deleteSession(running.id)
        try await macs.sync()
        XCTAssertNil(macs.a.store.runningSession)
        XCTAssertEqual(macs.a.store.sessions, [:])

        // Undoing the start here, then redoing it, cannot bring back what the other Mac
        // deleted.
        macs.a.store.undo()
        macs.a.store.redo()
        try await macs.sync()
        XCTAssertEqual(macs.a.store.sessions, [:])
        XCTAssertEqual(macs.b.store.sessions, [:])
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
    }

    /// Done means 4(c): a session started on one Mac while the other deletes its page.
    /// The page goes on both Macs; the session is study that happened, so it stays on both,
    /// its class the tag no page has any more: unfiled time.
    func testASessionStartedWhileTheOtherMacDeletesItsPageStaysAsUnfiledTime() async throws {
        let macs = try await TwoMacs.make()
        macs.a.store.createPage(tag: "history", title: "History")
        macs.a.store.add(title: "read chapter 4 #history")
        try await macs.sync()
        XCTAssertNotNil(macs.b.store.page("history"))

        // At the same time: B deletes History, A starts timing it.
        macs.b.store.deletePage("history")
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .homework))
        advance(macs.a, by: 40 * 60)
        macs.a.store.stopTimer()
        try await macs.sync()
        try await macs.sync()

        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
        for mac in [macs.a, macs.b] {
            XCTAssertNil(mac.store.page("history"), "\(mac.name): the page is gone")
            XCTAssertFalse(mac.store.sidebarPages().contains { $0.tag == "history" }, "\(mac.name): and no page has its tag")
            let kept = try XCTUnwrap(mac.store.sessions[session.id], "\(mac.name): the time is kept")
            XCTAssertEqual(kept.pageTag, "history")
            XCTAssertEqual(kept.endedAt?.timeIntervalSince(kept.startedAt), 40 * 60)
            XCTAssertEqual(try mac.database.loadSessions().map(\.id), [session.id])
        }
    }

    /// Both Macs change the same session's kind, and B's clock runs two days ahead, further
    /// than A's clock will follow it.
    /// A's edit, made after it saw B's, still carries the earlier stamp, so B's wins: A
    /// shows the winner in memory and on disk, not the edit sync overruled.
    func testAnOverruledSessionEditShowsTheWinnerInMemoryAndOnDisk() async throws {
        let macs = try await TwoMacs.make(clockB: Fixtures.clock.advanced(byDays: 2))
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
        advance(macs.a, by: 45 * 60)
        macs.a.store.stopTimer()
        try await macs.sync()

        var homework = try XCTUnwrap(macs.b.store.sessions[session.id])
        homework.kind = .homework
        XCTAssertNil(macs.b.store.editSession(homework))
        try await macs.sync()
        XCTAssertEqual(macs.a.store.sessions[session.id]?.kind, .homework)

        var study = try XCTUnwrap(macs.a.store.sessions[session.id])
        study.kind = .study
        XCTAssertNil(macs.a.store.editSession(study))
        try await macs.a.store.flush()
        let sent = try XCTUnwrap(try macs.a.database.loadOutbox().compactMap(\.sessionOp).last)
        let winner = try XCTUnwrap(macs.a.replica.state[session: session.id]?.fields[.kind])
        XCTAssertEqual(sent.action, .set(.kind, .text("study")), "A's edit is sent")
        XCTAssertLessThan(sent.stamp, winner.stamp, "with the earlier stamp")
        XCTAssertEqual(winner.stamp.device, macs.b.device)

        try await macs.sync()
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.sessions[session.id]?.kind, .homework, "\(mac.name): the later stamp wins")
            XCTAssertEqual(try mac.database.loadSessions().map(\.kind), [.homework], "\(mac.name): on disk too")
        }
    }

    // MARK: - Fixing the record on two Macs

    /// Each edit is one undo step on its Mac and reaches the other: A changes a session's
    /// class while B moves its start and end, B adds time, then A deletes it; both Macs end
    /// with the same sessions, in memory and on disk, and the same merged state.
    func testEditsAndAddedTimeConvergeOnBothMacs() async throws {
        let macs = try await TwoMacs.make()
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
        advance(macs.a, by: 50 * 60)
        macs.a.store.stopTimer()
        advance(macs.b, by: 50 * 60)
        try await macs.sync()

        var classChanged = try XCTUnwrap(macs.a.store.sessions[session.id])
        classChanged.pageTag = "math"
        XCTAssertNil(macs.a.store.editSession(classChanged))
        var timesChanged = try XCTUnwrap(macs.b.store.sessions[session.id])
        timesChanged.startedAt = session.startedAt.addingTimeInterval(-10 * 60)
        timesChanged.endedAt = session.startedAt.addingTimeInterval(30 * 60)
        XCTAssertNil(macs.b.store.editSession(timesChanged))
        let start = macs.b.store.now.addingTimeInterval(-5 * 3_600)
        let added = try macs.b.store.addSession(page: "chem", kind: .homework, start: start, end: start.addingTimeInterval(3_600)).get()
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let merged = try XCTUnwrap(mac.store.sessions[session.id], mac.name)
            XCTAssertEqual(merged.pageTag, "math", "\(mac.name): A's class")
            XCTAssertEqual(merged.startedAt, timesChanged.startedAt, "\(mac.name): B's start")
            XCTAssertEqual(merged.endedAt, timesChanged.endedAt, "\(mac.name): B's end")
            XCTAssertEqual(mac.store.sessions[added.id]?.endedAt, added.endedAt, "\(mac.name): the time added")
            XCTAssertFalse(mac.store.sessions[added.id]?.timedHere ?? true, "\(mac.name): timed by no Mac's timer")
        }

        macs.a.store.deleteSession(added.id)
        try await macs.sync()
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
        for mac in [macs.a, macs.b] {
            XCTAssertNil(mac.store.sessions[added.id], mac.name)
            let onDisk = Dictionary(uniqueKeysWithValues: try mac.database.loadSessions().map { ($0.id, $0) })
            XCTAssertEqual(Set(onDisk.keys), Set(mac.store.sessions.keys), "\(mac.name): on disk too")
            XCTAssertEqual(onDisk[session.id]?.pageTag, "math", mac.name)
        }

        // B's undo takes back B's last step, the time it added, which A deleted meanwhile,
        // so it stays deleted; its next takes back its edit, and A hears that.
        macs.b.store.undo()
        macs.b.store.undo()
        try await macs.sync()
        XCTAssertNil(macs.a.store.sessions[added.id], "what the other Mac deleted is not brought back")
        XCTAssertEqual(macs.a.store.sessions[session.id]?.startedAt, session.startedAt, "B's edit undone, on A too")
        XCTAssertEqual(macs.a.store.sessions[session.id]?.pageTag, "math", "A's own edit stays")
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
    }

    /// The slice 0 review's open question. A times a session; B deletes it, which stops A's
    /// timer; A starts another; B undoes its delete. The first session comes back running
    /// on both Macs with no timer to end it, and would count on for ever.
    /// A, whose timer made it, knows no Mac is timing it; B cannot tell it from one A is
    /// timing. Either Mac ends it by giving it an end, which reaches the other, and A's
    /// own timer runs on untouched.
    func testASessionLeftRunningWithNoMacTimingItIsFoundAndEitherMacCanEndIt() async throws {
        for ender in ["mac-a", "mac-b"] {
            let macs = try await TwoMacs.make()
            let lost = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
            try await macs.sync()
            advance(macs.a, by: 20 * 60)
            advance(macs.b, by: 20 * 60)
            macs.b.store.deleteSession(lost.id)
            try await macs.sync()
            XCTAssertEqual(macs.a.store.studyTimer, .idle, "B's delete stopped A's timer")
            advance(macs.a, by: 60)
            let timer = try XCTUnwrap(macs.a.store.startTimer(page: "math", kind: .homework))
            macs.b.store.undo()
            advance(macs.a, by: 30 * 60)
            advance(macs.b, by: 31 * 60)
            try await macs.sync()

            let backOnA = try XCTUnwrap(macs.a.store.sessions[lost.id], "the undo brought it back")
            let backOnB = try XCTUnwrap(macs.b.store.sessions[lost.id])
            XCTAssertTrue(backOnA.isRunning && backOnB.isRunning, "running, with no end")
            XCTAssertEqual(macs.a.store.runningSession?.id, timer.id, "A's timer runs its own session")
            XCTAssertTrue(macs.a.store.isTimedByNoMac(backOnA), "A made it, and A's timer is not running it: no Mac is")
            XCTAssertFalse(macs.a.store.isTimedByNoMac(timer))
            XCTAssertFalse(macs.b.store.isTimedByNoMac(backOnB), "to B it is A's, which B cannot see into")

            // Ended where A's timer stopped timing it, so the two never overlap.
            let mac = ender == "mac-a" ? macs.a : macs.b
            var ended = try XCTUnwrap(mac.store.sessions[lost.id])
            ended.endedAt = lost.startedAt.addingTimeInterval(20 * 60)
            XCTAssertNil(mac.store.editSession(ended), ender)
            XCTAssertEqual(mac.undo.undoActionName, "Edit Session")
            try await macs.sync()
            for each in [macs.a, macs.b] {
                let shown = try XCTUnwrap(each.store.sessions[lost.id], "\(ender), \(each.name)")
                XCTAssertEqual(shown.endedAt, lost.startedAt.addingTimeInterval(20 * 60), "\(ender), \(each.name): ended")
                XCTAssertFalse(each.store.isTimedByNoMac(shown))
            }
            XCTAssertEqual(macs.a.store.runningSession?.id, timer.id, "\(ender): A's timer runs on")
            XCTAssertEqual(macs.a.replica.state, macs.b.replica.state, ender)
        }
    }

    /// A timer left running on the other Mac is ended from this one by giving its session
    /// an end: the other Mac's timer goes idle, its session ended where this Mac said.
    func testGivingTheOtherMacsRunningSessionAnEndStopsItsTimer() async throws {
        let macs = try await TwoMacs.make()
        let left = try XCTUnwrap(macs.a.store.startTimer(page: "history", kind: .study))
        try await macs.sync()
        advance(macs.a, by: 3 * 3_600)
        advance(macs.b, by: 3 * 3_600)
        let seen = try XCTUnwrap(macs.b.store.sessions[left.id])
        XCTAssertFalse(macs.b.store.isTimedByNoMac(seen), "to B it is A's timer's")
        var ended = seen
        ended.endedAt = left.startedAt.addingTimeInterval(50 * 60)
        XCTAssertNil(macs.b.store.editSession(ended))
        try await macs.sync()
        XCTAssertEqual(macs.a.store.studyTimer, .idle, "A's timer stopped")
        XCTAssertEqual(macs.a.store.sessions[left.id]?.endedAt, left.startedAt.addingTimeInterval(50 * 60))
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
    }

    // MARK: - The running session's index

    /// `mac`'s running session is `expected`, and the index it is read from holds exactly
    /// what a walk of every session finds.
    private func assertRunningHere(_ mac: SimulatedMac, _ expected: UUID?, _ step: String, line: UInt = #line) {
        let walked = mac.store.sessions.values.filter { $0.timedHere && $0.isRunning }
        XCTAssertEqual(mac.store.runningSession?.id, expected, "\(mac.name), \(step)", line: line)
        XCTAssertEqual(mac.store.runningSession, walked.max { $0.startedAt < $1.startedAt }, "\(mac.name), \(step)", line: line)
        XCTAssertEqual(mac.store.runningHereIDs, Set(walked.map(\.id)), "\(mac.name), \(step): the index went stale", line: line)
    }

    /// ``TaskStore/runningSession`` reads an index rather than every session, which the
    /// menu bar does once a second: every path that changes a session keeps it in step.
    func testTheRunningSessionStaysInStepOnEveryPath() async throws {
        let macs = try await TwoMacs.make()
        let a = macs.a
        let first = try XCTUnwrap(a.store.startTimer(page: "history", kind: .study))
        assertRunningHere(a, first.id, "start")

        advance(a, by: 10 * 60)
        let second = try XCTUnwrap(a.store.startTimer(page: "math", kind: .homework))
        assertRunningHere(a, second.id, "a start that ends the one running")
        a.store.undo()
        assertRunningHere(a, first.id, "undoing it")
        a.store.redo()
        assertRunningHere(a, second.id, "redoing it")

        advance(a, by: 10 * 60)
        a.store.stopTimer()
        assertRunningHere(a, nil, "end")
        a.store.undo()
        assertRunningHere(a, second.id, "undoing the end")
        a.store.redo()
        assertRunningHere(a, nil, "redoing the end")
        a.store.undo()
        assertRunningHere(a, second.id, "undoing the end again")

        a.store.deleteSession(second.id)
        assertRunningHere(a, nil, "delete")
        a.store.undo()
        assertRunningHere(a, second.id, "undoing the delete")

        try await macs.sync()
        assertRunningHere(macs.b, nil, "the other Mac's timer")
        macs.b.store.deleteSession(second.id)
        try await macs.sync()
        assertRunningHere(a, nil, "deleted on the other Mac")

        let third = try XCTUnwrap(a.store.startTimer(page: nil, kind: .study))
        try await a.store.flush()
        let relaunched = try await SimulatedMac("mac-a", clock: Fixtures.clock.advanced(by: 3_600), database: a.database)
        assertRunningHere(relaunched, third.id, "relaunch")
    }
}
