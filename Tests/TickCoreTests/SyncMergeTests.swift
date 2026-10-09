import Foundation
import XCTest
@testable import TickCore

/// The merge rules one at a time, including the corners the random histories in
/// ``MergeConvergenceTests`` cannot reach because every generated task starts with an add.
final class SyncMergeTests: XCTestCase {
    private let id = UUID(uuidString: "00000000-0000-4000-8000-0000000000AA") ?? UUID()
    private let macA = SyncDeviceID(rawValue: "mac-a")
    private let macB = SyncDeviceID(rawValue: "mac-b")

    private func stamp(_ wall: Int64, _ device: SyncDeviceID? = nil, counter: Int64 = 0) -> SyncStamp {
        SyncStamp(wall: wall, counter: counter, device: device ?? macA)
    }

    private func op(_ action: SyncOp.Action, at stamp: SyncStamp) -> SyncOp {
        SyncOp(taskID: id, action: action, stamp: stamp)
    }

    func testDifferentFieldsChangedOnEachMacBothSurvive() {
        var state = SyncState()
        state.apply(op(.set(.title, .text("buy milk")), at: stamp(1)))
        state.apply(op(.set(.completedAt, .number(50)), at: stamp(10, macA)))
        state.apply(op(.set(.title, .text("buy oat milk")), at: stamp(11, macB)))
        XCTAssertEqual(state[id]?.fields[.title]?.value, .text("buy oat milk"))
        XCTAssertEqual(state[id]?.fields[.completedAt]?.value, .number(50))
    }

    func testTheLaterEditToOneFieldWinsWhicheverArrivesFirst() {
        let earlier = op(.set(.title, .text("earlier")), at: stamp(10, macB))
        let later = op(.set(.title, .text("later")), at: stamp(11, macA))
        var forwards = SyncState()
        forwards.apply([earlier, later])
        var backwards = SyncState()
        backwards.apply([later, earlier])
        XCTAssertEqual(forwards, backwards)
        XCTAssertEqual(forwards[id]?.fields[.title]?.value, .text("later"))
    }

    func testADeleteBeatsALaterEdit() {
        var state = SyncState()
        state.apply(op(.set(.title, .text("x")), at: stamp(1)))
        state.apply(op(.delete, at: stamp(10, macB)))
        XCTAssertTrue(state.apply(op(.set(.title, .text("edited after")), at: stamp(20, macA))))
        XCTAssertFalse(state[id]?.exists ?? true, "edits never clear a delete")
        XCTAssertEqual(state[id]?.fields[.title]?.value, .text("edited after"), "but the edit is kept for an undelete")
    }

    func testAnUndeleteNewerThanTheDeleteBringsTheTaskBackWithLaterEdits() {
        var state = SyncState()
        state.apply(op(.set(.title, .text("x")), at: stamp(1)))
        state.apply(op(.delete, at: stamp(10, macB)))
        state.apply(op(.set(.title, .text("renamed meanwhile")), at: stamp(20, macA)))
        state.apply(op(.undelete, at: stamp(30, macB)))
        XCTAssertTrue(state[id]?.exists ?? false)
        XCTAssertEqual(state[id]?.fields[.title]?.value, .text("renamed meanwhile"))
    }

    func testAnUndeleteOlderThanTheDeleteDoesNothing() {
        var state = SyncState()
        state.apply(op(.set(.title, .text("x")), at: stamp(1)))
        state.apply(op(.delete, at: stamp(30, macB)))
        state.apply(op(.undelete, at: stamp(20, macA)))
        XCTAssertFalse(state[id]?.exists ?? true)
    }

    func testATaskWithNoFieldSetDoesNotExistEvenWhenUndeleted() {
        var state = SyncState()
        state.apply(op(.undelete, at: stamp(5)))
        XCTAssertNotNil(state[id], "the undelete is remembered")
        XCTAssertFalse(state[id]?.exists ?? true, "a task exists only once some field has been set")
        state.apply(op(.set(.title, .text("arrives late")), at: stamp(1)))
        XCTAssertTrue(state[id]?.exists ?? false)
    }

    func testADeleteThatArrivesBeforeTheAddStillWins() {
        var state = SyncState()
        state.apply(op(.delete, at: stamp(10, macB)))
        state.apply(op(.set(.title, .text("x")), at: stamp(1)))
        XCTAssertFalse(state[id]?.exists ?? true)
    }

    func testApplyingTheSameOpTwiceChangesNothingTheSecondTime() {
        var state = SyncState()
        let set = op(.set(.sortKey, .number(3)), at: stamp(4))
        XCTAssertTrue(state.apply(set))
        XCTAssertFalse(state.apply(set))
        XCTAssertFalse(state.apply(op(.set(.sortKey, .number(2)), at: stamp(3))), "an older value changes nothing")
    }

    func testTwoValuesUnderOneStampSettleTheSameWayOnEveryMac() {
        // Only a database restored from a backup can write two values under one stamp.
        let one = op(.set(.title, .text("apple")), at: stamp(7))
        let other = op(.set(.title, .text("banana")), at: stamp(7))
        var forwards = SyncState()
        forwards.apply([one, other])
        var backwards = SyncState()
        backwards.apply([other, one])
        XCTAssertEqual(forwards, backwards)

        let delete = op(.delete, at: stamp(9))
        let undelete = op(.undelete, at: stamp(9))
        var deleteFirst = SyncState()
        deleteFirst.apply([one, delete, undelete])
        var undeleteFirst = SyncState()
        undeleteFirst.apply([one, undelete, delete])
        XCTAssertEqual(deleteFirst, undeleteFirst)
        XCTAssertFalse(deleteFirst[id]?.exists ?? true, "the delete wins a tie")
    }

    func testMergingASnapshotIsTheSameAsApplyingItsOps() {
        let ops = [
            op(.set(.title, .text("x")), at: stamp(1)),
            op(.set(.notes, .null), at: stamp(2, macB)),
            op(.delete, at: stamp(3)),
            op(.set(.title, .text("y")), at: stamp(4, macB)),
        ]
        var applied = SyncState()
        applied.apply(ops)
        var snapshot = SyncState()
        snapshot.apply(ops.suffix(2))
        var merged = SyncState()
        merged.apply(ops.prefix(2))
        XCTAssertEqual(merged.merge(snapshot), [id])
        XCTAssertEqual(merged, applied)
        XCTAssertEqual(merged.merge(snapshot), [], "merging it again changes nothing")
    }
}
