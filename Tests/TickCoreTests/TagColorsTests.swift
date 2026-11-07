import Foundation
import XCTest
@testable import TickCore

/// Tag colours: a tag keeps its colour for good, and live tags do not share one until
/// the palette runs out.
@MainActor
final class TagColorsTests: XCTestCase {
    // MARK: - The rule

    func testNewTagsTakeTheLeastUsedSlotLowestFirst() {
        var colors = TagColors()
        XCTAssertTrue(colors.assign(["pset", "email", "lab"], live: []))
        XCTAssertEqual(colors.slot(for: "pset"), 0)
        XCTAssertEqual(colors.slot(for: "email"), 1)
        XCTAssertEqual(colors.slot(for: "lab"), 2)
    }

    func testATagKeepsItsSlot() {
        var colors = TagColors(slots: ["pset": 4])
        XCTAssertFalse(colors.assign(["pset"], live: ["pset"]), "nothing new to hand out")
        XCTAssertEqual(colors.slot(for: "pset"), 4)
    }

    func testLiveTagsNeverShareUntilThePaletteRunsOut() {
        var colors = TagColors()
        let tags = (0..<TagColors.slotCount).map { "tag\($0)" }
        colors.assign(tags, live: [])
        XCTAssertEqual(Set(tags.compactMap(colors.slot(for:))).count, TagColors.slotCount)

        colors.assign(["one-more"], live: Set(tags))
        XCTAssertEqual(colors.slot(for: "one-more"), 0, "a full palette reuses the least used slot, lowest first")
    }

    func testADeadTagsSlotIsFreeForTheNextNewTag() {
        var colors = TagColors(slots: ["old": 0, "pset": 1])
        colors.assign(["new"], live: ["pset"])
        XCTAssertEqual(colors.slot(for: "new"), 0, "`old` is on no task, so its colour is free")
        XCTAssertEqual(colors.slot(for: "old"), 0, "and `old` keeps it, in case it comes back")
    }

    func testRememberedSlotsOutsideThePaletteAreDropped() {
        let colors = TagColors(slots: ["a": 0, "b": -1, "c": TagColors.slotCount])
        XCTAssertEqual(colors.slots, ["a": 0])
    }

    // MARK: - The store

    func testLoadingColoursTagsOldestTaskFirst() {
        let store = Fixtures.store(tasks: [
            Fixtures.task(title: "email the TA #email", createdAt: Fixtures.date(2026, 9, 20)),
            Fixtures.task(title: "math pset #pset", createdAt: Fixtures.date(2026, 9, 19)),
        ])
        XCTAssertEqual(store.tagColors.slot(for: "pset"), 0)
        XCTAssertEqual(store.tagColors.slot(for: "email"), 1)
    }

    func testCapturingAndEditingColourNewTags() {
        let store = Fixtures.store()
        let task = store.add(title: "math pset #pset")
        XCTAssertEqual(store.tagColors.slot(for: "pset"), 0)

        store.editTitle(task.id, to: "math pset #pset #urgent", reparse: false)
        XCTAssertEqual(store.tagColors.slot(for: "urgent"), 1)
    }

    func testUndoingADeleteBringsTheTagBackInItsColour() {
        let store = Fixtures.store()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        _ = store.add(title: "math pset #pset")
        store.endUndoEntry()
        let email = store.add(title: "email the TA #email")
        store.endUndoEntry()
        store.delete(email.id)
        store.endUndoEntry()
        _ = store.add(title: "lab report #lab")
        store.endUndoEntry()
        XCTAssertEqual(store.tagColors.slot(for: "lab"), 1, "`email` is gone, so `lab` takes its free colour")

        store.undo()
        store.undo()
        XCTAssertNotNil(store.task(id: email.id))
        XCTAssertEqual(store.tagColors.slot(for: "email"), 1, "`email` comes back in its own colour")
    }

    func testColoursSurviveARelaunch() {
        let session = RememberedSession()
        let first = TaskStore(clock: Fixtures.clock, session: session)
        _ = first.add(title: "math pset #pset")
        _ = first.add(title: "email the TA #email")
        XCTAssertEqual(session.tagColorSlots, ["pset": 0, "email": 1])

        // The next launch sees `#email` first, and it still wears its old colour.
        let second = TaskStore(
            clock: Fixtures.clock,
            session: session,
            tasks: [Fixtures.task(title: "email the TA #email")]
        )
        XCTAssertEqual(second.tagColors.slot(for: "email"), 1)
    }

    // MARK: - Choosing a colour

    func testPickingAColourSwapsItWithEveryTagWearingIt() {
        let colors = TagColors(slots: ["pset": 0, "email": 1, "old": 1, "lab": 2])
        XCTAssertEqual(colors.picking(1, for: "pset"), ["pset": 1, "email": 0, "old": 0],
                       "a tag on no task swaps too, so it never comes back sharing the choice")
        XCTAssertEqual(colors.picking(0, for: "pset"), [:], "the colour it wears already")
        XCTAssertEqual(colors.picking(TagColors.slotCount, for: "pset"), [:], "outside the palette")
        XCTAssertEqual(colors.picking(1, for: "unseen"), [:], "a tag with no colour yet")
        XCTAssertEqual(colors.picking(5, for: "lab"), ["lab": 5], "a colour nobody wears is just taken")
    }

    func testPickingAColourChoosesAnewATagSyncMovedOffEitherColour() {
        // `family` chose 1 too but sync showed it 4; `lab` chose 0 but shows 2.
        let colors = TagColors(slots: ["pset": 0, "email": 1, "family": 4, "lab": 2])
        let chosen = ["pset": 0, "email": 1, "family": 1, "lab": 0]
        XCTAssertEqual(colors.picking(1, for: "pset", chosen: chosen), ["pset": 1, "email": 0, "family": 4, "lab": 2],
                       "each keeps the colour it shows, now as its newest choice")
    }

    func testSetTagColorSwapsRemembersAndIsOneUndoStep() {
        let session = RememberedSession()
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = TaskStore(clock: Fixtures.clock, session: session)
        store.undoManager = undo
        _ = store.add(title: "math pset #pset")
        _ = store.add(title: "email the TA #email")
        XCTAssertEqual(store.tagColors.slots, ["pset": 0, "email": 1])

        store.setTagColor("pset", to: 0)
        XCTAssertNotEqual(undo.undoActionName, "Change Color", "the colour it wears already records nothing")
        store.setTagColor("pset", to: 1)
        XCTAssertEqual(store.tagColors.slots, ["pset": 1, "email": 0])
        XCTAssertEqual(session.tagColorSlots, ["pset": 1, "email": 0], "remembered across launches")
        XCTAssertEqual(undo.undoActionName, "Change Color")

        store.undo()
        XCTAssertEqual(store.tagColors.slots, ["pset": 0, "email": 1], "one undo puts both back")
        XCTAssertEqual(session.tagColorSlots, ["pset": 0, "email": 1])
        store.redo()
        XCTAssertEqual(store.tagColors.slots, ["pset": 1, "email": 0])
    }

    func testTheUserDefaultsSessionRoundTripsTagColours() throws {
        let suite = "tick.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(UserDefaultsSessionState(defaults: defaults).tagColorSlots, [:])
        UserDefaultsSessionState(defaults: defaults).tagColorSlots = ["pset": 3]
        XCTAssertEqual(UserDefaultsSessionState(defaults: defaults).tagColorSlots, ["pset": 3])
    }
}
