import Foundation

/// Where a task stands against its deadline: what the row's countdown box and date text
/// show, and what makes a missed deadline red.
///
/// Counted in calendar days of the calendar passed in, as the carry rule counts, so a
/// day is a day across both DST changes and a timezone hop.
public enum DeadlineState: Hashable, Sendable {
    /// The deadline is on a later day: `daysLeft` is at least 1.
    case ahead(daysLeft: Int)

    /// The deadline is today and has not passed: an all-day one until midnight, a timed
    /// one until its time.
    case dueToday

    /// The deadline has passed: an all-day one once its day is over, a timed one once its
    /// time is. `daysSince` is 0 for a timed deadline missed earlier today.
    case missed(daysSince: Int)

    /// The state of `deadline` at `now`.
    public init(deadline: ResolvedDate, now: Date, calendar: Calendar) {
        let days = Sectioning.dayDelta(from: now, to: deadline.date, calendar: calendar)
        if days > 0 {
            self = .ahead(daysLeft: days)
        } else if days < 0 {
            self = .missed(daysSince: -days)
        } else if deadline.hasTime, deadline.date <= now {
            self = .missed(daysSince: 0)
        } else {
            self = .dueToday
        }
    }

    /// The state of `task`'s deadline at `now`, or `nil` when it has none.
    public init?(of task: Task, now: Date, calendar: Calendar) {
        guard let deadline = task.deadline else { return nil }
        self.init(deadline: deadline, now: now, calendar: calendar)
    }

    /// `true` once the deadline has passed.
    public var isMissed: Bool {
        if case .missed = self { true } else { false }
    }
}
