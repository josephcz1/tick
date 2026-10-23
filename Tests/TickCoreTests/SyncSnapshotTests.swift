import Foundation
import XCTest
@testable import TickCore

/// The pure rules slice 3b adds: the snapshot and device file formats, the colour clash
/// rule, and each Mac's own place between two sort keys.
final class SyncSnapshotTests: XCTestCase {
    private let macA = SyncDeviceID(rawValue: "mac-a")
    private let macB = SyncDeviceID(rawValue: "mac-b")

    private func stamp(_ wall: Int64, _ device: SyncDeviceID) -> SyncStamp {
        SyncStamp(wall: wall, counter: 0, device: device)
    }

    // MARK: - Snapshot and device files

    func testASnapshotRoundTripsEveryRecordTombstonesIncluded() throws {
        var state = SyncState()
        let live = UUID()
        let deleted = UUID()
        for (offset, field) in SyncField.allCases.enumerated() {
            state.apply(SyncOp(taskID: live, action: .set(field, field.value(of: Fixtures.task(title: "café ☕️\nline"))), stamp: stamp(Int64(offset), macA)))
        }
        state.apply(SyncOp(taskID: deleted, action: .set(.title, .text("gone")), stamp: stamp(1, macB)))
        state.apply(SyncOp(taskID: deleted, action: .delete, stamp: stamp(2, macB)))
        let snapshot = SyncSnapshot(device: macA, covers: ["4b1e": 17, "9a00": 3], records: state.records)

        guard case .value(let decoded) = SyncFiles.decodeSnapshot(try SyncFiles.encode(snapshot)) else {
            return XCTFail("a snapshot this build wrote did not read back")
        }
        XCTAssertEqual(decoded, snapshot)
        XCTAssertTrue(decoded.records[deleted]?.isDeleted ?? false, "a tombstone is kept")
    }

    func testASnapshotFromANewerTickOrWithAFieldThisBuildDoesNotKnowStopsRatherThanHalfReads() {
        let newer = Data(#"{"v":\#(newerSyncFormat),"device":"mac-b","covers":{},"records":{},"lists":[]}"#.utf8)
        guard case .unsupported = SyncFiles.decodeSnapshot(newer) else { return XCTFail("a newer version must stop") }

        let unknownField = Data(#"{"v":1,"device":"mac-b","covers":{},"records":{"6F9A2C4E-0000-4000-8000-000000000001":{"fields":{"priority":{"value":3,"wall":1,"count":0,"device":"mac-b"}}}}}"#.utf8)
        guard case .unsupported = SyncFiles.decodeSnapshot(unknownField) else { return XCTFail("an unknown field must stop") }

        let wrongShape = Data(#"{"v":1,"device":"mac-b","covers":{},"records":{"6F9A2C4E-0000-4000-8000-000000000001":{"fields":{"title":{"value":3,"wall":1,"count":0,"device":"mac-b"}}}}}"#.utf8)
        guard case .malformed = SyncFiles.decodeSnapshot(wrongShape) else { return XCTFail("a value of the wrong shape is malformed") }

        guard case .malformed = SyncFiles.decodeSnapshot(Data("garbage".utf8)) else { return XCTFail("garbage is malformed") }
    }

    func testADeviceFileRoundTripsAndRejectsAColourOutsideThePalette() throws {
        let info = SyncDeviceInfo(device: macA, name: "Joseph's MacBook Air", hardware: "FEB554",
                                  tagColors: ["pset": Stamped(3, stamp: stamp(5, macA))], heartbeat: 1_790_000_000_000)
        guard case .value(let decoded) = SyncFiles.decodeDevice(try SyncFiles.encode(info)) else { return XCTFail("did not read back") }
        XCTAssertEqual(decoded, info)

        let outside = Data(#"{"v":1,"device":"mac-a","name":"x","hardware":"y","heartbeat":0,"tagColors":{"pset":{"value":9,"wall":1,"count":0,"device":"mac-a"}}}"#.utf8)
        guard case .malformed = SyncFiles.decodeDevice(outside) else { return XCTFail("slot 9 is not a colour") }
    }

    // MARK: - Tag colour clashes

    func testOfTwoLiveTagsSharingAColourTheLaterChoiceMovesToTheLeastUsed() {
        let chosen = [
            "pset": Stamped(0, stamp: stamp(1, macA)),
            "email": Stamped(1, stamp: stamp(2, macA)),
            "family": Stamped(1, stamp: stamp(3, macB)),
        ]
        let resolved = TagColors.resolving(chosen, live: ["pset", "email", "family"])
        XCTAssertEqual(resolved["pset"], 0)
        XCTAssertEqual(resolved["email"], 1, "the earlier choice keeps the slot")
        XCTAssertEqual(resolved["family"], 2, "the later one moves to the least used, lowest first")
        XCTAssertEqual(TagColors.resolving(chosen, live: ["pset", "email", "family"]), resolved, "the same answer every time")
    }

    func testATagThatLeftEveryTaskNeitherClashesNorMoves() {
        let chosen = [
            "old": Stamped(1, stamp: stamp(1, macA)),
            "new": Stamped(1, stamp: stamp(2, macB)),
        ]
        XCTAssertEqual(TagColors.resolving(chosen, live: ["new"]), ["old": 1, "new": 1],
                       "a slot only a dead tag holds is free for a new one")
    }

    func testWithMoreLiveTagsThanColoursAClashStays() {
        var chosen: [String: Stamped<Int>] = [:]
        for slot in 0..<TagColors.slotCount {
            chosen["tag\(slot)"] = Stamped(slot, stamp: stamp(Int64(slot), macA))
        }
        chosen["eighth"] = Stamped(2, stamp: stamp(99, macB))
        let resolved = TagColors.resolving(chosen, live: Set(chosen.keys))
        XCTAssertEqual(resolved["eighth"], 2, "no free slot is left to move to")
        XCTAssertEqual(Set(resolved.values).count, TagColors.slotCount)
    }

    // MARK: - Each Mac's own place between two keys

    func testWithoutJitterKeysAreTheMiddleAsBefore() {
        XCTAssertEqual(SortKey.between(nil, nil), 0)
        XCTAssertEqual(SortKey.between(nil, 2048), 1024)
        XCTAssertEqual(SortKey.between(1024, nil), 2048)
        XCTAssertEqual(SortKey.between(0, 1024), 512)
    }

    func testAnyJitterStaysStrictlyBetweenTheNeighbours() {
        for jitter in stride(from: -0.5, through: 0.5, by: 0.05) {
            let key = SortKey.between(0, 1, jitter: jitter) ?? -1
            XCTAssertGreaterThan(key, 0)
            XCTAssertLessThan(key, 1)
            XCTAssertLessThan(SortKey.between(nil, 0, jitter: jitter) ?? 1, 0)
            XCTAssertGreaterThan(SortKey.between(0, nil, jitter: jitter) ?? -1, 0)
        }
    }

    func testEachDeviceHasItsOwnFixedJitter() {
        let a = SortKey.jitter(for: macA)
        XCTAssertEqual(a, SortKey.jitter(for: SyncDeviceID(rawValue: "mac-a")), "the same on every launch")
        XCTAssertNotEqual(a, SortKey.jitter(for: macB))
        for _ in 0..<200 {
            let jitter = SortKey.jitter(for: SyncDeviceID.random())
            XCTAssertGreaterThanOrEqual(jitter, -0.5)
            XCTAssertLessThan(jitter, 0.5)
        }
    }
}
