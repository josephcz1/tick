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
        let session = StudySession(id: sessionID, pageTag: "history", startedAt: Fixtures.now,
                                   endedAt: Fixtures.now.addingTimeInterval(2_700), createdAt: Fixtures.now, updatedAt: Fixtures.now)
        var actions: [SessionOp.Action] = SessionField.allCases.map { .set($0, $0.value(of: session)) }
        actions += [.set(.page, .null), .set(.endedAt, .null), .delete, .undelete]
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

    /// A session has no kind any more: format 3 was edited in place before it shipped, so a
    /// format 3 line naming `kind`, as an earlier build of this branch wrote, stops the
    /// reader as any field it does not know does, rather than being skipped or half read.
    func testAFormatThreeLineNamingKindStopsTheReader() {
        let id = "3C1D0000-0000-4000-8000-000000000001"
        for value in ["homework", "study"] {
            let line = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"subject":"session","session":"\#(id)","v":3,"wall":1,"field":"kind","value":"\#(value)"}"#
            XCTAssertEqual(decode(line), .unsupported("field kind"), value)
        }
        XCTAssertEqual(SyncWire.version, 3, "still format 3")
        XCTAssertEqual(SessionField.allCases.map(\.rawValue), ["page", "startedAt", "endedAt", "createdAt"])
    }

    /// A snapshot whose session record names `kind` is as unknown as such a line, and stops
    /// the reader of that device in the same way.
    func testASnapshotWhoseSessionNamesKindStopsTheReader() throws {
        var state = SyncState()
        let session = StudySession(id: sessionID, pageTag: "history", startedAt: Fixtures.now,
                                   endedAt: Fixtures.now.addingTimeInterval(2_700), createdAt: Fixtures.now, updatedAt: Fixtures.now)
        for (offset, field) in SessionField.allCases.enumerated() {
            state.apply(SessionOp(sessionID: sessionID, action: .set(field, field.value(of: session)), stamp: stamp(Int64(offset))))
        }
        let encoded = String(decoding: try SyncFiles.encode(SyncSnapshot(device: device, covers: [:], records: [:], sessions: state.sessions)),
                             as: UTF8.self)
        XCTAssertFalse(encoded.contains("kind"), "this build writes no kind")
        guard case .value = SyncFiles.decodeSnapshot(Data(encoded.utf8)) else { return XCTFail("its own snapshot reads") }
        let withKind = encoded.replacingOccurrences(of: #""fields":{"#, with: #""fields":{"kind":{"count":0,"device":"d","value":"homework","wall":1},"#)
        XCTAssertNotEqual(withKind, encoded, "the snapshot gained a kind")
        guard case .unsupported = SyncFiles.decodeSnapshot(Data(withKind.utf8)) else {
            return XCTFail("a session naming kind must stop the reader: \(SyncFiles.decodeSnapshot(Data(withKind.utf8)))")
        }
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
        let session = StudySession(id: sessionID, pageTag: "history", startedAt: Fixtures.now,
                                   createdAt: Fixtures.now, updatedAt: Fixtures.now)
        for (offset, field) in SessionField.allCases.enumerated() {
            state.apply(SessionOp(sessionID: sessionID, action: .set(field, field.value(of: session)), stamp: stamp(Int64(offset))))
        }
        let gone = UUID()
        state.apply(SessionOp(sessionID: gone, action: .set(.page, .text("math")), stamp: stamp(10)))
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

    /// The outbox's session ops since `start`, each `set` with its stamp.
    private func sessionSets(_ database: TaskDatabase, from start: Int = 0) throws -> [(field: SessionField, stamp: SyncStamp)] {
        try database.loadOutbox().dropFirst(start).compactMap(\.sessionOp).compactMap { op in
            guard case .set(let field, _) = op.action else { return nil }
            return (field, op.stamp)
        }
    }

    /// A session's start and end are sent together under one stamp, so the other Mac takes
    /// this Mac's whole interval or none of it.
    private func assertTheIntervalSharesOneStamp(_ database: TaskDatabase, from start: Int, _ step: String,
                                                 line: UInt = #line) throws {
        let sets = try sessionSets(database, from: start)
        let starts = sets.filter { $0.field == .startedAt }
        let ends = sets.filter { $0.field == .endedAt }
        XCTAssertEqual(starts.count, 1, "\(step): one start", line: line)
        XCTAssertEqual(ends.count, 1, "\(step): one end", line: line)
        XCTAssertEqual(starts.first?.stamp, ends.first?.stamp, "\(step): one stamp for the interval", line: line)
    }

    /// Each intent sends exactly the fields it changed, as for tasks, except that a
    /// session's start and end are one unit (``SessionField/interval``): every intent that
    /// moves either, Stop, an edit of the start or the end and Add Time, sends both under
    /// one stamp, while a change of class sends only itself. The clock follow is no intent
    /// and sends nothing: the Stop after it carries the start it moved.
    func testEachIntentSendsExactlyWhatItChanged() async throws {
        let (store, database, undo) = try await syncingStore()
        defer { withExtendedLifetime(undo) {} }
        let started = try XCTUnwrap(store.startTimer(page: "history"))
        try await store.flush()
        XCTAssertEqual(try sessionOps(database), SessionField.sendOrder.map(\.rawValue), "a start sends the whole session")
        try assertTheIntervalSharesOneStamp(database, from: 0, "Start")

        // The clock set forward an hour moves the running start here, and sends nothing.
        var mark = try database.loadOutbox().count
        store.clock = Fixtures.clock.advanced(by: 600).settingTime(by: 3_600)
        store.followClockSetting()
        try await store.flush()
        XCTAssertEqual(store.runningSession?.startedAt, started.startedAt.addingTimeInterval(3_600), "the clock follow")
        XCTAssertEqual(try sessionOps(database, from: mark), [], "the clock follow sends nothing on its own")
        XCTAssertEqual(try database.loadSessions().first?.startedAt, started.startedAt.addingTimeInterval(3_600), "saved here")

        mark = try database.loadOutbox().count
        store.clock = (store.clock as? FixedClock ?? Fixtures.clock).advanced(by: 3_600)
        store.stopTimer()
        try await store.flush()
        XCTAssertEqual(try sessionOps(database, from: mark), ["startedAt", "endedAt"], "Stop")
        try assertTheIntervalSharesOneStamp(database, from: mark, "Stop")
        XCTAssertEqual(store.syncReplica?.state[session: started.id]?.fields[.startedAt]?.value,
                       .number(started.startedAt.addingTimeInterval(3_600).timeIntervalSince1970), "Stop carries the moved start")

        mark = try database.loadOutbox().count
        var edited = try XCTUnwrap(store.sessions[started.id])
        edited.pageTag = "math"
        store.editSession(edited)
        try await store.flush()
        XCTAssertEqual(try sessionOps(database, from: mark), ["page"], "a change of class sends only the class")

        for (name, change) in [("an edit of the start", { (session: inout StudySession) in
                                   session.startedAt = session.startedAt.addingTimeInterval(-600) }),
                               ("an edit of the end", { (session: inout StudySession) in
                                   session.endedAt = session.endedAt?.addingTimeInterval(-600) })] {
            mark = try database.loadOutbox().count
            var moved = try XCTUnwrap(store.sessions[started.id])
            change(&moved)
            XCTAssertNil(store.editSession(moved), name)
            try await store.flush()
            XCTAssertEqual(try sessionOps(database, from: mark), ["startedAt", "endedAt"], name)
            try assertTheIntervalSharesOneStamp(database, from: mark, name)
        }

        mark = try database.loadOutbox().count
        let addedEnd = store.now.addingTimeInterval(-5 * 3_600)
        _ = try store.addSession(page: "math", start: addedEnd.addingTimeInterval(-1_800), end: addedEnd).get()
        try await store.flush()
        XCTAssertEqual(try sessionOps(database, from: mark), SessionField.sendOrder.map(\.rawValue), "Add Time sends it whole")
        try assertTheIntervalSharesOneStamp(database, from: mark, "Add Time")

        mark = try database.loadOutbox().count
        store.deleteSession(started.id)
        store.undo()
        try await store.flush()
        XCTAssertEqual(try sessionOps(database, from: mark), ["delete", "undelete"])

        // The records saved beside the rows are the merged state, and read back as it.
        XCTAssertEqual(try database.loadSyncState().sessions, store.syncReplica?.state.sessions)
        XCTAssertEqual(try recordSubjects(database), ["session"])
        for (id, record) in try XCTUnwrap(store.syncReplica?.state.sessions) {
            XCTAssertEqual(record.fields[.startedAt]?.stamp, record.fields[.endedAt]?.stamp, "\(id): the interval's one stamp")
        }
    }

    /// A session's start and end go out as two ops under one stamp, which a publish must
    /// never split between two appends. The app publishes the whole outbox; a smaller limit,
    /// as tests use, takes the few ops more it needs to end after a stamp's last op, and no
    /// more, whatever limit is asked for.
    func testALimitedReadOfTheOutboxNeverEndsBetweenAStartAndItsEnd() async throws {
        let (store, database, undo) = try await syncingStore()
        defer { withExtendedLifetime(undo) {} }
        store.add(title: "read chapter 4 #history")
        let session = try XCTUnwrap(store.startTimer(page: "history"))
        store.clock = Fixtures.clock.advanced(by: 40 * 60)
        store.stopTimer()
        var edited = try XCTUnwrap(store.sessions[session.id])
        XCTAssertNil(store.editSession(edited))
        edited.endedAt = edited.endedAt?.addingTimeInterval(-5 * 60)
        XCTAssertNil(store.editSession(edited))
        store.add(title: "outline the essay #history")
        try await store.flush()

        let all = try database.loadOutbox(limit: .max)
        XCTAssertEqual(all.map(\.op), try database.loadOutbox())
        var widened = 0
        for limit in 0...all.count + 1 {
            let batch = try database.loadOutbox(limit: limit)
            XCTAssertEqual(batch.map(\.id), all.prefix(batch.count).map(\.id), "limit \(limit): the oldest, in order")
            let inside = Set(batch.map(\.op.stamp))
            let outside = Set(all.dropFirst(batch.count).map(\.op.stamp))
            XCTAssertTrue(inside.isDisjoint(with: outside), "limit \(limit): a stamp split between this batch and the next")
            let needed = all.prefix(limit).isEmpty ? 0
                : (all.lastIndex { $0.op.stamp == all[min(limit, all.count) - 1].op.stamp } ?? 0) + 1
            XCTAssertEqual(batch.count, max(min(limit, all.count), needed), "limit \(limit): no more than it needs")
            if batch.count > limit { widened += 1 }
        }
        XCTAssertEqual(widened, 3, "a limit between the start and the end of each of the three intervals")
    }

    /// Synchronous, so GRDB's own async `read` is not picked inside an async test.
    private func recordSubjects(_ database: TaskDatabase) throws -> [String] {
        try database.writer.read { try String.fetchAll($0, sql: "SELECT DISTINCT subject FROM sync_record") }
    }

    func testStartingSyncSeedsTheSessionsAlreadyHere() async throws {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        let session = try XCTUnwrap(store.startTimer(page: "history"))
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
        let history = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        try await macs.sync()
        let seen = try XCTUnwrap(macs.b.store.sessions[history.id])
        XCTAssertTrue(seen.isRunning)
        XCTAssertFalse(seen.timedHere, "the other Mac's timer, not this one's")
        XCTAssertNil(macs.b.store.runningSession)

        // B starts its own while A's runs: A's is not B's to end.
        let math = try XCTUnwrap(macs.b.store.startTimer(page: "math"))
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
        let running = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        try await macs.sync()
        var edited = try XCTUnwrap(macs.b.store.sessions[running.id])
        edited.pageTag = "math"
        XCTAssertNil(macs.b.store.editSession(edited))
        try await macs.sync()
        let shown = try XCTUnwrap(macs.a.store.runningSession, "still this Mac's to end")
        XCTAssertEqual(shown.pageTag, "math")
        XCTAssertEqual(shown.startedAt, running.startedAt)
    }

    func testARunningSessionDeletedOnTheOtherMacStopsTheTimerAndStaysDeleted() async throws {
        let macs = try await TwoMacs.make()
        let running = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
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
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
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

    /// Both Macs change the same session's class, and B's clock runs two days ahead, further
    /// than A's clock will follow it.
    /// A's edit, made after it saw B's, still carries the earlier stamp, so B's wins: A
    /// shows the winner in memory and on disk, not the edit sync overruled.
    func testAnOverruledSessionEditShowsTheWinnerInMemoryAndOnDisk() async throws {
        let macs = try await TwoMacs.make(clockB: Fixtures.clock.advanced(byDays: 2))
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        advance(macs.a, by: 45 * 60)
        macs.a.store.stopTimer()
        try await macs.sync()

        var math = try XCTUnwrap(macs.b.store.sessions[session.id])
        math.pageTag = "math"
        XCTAssertNil(macs.b.store.editSession(math))
        try await macs.sync()
        XCTAssertEqual(macs.a.store.sessions[session.id]?.pageTag, "math")

        var biology = try XCTUnwrap(macs.a.store.sessions[session.id])
        biology.pageTag = "biology"
        XCTAssertNil(macs.a.store.editSession(biology))
        try await macs.a.store.flush()
        let sent = try XCTUnwrap(try macs.a.database.loadOutbox().compactMap(\.sessionOp).last)
        let winner = try XCTUnwrap(macs.a.replica.state[session: session.id]?.fields[.page])
        XCTAssertEqual(sent.action, .set(.page, .text("biology")), "A's edit is sent")
        XCTAssertLessThan(sent.stamp, winner.stamp, "with the earlier stamp")
        XCTAssertEqual(winner.stamp.device, macs.b.device)

        try await macs.sync()
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.sessions[session.id]?.pageTag, "math", "\(mac.name): the later stamp wins")
            XCTAssertEqual(try mac.database.loadSessions().map(\.pageTag), ["math"], "\(mac.name): on disk too")
        }
    }

    // MARK: - Fixing the record on two Macs

    /// Two Macs change two independent things about one session at once, its class on one
    /// and its end on the other, and both survive on both; a delete on one against an edit
    /// on the other leaves it deleted on both, since edits never undo a delete.
    func testConcurrentClassAndEndEditsBothSurviveAndADeleteBeatsAnEdit() async throws {
        let macs = try await TwoMacs.make()
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        advance(macs.a, by: 50 * 60)
        macs.a.store.stopTimer()
        advance(macs.b, by: 50 * 60)
        let other = try macs.a.store.addSession(page: "math", start: Fixtures.now.addingTimeInterval(-3 * 3_600),
                                                end: Fixtures.now.addingTimeInterval(-2 * 3_600)).get()
        try await macs.sync()

        try edit(macs.a, session.id) { $0.pageTag = "chem" }
        let end = session.startedAt.addingTimeInterval(35 * 60)
        try edit(macs.b, session.id) { $0.endedAt = end }
        macs.a.store.deleteSession(other.id)
        // B's edit is the later, and still never brings the session back.
        advance(macs.b, by: 60)
        try edit(macs.b, other.id) { $0.pageTag = "art" }
        try await macs.sync()

        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
        for mac in [macs.a, macs.b] {
            let merged = try XCTUnwrap(mac.store.sessions[session.id], mac.name)
            XCTAssertEqual(merged.pageTag, "chem", "\(mac.name): A's class")
            XCTAssertEqual(merged.startedAt, session.startedAt, "\(mac.name): the start as it was")
            XCTAssertEqual(merged.endedAt, end, "\(mac.name): B's end")
            XCTAssertNil(mac.store.sessions[other.id], "\(mac.name): the delete holds against the edit")
            let onDisk = try mac.database.loadSessions()
            XCTAssertEqual(onDisk.map(\.id), [session.id], "\(mac.name): on disk too")
            XCTAssertEqual(onDisk.first?.pageTag, "chem", mac.name)
            XCTAssertEqual(onDisk.first?.endedAt, end, mac.name)
        }
    }

    /// Each edit is one undo step on its Mac and reaches the other: A changes a session's
    /// class while B moves its start and end, B adds time, then A deletes it; both Macs end
    /// with the same sessions, in memory and on disk, and the same merged state.
    func testEditsAndAddedTimeConvergeOnBothMacs() async throws {
        let macs = try await TwoMacs.make()
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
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
        let added = try macs.b.store.addSession(page: "chem", start: start, end: start.addingTimeInterval(3_600)).get()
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

    // MARK: - A session's interval is one unit

    /// Two Macs with an hour of History recorded on A, 10:00 to 11:00 by the clock both
    /// read, heard by B.
    private func twoMacsWithAnHour() async throws -> (TwoMacs, StudySession) {
        let macs = try await TwoMacs.make()
        let start = Fixtures.now.addingTimeInterval(-3 * 3_600)
        let session = try macs.a.store.addSession(page: "history", start: start,
                                                  end: start.addingTimeInterval(3_600)).get()
        try await macs.sync()
        XCTAssertNotNil(macs.b.store.sessions[session.id])
        return (macs, session)
    }

    /// `change` on `mac`, a valid edit there, refused by nothing.
    private func edit(_ mac: SimulatedMac, _ id: UUID, _ change: (inout StudySession) -> Void,
                      line: UInt = #line) throws {
        var session = try XCTUnwrap(mac.store.sessions[id], line: line)
        change(&session)
        XCTAssertNil(mac.store.editSession(session), "\(mac.name)'s edit is valid on its own", line: line)
    }

    /// Both Macs hold the same session, in memory, on disk and in the merged state, its
    /// end after its start, listed in its day, and with exactly `expected`'s times.
    private func assertBothShow(_ macs: TwoMacs, _ id: UUID, start: Date, end: Date, page: String? = "history",
                                _ step: String, line: UInt = #line) throws {
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state, "\(step): one merged state", line: line)
        for mac in [macs.a, macs.b] {
            let shown = try XCTUnwrap(mac.store.sessions[id], "\(step), \(mac.name)", line: line)
            XCTAssertEqual(shown.startedAt, start, "\(step), \(mac.name): the start", line: line)
            XCTAssertEqual(shown.endedAt, end, "\(step), \(mac.name): the end", line: line)
            XCTAssertEqual(shown.pageTag, page, "\(step), \(mac.name): the class", line: line)
            XCTAssertFalse(shown.hasConflictingTimes, "\(step), \(mac.name): never ends before it starts", line: line)
            XCTAssertTrue(mac.store.studySessions(on: start).contains { $0.id == id }, "\(step), \(mac.name): listed", line: line)
            XCTAssertEqual(try mac.database.loadSessions().first { $0.id == id }?.endedAt, end, "\(step), \(mac.name): on disk",
                           line: line)
        }
    }

    /// The slice 5 review's finding. A moves the start from 10:00 to 10:40 while B moves the
    /// end from 11:00 to 10:20; each edit is valid where it is made. Merged field by field
    /// they made 10:40 to 10:20, a session that ends before it starts, which vanished from
    /// the day list and the week graphic and could be neither picked, edited nor deleted.
    /// The start and the end now travel together under one stamp, so the later edit's whole
    /// interval wins, whichever Mac made it.
    func testAStartMovedOnOneMacAndAnEndOnTheOtherNeverMergeIntoASessionEndingBeforeItStarts() async throws {
        for bIsLater in [true, false] {
            let (macs, session) = try await twoMacsWithAnHour()
            let ten = session.startedAt
            let (first, second) = bIsLater ? (macs.a, macs.b) : (macs.b, macs.a)
            let moveStart = { (session: inout StudySession) in session.startedAt = ten.addingTimeInterval(40 * 60) }
            let moveEnd = { (session: inout StudySession) in session.endedAt = ten.addingTimeInterval(20 * 60) }
            try edit(first, session.id, first === macs.a ? moveStart : moveEnd)
            advance(second, by: 60)
            try edit(second, session.id, second === macs.a ? moveStart : moveEnd)
            try await macs.sync()
            try await macs.sync()
            let label = bIsLater ? "B's end is later" : "A's start is later"
            if bIsLater {
                try assertBothShow(macs, session.id, start: ten, end: ten.addingTimeInterval(20 * 60), label)
            } else {
                try assertBothShow(macs, session.id, start: ten.addingTimeInterval(40 * 60), end: ten.addingTimeInterval(3_600), label)
            }
        }
    }

    /// The mirror: A moves the end from 11:00 to 10:20 while B moves the start from 10:00 to
    /// 10:40. Again one Mac's whole interval wins.
    func testAnEndMovedOnOneMacAndAStartOnTheOtherNeverMergeIntoASessionEndingBeforeItStarts() async throws {
        for bIsLater in [true, false] {
            let (macs, session) = try await twoMacsWithAnHour()
            let ten = session.startedAt
            let (first, second) = bIsLater ? (macs.a, macs.b) : (macs.b, macs.a)
            let moveEnd = { (session: inout StudySession) in session.endedAt = ten.addingTimeInterval(20 * 60) }
            let moveStart = { (session: inout StudySession) in session.startedAt = ten.addingTimeInterval(40 * 60) }
            try edit(first, session.id, first === macs.a ? moveEnd : moveStart)
            advance(second, by: 60)
            try edit(second, session.id, second === macs.a ? moveEnd : moveStart)
            try await macs.sync()
            try await macs.sync()
            let label = bIsLater ? "B's start is later" : "A's end is later"
            if bIsLater {
                try assertBothShow(macs, session.id, start: ten.addingTimeInterval(40 * 60), end: ten.addingTimeInterval(3_600), label)
            } else {
                try assertBothShow(macs, session.id, start: ten, end: ten.addingTimeInterval(20 * 60), label)
            }
        }
    }

    /// A time edit racing a class edit still merges field by field, as before: the class
    /// is not part of the interval, so both edits survive, whichever came later.
    func testATimeEditRacingAClassEditKeepsBoth() async throws {
        for timeOnA in [true, false] {
            let (macs, session) = try await twoMacsWithAnHour()
            let ten = session.startedAt
            let (timer, classer) = timeOnA ? (macs.a, macs.b) : (macs.b, macs.a)
            try edit(timer, session.id) { $0.startedAt = ten.addingTimeInterval(40 * 60) }
            advance(classer, by: 60)
            try edit(classer, session.id) { $0.pageTag = "math" }
            try await macs.sync()
            try await macs.sync()
            try assertBothShow(macs, session.id, start: ten.addingTimeInterval(40 * 60), end: ten.addingTimeInterval(3_600),
                               page: "math", timeOnA ? "the time on A, the class on B" : "the time on B, the class on A")
        }
    }

    /// Stop on one Mac racing an edit of its start on the other, which sees it running:
    /// the later interval wins whole, and when that is the edit, the session comes back
    /// running. The Mac whose timer had stopped it takes it back while its timer runs
    /// nothing else, so its menu bar shows it and Stop ends it; once that timer has moved on
    /// to another session, it runs with no Mac timing it, marked there, and that Mac never
    /// runs two sessions of its own.
    func testAStartEditRacingStopNeverGivesATimerTwoSessions() async throws {
        for movedOn in [true, false] {
            let label = movedOn ? "A started another" : "A stayed idle"
            let macs = try await TwoMacs.make()
            let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
            try await macs.sync()
            advance(macs.a, by: 40 * 60)
            advance(macs.b, by: 40 * 60)
            macs.a.store.stopTimer()
            advance(macs.a, by: 60)
            let next = movedOn ? try XCTUnwrap(macs.a.store.startTimer(page: "math")) : nil
            advance(macs.b, by: 2 * 60)
            try edit(macs.b, session.id) { $0.startedAt = $0.startedAt.addingTimeInterval(-10 * 60) }
            try await macs.sync()
            try await macs.sync()

            XCTAssertEqual(macs.a.replica.state, macs.b.replica.state, label)
            let back = try XCTUnwrap(macs.a.store.sessions[session.id])
            XCTAssertTrue(back.isRunning, "\(label): B's later interval, running, wins whole")
            XCTAssertEqual(back.startedAt, session.startedAt.addingTimeInterval(-10 * 60), label)
            let running = macs.a.store.sessions.values.filter { $0.timedHere && $0.isRunning }.map(\.id)
            XCTAssertEqual(running, [next?.id ?? session.id], "\(label): one running session of A's own")
            XCTAssertEqual(macs.a.store.runningSession?.id, next?.id ?? session.id, label)
            XCTAssertEqual(macs.a.store.isTimedByNoMac(back), movedOn, "\(label): marked only when no timer has it")
            XCTAssertEqual(try macs.a.database.loadSessions().first { $0.id == session.id }?.timedHere, !movedOn, "\(label): on disk")
            if !movedOn {
                // Taken back, A's Stop ends it, and B hears that.
                advance(macs.a, by: 60)
                macs.a.store.stopTimer()
                try await macs.sync()
                XCTAssertNotNil(macs.b.store.sessions[session.id]?.endedAt, label)
            }
        }
    }

    /// A session whose end is not after its start arriving from sync, as from a Mac that
    /// wrote it before the interval was one unit or from a damaged snapshot, is kept as
    /// sync says and listed, marked by its times, counting nothing, and fixed or deleted
    /// from here like any other, which the other Mac then hears.
    func testASessionWhoseTimesConflictArrivingFromSyncIsListedAndCanBeFixed() async throws {
        let (store, database, undo) = try await syncingStore()
        defer { withExtendedLifetime(undo) {} }
        let other = SyncDeviceID(rawValue: "mac-b")
        let start = Fixtures.now.addingTimeInterval(-3 * 3_600)
        let stamp = SyncStamp(wall: HybridLogicalClock.milliseconds(start), counter: 0, device: other)
        var record = SessionRecord()
        for (field, value) in [(SessionField.page, SyncValue.text("history")),
                               (.startedAt, .number(start.timeIntervalSince1970)),
                               (.endedAt, .number(start.addingTimeInterval(-20 * 60).timeIntervalSince1970)),
                               (.createdAt, .number(start.timeIntervalSince1970))] {
            record.apply(.set(field, value), stamp: stamp)
        }
        XCTAssertTrue(store.receive(SyncIncoming(sessions: [sessionID: record])))
        try await store.flush()

        let shown = try XCTUnwrap(store.sessions[sessionID], "kept as sync says")
        XCTAssertTrue(shown.hasConflictingTimes)
        XCTAssertEqual(store.studySessions(on: start).map(\.id), [sessionID])
        XCTAssertEqual(store.studyTime(in: .day(containing: start)), 0)

        var fixed = shown
        fixed.endedAt = start.addingTimeInterval(45 * 60)
        XCTAssertNil(store.editSession(fixed))
        try await store.flush()
        let sent = try XCTUnwrap(store.syncReplica?.state[session: sessionID])
        XCTAssertEqual(sent.fields[.endedAt]?.value, .number(start.addingTimeInterval(45 * 60).timeIntervalSince1970))
        XCTAssertEqual(sent.fields[.startedAt]?.stamp, sent.fields[.endedAt]?.stamp, "fixed as one unit, for the other Mac to take whole")
        XCTAssertEqual(try database.loadSessions().first?.endedAt, fixed.endedAt)
        XCTAssertFalse(store.sessions[sessionID]?.hasConflictingTimes ?? true)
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
            let lost = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
            try await macs.sync()
            advance(macs.a, by: 20 * 60)
            advance(macs.b, by: 20 * 60)
            macs.b.store.deleteSession(lost.id)
            try await macs.sync()
            XCTAssertEqual(macs.a.store.studyTimer, .idle, "B's delete stopped A's timer")
            advance(macs.a, by: 60)
            let timer = try XCTUnwrap(macs.a.store.startTimer(page: "math"))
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
        let left = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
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

    // MARK: - The clock follow speaks for no one

    /// Set `mac`'s clock by `offset` while no time passes, and let it notice, as the app
    /// does when the system says the clock changed.
    private func setClock(_ mac: SimulatedMac, by offset: TimeInterval, line: UInt = #line) {
        guard let clock = mac.store.clock as? FixedClock else { return XCTFail("a fixed clock", line: line) }
        mac.store.clock = clock.settingTime(by: offset)
        mac.store.rollDayForwardIfNeeded()
    }

    /// The interval sync review's finding. A's timer runs a session; B, which sees it
    /// running, gives it an end (Set End); A's clock is set before A hears of that end.
    /// The follow once sent the session's interval as A saw it, running, under a fresh
    /// stamp, and when A's clock was set forward that stamp beat B's end, bringing back
    /// running a session B had deliberately ended. A clock being set is no decision of
    /// anyone's: the follow moves the start on A alone, and B's end stands on both Macs,
    /// whichever way the clock was set and whether B's end or A's follow came first.
    func testAClockFollowRacingAnEndFromTheOtherMacNeverBringsTheSessionBack() async throws {
        for setting in [3_600.0, -3_600] {
            for endFirst in [true, false] {
                let label = "clock set by \(setting) s, \(endFirst ? "after" : "before") B's end"
                let macs = try await TwoMacs.make()
                let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
                try await macs.sync()
                advance(macs.a, by: 40 * 60)
                advance(macs.b, by: 40 * 60)
                let end = session.startedAt.addingTimeInterval(30 * 60)
                let giveTheEnd = { [self] in
                    try edit(macs.b, session.id) { $0.endedAt = end }
                }
                if endFirst {
                    try giveTheEnd()
                    setClock(macs.a, by: setting)
                } else {
                    setClock(macs.a, by: setting)
                    advance(macs.b, by: 60)
                    try giveTheEnd()
                }
                XCTAssertEqual(macs.a.store.runningSession?.startedAt, session.startedAt.addingTimeInterval(setting),
                               "\(label): A follows its clock")
                try await macs.sync()
                try await macs.sync()

                XCTAssertEqual(macs.a.replica.state, macs.b.replica.state, label)
                for mac in [macs.a, macs.b] {
                    let shown = try XCTUnwrap(mac.store.sessions[session.id], "\(label), \(mac.name)")
                    XCTAssertEqual(shown.endedAt, end, "\(label), \(mac.name): B's end stands")
                    XCTAssertEqual(shown.startedAt, session.startedAt, "\(label), \(mac.name): B's interval, whole")
                    XCTAssertEqual(try mac.database.loadSessions().first { $0.id == session.id }?.endedAt, end,
                                   "\(label), \(mac.name): on disk")
                }
                XCTAssertEqual(macs.a.store.studyTimer, .idle, "\(label): A's timer stopped with B's end")
            }
        }
    }

    /// The move the follow keeps here goes out with the session's next start and end, so
    /// whatever the user does next carries it: until then B shows the start it heard, and a
    /// change of class from B in the meantime leaves A's moved start alone.
    func testAClockFollowGoesOutWithTheSessionsNextStartAndEnd() async throws {
        for intent in ["Stop", "an edit of the start"] {
            let macs = try await TwoMacs.make()
            let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
            try await macs.sync()
            advance(macs.a, by: 30 * 60)
            advance(macs.b, by: 30 * 60)
            setClock(macs.a, by: -3_600)
            let moved = session.startedAt.addingTimeInterval(-3_600)
            try await macs.sync()
            XCTAssertEqual(macs.a.store.runningSession?.startedAt, moved, intent)
            XCTAssertEqual(macs.b.store.sessions[session.id]?.startedAt, session.startedAt, "\(intent): B has not heard of it")

            try edit(macs.b, session.id) { $0.pageTag = "math" }
            try await macs.sync()
            let kept = try XCTUnwrap(macs.a.store.runningSession, intent)
            XCTAssertEqual(kept.pageTag, "math", "\(intent): B's class")
            XCTAssertEqual(kept.startedAt, moved, "\(intent): A keeps the start it moved")
            XCTAssertEqual(try macs.a.database.loadSessions().first?.startedAt, moved, "\(intent): on disk too")

            advance(macs.a, by: 15 * 60)
            let mark = macs.a.log.count
            var expectedStart = moved
            switch intent {
            case "Stop": macs.a.store.stopTimer()
            default:
                expectedStart = moved.addingTimeInterval(-5 * 60)
                try edit(macs.a, session.id) { $0.startedAt = expectedStart }
            }
            try await macs.sync()
            let sent = macs.a.log.dropFirst(mark).compactMap(\.sessionOp).filter { $0.sessionID == session.id }
            let start = sent.first { if case .set(.startedAt, _) = $0.action { true } else { false } }
            let end = sent.first { if case .set(.endedAt, _) = $0.action { true } else { false } }
            XCTAssertEqual(start?.action, .set(.startedAt, .number(expectedStart.timeIntervalSince1970)), "\(intent) carries the start")
            XCTAssertEqual(start?.stamp, end?.stamp, "\(intent): with its end, under one stamp")
            XCTAssertEqual(macs.a.replica.state, macs.b.replica.state, intent)
            for mac in [macs.a, macs.b] {
                let shown = try XCTUnwrap(mac.store.sessions[session.id], "\(intent), \(mac.name)")
                XCTAssertEqual(shown.startedAt, expectedStart, "\(intent), \(mac.name)")
                XCTAssertEqual(shown.pageTag, "math", "\(intent), \(mac.name)")
            }
            if intent != "an edit of the start" {
                XCTAssertEqual(macs.b.store.sessions[session.id]?.length(now: macs.b.store.now), 45 * 60,
                               "\(intent): the time that really passed")
            }
        }
    }

    /// The moved start is in the row, so a relaunch keeps it, still unsent, and the Stop
    /// after the relaunch carries it.
    func testAClockFollowSurvivesARelaunchAndTheNextStopCarriesIt() async throws {
        let macs = try await TwoMacs.make()
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        try await macs.sync()
        advance(macs.a, by: 30 * 60)
        setClock(macs.a, by: -3_600)
        let moved = session.startedAt.addingTimeInterval(-3_600)
        try await macs.a.store.flush()

        let clock = try XCTUnwrap(macs.a.store.clock as? FixedClock).advanced(by: 60)
        let relaunched = try await SimulatedMac("mac-a", clock: clock, database: macs.a.database)
        XCTAssertEqual(relaunched.store.runningSession?.startedAt, moved, "kept across the relaunch")
        let again = TwoMacs(a: relaunched, b: macs.b)
        try await again.sync()
        XCTAssertEqual(relaunched.store.runningSession?.startedAt, moved, "and across B's ops read again")
        XCTAssertEqual(macs.b.store.sessions[session.id]?.startedAt, session.startedAt, "still unsent")

        relaunched.store.stopTimer()
        try await again.sync()
        XCTAssertEqual(macs.b.store.sessions[session.id]?.startedAt, moved)
        XCTAssertEqual(macs.b.store.sessions[session.id]?.endedAt, relaunched.store.now)
        XCTAssertEqual(relaunched.replica.state, macs.b.replica.state)
    }

    /// An edit of A's own that sync overrules, B's clock running days ahead, settles the
    /// row from the merged state; the start the follow moved, which the edit did not touch,
    /// stays A's.
    func testAnOverruledEditKeepsTheStartTheFollowMoved() async throws {
        let macs = try await TwoMacs.make(clockB: Fixtures.clock.advanced(byDays: 2))
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        try await macs.sync()
        try edit(macs.b, session.id) { $0.pageTag = "math" }
        try await macs.sync()
        advance(macs.a, by: 30 * 60)
        setClock(macs.a, by: -3_600)
        try edit(macs.a, session.id) { $0.pageTag = "biology" }
        let shown = try XCTUnwrap(macs.a.store.runningSession)
        XCTAssertEqual(shown.pageTag, "math", "B's later class wins")
        XCTAssertEqual(shown.startedAt, session.startedAt.addingTimeInterval(-3_600), "A's moved start stays")
    }

    /// A start the other Mac sends for the session A's timer runs, after A's clock follow
    /// moved it, wins whole, by a line or in a snapshot, and so does one that beats an edit
    /// of A's own start: the start A kept was A's only while nothing newer came.
    func testAStartFromTheOtherMacReplacesTheStartTheFollowMoved() async throws {
        for bySnapshot in [false, true] {
            let label = bySnapshot ? "in a snapshot" : "by a line"
            let macs = try await TwoMacs.make()
            let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
            try await macs.sync()
            advance(macs.a, by: 30 * 60)
            advance(macs.b, by: 31 * 60)
            setClock(macs.a, by: -3_600)
            let bStart = session.startedAt.addingTimeInterval(-20 * 60)
            try edit(macs.b, session.id) { $0.startedAt = bStart }
            if bySnapshot {
                let record = try XCTUnwrap(macs.b.replica.state[session: session.id])
                XCTAssertTrue(macs.a.store.receive(SyncIncoming(sessions: [session.id: record])), label)
            } else {
                try await macs.sync()
            }
            XCTAssertEqual(macs.a.store.runningSession?.startedAt, bStart, "\(label): B's start, whole")
            XCTAssertEqual(macs.a.store.runningSession?.id, session.id, "\(label): still A's timer's")
        }

        let macs = try await TwoMacs.make(clockB: Fixtures.clock.advanced(byDays: 2))
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        try await macs.sync()
        let bStart = session.startedAt.addingTimeInterval(-20 * 60)
        try edit(macs.b, session.id) { $0.startedAt = bStart }
        try await macs.sync()
        advance(macs.a, by: 30 * 60)
        try edit(macs.a, session.id) { $0.startedAt = session.startedAt.addingTimeInterval(-5 * 60) }
        XCTAssertEqual(macs.a.store.runningSession?.startedAt, bStart, "A's own start, overruled, shows B's")
        try await macs.a.store.flush()
        XCTAssertEqual(try macs.a.database.loadSessions().first?.startedAt, bStart, "on disk too")
    }

    /// Deleting the running session after the clock follow moved its start, and undoing
    /// the delete, brings it back on the timer from the moved start, still A's own until
    /// the Stop carries it, since no start or end from B came meanwhile.
    func testUndoingTheDeleteOfTheRunningSessionKeepsTheStartTheFollowMoved() async throws {
        let macs = try await TwoMacs.make()
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        try await macs.sync()
        advance(macs.a, by: 30 * 60)
        setClock(macs.a, by: -3_600)
        let moved = session.startedAt.addingTimeInterval(-3_600)
        macs.a.store.deleteSession(session.id)
        try await macs.sync()
        XCTAssertNil(macs.b.store.sessions[session.id])
        macs.a.store.undo()
        XCTAssertEqual(macs.a.store.runningSession?.id, session.id, "back on the timer")
        XCTAssertEqual(macs.a.store.runningSession?.startedAt, moved, "from the moved start")
        advance(macs.a, by: 10 * 60)
        macs.a.store.stopTimer()
        try await macs.sync()
        XCTAssertEqual(macs.b.store.sessions[session.id]?.startedAt, moved, "which the Stop carries")
        XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
    }

    /// An editor opened before the clock was set and saved after holds the start as it
    /// was then; a start the user left alone is not a change, so a change of class never
    /// puts back the start the follow moved.
    func testAnEditMadeAcrossAClockSettingKeepsTheMovedStart() async throws {
        let (store, _, undo) = try await syncingStore()
        defer { withExtendedLifetime(undo) {} }
        let session = try XCTUnwrap(store.startTimer(page: "history"))
        store.clock = Fixtures.clock.advanced(by: 30 * 60)
        var draft = try XCTUnwrap(store.sessions[session.id])
        store.clock = Fixtures.clock.advanced(by: 30 * 60).settingTime(by: -3_600)
        draft.pageTag = "math"
        XCTAssertNil(store.editSession(draft))
        let shown = try XCTUnwrap(store.runningSession)
        XCTAssertEqual(shown.pageTag, "math")
        XCTAssertEqual(shown.startedAt, session.startedAt.addingTimeInterval(-3_600), "the follow's start, not the draft's")
    }

    // MARK: - Undo, redo and a session brought back running

    /// A Stop undone and redone around B's edit of the start, which B made seeing the
    /// session running: whether A undoes before or after hearing B, the session runs on A's
    /// timer from B's start, and the redone Stop ends it where the Stop did. When B moved
    /// the start past that end, the redo puts back the whole interval the Stop made rather
    /// than end the session before it starts.
    func testUndoAndRedoOfAStopAroundTheOtherMacsEditOfTheStart() async throws {
        for startPastTheEnd in [false, true] {
            for undoFirst in [false, true] {
                let label = "\(startPastTheEnd ? "start moved past the end" : "start moved earlier"), "
                    + "\(undoFirst ? "undone before hearing B" : "undone after")"
                let macs = try await TwoMacs.make()
                let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
                try await macs.sync()
                advance(macs.a, by: 40 * 60)
                advance(macs.b, by: 40 * 60)
                macs.a.store.stopTimer()
                let end = macs.a.store.now
                advance(macs.a, by: 60)
                advance(macs.b, by: 2 * 60)
                let bStart = startPastTheEnd ? end.addingTimeInterval(60) : session.startedAt.addingTimeInterval(-10 * 60)
                try edit(macs.b, session.id) { $0.startedAt = bStart }
                if undoFirst { macs.a.store.undo() }
                try await macs.sync()
                try await macs.sync()
                if !undoFirst {
                    XCTAssertEqual(macs.a.store.runningSession?.id, session.id, "\(label): B's start brought it back on A's timer")
                    macs.a.store.undo()
                    try await macs.sync()
                }
                XCTAssertEqual(macs.a.replica.state, macs.b.replica.state, label)
                for mac in [macs.a, macs.b] {
                    let shown = try XCTUnwrap(mac.store.sessions[session.id], "\(label), \(mac.name)")
                    XCTAssertTrue(shown.isRunning, "\(label), \(mac.name): the Stop undone")
                    XCTAssertEqual(shown.startedAt, bStart, "\(label), \(mac.name): B's later start")
                }
                XCTAssertEqual(macs.a.store.runningSession?.id, session.id, "\(label): on A's timer")

                advance(macs.a, by: 60)
                macs.a.store.redo()
                try await macs.sync()
                XCTAssertEqual(macs.a.replica.state, macs.b.replica.state, label)
                let expectedStart = startPastTheEnd ? session.startedAt : bStart
                for mac in [macs.a, macs.b] {
                    let shown = try XCTUnwrap(mac.store.sessions[session.id], "\(label), \(mac.name)")
                    XCTAssertEqual(shown.endedAt, end, "\(label), \(mac.name): the Stop redone")
                    XCTAssertEqual(shown.startedAt, expectedStart, "\(label), \(mac.name)")
                    XCTAssertFalse(shown.hasConflictingTimes, "\(label), \(mac.name): never ends before it starts")
                }
                XCTAssertEqual(macs.a.store.studyTimer, .idle, label)
            }
        }
    }

    /// B's start brings back running a session A's timer stopped, after A's timer has
    /// moved on, so it runs with no Mac timing it. Undoing that Start and then the Stop
    /// frees the timer and gives the session back to it, rather than leave it running with
    /// no timer while the timer sits idle.
    func testUndoingTheStopOfASessionBroughtBackGivesItBackToTheFreedTimer() async throws {
        let macs = try await TwoMacs.make()
        let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
        try await macs.sync()
        advance(macs.a, by: 40 * 60)
        advance(macs.b, by: 40 * 60)
        macs.a.store.stopTimer()
        advance(macs.a, by: 60)
        let next = try XCTUnwrap(macs.a.store.startTimer(page: "math"))
        advance(macs.b, by: 2 * 60)
        try edit(macs.b, session.id) { $0.startedAt = $0.startedAt.addingTimeInterval(-10 * 60) }
        try await macs.sync()
        try await macs.sync()
        let back = try XCTUnwrap(macs.a.store.sessions[session.id])
        XCTAssertTrue(macs.a.store.isTimedByNoMac(back), "A's timer runs the next one")

        macs.a.store.undo()
        XCTAssertNil(macs.a.store.sessions[next.id], "the next Start undone")
        macs.a.store.undo()
        XCTAssertEqual(macs.a.store.runningSession?.id, session.id, "the Stop undone gives it back to the timer")
        XCTAssertEqual(macs.a.store.runningSession?.startedAt, session.startedAt.addingTimeInterval(-10 * 60), "from B's start")
        try await macs.a.store.flush()
        XCTAssertEqual(try macs.a.database.loadSessions().first { $0.id == session.id }?.timedHere, true, "on disk")
        macs.a.store.redo()
        XCTAssertEqual(macs.a.store.studyTimer, .idle, "and the Stop redone ends it")
        XCTAssertNotNil(macs.a.store.sessions[session.id]?.endedAt)
    }

    /// Only an undone Stop gives the timer back a session. A edits the class of the session
    /// its timer runs; B deletes it, which stops A's timer, and undoes the delete, so it
    /// comes back running with no Mac timing it while A's timer is free. Undoing or redoing
    /// A's class edit then leaves it as it is, timed by no Mac and marked for an end, rather
    /// than hand it to the idle timer as though a Stop had been undone.
    func testUndoingOrRedoingAClassEditLeavesASessionTimedByNoMacAsItIs() async throws {
        for step in ["undo", "redo"] {
            let macs = try await TwoMacs.make()
            let session = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
            advance(macs.a, by: 10 * 60)
            try edit(macs.a, session.id) { $0.pageTag = "math" }
            XCTAssertEqual(macs.a.undo.undoActionName, "Edit Session", step)
            if step == "redo" { macs.a.store.undo() }
            try await macs.sync()
            advance(macs.a, by: 10 * 60)
            advance(macs.b, by: 10 * 60)
            macs.b.store.deleteSession(session.id)
            try await macs.sync()
            XCTAssertEqual(macs.a.store.studyTimer, .idle, "\(step): B's delete stopped A's timer")
            macs.b.store.undo()
            try await macs.sync()
            let back = try XCTUnwrap(macs.a.store.sessions[session.id], step)
            XCTAssertTrue(back.isRunning, step)
            XCTAssertTrue(macs.a.store.isTimedByNoMac(back), "\(step): back running, timed by no Mac")

            if step == "undo" { macs.a.store.undo() } else { macs.a.store.redo() }
            try await macs.a.store.flush()
            let after = try XCTUnwrap(macs.a.store.sessions[session.id], step)
            XCTAssertEqual(after.pageTag, step == "undo" ? "history" : "math", "\(step): the class edit itself")
            XCTAssertFalse(after.timedHere, "\(step): not handed to the timer")
            XCTAssertEqual(macs.a.store.studyTimer, .idle, "\(step): the timer stays idle")
            XCTAssertTrue(macs.a.store.isTimedByNoMac(after), "\(step): still marked for an end")
            XCTAssertEqual(try macs.a.database.loadSessions().first { $0.id == session.id }?.timedHere, false, "\(step): on disk")
            try await macs.sync()
            XCTAssertEqual(macs.a.replica.state, macs.b.replica.state, step)
        }
    }

    /// B gives two of A's sessions ends and undoes both, and A hears both comebacks in one
    /// batch with its timer idle: the timer takes back exactly one, the one that started
    /// last, whatever order their random ids fall in, and the other runs with no Mac
    /// timing it, marked.
    func testTwoSessionsBroughtBackInOneBatchGiveTheTimerTheLaterOne() async throws {
        var orders: Set<Bool> = []
        var attempts = 0
        while orders.count < 2 {
            attempts += 1
            guard attempts <= 40 else { return XCTFail("the two ids never fell both ways round") }
            let macs = try await TwoMacs.make()
            let first = try XCTUnwrap(macs.a.store.startTimer(page: "history"))
            try await macs.sync()
            advance(macs.a, by: 30 * 60)
            advance(macs.b, by: 30 * 60)
            try edit(macs.b, first.id) { $0.endedAt = first.startedAt.addingTimeInterval(20 * 60) }
            try await macs.sync()
            XCTAssertEqual(macs.a.store.studyTimer, .idle)
            let second = try XCTUnwrap(macs.a.store.startTimer(page: "math"))
            try await macs.sync()
            advance(macs.a, by: 30 * 60)
            advance(macs.b, by: 30 * 60)
            try edit(macs.b, second.id) { $0.endedAt = second.startedAt.addingTimeInterval(20 * 60) }
            try await macs.sync()
            XCTAssertEqual(macs.a.store.studyTimer, .idle)
            orders.insert(first.id.uuidString < second.id.uuidString)

            macs.b.store.undo()
            macs.b.store.undo()
            try await macs.sync()
            let running = macs.a.store.sessions.values.filter { $0.timedHere && $0.isRunning }.map(\.id)
            XCTAssertEqual(running, [second.id], "the one that started last")
            XCTAssertEqual(macs.a.store.runningSession?.id, second.id)
            let other = try XCTUnwrap(macs.a.store.sessions[first.id])
            XCTAssertTrue(other.isRunning)
            XCTAssertTrue(macs.a.store.isTimedByNoMac(other), "the other runs with no Mac timing it")
            XCTAssertEqual(macs.a.replica.state, macs.b.replica.state)
        }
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
        let first = try XCTUnwrap(a.store.startTimer(page: "history"))
        assertRunningHere(a, first.id, "start")

        advance(a, by: 10 * 60)
        let second = try XCTUnwrap(a.store.startTimer(page: "math"))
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

        let third = try XCTUnwrap(a.store.startTimer(page: nil))
        try await a.store.flush()
        let relaunched = try await SimulatedMac("mac-a", clock: Fixtures.clock.advanced(by: 3_600), database: a.database)
        assertRunningHere(relaunched, third.id, "relaunch")
    }
}
