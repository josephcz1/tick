import Foundation
import GRDB
import Observation
import XCTest
@testable import TickCore

/// How the importer lands a batch from the other Mac: as one change to the list and one
/// transaction on disk, after a waiting day roll, and without touching per-Mac view state.
@MainActor
final class SyncImporterTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private let tuesday = Fixtures.date(2026, 9, 22)

    func testABatchTouchingManyRowsIsOneChangeToTheListAndOneTransaction() async throws {
        let macs = try await TwoMacs.make()
        let first = macs.a.store.add(title: "first")
        let second = macs.a.store.add(title: "second")
        let third = macs.a.store.add(title: "third")
        try await macs.sync()

        macs.a.store.editTitle(first.id, to: "first, renamed", reparse: false)
        macs.a.store.toggleComplete(second.id)
        macs.a.store.delete(third.id)
        let added = macs.a.store.add(title: "fourth")

        let changes = ChangeCounter()
        changes.track(macs.b.store)
        let commits = CommitCounter()
        macs.b.database.writer.add(transactionObserver: commits, extent: .observerLifetime)

        try await macs.deliver(from: macs.a, to: macs.b)

        XCTAssertEqual(macs.b.store.task(id: first.id)?.title, "first, renamed")
        XCTAssertTrue(macs.b.store.task(id: second.id)?.isCompleted ?? false)
        XCTAssertNil(macs.b.store.task(id: third.id))
        XCTAssertEqual(macs.b.store.task(id: added.id)?.title, "fourth")
        XCTAssertEqual(changes.count, 1, "the whole batch lands as one change to tasks")
        XCTAssertEqual(commits.count, 1, "rows, records, clock and read positions in one transaction")
        XCTAssertFalse(macs.b.undo.canUndo, "nothing from the other Mac is on the undo stack")
    }

    func testABatchWaitsForADeferredDayRollAndLandsOnTheNewDay() async throws {
        let mondayMorning = Fixtures.clock.advanced(byDays: -1)
        let macs = try await TwoMacs.make(clockA: mondayMorning, clockB: mondayMorning)
        let task = macs.a.store.add(title: "pay rent", dueAt: Fixtures.date(2026, 9, 21, 9, 30), hasTime: true)
        try await macs.sync()

        // B crosses midnight mid-drag: the roll waits for the drag, and so does A's rename.
        macs.b.store.beginInteraction()
        macs.b.advance(by: day)
        XCTAssertTrue(macs.b.store.hasPendingRoll)
        macs.a.store.editTitle(task.id, to: "pay rent and the water bill", reparse: false)
        try await macs.deliver(from: macs.a, to: macs.b)
        XCTAssertEqual(macs.b.store.task(id: task.id)?.title, "pay rent", "held while the roll waits")

        macs.b.store.endInteraction()
        try await macs.b.store.flush()
        let shown = try XCTUnwrap(macs.b.store.task(id: task.id))
        XCTAssertEqual(shown.title, "pay rent and the water bill")
        XCTAssertEqual(shown.dueAt, tuesday, "applied against the new day, so still carried")
        XCTAssertEqual(macs.b.store.carriedDays(for: shown), 1)

        // The carry is B's own: A, still on Monday, keeps the original date.
        try await macs.sync()
        XCTAssertEqual(macs.a.store.task(id: task.id)?.dueAt, Fixtures.date(2026, 9, 21, 9, 30))

        // B's only undo is its roll; it puts the date back and leaves A's rename alone.
        XCTAssertEqual(macs.b.undo.undoActionName, "Roll Day Forward")
        macs.b.undo.undo()
        XCTAssertEqual(macs.b.store.task(id: task.id)?.title, "pay rent and the water bill")
        XCTAssertFalse(macs.b.undo.canUndo)
    }

    func testTheListEachMacShowsStaysItsOwn() async throws {
        let macs = try await TwoMacs.make()
        let task = macs.a.store.add(title: "buy milk #errands")
        let shownOnB = macs.b.store.destination
        macs.a.store.destination = .page("errands")
        try await macs.sync()

        XCTAssertEqual(macs.a.store.destination, .page("errands"))
        XCTAssertEqual(macs.b.store.destination, shownOnB, "the list on screen is per Mac")
        XCTAssertNotNil(macs.b.store.task(id: task.id))
    }
}

/// Counts changes to a store's ``TaskStore/tasks``.
@MainActor
private final class ChangeCounter {
    private(set) var count = 0

    func track(_ store: TaskStore) {
        withObservationTracking {
            _ = store.tasks
        } onChange: {
            MainActor.assumeIsolated {
                self.count += 1
                self.track(store)
            }
        }
    }
}

/// Counts committed transactions on a database.
private final class CommitCounter: TransactionObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var commits = 0

    var count: Int { lock.withLock { commits } }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) {}
    func databaseDidCommit(_ db: Database) { lock.withLock { commits += 1 } }
    func databaseDidRollback(_ db: Database) {}
}
