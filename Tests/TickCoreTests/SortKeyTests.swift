import Foundation
import XCTest
@testable import TickCore

/// The fractional ordering rules from the spec:
///
/// ```
/// gap        = 1024
/// minimumGap = 1e-4
///
/// between(nil, b)   = b - gap
/// between(a, nil)   = a + gap
/// between(nil, nil) = 0
/// between(a, b)     = (b - a) > minimumGap ? a + (b - a)/2 : nil
/// ```
final class SortKeyTests: XCTestCase {
    // MARK: - between

    func testBetweenNothingIsZero() {
        XCTAssertEqual(SortKey.between(nil, nil), 0)
    }

    func testBetweenTopOfListSubtractsOneGap() {
        XCTAssertEqual(SortKey.between(nil, 0), -SortKey.gap)
        XCTAssertEqual(SortKey.between(nil, 4096), 4096 - SortKey.gap)
    }

    func testBetweenBottomOfListAddsOneGap() {
        XCTAssertEqual(SortKey.between(0, nil), SortKey.gap)
        XCTAssertEqual(SortKey.between(4096, nil), 4096 + SortKey.gap)
    }

    func testBetweenTwoNeighboursBisects() {
        XCTAssertEqual(SortKey.between(0, 1024), 512)
        XCTAssertEqual(SortKey.between(1024, 2048), 1536)
        XCTAssertEqual(SortKey.between(-1, 1), 0)
    }

    func testBetweenAskingForRebalanceWhenTheGapIsTooSmall() {
        XCTAssertNil(SortKey.between(0, SortKey.minimumGap))
        XCTAssertNil(SortKey.between(0, SortKey.minimumGap / 2))
        XCTAssertNil(SortKey.between(5, 5), "equal neighbours cannot be bisected")
        XCTAssertNil(SortKey.between(5, 4), "reversed neighbours cannot be bisected")
    }

    func testBetweenJustAboveTheMinimumGapStillBisects() {
        let key = SortKey.between(0, SortKey.minimumGap * 2)
        XCTAssertEqual(key, SortKey.minimumGap)
    }

    func testRepeatedBisectionEventuallyAsksForARebalance() {
        var lower = 0.0
        let upper = SortKey.gap
        var steps = 0
        while let key = SortKey.between(lower, upper) {
            lower = key
            steps += 1
            if steps > 200 { break }
        }
        XCTAssertLessThan(steps, 200, "bisection must terminate, not grind on forever")
        XCTAssertGreaterThan(steps, 10, "a 1024 gap should survive more than a handful of splits")
    }

    // MARK: - rebalanced

    func testRebalancedRenumbersAtIndexTimesGap() {
        XCTAssertEqual(SortKey.rebalanced(count: 0), [])
        XCTAssertEqual(SortKey.rebalanced(count: 1), [0])
        XCTAssertEqual(SortKey.rebalanced(count: 4), [0, 1024, 2048, 3072])
    }

    func testRebalancedIsStrictlyIncreasingAndLeavesRoomToBisect() {
        let keys = SortKey.rebalanced(count: 50)
        for (lower, upper) in zip(keys, keys.dropFirst()) {
            XCTAssertLessThan(lower, upper)
            XCTAssertNotNil(SortKey.between(lower, upper))
        }
    }

    // MARK: - key(forInserting:into:)

    func testKeyForInsertingIntoAnEmptySection() {
        XCTAssertEqual(SortKey.key(forInserting: 0, into: []), 0)
    }

    func testKeyForInsertingAtEachEdge() {
        let section = [row(sortKey: 0), row(sortKey: 1024), row(sortKey: 2048)]
        XCTAssertEqual(SortKey.key(forInserting: 0, into: section), -1024)
        XCTAssertEqual(SortKey.key(forInserting: 1, into: section), 512)
        XCTAssertEqual(SortKey.key(forInserting: 2, into: section), 1536)
        XCTAssertEqual(SortKey.key(forInserting: 3, into: section), 3072)
    }

    func testKeyForInsertingClampsAnOutOfRangeIndex() {
        let section = [row(sortKey: 0), row(sortKey: 1024)]
        XCTAssertEqual(SortKey.key(forInserting: -5, into: section), -1024)
        XCTAssertEqual(SortKey.key(forInserting: 99, into: section), 2048)
    }

    func testKeyForInsertingAsksForARebalanceBetweenCrowdedNeighbours() {
        let section = [row(sortKey: 0), row(sortKey: SortKey.minimumGap / 4)]
        XCTAssertNil(SortKey.key(forInserting: 1, into: section))
        XCTAssertNotNil(SortKey.key(forInserting: 0, into: section), "the edges never crowd")
        XCTAssertNotNil(SortKey.key(forInserting: 2, into: section))
    }

    // MARK: - chronologicalInsertion

    func testChronologicalInsertionOrdersByDueDate() {
        let peers = [
            row(sortKey: 0, dueAt: day(22)),
            row(sortKey: 1024, dueAt: day(24)),
            row(sortKey: 2048, dueAt: day(26)),
        ]
        let newcomer = row(sortKey: 0, dueAt: day(25))
        XCTAssertEqual(SortKey.chronologicalIndex(of: newcomer, among: peers), 2)
        XCTAssertEqual(SortKey.chronologicalInsertion(of: newcomer, among: peers), 1536)
    }

