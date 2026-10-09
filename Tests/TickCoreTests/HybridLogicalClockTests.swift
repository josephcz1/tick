import Foundation
import XCTest
@testable import TickCore

/// The clock that stamps every synced change: it never goes backwards, it moves past
/// every stamp it sees, and a far-ahead clock on the other Mac drags it at most a day.
final class HybridLogicalClockTests: XCTestCase {
    private let macA = SyncDeviceID(rawValue: "mac-a")
    private let macB = SyncDeviceID(rawValue: "mac-b")
    private let tenOClock = Date(timeIntervalSince1970: 1_790_000_000)

    func testReadingsOnlyGoUpEvenWhenTheWallClockGoesBack() {
        var clock = HybridLogicalClock(device: macA)
        let first = clock.tick(now: tenOClock)
        let sameMillisecond = clock.tick(now: tenOClock)
        let wallClockStepsBack = clock.tick(now: tenOClock - 30)
        let later = clock.tick(now: tenOClock + 1)

        XCTAssertLessThan(first, sameMillisecond)
        XCTAssertLessThan(sameMillisecond, wallClockStepsBack)
        XCTAssertEqual(wallClockStepsBack.wall, first.wall, "a clock set back keeps counting from where it was")
        XCTAssertLessThan(wallClockStepsBack, later)
        XCTAssertEqual(later.counter, 0)
    }

    func testAPersistedClockResumesAboveItsLastReading() {
        var before = HybridLogicalClock(device: macA)
        _ = before.tick(now: tenOClock)
        let last = before.tick(now: tenOClock)

        // A restart whose wall clock reads earlier than the last stamp written.
        var restarted = HybridLogicalClock(device: macA, wall: before.wall, counter: before.counter)
        XCTAssertGreaterThan(restarted.tick(now: tenOClock - 3_600), last)
    }

    func testAnEditMadeAfterSeeingTheOtherMacsEditWinsThoughThisClockIsMinutesSlow() {
        var fast = HybridLogicalClock(device: macA)
        var slow = HybridLogicalClock(device: macB)
        let fastEdit = fast.tick(now: tenOClock)

        // Mac B's clock is five minutes slow. It reads A's edit a minute later and edits
        // the same field: its edit is the later one, and must win.
        let slowNow = tenOClock + 60 - 300
        slow.observe(fastEdit, now: slowNow)
        let slowEdit = slow.tick(now: slowNow)
        XCTAssertGreaterThan(slowEdit, fastEdit)
    }

    func testAnEditMadeWithoutSeeingTheOtherMacsEditIsOrderedByWallTime() {
        var macAClock = HybridLogicalClock(device: macA)
        var macBClock = HybridLogicalClock(device: macB)
        let earlier = macBClock.tick(now: tenOClock)
        let later = macAClock.tick(now: tenOClock + 0.5)
        XCTAssertLessThan(earlier, later)
    }

    func testAStampDaysAheadPullsThisClockOnlyADayAhead() {
        var clock = HybridLogicalClock(device: macA)
        let threeDaysAhead = SyncStamp(
            wall: HybridLogicalClock.milliseconds(tenOClock + 3 * 86_400), counter: 4, device: macB)
        clock.observe(threeDaysAhead, now: tenOClock)
        let next = clock.tick(now: tenOClock)

        XCTAssertEqual(next.wall, HybridLogicalClock.milliseconds(tenOClock) + HybridLogicalClock.maximumAdoptedLead)
        // Its change still wins this Mac's edits to the same field until real time
        // catches up, which the plan accepts.
        XCTAssertLessThan(next, threeDaysAhead)
    }

    func testAStampBehindThisClockDoesNotMoveIt() {
        var clock = HybridLogicalClock(device: macA)
        let mine = clock.tick(now: tenOClock)
        clock.observe(SyncStamp(wall: mine.wall - 10_000, counter: 9, device: macB), now: tenOClock)
        XCTAssertEqual(clock.last, mine)
    }

    func testStampsFromTwoMacsInOneMillisecondNeverTie() {
        var macAClock = HybridLogicalClock(device: macA)
        var macBClock = HybridLogicalClock(device: macB)
        let fromA = macAClock.tick(now: tenOClock)
        let fromB = macBClock.tick(now: tenOClock)
        XCTAssertNotEqual(fromA, fromB)
        XCTAssertLessThan(fromA, fromB, "the device id breaks the tie")
    }
}
