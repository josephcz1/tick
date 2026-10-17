import Foundation
import GRDB
import XCTest
@testable import TickCore

/// Pages as the second sync subject: their line and snapshot format, the outbox, one
/// transaction with the tasks a command touches, undo and redo, and Joseph's merge rules
/// for pages on two Macs.
@MainActor
final class PageSyncTests: XCTestCase {
    private let device = SyncDeviceID(rawValue: "mac-a")
    private let minute: TimeInterval = 60

    private func stamp(_ wall: Int64) -> SyncStamp {
        SyncStamp(wall: wall, counter: 0, device: device)
    }

    private func line(_ entry: SyncEntry, seq: Int64 = 1) throws -> String {
        String(decoding: try SyncWire.encode(SyncEnvelope(entry: entry, generation: "g", seq: seq)), as: UTF8.self)
    }

    private func decode(_ line: String) -> SyncWire.Line {
        SyncWire.decode(Data(line.utf8))
    }

    // MARK: - The line format

    func testEveryPageOpSurvivesTheLineFormat() throws {
        let page = Page(tag: "japan-trip", title: "Japan trip", notes: "rail pass\nhttps://example.com", kind: .ideas,
                        goalTarget: 12, goalStart: Fixtures.now, goalEnd: Fixtures.now.addingTimeInterval(86_400 * 90),
                        timeframeLabel: "next summer", timeframeEnd: Fixtures.now.addingTimeInterval(86_400 * 300),
                        createdAt: Fixtures.now, updatedAt: Fixtures.now)
        var actions: [PageOp.Action] = PageField.allCases.map { .set($0, $0.value(of: page)) }
        actions += [.set(.title, .null), .set(.goalTarget, .null), .delete, .undelete]
        for (offset, action) in actions.enumerated() {
            let entry = SyncEntry.page(PageOp(tag: "japan-trip", action: action, stamp: stamp(Int64(offset))))
            let encoded = try line(entry, seq: Int64(offset + 1))
            XCTAssertTrue(encoded.contains(#""subject":"page""#), encoded)
            XCTAssertTrue(encoded.contains(#""page":"japan-trip""#), encoded)
            XCTAssertFalse(encoded.contains(#""task""#), encoded)
            guard case .op(let decoded) = decode(String(encoded.dropLast())) else { return XCTFail("did not read: \(encoded)") }
            XCTAssertEqual(decoded.entry, entry)
        }
    }

    func testATaskLineStillHasNoSubject() throws {
        let encoded = try line(.task(SyncOp(taskID: UUID(), action: .delete, stamp: stamp(1))))
        XCTAssertFalse(encoded.contains("subject"))
        XCTAssertFalse(encoded.contains(#""page""#))
    }

    func testAnUnknownSubjectOrPageFieldStopsTheReader() {
        let list = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"subject":"list","list":"x","v":2,"wall":1,"field":"title","value":"x"}"#
        XCTAssertEqual(decode(list), .unsupported("subject list"))
        let field = #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"subject":"page","page":"school","v":2,"wall":1,"field":"colour","value":"teal"}"#
        XCTAssertEqual(decode(field), .unsupported("field colour"))
        let op = #"{"count":0,"device":"d","gen":"g","op":"archive","seq":1,"subject":"page","page":"school","v":2,"wall":1}"#
        XCTAssertEqual(decode(op), .unsupported("op archive"))
    }

    func testPageLinesNoTickWroteAreSkipped() {
        let lines = [
            // Pages arrived with format 2.
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"page","page":"school","v":1,"wall":1}"#,
            // Not a tag.
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"page","page":"School","v":2,"wall":1}"#,
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"page","page":"1st","v":2,"wall":1}"#,
            // No tag, or a task id too.
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"page","v":2,"wall":1}"#,
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"subject":"page","page":"school","task":"6F9A2C4E-0000-4000-8000-000000000001","v":2,"wall":1}"#,
            // A value its field cannot hold.
            #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"subject":"page","page":"school","v":2,"wall":1,"field":"kind","value":"board"}"#,
            #"{"count":0,"device":"d","gen":"g","op":"set","seq":1,"subject":"page","page":"school","v":2,"wall":1,"field":"goalTarget","value":2.5}"#,
            // A task line naming a page.
            #"{"count":0,"device":"d","gen":"g","op":"delete","seq":1,"page":"school","task":"6F9A2C4E-0000-4000-8000-000000000001","v":2,"wall":1}"#,
        ]
        for line in lines {
            guard case .malformed = decode(line) else { return XCTFail("read as more than malformed: \(line)") }
        }
    }

    // MARK: - Snapshots

    func testASnapshotCarriesPagesAndAFormatOneSnapshotHasNone() throws {
        var state = SyncState()
        state.apply(PageOp(tag: "school", action: .set(.title, .text("School")), stamp: stamp(1)))
        state.apply(PageOp(tag: "school", action: .set(.createdAt, .number(1)), stamp: stamp(2)))
        state.apply(PageOp(tag: "gone", action: .set(.createdAt, .number(1)), stamp: stamp(3)))
        state.apply(PageOp(tag: "gone", action: .delete, stamp: stamp(4)))
        let snapshot = SyncSnapshot(device: device, covers: [:], records: [:], pages: state.pages)
        guard case .value(let back) = SyncFiles.decodeSnapshot(try SyncFiles.encode(snapshot)) else { return XCTFail("did not read back") }
        XCTAssertEqual(back, snapshot)
        XCTAssertTrue(back.pages["gone"]?.isDeleted ?? false, "a deleted page keeps its record")

        let formatOne = Data(#"{"v":1,"device":"mac-b","covers":{},"records":{}}"#.utf8)
        guard case .value(let old) = SyncFiles.decodeSnapshot(formatOne) else { return XCTFail("a format 1 snapshot did not read") }
        XCTAssertEqual(old.pages, [:])

        let unknownField = Data(#"{"v":2,"device":"mac-b","covers":{},"records":{},"pages":{"school":{"fields":{"colour":{"value":"teal","wall":1,"count":0,"device":"mac-b"}}}}}"#.utf8)
        guard case .unsupported = SyncFiles.decodeSnapshot(unknownField) else { return XCTFail("an unknown page field must stop") }
        let notATag = Data(#"{"v":2,"device":"mac-b","covers":{},"records":{},"pages":{"Not A Tag":{"fields":{}}}}"#.utf8)
        guard case .malformed = SyncFiles.decodeSnapshot(notATag) else { return XCTFail("a page that is not a tag must be skipped") }
    }

    // MARK: - The store, the outbox and the transaction

    private func makeStore() throws -> (TaskStore, TaskDatabase, UndoManager) {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        return (store, database, undo)
    }

    private func syncingStore() async throws -> (TaskStore, TaskDatabase) {
        let (store, database, _) = try makeStore()
        try await store.load()
        try await store.startSync(SyncReplica(device: device))
        try await store.flush()
        return (store, database)
    }

    /// Synchronous, so GRDB's own async `write` is not picked inside an async test.
    private func execute(_ sql: String, in database: TaskDatabase) throws {
        try database.writer.write { try $0.execute(sql: sql) }
    }

    func testAPageEditAndATaskEditFromOneCommandAreSavedInOneTransaction() async throws {
        let (store, database) = try await syncingStore()
        let task = store.add(title: "read dune #reading")
        try await store.flush()
        let outboxBefore = try database.loadOutbox().count

        // A page that cannot be written takes the task's edit and both their ops with it.
        try execute("CREATE TRIGGER refuse_page BEFORE INSERT ON page BEGIN SELECT RAISE(ABORT, 'injected'); END", in: database)
        let page = Page(tag: "reading", title: "Reading", createdAt: Fixtures.now, updatedAt: Fixtures.now)
        store.perform(CompositeCommand(undoName: "Both", [
            EditTitle(taskID: task.id, previousTitle: task.title, newTitle: "read dune again #reading",
                      previousUpdatedAt: task.updatedAt, newUpdatedAt: Fixtures.now),
            EditPage(tag: "reading", previous: nil, new: page, fields: Set(PageField.allCases), undoName: "New Page"),
        ]))
        do {
            try await store.flush()
            XCTFail("the injected failure should surface")
        } catch {}
        XCTAssertEqual(try database.loadAll().first?.title, "read dune #reading", "the task edit rolled back with the page")
        XCTAssertEqual(try database.loadPages(), [])
        XCTAssertEqual(try database.loadOutbox().count, outboxBefore, "and so did every op")
        XCTAssertNil(try database.loadSyncState()[page: "reading"])

        try execute("DROP TRIGGER refuse_page", in: database)
        try await store.flush()
        XCTAssertEqual(try database.loadAll().first?.title, "read dune again #reading")
        XCTAssertEqual(try database.loadPages().map(\.tag), ["reading"])
        let ops = Array(try database.loadOutbox().dropFirst(outboxBefore))
        XCTAssertEqual(ops.compactMap(\.taskOp).count, 1, "the title")
        XCTAssertEqual(ops.compactMap(\.pageOp).count, PageField.allCases.count, "every field of the new page")
        XCTAssertEqual(ops.map(\.stamp), ops.map(\.stamp).sorted(), "in the order they were made")
        XCTAssertEqual(try database.loadSyncState()[page: "reading"]?.isComplete, true)
    }

    func testPagesSurviveARelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tick-pages-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("tasks.sqlite")
        do {
            let database = try TaskDatabase.open(at: url, now: Fixtures.now)
            let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
            try await store.load()
            store.createPage(tag: "school", title: "School")
            store.editPageNotes("school", to: "  office hours tue  ")
            store.setPageGoal("school", target: 4, start: Fixtures.now, end: Fixtures.now.addingTimeInterval(86_400))
            try await store.flush()
            try database.close()
        }
        let database = try TaskDatabase.open(at: url, now: Fixtures.now)
        defer { try? database.close() }
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        let page = try XCTUnwrap(store.page("school"))
        XCTAssertEqual(page.title, "School")
        XCTAssertEqual(page.notes, "office hours tue", "trimmed")
        XCTAssertEqual(page.goalTarget, 4)
    }

    // MARK: - Undo and redo

    func testEveryPageCommandUndoesAndRedoes() async throws {
        let (store, database, undo) = try makeStore()
        try await store.load()

        store.createPage(tag: "school", title: "School")
        let made = try XCTUnwrap(store.page("school"))
        XCTAssertEqual(undo.undoActionName, "New Page")
        store.undo()
        XCTAssertNil(store.page("school"))
        store.redo()
        XCTAssertEqual(store.page("school"), made)

        let edits: [(String, () -> Void, (Page) -> Bool)] = [
            ("Rename Page", { store.renamePage("school", to: "Classes") }, { $0.title == "Classes" }),
            ("Edit Page Notes", { store.editPageNotes("school", to: "bring the lab book") }, { $0.notes == "bring the lab book" }),
            ("Use as Ideas Page", { store.setPageKind("school", to: .ideas) }, { $0.kind == .ideas }),
            ("Set Goal", { store.setPageGoal("school", target: 10, start: Fixtures.now, end: nil) }, { $0.goalTarget == 10 }),
            ("Set Timeframe", { store.setPageTimeframe("school", label: "this fall", end: Fixtures.now) }, { $0.timeframeLabel == "this fall" }),
        ]
        for (name, edit, holds) in edits {
            let before = try XCTUnwrap(store.page("school"))
            edit()
            XCTAssertEqual(undo.undoActionName, name)
            XCTAssertTrue(holds(try XCTUnwrap(store.page("school"))), name)
            store.undo()
            XCTAssertEqual(store.page("school"), before, "undo of \(name)")
            store.redo()
            XCTAssertTrue(holds(try XCTUnwrap(store.page("school"))), "redo of \(name)")
        }

        let whole = try XCTUnwrap(store.page("school"))
        store.deletePageRecord("school")
        XCTAssertNil(store.page("school"))
        store.undo()
        XCTAssertEqual(store.page("school"), whole, "undoing the delete brings every field back")
        store.redo()
        XCTAssertNil(store.page("school"))
        try await store.flush()
        XCTAssertEqual(try database.loadPages(), [])
    }

    func testTheFirstEditOfATagWithNoRecordMakesOneAndItsUndoRemovesIt() async throws {
        let (store, database, undo) = try makeStore()
        defer { withExtendedLifetime(undo) {} }
        try await store.load()
        store.add(title: "kanji drills #japanese")
        store.renamePage("japanese", to: "日本語")
        XCTAssertEqual(store.page("japanese")?.title, "日本語")
        XCTAssertEqual(store.page("japanese")?.displayName, "日本語")
        store.undo()
        XCTAssertNil(store.page("japanese"))
        try await store.flush()
        XCTAssertEqual(try database.loadPages(), [])
    }

    func testAnEditThatChangesNothingRecordsNothing() async throws {
        let (store, _, undo) = try makeStore()
        try await store.load()
        store.createPage(tag: "school", title: "School")
        store.editPageNotes("school", to: "  ")
        store.renamePage("school", to: " School ")
        XCTAssertEqual(undo.undoActionName, "New Page", "neither edit was recorded")
        store.editPageNotes("school", to: "x")
        store.editPageNotes("school", to: "  ")
        XCTAssertNil(store.page("school")?.notes, "blank clears the notes")
    }

    func testNoPageIsMadeForSomethingThatIsNotATag() async throws {
        let (store, _, _) = try makeStore()
        try await store.load()
        XCTAssertNil(store.createPage(tag: "Not a tag", title: nil))
        store.renamePage("#school", to: "x")
        XCTAssertTrue(store.pages.isEmpty)
    }

    func testTheDisplayNameComesFromTheTagUntilThePageIsNamed() {
        XCTAssertEqual(Page.displayName(title: nil, tag: "japan-trip"), "Japan trip")
        XCTAssertEqual(Page.displayName(title: nil, tag: "to_read"), "To read")
        XCTAssertEqual(Page.displayName(title: "  ", tag: "school"), "School")
        XCTAssertEqual(Page.displayName(title: "Classes", tag: "school"), "Classes")
    }

    // MARK: - Two Macs

    private func makeMacs() async throws -> TwoMacs {
        let folder = try makeTemporaryCloudDrive(for: self).appendingPathComponent("Tick Sync", isDirectory: true)
        return try await TwoMacs.make(folder: folder)
    }

    func testAPageMadeOnOneMacAppearsOnTheOther() async throws {
        let macs = try await makeMacs()
        macs.a.store.createPage(tag: "school", title: "School")
        macs.a.store.editPageNotes("school", to: "office hours tue")
        try await macs.sync()
        let page = try XCTUnwrap(macs.b.store.page("school"))
        XCTAssertEqual(page.title, "School")
        XCTAssertEqual(page.notes, "office hours tue")
        XCTAssertEqual(try macs.b.database.loadPages().map(\.tag), ["school"])
    }

    func testPageNotesEditedOnBothMacsKeepTheLaterEditAndOtherFieldsBothSurvive() async throws {
        let macs = try await makeMacs()
        macs.a.store.createPage(tag: "school", title: "School")
        try await macs.sync()

        macs.a.store.editPageNotes("school", to: "from A")
        macs.a.store.setPageKind("school", to: .ideas)
        macs.b.advance(by: minute)
        macs.b.store.editPageNotes("school", to: "from B, a minute later")
        macs.b.store.renamePage("school", to: "Classes")
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let page = try XCTUnwrap(mac.store.page("school"), mac.name)
            XCTAssertEqual(page.notes, "from B, a minute later", mac.name)
            XCTAssertEqual(page.title, "Classes", mac.name)
            XCTAssertEqual(page.kind, .ideas, mac.name)
        }
    }

    func testAPageDeletedOnOneMacWhileATaskIsAddedToItOnTheOther() async throws {
        let macs = try await makeMacs()
        macs.a.store.createPage(tag: "school", title: "School")
        try await macs.sync()

        macs.a.store.deletePageRecord("school")
        let added = macs.b.store.add(title: "history essay #school")
        macs.b.store.editPageNotes("school", to: "edited after the delete")
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            XCTAssertNil(mac.store.page("school"), "\(mac.name): the delete wins over the later edit")
            XCTAssertEqual(mac.store.task(id: added.id)?.title, "history essay #school", "\(mac.name): the new task stays, with its tag")
            XCTAssertEqual(try mac.database.loadPages(), [], mac.name)
        }
    }

    func testTheFirstEditsOfATagOnBothMacsAtOnceBothSurvive() async throws {
        let macs = try await makeMacs()
        macs.a.store.add(title: "history essay #school")
        try await macs.sync()

        // Neither Mac has a record for the tag yet.
        macs.a.store.renamePage("school", to: "Classes")
        macs.b.advance(by: minute)
        macs.b.store.editPageNotes("school", to: "office hours tue")
        macs.b.store.setPageKind("school", to: .ideas)
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let page = try XCTUnwrap(mac.store.page("school"), mac.name)
            XCTAssertEqual(page.title, "Classes", "\(mac.name): the later first edit did not wipe the rename")
            XCTAssertEqual(page.notes, "office hours tue", mac.name)
            XCTAssertEqual(page.kind, .ideas, mac.name)
        }
    }

    /// The other Mac's goal for a page arrives without the page's `createdAt`, so the page
    /// is not whole here yet; this Mac then names it. Its page shows the goal at once.
    func testAFirstEditOverPartOfTheOtherMacsPageShowsWhatArrivedOfIt() async throws {
        let macs = try await TwoMacs.make()
        macs.b.store.setPageGoal("pset", target: 5, start: Fixtures.now, end: nil)
        try await macs.deliver(from: macs.b, to: macs.a, count: 3)
        XCTAssertNil(macs.a.store.page("pset"), "goal fields alone are not a page")

        macs.a.advance(by: minute)
        macs.a.store.renamePage("pset", to: "Problem sets")
        let page = try XCTUnwrap(macs.a.store.page("pset"))
        XCTAssertEqual(page.title, "Problem sets")
        XCTAssertEqual(page.goalTarget, 5, "the goal that arrived is part of the page now")
        try await macs.sync()
        XCTAssertEqual(macs.b.store.page("pset")?.title, "Problem sets")
        XCTAssertEqual(macs.b.store.page("pset")?.goalTarget, 5)
    }

    func testANewPageSendsOnlyWhatTheUserSet() async throws {
        let (store, database) = try await syncingStore()
        store.createPage(tag: "school", title: "School")
        try await store.flush()
        let fields = try database.loadOutbox().compactMap(\.pageOp).compactMap { op -> PageField? in
            if case .set(let field, _) = op.action { return field }
            return nil
        }
        XCTAssertEqual(fields, [.title, .createdAt])
    }

    func testUndoingTheDeleteOfAPageTheOtherMacDeletedLeavesItDeleted() async throws {
        let macs = try await makeMacs()
        macs.a.store.createPage(tag: "school", title: "School")
        try await macs.sync()
        macs.a.store.deletePageRecord("school")
        macs.b.advance(by: minute)
        macs.b.store.renamePage("school", to: "renamed")
        macs.b.advance(by: minute)
        macs.b.store.deletePageRecord("school")
        try await macs.sync()

        // A's undo: the newest delete is B's, so the page stays deleted.
        macs.a.store.undo()
        try await macs.sync()
        for mac in [macs.a, macs.b] {
            XCTAssertNil(mac.store.page("school"), mac.name)
        }
    }

    func testATaskAndAPageChangeNeverCoalesceAndEachKeepsItsNewest() {
        let task = Fixtures.task(title: "x")
        let page = Page(tag: "school", createdAt: Fixtures.now, updatedAt: Fixtures.now)
        var renamed = page
        renamed.title = "Classes"
        let coalesced = TaskChange.coalesced([.upsertPage(page, .local), .upsert(task, .local), .upsertPage(renamed, .local)])
        XCTAssertEqual(coalesced, [.upsertPage(renamed, .local), .upsert(task, .local)])
    }

    func testAPageChangedWhileTheListLoadsIsNotWipedByTheLoad() async throws {
        let database = try TaskDatabase.inMemory()
        try database.apply([.upsertPage(Page(tag: "gone", createdAt: Fixtures.now, updatedAt: Fixtures.now), .local),
                            .upsertPage(Page(tag: "school", createdAt: Fixtures.now, updatedAt: Fixtures.now), .local)])
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.hydrate {
            let snapshot = (try database.loadAll(), try database.loadPages())
            store.renamePage("school", to: "Classes")
            store.createPage(tag: "reading", title: "Books")
            store.perform(EditPage(tag: "gone", previous: snapshot.1.first { $0.tag == "gone" }, new: nil, fields: [], undoName: "Delete Page"))
            return snapshot
        }
        XCTAssertEqual(store.page("school")?.title, "Classes")
        XCTAssertEqual(store.page("reading")?.title, "Books")
        XCTAssertNil(store.page("gone"))
    }

    func testUndoingAPageDeleteBringsItBackWithTheOtherMacsLaterEdits() async throws {
        let macs = try await makeMacs()
        macs.a.store.createPage(tag: "school", title: "School")
        try await macs.sync()
        macs.a.store.deletePageRecord("school")
        macs.b.advance(by: minute)
        macs.b.store.editPageNotes("school", to: "edited meanwhile")
        try await macs.sync()

        macs.a.advance(by: minute * 2)
        macs.a.store.undo()
        try await macs.sync()
        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.page("school")?.notes, "edited meanwhile", mac.name)
            XCTAssertEqual(mac.store.page("school")?.title, "School", mac.name)
        }
    }

    func testMakingAPageAgainWithTheTagOfADeletedOneBringsItBackOnBothMacs() async throws {
        let macs = try await makeMacs()
        macs.a.store.createPage(tag: "school", title: "School")
        try await macs.sync()
        macs.b.store.deletePageRecord("school")
        try await macs.sync()
        XCTAssertNil(macs.a.store.page("school"))

        macs.a.advance(by: minute)
        macs.a.store.createPage(tag: "school", title: "School again")
        try await macs.sync()
        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.page("school")?.title, "School again", mac.name)
        }
    }

    func testAPageMadeBeforeSyncWasOnReachesTheOtherMacInTheFirstSnapshot() async throws {
        let folder = try makeTemporaryCloudDrive(for: self).appendingPathComponent("Tick Sync", isDirectory: true)
        let database = try TaskDatabase.inMemory()
        let page = Page(tag: "reading", title: "Books", createdAt: Fixtures.now, updatedAt: Fixtures.now)
        try database.apply([.upsertPage(page, .local)])
        let a = try await SimulatedMac("mac-a", folder: folder, database: database)
        try await XCTUnwrap(a.engine).writeSnapshot()
        let b = try await SimulatedMac("mac-b", folder: folder)
        try await XCTUnwrap(b.engine).pull()
        try await b.store.flush()
        XCTAssertEqual(b.store.page("reading")?.title, "Books")
    }
}
