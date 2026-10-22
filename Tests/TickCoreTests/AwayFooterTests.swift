import Foundation
import XCTest
@testable import TickCore

/// The footer's `Away N days · M carried`, and what has to survive a quit for it to be true.
@MainActor
final class AwayFooterTests: XCTestCase {
    // MARK: - The footer across undo

    /// Undo has to reverse the *whole* command, and the footer is part of it: forcing a
    /// roll from the Date menu and pressing Cmd-Z must put back the line it found rather
    /// than blanking it. Every other command in the package captures both sides.
    func testUndoOfARollRestoresTheFooterItFound() {
        let store = Fixtures.store(tasks: [
            Fixtures.task(dueAt: Fixtures.date(2026, 9, 20), plannedFor: Fixtures.date(2026, 9, 20)),
        ])
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        store.lastSeenAt = Fixtures.date(2026, 9, 20, 17, 0)

        // The roll that ran this morning left a footer behind.
        store.rollDayForward()
        XCTAssertEqual(store.awaySummary, AwaySummary(days: 2, carried: 1))

        // Four days later the user forces another roll from the menu, then undoes it.
        store.clock = Fixtures.clock.advanced(byDays: 4)
        store.rollDayForward()
        XCTAssertEqual(store.awaySummary?.days, 4)

        store.undo()

        XCTAssertEqual(store.awaySummary, AwaySummary(days: 2, carried: 1), "undo blanked a footer it did not write")
    }

    // MARK: - lastSeenAt across a quit

    /// `Away N days · M carried` exists for a long absence, and the commonest long
    /// absence is a quit: close on Friday, open on Monday. That only works when
    /// `lastSeenAt` outlives the process, so ``TaskStore/load()`` seeds it from the
    /// session store before deciding whether a roll is due.
    func testAwayDaysSurvivesAQuitBecauseLastSeenAtIsPersisted() async throws {
        let session = RememberedSession(lastSeenAt: Fixtures.date(2026, 9, 18, 17, 0))
        let store = TaskStore(
            clock: Fixtures.clock,
            session: session,
            tasks: [
                Fixtures.task(dueAt: Fixtures.date(2026, 9, 18), plannedFor: Fixtures.date(2026, 9, 18)),
                Fixtures.task(dueAt: Fixtures.date(2026, 9, 17), plannedFor: Fixtures.date(2026, 9, 17)),
            ]
        )

        try await store.load()

        XCTAssertEqual(store.awaySummary, AwaySummary(days: 4, carried: 2))
        XCTAssertEqual(store.lastSeenAt, Fixtures.now, "the roll stamps the new last-seen instant")
        XCTAssertEqual(session.lastSeenAt, Fixtures.now, "the new instant was not written back")
    }

    func testAFirstEverLaunchCarriesButInventsNoAbsence() async throws {
        let overdue = Fixtures.task(dueAt: Fixtures.date(2026, 9, 18), plannedFor: Fixtures.date(2026, 9, 18))
        let store = Fixtures.store(tasks: [overdue])

        try await store.load()

        XCTAssertNil(store.awaySummary, "there is no record, so there is no absence to report")
        XCTAssertEqual(store.task(id: overdue.id)?.dueAt, Fixtures.date(2026, 9, 22), "but it still carries")
    }

    /// A relaunch on the same day runs no roll at all and reports no absence.
    func testASameDayRelaunchRunsNoRollAndShowsNoFooter() async throws {
        let session = RememberedSession(lastSeenAt: Fixtures.date(2026, 9, 22, 8, 0))
        let store = TaskStore(
            clock: Fixtures.clock,
            session: session,
            tasks: [
                Fixtures.task(completedAt: Fixtures.date(2026, 9, 21, 16, 0)),
                Fixtures.task(completedAt: Fixtures.date(2026, 9, 21, 17, 0)),
                Fixtures.task(completedAt: Fixtures.date(2026, 9, 22, 9, 0)),
            ]
        )

        try await store.load()

        XCTAssertNil(store.awaySummary)
        XCTAssertFalse(store.canUndo, "nothing was due, so nothing was registered")
    }

    func testMarkSeenWritesThroughToTheSessionStore() {
        let session = RememberedSession(lastSeenAt: nil)
        let store = TaskStore(clock: Fixtures.clock, session: session)

        store.markSeen()

        XCTAssertEqual(session.lastSeenAt, Fixtures.now, "termination did not record the session")
    }

    func testTheUserDefaultsSessionStoreRoundTripsAndForgets() throws {
        let suite = "tick.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return XCTFail("could not make a test defaults suite")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let session = UserDefaultsSessionState(defaults: defaults)
        XCTAssertNil(session.lastSeenAt, "an absent key means never seen, not the epoch")

        session.lastSeenAt = Fixtures.now
        XCTAssertEqual(UserDefaultsSessionState(defaults: defaults).lastSeenAt, Fixtures.now)

        session.lastSeenAt = nil
        XCTAssertNil(UserDefaultsSessionState(defaults: defaults).lastSeenAt)
    }
}

/// A ``SessionState`` that remembers in memory, so the persistence rule can be tested
/// without touching the user's defaults.
@MainActor
final class RememberedSession: SessionState {
    var lastSeenAt: Date?
    var tagColorSlots: [String: Int]
    var destination: Destination?
    var isSidebarHidden = false
    var isStudyWeekOpen = false
    var studyBreak: StudyBreak?
    var studySetup: StudySetup?
    var studyRun: StudyRun?
    var timerSeen: TimerSeen? {
        didSet { timerSeenWrites += 1 }
    }
    /// How many times ``timerSeen`` was written, to hold the timer to once a minute.
    var timerSeenWrites = 0

    init(lastSeenAt: Date? = nil, tagColorSlots: [String: Int] = [:], destination: Destination? = nil) {
        self.lastSeenAt = lastSeenAt
        self.tagColorSlots = tagColorSlots
        self.destination = destination
    }
}
