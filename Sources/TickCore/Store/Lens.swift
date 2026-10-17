import Foundation

/// Where a row sits in the Today view, top to bottom.
public enum TodayGroup: Int, Comparable, Hashable, Sendable {
    /// A deadline within ``Lens/deadlineLeadDays`` days, or missed: floated to the top,
    /// by deadline, and never dragged.
    case deadline
    /// Planned for an earlier day and not done: by the day it was planned for, then by
    /// hand.
    case carried
    /// Planned for today: by hand.
    case planned
    /// Ticked off today: in the order they were ticked off.
    case completed

    public static func < (lhs: TodayGroup, rhs: TodayGroup) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Today is a lens, not a box: which tasks it shows, and in what order, is derived from
/// each task's dates and the store's section date, never stored.
///
/// It classifies against the section date rather than the wall clock, as
/// ``TaskStore/openTodayCount`` does, so the Today view and the Dock badge agree while a
/// day roll is deferred.
public enum Lens {
    /// How many days before its deadline a task enters Today.
    public static let deadlineLeadDays = 3

    /// The day boundaries the lens compares against, resolved once per pass: classifying
    /// a task is then a few `Date` comparisons, never `Calendar` work.
    public struct Window: Sendable {
        /// Start of today.
        public let today: Date
        /// Start of tomorrow.
        public let tomorrow: Date
        /// Start of the first day a deadline is too far off to show in Today.
        public let deadlineHorizon: Date

        public init(today: Date, calendar: Calendar) {
            let start = calendar.startOfDay(for: today)
            self.today = start
            self.tomorrow = calendar.date(byAdding: .day, value: 1, to: start) ?? start
            self.deadlineHorizon = calendar.date(byAdding: .day, value: Lens.deadlineLeadDays + 1, to: start) ?? start
        }

        /// `true` when the task's deadline is within the lead days or already passed.
        public func hasDeadlineInRange(_ task: Task) -> Bool {
            task.deadlineAt.map { $0 < deadlineHorizon } ?? false
        }

        /// The task's group in Today, or `nil` when Today does not show it. Steps are the
        /// caller's to leave out.
        ///
        /// Open: a deadline in range, else planned for today or carried from earlier.
        /// Completed today: shown when it would otherwise be there. Completed on an earlier
        /// day: Done, not Today.
        public func group(of task: Task) -> TodayGroup? {
            if let completedAt = task.completedAt {
                guard completedAt >= today else { return nil }
                return hasDeadlineInRange(task) || isPlannedByToday(task) ? .completed : nil
            }
            if hasDeadlineInRange(task) { return .deadline }
            guard isPlannedByToday(task) else { return nil }
            // `plannedFor` keeps the time of day it was chosen with, so comparing it with
            // the start of today asks exactly whether its day is before today.
            if let planned = task.plannedFor, planned < today { return .carried }
            return .planned
        }

        private func isPlannedByToday(_ task: Task) -> Bool {
            task.dueAt.map { $0 < tomorrow } ?? false
        }
    }

    /// `rows` grouped and ordered for the Today view.
    ///
    /// Carried rows are ordered by the day they were planned for and then by hand. Their
    /// keys were only ever compared among peers planned for the same day, so a row whose
    /// day came round on its own never jumps among keys set on another day. The carried
    /// rows are sorted by `plannedFor` first and bucketed by day as the walk crosses a day
    /// boundary, so `Calendar` is asked once per distinct day, not once per row.
    public static func ordered(_ rows: [(task: Task, group: TodayGroup)], calendar: Calendar) -> [TodayGroup: [Task]] {
        var grouped: [TodayGroup: [Task]] = [:]
        for row in rows { grouped[row.group, default: []].append(row.task) }

        grouped[.deadline]?.sort { lhs, rhs in
            let left = lhs.deadlineAt ?? .distantFuture
            let right = rhs.deadlineAt ?? .distantFuture
            if left != right { return left < right }
            return tieBreak(lhs, rhs)
        }
        grouped[.planned]?.sort(by: byHand)
        grouped[.completed]?.sort(by: Sectioning.isOrderedBefore)
        if let carried = grouped[.carried] {
            grouped[.carried] = byPlannedDay(carried, calendar: calendar)
        }
        return grouped
    }

    /// The carried rows by the day each was planned for, then by hand.
    static func byPlannedDay(_ rows: [Task], calendar: Calendar) -> [Task] {
        byDay(rows, of: \.plannedFor, calendar: calendar)
    }

    /// `rows` by the day of `date`, then by hand: sorted by the date first and bucketed as
    /// the walk crosses a day boundary, so `Calendar` is asked once per distinct day.
    static func byDay(_ rows: [Task], of date: KeyPath<Task, Date?>, calendar: Calendar) -> [Task] {
        let chronological = rows.sorted { ($0[keyPath: date] ?? .distantPast) < ($1[keyPath: date] ?? .distantPast) }
        var buckets: [[Task]] = []
        var dayEnd = Date.distantPast
        for task in chronological {
            let day = task[keyPath: date] ?? .distantPast
            if buckets.isEmpty || day >= dayEnd {
                let dayStart = calendar.startOfDay(for: day)
                dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? day
                buckets.append([])
            }
            buckets[buckets.count - 1].append(task)
        }
        return buckets.flatMap { $0.sorted(by: byHand) }
    }

    /// `sortKey`, then the tie breakers every order in Tick shares.
    static func byHand(_ lhs: Task, _ rhs: Task) -> Bool {
        if lhs.sortKey != rhs.sortKey { return lhs.sortKey < rhs.sortKey }
        return tieBreak(lhs, rhs)
    }

    private static func tieBreak(_ lhs: Task, _ rhs: Task) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
