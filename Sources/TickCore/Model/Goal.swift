import Foundation

/// A page's goal: tick off `target` of its tasks between `start` and `end`.
public struct Goal: Hashable, Sendable {
    public var target: Int
    /// The period's first instant.
    public var start: Date
    /// The first instant after the period.
    public var end: Date

    public init(target: Int, start: Date, end: Date) {
        self.target = target
        self.start = start
        self.end = end
    }
}

/// Where a page stands against its goal at an instant.
public struct GoalProgress: Hashable, Sendable {
    public var goal: Goal
    /// The page's tasks ticked off within the period.
    public var done: Int
    /// How many the pace expects by now: the target times the elapsed share of the period.
    public var expected: Double

    /// `true` once the period is over: the goal says how it ended rather than how far
    /// behind it is.
    public let isOver: Bool

    /// Whole tasks behind pace, or 0 when on pace, ahead or over: the floor of expected
    /// minus done, so being part of a task behind is still on pace. A hair of slack keeps a
    /// shortfall that is exactly whole from reading one less after floating point.
    public var behind: Int {
        guard !isOver else { return 0 }
        return max(0, Int((expected - Double(done) + 1e-9).rounded(.down)))
    }

    /// How far along the target the page is, 0 to 1, for the bar.
    public var fraction: Double {
        goal.target > 0 ? min(1, Double(done) / Double(goal.target)) : 0
    }

    /// Where the pace mark sits on the bar, 0 to 1.
    public var paceFraction: Double {
        goal.target > 0 ? min(1, expected / Double(goal.target)) : 0
    }

    public init(goal: Goal, done: Int, now: Date) {
        self.goal = goal
        self.done = done
        let span = goal.end.timeIntervalSince(goal.start)
        let elapsed = span > 0 ? min(1, max(0, now.timeIntervalSince(goal.start) / span)) : 1
        self.expected = Double(goal.target) * elapsed
        self.isOver = now >= goal.end
    }
}

/// Reads a goal typed into a page's header: `12`, `12 this year`, `4 this month`,
/// `3 this week`, `6 next month`, `10 by nov 15`, `20 by end of year`.
///
/// The count comes first; with no period the period is the current calendar year. A
/// `by` date ends the period at the end of that day and starts it today. Anything else is
/// no goal: the bias, as for dates, is toward not guessing.
public struct GoalParser: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar) {
        self.calendar = calendar
    }

    public func parse(_ input: String, now: Date) -> Goal? {
        let words = input.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, first.allSatisfy(\.isASCII), first.allSatisfy(\.isNumber),
              let target = Int(first), target > 0, target <= 10_000 else { return nil }
        let rest = words.dropFirst().joined(separator: " ")
        let today = calendar.startOfDay(for: now)

        switch rest {
        case "", "this year", "a year", "in a year", "per year":
            return period(of: .year, containing: now, target: target)
        case "this month", "a month", "per month":
            return period(of: .month, containing: now, target: target)
        case "this week", "a week", "per week":
            return period(of: .weekOfYear, containing: now, target: target)
        case "next month":
            return calendar.date(byAdding: .month, value: 1, to: now).flatMap { period(of: .month, containing: $0, target: target) }
        case "next year":
            return calendar.date(byAdding: .year, value: 1, to: now).flatMap { period(of: .year, containing: $0, target: target) }
        case "by end of year", "by the end of the year", "by year end":
            return period(of: .year, containing: now, target: target).map { Goal(target: target, start: today, end: $0.end) }
        case "by end of month", "by the end of the month":
            return period(of: .month, containing: now, target: target).map { Goal(target: target, start: today, end: $0.end) }
        default:
            guard rest.hasPrefix("by ") else { return nil }
            let phrase = String(rest.dropFirst(3))
            guard let date = DueDateParser(calendar: calendar).parsePhrase(phrase, now: now)?.date.date,
                  date >= today,
                  let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date)) else { return nil }
            return Goal(target: target, start: today, end: end)
        }
    }

    private func period(of component: Calendar.Component, containing date: Date, target: Int) -> Goal? {
        calendar.dateInterval(of: component, for: date).map { Goal(target: target, start: $0.start, end: $0.end) }
    }
}
