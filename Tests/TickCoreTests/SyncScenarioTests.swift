import Foundation
import XCTest
@testable import TickCore

/// Joseph's sync rules, one scenario each, through real store intents on two Macs.
///
/// Done means checks 3, 4 and 6 of `docs/plans/2026-10-08-mac-sync.md`. The tag-colour
/// scenario of check 3 arrives with tag colour sync in slice 3b.
@MainActor
final class SyncScenarioTests: XCTestCase {
    private let minute: TimeInterval = 60
    private let day: TimeInterval = 86_400
    private let monday = Fixtures.date(2026, 9, 21)
    private let tuesday = Fixtures.date(2026, 9, 22)
    private let friday = Fixtures.date(2026, 9, 25)

    /// Two Macs sharing one temporary `Tick Sync` folder through the real transport.
    private func makeMacs(clockA: FixedClock = Fixtures.clock, clockB: FixedClock = Fixtures.clock) async throws -> TwoMacs {
        let folder = try makeTemporaryCloudDrive(for: self).appendingPathComponent("Tick Sync", isDirectory: true)
        return try await TwoMacs.make(clockA: clockA, clockB: clockB, folder: folder)
    }

    // MARK: - Check 3: the merge rules

    func testDifferentFieldsChangedOnEachMacBothSurvive() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "buy milk")
        try await macs.sync()

        macs.a.store.toggleComplete(task.id)
        macs.b.store.editTitle(task.id, to: "buy oat milk")
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let merged = try XCTUnwrap(mac.store.task(id: task.id), mac.name)
            XCTAssertEqual(merged.title, "buy oat milk", mac.name)
            XCTAssertTrue(merged.isCompleted, mac.name)
        }
    }

    func testTheSameFieldEditedOnBothKeepsTheLaterEdit() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "call mom")
        try await macs.sync()

        macs.a.store.editTitle(task.id, to: "call mom at noon", reparse: false)
        macs.b.advance(by: minute)
        macs.b.store.editTitle(task.id, to: "call mom tonight", reparse: false)
        try await macs.sync()

        XCTAssertEqual(macs.a.store.task(id: task.id)?.title, "call mom tonight")
        XCTAssertEqual(macs.b.store.task(id: task.id)?.title, "call mom tonight")
    }

    func testADeleteBeatsALaterEdit() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "renew passport")
        try await macs.sync()

        macs.a.store.delete(task.id)
        macs.b.advance(by: minute)
        macs.b.store.editTitle(task.id, to: "renew passport before the trip", reparse: false)
        try await macs.sync()

        XCTAssertNil(macs.a.store.task(id: task.id))
        XCTAssertNil(macs.b.store.task(id: task.id))
        XCTAssertNil(try macs.b.rowsOnDisk()[task.id], "and it is gone from disk too")
    }

    func testUndoingADeleteBringsTheTaskBackWithTheOtherMacsLaterEdits() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "renew passport")
        try await macs.sync()

        macs.a.store.delete(task.id)
        macs.b.advance(by: minute)
        macs.b.store.editTitle(task.id, to: "renew passport before the trip", reparse: false)
        try await macs.sync()
        XCTAssertNil(macs.b.store.task(id: task.id))

        macs.a.advance(by: 2 * minute)
        macs.a.store.undo()
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.task(id: task.id)?.title, "renew passport before the trip", mac.name)
        }
    }

    func testRedoingAnAddDoesNotBringBackATaskTheOtherMacDeleted() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "buy milk")
        try await macs.sync()

        macs.b.advance(by: minute)
        macs.b.store.delete(task.id)
        try await macs.sync()
        XCTAssertNil(macs.a.store.task(id: task.id))

        macs.a.store.undo()
        macs.a.store.redo()
        try await macs.sync()

        XCTAssertNil(macs.a.store.task(id: task.id), "delete wins")
        XCTAssertNil(macs.b.store.task(id: task.id))
    }

    func testUndoingATitleEditAfterTheOtherMacChangedTheDueDateLeavesTheDateAlone() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "ship the deck", dueAt: tuesday)
        try await macs.sync()

        macs.a.store.editTitle(task.id, to: "ship the final deck", reparse: false)
        macs.b.advance(by: minute)
        macs.b.store.reschedule(task.id, to: friday, hasTime: false)
        try await macs.sync()

        macs.a.advance(by: 2 * minute)
        macs.a.store.undo()
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let merged = try XCTUnwrap(mac.store.task(id: task.id), mac.name)
            XCTAssertEqual(merged.title, "ship the deck", mac.name)
            XCTAssertEqual(merged.dueAt, friday, mac.name)
        }
    }

    func testATaskAddedOnEachMacAtOnceGivesTwoTasks() async throws {
        let macs = try await makeMacs()
        macs.a.store.add(title: "buy milk")
        macs.b.store.add(title: "buy milk")
        try await macs.sync()

        XCTAssertEqual(macs.a.store.tasks.map(\.title), ["buy milk", "buy milk"])
        XCTAssertEqual(Set(macs.a.store.tasks.map(\.id)), Set(macs.b.store.tasks.map(\.id)))
    }

    func testAnEditMadeWhileTheOtherMacIsOfflineForThreeDaysStillArrives() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "file taxes", dueAt: friday)
        try await macs.sync()

        macs.a.store.editNotes(task.id, to: "receipts are in the blue folder")
        try await macs.a.publish()
        macs.a.advance(by: 3 * day)
        macs.b.advance(by: 3 * day)
        try await macs.sync()

        XCTAssertEqual(macs.b.store.task(id: task.id)?.notes, "receipts are in the blue folder")
    }

    func testAClockAFewMinutesWrongOnOneMacStillMerges() async throws {
        // Mac B's clock is five minutes slow.
        let macs = try await makeMacs(clockB: Fixtures.clock.advanced(by: -5 * 60))
        let task = macs.a.store.add(title: "book flights")
        try await macs.sync()

        macs.a.store.editTitle(task.id, to: "book flights to Boston", reparse: false)
        try await macs.sync()
        // A minute later in real time, B edits the title it now shows: its clock reads
        // four minutes before A's edit, yet its edit is the later one and must win.
        macs.b.advance(by: minute)
        macs.b.store.editTitle(task.id, to: "book flights to Boston and back", reparse: false)
        macs.a.store.toggleComplete(task.id)
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let merged = try XCTUnwrap(mac.store.task(id: task.id), mac.name)
            XCTAssertEqual(merged.title, "book flights to Boston and back", mac.name)
            XCTAssertTrue(merged.isCompleted, mac.name)
        }
    }

    func testAnEditThatLosesToAClockDaysAheadShowsTheWinnerOnBothMacs() async throws {
        // Mac A's clock runs four days ahead. Its stamps are merged as they are but pull
        // B's clock at most a day ahead, so A's edit keeps winning the field, as the plan
        // accepts, and B must show A's value rather than its own losing edit.
        let macs = try await makeMacs(clockA: Fixtures.clock.advanced(byDays: 4))
        let task = macs.a.store.add(title: "plan the trip")
        try await macs.sync()

        macs.a.store.editTitle(task.id, to: "plan the trip to Lisbon", reparse: false)
        try await macs.sync()
        macs.b.advance(by: minute)
        macs.b.store.editTitle(task.id, to: "plan the trip to Porto", reparse: false)
        XCTAssertEqual(macs.b.store.task(id: task.id)?.title, "plan the trip to Lisbon", "B's edit lost at once")
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.task(id: task.id)?.title, "plan the trip to Lisbon", mac.name)
            XCTAssertEqual(try mac.rowsOnDisk()[task.id]?.title, "plan the trip to Lisbon", mac.name)
        }
    }

    func testTagColoursEndUpTheSameOnBothMacsAndDistinctWhileThereAreSevenOrFewer() async throws {
        let macs = try await makeMacs()
        macs.a.store.add(title: "math pset #pset")
        try await macs.sync()
        XCTAssertEqual(macs.b.store.tagColors.slot(for: "pset"), macs.a.store.tagColors.slot(for: "pset"),
                       "a colour chosen on one Mac is the colour on the other")

        // Both Macs add a new tag at once: each picks the least used colour on its own,
        // which is the same slot, and the later choice moves.
        macs.a.store.add(title: "email Dieter #email")
        macs.b.advance(by: minute)
        macs.b.store.add(title: "call mom #family")
        XCTAssertEqual(macs.a.store.tagColors.slot(for: "email"), macs.b.store.tagColors.slot(for: "family"), "the clash this test is about")
        try await macs.sync()
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let slots = ["pset", "email", "family"].compactMap { mac.store.tagColors.slot(for: $0) }
            XCTAssertEqual(slots.count, 3, mac.name)
            XCTAssertEqual(Set(slots).count, 3, "\(mac.name): no two live tags share a colour")
        }
        XCTAssertEqual(macs.a.store.tagColors, macs.b.store.tagColors, "and both Macs show the same colours")
    }

    /// A colour chosen from a page's Color menu, swap and undo included, is the colour on
    /// the other Mac too, and sync never moves it away again.
    func testAChosenTagColourReachesTheOtherMacAndItsUndoDoesToo() async throws {
        let macs = try await makeMacs()
        macs.a.store.add(title: "math pset #pset")
        macs.a.store.add(title: "email Dieter #email")
        macs.a.store.add(title: "call mom #family")
        try await macs.sync()
        let email = try XCTUnwrap(macs.a.store.tagColors.slot(for: "email"))
        let pset = try XCTUnwrap(macs.a.store.tagColors.slot(for: "pset"))

        macs.a.advance(by: minute)
        macs.a.store.setTagColor("pset", to: email)
        try await macs.sync()
        try await macs.sync()
        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.tagColors.slot(for: "pset"), email, mac.name)
            XCTAssertEqual(mac.store.tagColors.slot(for: "email"), pset, "the two swapped on \(mac.name)")
        }

        macs.a.advance(by: minute)
        macs.a.store.undo()
        try await macs.sync()
        try await macs.sync()
        XCTAssertEqual(macs.b.store.tagColors.slot(for: "pset"), pset, "the undo reaches B too")
        XCTAssertEqual(macs.b.store.tagColors.slot(for: "email"), email)
        XCTAssertEqual(macs.a.store.tagColors, macs.b.store.tagColors)
    }

    /// A tag sync moved off a contested colour still holds its older choice of it. Picking
    /// that colour for another tag must not let the older choice win it back.
    func testAChosenTagColourHoldsAgainstATagSyncMovedOffIt() async throws {
        let macs = try await makeMacs()
        macs.a.store.add(title: "math pset #pset")
        try await macs.sync()
        macs.a.store.add(title: "email Dieter #email")
        macs.b.advance(by: minute)
        macs.b.store.add(title: "call mom #family")
        try await macs.sync()
        try await macs.sync()
        let email = try XCTUnwrap(macs.a.store.tagColors.slot(for: "email"))
        let pset = try XCTUnwrap(macs.a.store.tagColors.slot(for: "pset"))
        let family = try XCTUnwrap(macs.a.store.tagColors.slot(for: "family"))
        XCTAssertNotEqual(family, email, "the clash this test is about: family chose email's colour and was moved")

        macs.a.advance(by: minute)
        macs.a.store.setTagColor("pset", to: email)
        try await macs.sync()
        try await macs.sync()
        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.tagColors.slot(for: "pset"), email, "\(mac.name): the user's choice holds")
            XCTAssertEqual(mac.store.tagColors.slot(for: "email"), pset, mac.name)
            XCTAssertEqual(mac.store.tagColors.slot(for: "family"), family, mac.name)
        }

        macs.a.advance(by: minute)
        macs.a.store.undo()
        try await macs.sync()
        try await macs.sync()
        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.tagColors.slot(for: "pset"), pset, "\(mac.name): one undo puts all three back")
            XCTAssertEqual(mac.store.tagColors.slot(for: "email"), email, mac.name)
            XCTAssertEqual(mac.store.tagColors.slot(for: "family"), family, mac.name)
        }
    }

    func testTwoMacsInsertingAtOneSpotPickDifferentKeysAndRebalancingKeepsOneOrder() async throws {
        let macs = try await makeMacs()
        // Placed by hand: two tasks due the same day would otherwise order by their
        // random ids.
        let first = Fixtures.task(title: "first", dueAt: tuesday, plannedFor: tuesday, sortKey: 0)
        let last = Fixtures.task(title: "last", dueAt: tuesday, plannedFor: tuesday, sortKey: SortKey.gap)
        macs.a.store.perform(AddTask(task: first))
        macs.a.store.perform(AddTask(task: last))
        try await macs.sync()

        let fromA = macs.a.store.add(title: "between, from A", dueAt: tuesday)
        let fromB = macs.b.store.add(title: "between, from B", dueAt: tuesday)
        macs.a.store.move(fromA.id, toIndex: 1, in: .section(.today))
        macs.b.store.move(fromB.id, toIndex: 1, in: .section(.today))
        try await macs.sync()
        let keyA = try XCTUnwrap(macs.a.store.task(id: fromA.id)?.sortKey)
        let keyB = try XCTUnwrap(macs.a.store.task(id: fromB.id)?.sortKey)
        XCTAssertNotEqual(keyA, keyB, "the same spot gives different keys on different Macs")
        XCTAssertEqual(macs.a.store.orderedTaskIDs(), macs.b.store.orderedTaskIDs())
        XCTAssertEqual(macs.a.store.orderedTaskIDs().first, first.id)
        XCTAssertEqual(macs.a.store.orderedTaskIDs().last, last.id)

        // Both Macs keep dropping the last row into the second place, which halves the
        // room there at least every other move: within 80 moves it is below what can be
        // bisected, so each Mac must renumber the section, and they do it at once.
        for mac in [macs.a, macs.b] {
            for _ in 0..<80 {
                guard let row = mac.store.rows(in: .today).last else { break }
                mac.store.move(row.id, toIndex: 1, in: .section(.today))
            }
            let keys = mac.store.rows(in: .today).map(\.sortKey)
            XCTAssertTrue(zip(keys, keys.dropFirst()).allSatisfy { $1 - $0 > SortKey.minimumGap },
                          "\(mac.name) renumbered: no two neighbours are closer than can be bisected")
        }
        try await macs.sync()
        XCTAssertEqual(macs.a.store.orderedTaskIDs(), macs.b.store.orderedTaskIDs(), "one total order on both")
        XCTAssertEqual(Set(macs.a.store.orderedTaskIDs()).count, 4)
    }

    func testATagThatArrivesFromTheOtherMacKeepsTheColourThatMacChose() async throws {
        let macs = try await makeMacs()
        macs.b.store.add(title: "stretch #gym")
        macs.b.store.add(title: "water the fern #home")
        try await macs.sync()

        macs.a.advance(by: minute)
        macs.a.store.add(title: "math pset #pset")
        try await macs.sync()

        let chosen = try XCTUnwrap(macs.a.replica.tagColors["pset"])
        XCTAssertEqual(chosen.stamp.device, macs.a.device)
        XCTAssertEqual(macs.b.replica.tagColors["pset"], chosen, "B recorded no colour of its own for A's tag")
        XCTAssertEqual(macs.a.store.tagColors, macs.b.store.tagColors)
        XCTAssertEqual(Set(["gym", "home", "pset"].compactMap { macs.b.store.tagColors.slot(for: $0) }).count, 3)
    }

    func testATagWhoseColourHasNotArrivedYetIsLentOneAndTakesTheOtherMacsWhenItComes() async throws {
        // In memory, so the rows arrive before the device file that carries the colour.
        let macs = try await TwoMacs.make()
        macs.b.store.add(title: "stretch #gym")
        try await macs.sync()
        macs.a.store.add(title: "email Dieter #email")
        macs.a.store.add(title: "math pset #pset")
        try await macs.deliver(from: macs.a, to: macs.b)

        XCTAssertNotNil(macs.b.store.tagColors.slot(for: "pset"), "lent a colour to show meanwhile")
        XCTAssertNil(macs.b.replica.tagColors["pset"], "but B records no choice that would outrank A's")

        macs.b.store.receive(SyncIncoming(tagColors: macs.a.replica.tagColors))
        try await macs.b.store.flush()
        XCTAssertEqual(macs.b.store.tagColors.slot(for: "pset"), macs.a.store.tagColors.slot(for: "pset"))
        XCTAssertEqual(macs.b.store.tagColors.slot(for: "email"), macs.a.store.tagColors.slot(for: "email"))
    }

    func testALentColourStaysLentAcrossARelaunchAndTheOtherMacsChoiceStillWins() async throws {
        let a = try await SimulatedMac("mac-a")
        a.store.add(title: "math pset #pset")
        let fromA = try await a.publish()

        let mac = SyncDeviceID(rawValue: "mac-b")
        let database = try TaskDatabase.inMemory()
        try database.apply([.upsert(Fixtures.task(title: "stretch #gym"), .created)])
        let session = RememberedSession()
        func launch(firstSync: Bool) async throws -> TaskStore {
            let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database), session: session)
            try await store.load()
            let replica = SyncReplica(
                device: mac, clock: try database.loadClock(), state: try database.loadSyncState(),
                tagColors: try database.loadTagColors())
            try await store.startSync(replica, seedingTagColors: firstSync)
            try await store.flush()
            return store
        }

        let first = try await launch(firstSync: true)
        XCTAssertEqual(first.syncReplica?.tagColors["gym"]?.stamp.device, mac, "a colour from before sync is B's first choice")
        first.receive(SyncIncoming(entries: fromA))
        try await first.flush()
        let lent = try XCTUnwrap(first.tagColors.slot(for: "pset"))
        XCTAssertNil(first.syncReplica?.tagColors["pset"])

        // Tick quits before A's device file arrives, and launches again.
        let relaunched = try await launch(firstSync: false)
        XCTAssertEqual(relaunched.tagColors.slot(for: "pset"), lent, "the lent colour survives the relaunch")
        XCTAssertNil(relaunched.syncReplica?.tagColors["pset"], "without becoming B's choice")
        XCTAssertNil(try database.loadTagColors()["pset"])

        relaunched.receive(SyncIncoming(tagColors: a.replica.tagColors))
        try await relaunched.flush()
        XCTAssertEqual(relaunched.syncReplica?.tagColors["pset"], a.replica.tagColors["pset"], "A's choice wins when it comes")
    }

    func testAColourChosenWhileTheDeviceFileIsWrittenIsWrittenNextTime() {
        let replica = SyncReplica(device: SyncDeviceID(rawValue: "mac-a"))
        _ = replica.chooseTagColors(["pset": 0], now: Fixtures.now)
        let written = replica.tagColors
        // Chosen while the device file that copied `written` was still being written.
        _ = replica.chooseTagColors(["email": 1], now: Fixtures.now)
        replica.markTagColorsPublished(written)
        XCTAssertTrue(replica.tagColorsUnpublished, "the file written lacks the new choice, so the next publish writes it")

        replica.markTagColorsPublished(replica.tagColors)
        XCTAssertFalse(replica.tagColorsUnpublished)
    }

    func testDeliveriesThatRepeatOrArriveInPiecesChangeNothingExtra() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "water plants", dueAt: friday)
        macs.a.store.editNotes(task.id, to: "the fern too")
        macs.a.store.toggleComplete(task.id)

        // Each op on its own, then everything again.
        try await macs.a.publish()
        for _ in macs.a.log {
            try await macs.deliver(from: macs.a, to: macs.b, count: 1)
        }
        try await macs.redeliverEverything(from: macs.a, to: macs.b)

        let onB = try XCTUnwrap(macs.b.store.task(id: task.id))
        let onA = try XCTUnwrap(macs.a.store.task(id: task.id))
        XCTAssertEqual(onB.notes, "the fern too")
        XCTAssertEqual(onB.completedAt, onA.completedAt)
        XCTAssertEqual(macs.b.store.tasks.count, 1)
        XCTAssertFalse(macs.b.undo.canUndo, "receiving puts nothing on the undo stack")
    }

    // MARK: - Check 4: the midnight roll and sync never fight

    /// Monday: a task due Monday, on both Macs. Tuesday: Mac B wakes, rolls and moves it to
    /// Friday, while Mac A sleeps through B's change.
    private func overdueTaskMovedToFridayWhileMacASlept() async throws -> (TwoMacs, TickTask) {
        let mondayMorning = Fixtures.clock.advanced(byDays: -1)
        let macs = try await makeMacs(clockA: mondayMorning, clockB: mondayMorning)
        let task = macs.a.store.add(title: "pay rent", dueAt: Fixtures.date(2026, 9, 21, 9, 30), hasTime: true)
        try await macs.sync()

        macs.b.advance(by: day)
        XCTAssertEqual(macs.b.store.task(id: task.id)?.dueAt, tuesday, "B carried it")
        macs.b.store.reschedule(task.id, to: friday, hasTime: false)
        try await macs.b.publish()
        return (macs, task)
    }

    func testDayRollOnAStaleMacDoesNotUndoTheOtherMacsReschedule() async throws {
        let (macs, task) = try await overdueTaskMovedToFridayWhileMacASlept()

        // A wakes on Tuesday without B's change and rolls: it carries the task itself.
        macs.a.advance(by: day)
        XCTAssertEqual(macs.a.store.task(id: task.id)?.dueAt, tuesday)
        try await macs.sync()

        XCTAssertEqual(macs.a.store.task(id: task.id)?.dueAt, friday)
        XCTAssertEqual(macs.b.store.task(id: task.id)?.dueAt, friday, "A's carry was never sent")
    }

    func testDayRollCarryIsKeptWhenTheOtherMacRenamesTheTask() async throws {
        let mondayMorning = Fixtures.clock.advanced(byDays: -1)
        let macs = try await makeMacs(clockA: mondayMorning, clockB: mondayMorning)
        let task = macs.a.store.add(title: "pay rent", dueAt: Fixtures.date(2026, 9, 21, 9, 30), hasTime: true)
        try await macs.sync()
        macs.a.advance(by: day)
        macs.b.advance(by: day)
        let carried = try XCTUnwrap(macs.a.store.task(id: task.id))
        XCTAssertEqual(carried.dueAt, tuesday)
        XCTAssertFalse(carried.dueHasTime)
        XCTAssertEqual(macs.a.store.carriedDays(for: carried), 1)

        macs.b.store.editTitle(task.id, to: "pay rent and the water bill", reparse: false)
        try await macs.sync()

        let renamed = try XCTUnwrap(macs.a.store.task(id: task.id))
        XCTAssertEqual(renamed.title, "pay rent and the water bill")
        XCTAssertEqual(renamed.dueAt, tuesday, "still carried to today")
        XCTAssertFalse(renamed.dueHasTime, "still all-day")
        XCTAssertEqual(macs.a.store.carriedDays(for: renamed), 1, "the same carry badge")
        XCTAssertEqual(macs.a.store.section(of: renamed), .today)
    }

    func testDayRollUndoDoesNotPutTheOldDateBackOnEitherMac() async throws {
        let (macs, task) = try await overdueTaskMovedToFridayWhileMacASlept()
        macs.a.advance(by: day)
        try await macs.sync()
        XCTAssertEqual(macs.a.undo.undoActionName, "Roll Day Forward")

        macs.a.store.undo()
        try await macs.sync()

        XCTAssertEqual(macs.a.store.task(id: task.id)?.dueAt, friday)
        XCTAssertEqual(macs.b.store.task(id: task.id)?.dueAt, friday)
    }

    func testDayRollUndoOfTheLaunchRollStillRestoresDatesAfterSyncStarts() async throws {
        // The roll a launch runs comes before sync starts, so it saw no stamps; turning
        // sync on then stamps every task. Undoing that roll must still put dates back.
        let monday = Fixtures.date(2026, 9, 21, 9, 30)
        let overdue = Fixtures.task(title: "pay rent", dueAt: monday, dueHasTime: true, plannedFor: monday)
        let mac = try await SimulatedMac("mac-a", rows: [overdue])
        XCTAssertEqual(mac.store.task(id: overdue.id)?.dueAt, tuesday, "the launch roll carried it")
        XCTAssertEqual(mac.undo.undoActionName, "Roll Day Forward")

        mac.store.undo()
        XCTAssertEqual(mac.store.task(id: overdue.id)?.dueAt, monday)
        XCTAssertEqual(mac.store.task(id: overdue.id)?.dueHasTime, true)
    }

    func testDayRollUndoOfTheLaunchRollStillSkipsTheOtherMacsReschedule() async throws {
        let monday = Fixtures.date(2026, 9, 21, 9, 30)
        let overdue = Fixtures.task(title: "pay rent", dueAt: monday, plannedFor: monday)
        let a = try await SimulatedMac("mac-a", rows: [overdue])
        let b = try await SimulatedMac("mac-b")
        let macs = TwoMacs(a: a, b: b)
        try await macs.deliverSnapshot(from: a, to: b)
        b.advance(by: minute)
        b.store.reschedule(overdue.id, to: friday, hasTime: false)
        try await macs.deliver(from: b, to: a)

        a.store.undo()
        XCTAssertEqual(a.store.task(id: overdue.id)?.dueAt, friday)
    }

    func testDayRollUndoBringsBackHiddenRowsWithTheOtherMacsEditsMadeWhileHidden() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "file the report")
        macs.a.store.toggleComplete(task.id)
        try await macs.sync()

        // Eight days on, B's roll hides the old completed task; A, not rolled, renames it.
        macs.b.advance(by: 8 * day)
        XCTAssertNil(macs.b.store.task(id: task.id))
        macs.a.store.editTitle(task.id, to: "file the quarterly report", reparse: false)
        try await macs.sync()
        XCTAssertNil(macs.b.store.task(id: task.id), "a change to a hidden task keeps it hidden")

        macs.b.store.undo()
        XCTAssertEqual(macs.b.store.task(id: task.id)?.title, "file the quarterly report",
                       "undoing the roll shows it as it is now, not as the roll saw it")
    }

    /// Monday: a task due Monday 9:30, on both Macs. Tuesday: both roll, carrying it, and
    /// A ticks it off. Friday: both roll again, which leaves it on Tuesday.
    private func taskTickedOffTuesdaySeenOnFriday() async throws -> (TwoMacs, TickTask) {
        let mondayMorning = Fixtures.clock.advanced(byDays: -1)
        let macs = try await makeMacs(clockA: mondayMorning, clockB: mondayMorning)
        let task = macs.a.store.add(title: "pay rent", dueAt: Fixtures.date(2026, 9, 21, 9, 30), hasTime: true)
        try await macs.sync()
        macs.a.advance(by: day)
        macs.b.advance(by: day)
        macs.a.store.toggleComplete(task.id)
        try await macs.sync()
        macs.a.advance(by: 3 * day)
        macs.b.advance(by: 3 * day)
        for mac in [macs.a, macs.b] {
            XCTAssertEqual(mac.store.task(id: task.id)?.dueAt, tuesday, mac.name)
        }
        return (macs, task)
    }

    func testUntickingATaskTickedOffDaysAgoShowsTheSameRowOnBothMacsAtOnce() async throws {
        let (macs, task) = try await taskTickedOffTuesdaySeenOnFriday()

        macs.a.store.toggleComplete(task.id)
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let row = try XCTUnwrap(mac.store.task(id: task.id), mac.name)
            XCTAssertNil(row.completedAt, mac.name)
            XCTAssertEqual(row.dueAt, friday, mac.name)
            XCTAssertFalse(row.dueHasTime, mac.name)
            XCTAssertEqual(mac.store.carriedDays(for: row), 4, mac.name)
        }

        macs.a.advance(by: minute)
        macs.a.store.undo()
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let row = try XCTUnwrap(mac.store.task(id: task.id), mac.name)
            XCTAssertTrue(row.isCompleted, mac.name)
            XCTAssertEqual(row.dueAt, tuesday, "back on the day it was ticked off on " + mac.name)
            XCTAssertFalse(row.dueHasTime, mac.name)
            XCTAssertEqual(mac.store.carriedDays(for: row), 1, mac.name)
        }
    }

    func testUndoingAnUntickAfterTheOtherMacRescheduledKeepsTheirDateOnBothMacs() async throws {
        let (macs, task) = try await taskTickedOffTuesdaySeenOnFriday()
        let nextMonday = Fixtures.date(2026, 9, 28)

        macs.a.store.toggleComplete(task.id)
        try await macs.sync()
        macs.b.advance(by: minute)
        macs.b.store.reschedule(task.id, to: nextMonday, hasTime: false)
        try await macs.sync()

        macs.a.advance(by: 2 * minute)
        macs.a.store.undo()
        try await macs.sync()

        for mac in [macs.a, macs.b] {
            let row = try XCTUnwrap(mac.store.task(id: task.id), mac.name)
            XCTAssertTrue(row.isCompleted, mac.name)
            XCTAssertEqual(row.dueAt, nextMonday, "the other Mac's date, not the one the untick found, on " + mac.name)
        }
    }

    // MARK: - Read positions

    func testReadPositionsAreSavedWithTheBatchAndNeverMoveBack() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "buy milk")
        try await macs.a.publish()
        let position = SyncLogPosition(device: macs.a.device, generation: "generation-1")
        let read = Int64(macs.a.log.count)

        macs.b.store.receive(SyncIncoming(entries: macs.a.log, positions: [position: read]))
        try await macs.b.store.flush()
        XCTAssertEqual(try macs.b.database.loadPositions(), [position: read])
        XCTAssertEqual(try macs.b.rowsOnDisk()[task.id]?.title, "buy milk", "saved with the rows it read")

        // A file read again from an older copy must not make the next read start over.
        macs.b.store.receive(SyncIncoming(entries: Array(macs.a.log.prefix(1)), positions: [position: 1]))
        try await macs.b.store.flush()
        XCTAssertEqual(try macs.b.database.loadPositions(), [position: read], "never moves back")

        macs.b.store.receive(SyncIncoming(positions: [position: read + 2]))
        try await macs.b.store.flush()
        XCTAssertEqual(try macs.b.database.loadPositions(), [position: read + 2], "and moves on")
    }

    // MARK: - Check 6: hidden Done history

    func testHiddenDoneHistoryIsSentWholeAndStaysHiddenOnTheOtherMac() async throws {
        let longAgo = Fixtures.date(2026, 9, 10, 9, 0)
        let history = Fixtures.task(title: "finished long ago", completedAt: longAgo, createdAt: longAgo, updatedAt: longAgo)
        let open = Fixtures.task(title: "still to do", dueAt: friday, plannedFor: friday)
        let a = try await SimulatedMac("mac-a", rows: [history, open])
        let b = try await SimulatedMac("mac-b")
        let macs = TwoMacs(a: a, b: b)
        XCTAssertNil(a.store.task(id: history.id), "A keeps it on disk but does not show it")

        try await macs.deliverSnapshot(from: a, to: b)

        XCTAssertEqual(b.store.task(id: open.id)?.title, "still to do", "B picked up the whole list")
        XCTAssertNil(b.store.task(id: history.id), "and keeps the old history hidden")
        XCTAssertEqual(try b.rowsOnDisk()[history.id]?.title, "finished long ago", "but on disk, so nothing is lost")

        // A remote change to the hidden task does not bring it into view.
        let newer = SyncStamp(wall: HybridLogicalClock.milliseconds(Fixtures.now) + 1_000, counter: 0, device: a.device)
        b.store.receive(SyncIncoming(ops: [SyncOp(taskID: history.id, action: .set(.notes, .text("kept for records")), stamp: newer)]))
        try await b.store.flush()
        XCTAssertNil(b.store.task(id: history.id))
        XCTAssertEqual(try b.rowsOnDisk()[history.id]?.notes, "kept for records")
    }

    // MARK: - When changes are applied

    func testChangesWaitWhileTheUserIsEditingAndArriveWhenTheEditEnds() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "buy milk")
        try await macs.sync()

        macs.a.store.editTitle(task.id, to: "buy oat milk", reparse: false)
        macs.b.store.beginInteraction()
        try await macs.deliver(from: macs.a, to: macs.b)
        XCTAssertEqual(macs.b.store.task(id: task.id)?.title, "buy milk", "not under the cursor")

        macs.b.store.endInteraction()
        XCTAssertEqual(macs.b.store.task(id: task.id)?.title, "buy oat milk")
    }

    func testChangesWaitWhileAPopoverIsOpen() async throws {
        let macs = try await makeMacs()
        let task = macs.a.store.add(title: "buy milk")
        try await macs.sync()

        macs.a.store.toggleComplete(task.id)
        macs.b.store.holdsRemoteChanges = true
        try await macs.deliver(from: macs.a, to: macs.b)
        XCTAssertFalse(macs.b.store.task(id: task.id)?.isCompleted ?? true)

        macs.b.store.holdsRemoteChanges = false
        XCTAssertTrue(macs.b.store.task(id: task.id)?.isCompleted ?? false)
    }

    func testChangesThatArriveBeforeTheListLoadsWaitForItAndAreNotWiped() async throws {
        let a = try await SimulatedMac("mac-a")
        let task = a.store.add(title: "buy milk")
        try await a.publish()

        let database = try TaskDatabase.inMemory()
        let b = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        b.syncReplica = SyncReplica(device: SyncDeviceID(rawValue: "mac-b"))
        b.receive(SyncIncoming(entries: a.log))
        XCTAssertNil(b.task(id: task.id), "held while loading")

        try await b.load()
        XCTAssertEqual(b.task(id: task.id)?.title, "buy milk", "applied once the load finished, not wiped by it")
    }

    /// The other Mac's change that takes the selected row off the screen, a delete or a
    /// tick, moves the selection to the row that takes its place, as the same change made
    /// here does; an edit that keeps the row keeps it.
    func testARemoteChangeThatTakesTheSelectedRowAwayMovesTheSelectionToTheRowInItsPlace() async throws {
        let macs = try await makeMacs()
        let made = ["first", "second", "third"].map { macs.a.store.add(title: $0) }
        try await macs.sync()
        macs.b.store.destination = .inbox
        // Made at one instant, they are ordered by id: read the order rather than assume it.
        let order = macs.b.store.orderedTaskIDs()
        XCTAssertEqual(Set(order), Set(made.map(\.id)))
        let first = try XCTUnwrap(macs.a.store.task(id: order[0]))
        let second = try XCTUnwrap(macs.a.store.task(id: order[1]))
        let third = try XCTUnwrap(macs.a.store.task(id: order[2]))

        macs.b.store.selectedTaskID = first.id
        macs.a.store.editTitle(first.id, to: "first, renamed", reparse: false)
        try await macs.sync()
        XCTAssertEqual(macs.b.store.selectedTaskID, first.id, "a remote edit keeps the selection")

        macs.a.store.delete(first.id)
        try await macs.sync()
        XCTAssertEqual(macs.b.store.selectedTaskID, second.id, "a remote delete moves it to the row below")

        macs.a.store.toggleComplete(second.id)
        try await macs.sync()
        XCTAssertEqual(macs.b.store.selectedTaskID, third.id, "and so does a remote tick")
    }

    /// In the Inbox, the other Mac's tick of the selected row, the last of Today's group,
    /// takes the selection to the first row of the group below; its change that moves the
    /// selected row to another of the Inbox's groups keeps it there.
    func testARemoteTickOfTheSelectedRowInTheInboxMovesTheSelectionIntoTheGroupBelow() async throws {
        let macs = try await makeMacs()
        let today = Fixtures.date(2026, 9, 22)
        let made = macs.a.store.add(title: "today's", dueAt: today)
        macs.a.store.clock = Fixtures.clock.advanced(by: 60)
        let tomorrows = macs.a.store.add(title: "tomorrow's", dueAt: Fixtures.date(2026, 9, 23))
        macs.a.store.clock = Fixtures.clock.advanced(by: 120)
        let undated = macs.a.store.add(title: "someday")
        try await macs.sync()
        macs.b.store.destination = .inbox
        XCTAssertEqual(macs.b.store.orderedTaskIDs(), [made.id, tomorrows.id, undated.id])

        macs.b.store.selectedTaskID = tomorrows.id
        macs.a.store.reschedule(tomorrows.id, to: nil, hasTime: false)
        try await macs.sync()
        XCTAssertEqual(macs.b.store.group(of: try XCTUnwrap(macs.b.store.task(id: tomorrows.id))), .noDate)
        XCTAssertEqual(macs.b.store.selectedTaskID, tomorrows.id, "moved to No date, still on screen")

        macs.b.store.selectedTaskID = made.id
        macs.a.store.toggleComplete(made.id)
        try await macs.sync()
        let selected = try XCTUnwrap(macs.b.store.selectedTaskID.flatMap { macs.b.store.task(id: $0) })
        XCTAssertEqual(selected.id, macs.b.store.orderedTaskIDs().first, "the row in its place, the first below")
        XCTAssertEqual(macs.b.store.group(of: selected), .noDate, "in the group below Today's")
    }
}
