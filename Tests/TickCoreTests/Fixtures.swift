import Foundation
import XCTest
@testable import TickCore

/// `TickCore.Task` shadows `_Concurrency.Task` wherever `TickCore` is imported.
/// Tests spell the model type `TickTask` so neither meaning is ever ambiguous.
typealias TickTask = TickCore.Task

/// The pinned world every test runs in.
///
/// No test reads the real wall clock and no test sleeps. Anything time-dependent takes
/// ``Fixtures/clock`` (or a copy advanced with ``FixedClock/advanced(byDays:)``).
enum Fixtures {
    /// Pinned timezone. Chosen for a well-known DST calendar so the spring-forward and
    /// fall-back cases have somewhere to live.
    static let timeZone: TimeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt

    /// Second pinned timezone, east of ``timeZone``, for the westward-hop carry test.
    static let easternTimeZone: TimeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    /// Gregorian, Monday-first, `en_US_POSIX`, pinned to ``timeZone``.
    static let calendar: Calendar = makeCalendar(timeZone: timeZone)

    /// A calendar identical to ``calendar`` but in another timezone.
    static func makeCalendar(timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    /// Tuesday 22 September 2026, 10:00, in ``timeZone``. The instant the spec's
    /// parser table is written against.
    static let now: Date = date(2026, 9, 22, 10, 0)

    /// The pinned clock: ``now`` plus ``calendar``.
    static let clock = FixedClock(now: now, calendar: calendar)

    /// A date in ``calendar``. Falls back to the reference date only if the components
    /// cannot be formed, which never happens for the values tests use.
    static func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int = 0,
        _ minute: Int = 0,
        calendar: Calendar = Fixtures.calendar
    ) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        guard let date = calendar.date(from: components) else {
            XCTFail("fixture date \(year)-\(month)-\(day) \(hour):\(minute) is not representable")
            return Date(timeIntervalSinceReferenceDate: 0)
        }
        return date
    }

    /// A task with the stamps pinned to ``now`` unless overridden.
    static func task(
        id: UUID = UUID(),
        title: String = "a task",
        notes: String? = nil,
        dueAt: Date? = nil,
        dueHasTime: Bool = false,
        plannedFor: Date? = nil,
        completedAt: Date? = nil,
        sortKey: Double = 0,
        createdAt: Date = Fixtures.now,
        updatedAt: Date = Fixtures.now
    ) -> TickTask {
        TickTask(
            id: id,
            title: title,
            notes: notes,
            dueAt: dueAt,
            dueHasTime: dueHasTime,
            plannedFor: plannedFor,
            completedAt: completedAt,
            sortKey: sortKey,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    /// A store on the pinned clock with no database, for pure in-memory tests.
    @MainActor
    /// A store on `clock` holding `tasks`, showing Today: the list most of these tests
    /// were written against, where a store opens on the Inbox (``LaunchTests``).
    static func store(tasks: [TickTask] = [], clock: FixedClock = Fixtures.clock) -> TaskStore {
        let store = TaskStore(clock: clock, tasks: tasks)
        store.destination = .today
        return store
    }
}
