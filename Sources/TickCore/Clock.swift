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

    /// Seconds on a clock that keeps counting while the Mac sleeps and that setting the
    /// Mac's time never moves, from an arbitrary zero.
    ///
    /// Only differences between two readings mean anything: the study timer compares them
    /// with ``now`` to tell the time that really passed from the clock being set.
    var uptime: TimeInterval { get }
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

    /// `CLOCK_MONOTONIC`, which counts the time the Mac sleeps, unlike `CLOCK_UPTIME_RAW`
    /// and `ProcessInfo.systemUptime`: the timer never stops on sleep.
    ///
    /// It is the wall clock less the time the Mac started (`kern.boottime`, which setting
    /// the clock moves too), so it carries the wall clock's corrections, seconds off the
    /// raw `mach_continuous_time`: the clock being kept in time moves both readings alike
    /// and only the clock being set tells them apart.
    public var uptime: TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }
}

/// A clock pinned to a fixed instant.
///
/// Both fields are `var`, so a test advances time by assigning a new value
/// (`store.clock = clock.advanced(byDays: 1)`) rather than sleeping.
///
/// Moving ``now`` is time passing, so ``uptime`` moves with it, sleep included; only
/// ``settingTime(by:)`` moves ``now`` alone, as setting the Mac's clock does.
public struct FixedClock: TickClock {
    public var now: Date
    public var calendar: Calendar

    /// How far the Mac's clock has been set away from the time that really passed.
    public var timeSetting: TimeInterval

    public init(now: Date, calendar: Calendar, timeSetting: TimeInterval = 0) {
        self.now = now
        self.calendar = calendar
        self.timeSetting = timeSetting
    }

    /// ``now`` less ``timeSetting``: what a clock that is never set reads.
    public var uptime: TimeInterval { now.timeIntervalSinceReferenceDate - timeSetting }

    /// A copy of this clock with the Mac's time set `offset` seconds ahead, or behind when
    /// negative, while no time passes.
    public func settingTime(by offset: TimeInterval) -> FixedClock {
        FixedClock(now: now.addingTimeInterval(offset), calendar: calendar, timeSetting: timeSetting + offset)
    }

    /// A copy of this clock moved forward by `days` calendar days, keeping the time of day.
    ///
    /// Returns an unchanged copy if the calendar cannot express the result.
    public func advanced(byDays days: Int) -> FixedClock {
        guard let moved = calendar.date(byAdding: .day, value: days, to: now) else { return self }
        return FixedClock(now: moved, calendar: calendar, timeSetting: timeSetting)
    }

    /// A copy of this clock moved forward by `interval` seconds.
    public func advanced(by interval: TimeInterval) -> FixedClock {
        FixedClock(now: now.addingTimeInterval(interval), calendar: calendar, timeSetting: timeSetting)
    }
}
