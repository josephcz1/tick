import Foundation

/// The single source of "now" and of the calendar every date rule in `TickCore` uses.
///
/// Nothing in `TickCore` may call `Date()` or `Calendar.current` directly.
/// Tests inject a `FixedClock`; the app injects a `SystemClock`.
public protocol TickClock: Sendable {
    /// The current instant.
    var now: Date { get }

    /// The calendar every date computation runs through.
    ///
    /// All date arithmetic in this package goes through this calendar,
    /// never through arithmetic on seconds.
    var calendar: Calendar { get }
}

/// The production clock: real wall time, with a caller-supplied calendar.
public struct SystemClock: TickClock {
    public var calendar: Calendar

    /// - Parameter calendar: Defaults to `.autoupdatingCurrent`, so a timezone
    ///   change at runtime is picked up without restarting the app.
    public init(calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
    }

    public var now: Date { Date() }
}

/// A clock pinned to a fixed instant.
///
/// Both fields are `var`, so a test advances time by assigning a new value
/// (`store.clock = clock.advanced(byDays: 1)`) rather than sleeping.
public struct FixedClock: TickClock {
    public var now: Date
    public var calendar: Calendar

    public init(now: Date, calendar: Calendar) {
        self.now = now
        self.calendar = calendar
    }

    /// A copy of this clock moved forward by `days` calendar days, keeping the time of day.
    ///
    /// Returns an unchanged copy if the calendar cannot express the result.
    public func advanced(byDays days: Int) -> FixedClock {
        guard let moved = calendar.date(byAdding: .day, value: days, to: now) else { return self }
        return FixedClock(now: moved, calendar: calendar)
    }

    /// A copy of this clock moved forward by `interval` seconds.
    public func advanced(by interval: TimeInterval) -> FixedClock {
        FixedClock(now: now.addingTimeInterval(interval), calendar: calendar)
    }
}
