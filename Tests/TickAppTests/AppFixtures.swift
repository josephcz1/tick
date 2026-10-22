import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// `TickCore.Task` shadows `_Concurrency.Task` wherever `TickCore` is imported.
/// Tests spell the model type `TickTask` so neither meaning is ever ambiguous.
typealias TickTask = TickCore.Task

/// The pinned world these tests run in.
///
/// No test here reads the real wall clock and none sleeps: everything takes
/// ``AppFixtures/clock``.
enum AppFixtures {
    static let timeZone: TimeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt

    /// Gregorian, Monday-first, `en_US_POSIX`, pinned to ``timeZone``.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }()

    /// Tuesday 22 September 2026, 10:00. The instant the spec's parser table is written
    /// against.
    static let now: Date = date(2026, 9, 22, 10, 0)

    static let clock = FixedClock(now: now, calendar: calendar)

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        guard let date = calendar.date(from: components) else {
            XCTFail("fixture date \(year)-\(month)-\(day) is not representable")
            return Date(timeIntervalSinceReferenceDate: 0)
        }
        return date
    }

    /// A store on the pinned clock, with a strongly held undo manager so `Cmd-Z` is real,
    /// showing Today: the list most of these tests were written against, where a store
    /// opens on the Inbox.
    ///
    /// `TaskStore.undoManager` is `weak`, so the manager is returned alongside the store
    /// and the caller must keep it alive for the length of the test.
    @MainActor
    static func store(tasks: [TickTask] = []) -> (store: TaskStore, undo: UndoManager) {
        let store = TaskStore(clock: clock, tasks: tasks)
        store.destination = .today
        let undo = UndoManager()
        // Tests drive undo directly rather than through a run loop, so each command gets
        // its own group and one `undo()` reverses exactly one command.
        undo.groupsByEvent = false
        store.undoManager = undo
        // `lastSeenAt` is set so nothing here triggers an unexpected day roll.
        store.lastSeenAt = now
        return (store, undo)
    }

    /// A task on the pinned clock.
    @MainActor
    static func task(
        _ title: String,
        dueAt: Date? = nil,
        hasTime: Bool = false,
        sortKey: Double = 0
    ) -> TickTask {
        TickTask(
            title: title,
            dueAt: dueAt,
            dueHasTime: hasTime,
            plannedFor: dueAt,
            sortKey: sortKey,
            createdAt: now,
            updatedAt: now
        )
    }
}

/// A ``SessionState`` that remembers in memory, so what the window remembers between
/// launches can be tested without touching the user's defaults.
@MainActor
final class RememberedSession: SessionState {
    var lastSeenAt: Date?
    var tagColorSlots: [String: Int] = [:]
    var isSidebarHidden = false
    var isStudyWeekOpen = false
    var studyBreak: StudyBreak?
    var studySetup: StudySetup?
    var studyRun: StudyRun?
    var timerSeen: TimerSeen?
}