    func testChronologicalInsertionPutsTheEarliestFirstAndTheLatestLast() {
        let peers = [
            row(sortKey: 0, dueAt: day(24)),
            row(sortKey: 1024, dueAt: day(26)),
        ]
        XCTAssertEqual(SortKey.chronologicalInsertion(of: row(dueAt: day(23)), among: peers), -1024)
        XCTAssertEqual(SortKey.chronologicalInsertion(of: row(dueAt: day(27)), among: peers), 2048)
    }

    func testChronologicalInsertionSortsAllDayAboveTimedOnTheSameDay() {
        let allDay = row(sortKey: 0, dueAt: day(24), createdAt: Fixtures.date(2026, 9, 1))
        let timed = row(
            sortKey: 1024,
            dueAt: Fixtures.date(2026, 9, 24, 9, 30),
            dueHasTime: true,
            createdAt: Fixtures.date(2026, 9, 1)
        )
        let peers = [allDay, timed]

        let anotherAllDay = row(dueAt: day(24), createdAt: Fixtures.date(2026, 9, 2))
        XCTAssertEqual(
            SortKey.chronologicalIndex(of: anotherAllDay, among: peers),
            1,
            "an all-day task belongs above the timed ones on its day"
        )

        let lateTimed = row(dueAt: Fixtures.date(2026, 9, 24, 17, 0), dueHasTime: true)
        XCTAssertEqual(SortKey.chronologicalIndex(of: lateTimed, among: peers), 2)
    }

    func testChronologicalInsertionBreaksAMidnightTieWithTheAllDayTask() {
        let midnight = day(24)
        let timedAtMidnight = row(sortKey: 0, dueAt: midnight, dueHasTime: true)
        let allDay = row(dueAt: midnight)
        XCTAssertEqual(
            SortKey.chronologicalIndex(of: allDay, among: [timedAtMidnight]),
            0,
            "an all-day task outranks a task timed at exactly midnight"
        )
    }

    func testChronologicalInsertionFallsBackToCreatedAt() {
        let earlier = row(sortKey: 0, dueAt: day(24), createdAt: Fixtures.date(2026, 9, 1))
        let later = row(sortKey: 1024, dueAt: day(24), createdAt: Fixtures.date(2026, 9, 20))
        let newest = row(dueAt: day(24), createdAt: Fixtures.date(2026, 9, 21))
        XCTAssertEqual(SortKey.chronologicalIndex(of: newest, among: [earlier, later]), 2)

        let oldest = row(dueAt: day(24), createdAt: Fixtures.date(2026, 8, 1))
        XCTAssertEqual(SortKey.chronologicalIndex(of: oldest, among: [earlier, later]), 0)
    }

    func testChronologicalInsertionPutsUndatedBelowEverythingDated() {
        let dated = row(sortKey: 0, dueAt: day(24), createdAt: Fixtures.date(2026, 9, 1))
        let undated = row(sortKey: 1024, createdAt: Fixtures.date(2026, 9, 20))
        let newcomer = row(createdAt: Fixtures.date(2026, 9, 10))
        XCTAssertEqual(SortKey.chronologicalIndex(of: newcomer, among: [dated, undated]), 1)

        let dueSooner = row(dueAt: day(23), createdAt: Fixtures.date(2026, 9, 10))
        XCTAssertEqual(SortKey.chronologicalIndex(of: dueSooner, among: [dated, undated]), 0)
    }

    func testChronologicalInsertionIntoAnEmptySection() {
        XCTAssertEqual(SortKey.chronologicalInsertion(of: row(dueAt: day(24)), among: []), 0)
    }

    func testChronologicalInsertionNeverReordersAPeerTheUserDragged() {
        // The user dragged the 26th above the 22nd. A new task for the 24th lands at the
        // first peer that is chronologically after it, and nothing else moves.
        let peers = [
            row(sortKey: 0, dueAt: day(26)),
            row(sortKey: 1024, dueAt: day(22)),
        ]
        XCTAssertEqual(SortKey.chronologicalIndex(of: row(dueAt: day(24)), among: peers), 0)
    }

    func testPrecedesIsATotalOrder() {
        let candidates = [
            row(dueAt: day(22)),
            row(dueAt: day(22), dueHasTime: true),
            row(dueAt: day(24)),
            row(),
            row(createdAt: Fixtures.date(2026, 1, 1)),
        ]
        for left in candidates {
            XCTAssertFalse(SortKey.precedes(left, left), "nothing precedes itself")
            for right in candidates where left.id != right.id {
                let forward = SortKey.precedes(left, right)
                let backward = SortKey.precedes(right, left)
                XCTAssertNotEqual(forward, backward, "exactly one direction must hold")
            }
        }
    }

    // MARK: - Helpers

    private func day(_ day: Int) -> Date {
        Fixtures.date(2026, 9, day)
    }

    private func row(
        sortKey: Double = 0,
        dueAt: Date? = nil,
        dueHasTime: Bool = false,
        createdAt: Date = Fixtures.now
    ) -> TickTask {
        Fixtures.task(
            dueAt: dueAt,
            dueHasTime: dueHasTime,
            sortKey: sortKey,
            createdAt: createdAt
        )
    }
}
