import Foundation

/// Sections are a pure function of a task's date and the current clock.
/// Nothing about section membership is ever stored.
public enum Sectioning {
    public struct DayContext: Equatable, Sendable {
        public let date: Date
        public let calendar: Calendar

        public init(now: Date, calendar: Calendar) {
            var snapshot = Calendar(identifier: calendar.identifier)
            snapshot.locale = calendar.locale.map { Locale(identifier: $0.identifier) }
            snapshot.timeZone = TimeZone(identifier: calendar.timeZone.identifier) ?? calendar.timeZone
            snapshot.firstWeekday = calendar.firstWeekday
            snapshot.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek
            self.calendar = snapshot
            self.date = snapshot.startOfDay(for: now)
        }
    }

    /// The width of the rolling ``Section/next7`` window, in days from today.
    public static let rollingWindowDays = 7

    /// Which section a task belongs to right now.
    ///
    /// | Section | Rule |
    /// |---|---|
    /// | ``Section/today`` | Due today, plus everything carried forward from any earlier day. |
    /// | ``Section/tomorrow`` | Due tomorrow. |
    /// | ``Section/next7`` | After tomorrow, through seven days from today. Rolling, not the calendar week. |
    /// | ``Section/later`` | Any date beyond seven days out. |
    /// | ``Section/someday`` | `dueAt == nil`. |
    /// | ``Section/done`` | Completed on an earlier day. |
    ///
    /// A task completed *today* stays in its date section, dimmed, struck through and
    /// sorted below the open rows, until the next day boundary moves it to ``Section/done``.
    public static func section(for task: Task, now: Date, calendar: Calendar) -> Section {
        DayWindow(now: now, calendar: calendar).section(for: task)
    }

    /// The four day boundaries every section test compares against, resolved once.
    ///
    /// Classifying a task is three `Date` comparisons against these, not a pair of
    /// `Calendar` round trips per task. `Calendar.startOfDay` and
    /// `Calendar.dateComponents` cost around 10 us each, which at 5,000 tasks is ~50 ms
    /// per render pass - over the spec's 16 ms "Return to new row on screen" budget on
    /// its own. Hoisting them out of the loop makes the same classification ~0.2 ms.
    ///
    /// The comparisons are exact, not an approximation of the day arithmetic: every
    /// boundary is itself a start-of-day produced by `Calendar`, so `dueAt < tomorrow`
    /// says precisely what `dayDelta(now, dueAt) < 1` said, DST-shortened days included.
    /// Nothing here does arithmetic on seconds.
    public struct DayWindow: Sendable {
        /// Start of the day containing `now`.
        public let today: Date
        /// Start of the next day. The ``Section/today``/``Section/tomorrow`` edge.
        public let tomorrow: Date
        /// Start of the day after that. The first day of the rolling window.
        public let windowStart: Date
        /// Start of the first day past the rolling window. The ``Section/later`` edge.
        public let windowEnd: Date

        public init(now: Date, calendar: Calendar) {
            let today = calendar.startOfDay(for: now)
            self.today = today
            // A nil here would mean the calendar cannot add a day to a start-of-day,
            // which it always can; the fallbacks exist only because the API is optional.
            self.tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
            self.windowStart = calendar.date(byAdding: .day, value: 2, to: today) ?? today
            self.windowEnd = calendar.date(byAdding: .day, value: rollingWindowDays + 1, to: today) ?? today
        }

        /// Which section a task belongs to, in three comparisons and no `Calendar` work.
        public func section(for task: Task) -> Section {
            // Completed on an *earlier* day. A task completed today stays in its date
            // section, below the open rows, until the next day boundary.
            if let completedAt = task.completedAt, completedAt < today { return .done }
            guard let dueAt = task.dueAt else { return .someday }

            // Today, plus everything carried forward from any earlier day.
            // There is deliberately no Overdue section.
            if dueAt < tomorrow { return .today }
            if dueAt < windowStart { return .tomorrow }
            // Rolling window: seven days from *today*, never the calendar week.
            if dueAt < windowEnd { return .next7 }
            return .later
        }
    }

    /// Group tasks into sections, each section's array in ``isOrderedBefore(_:_:)`` order.
    ///
    /// Sections with no rows are absent from the result; ``Section/today`` is the
    /// caller's responsibility to show anyway.
    public static func group(_ tasks: [Task], now: Date, calendar: Calendar) -> [Section: [Task]] {
        let window = DayWindow(now: now, calendar: calendar)
        let grouped = Dictionary(grouping: tasks) { window.section(for: $0) }
        return grouped.mapValues { rows in
            rows.sorted(by: isOrderedBefore)
        }
    }

    /// The date a row takes on when it is dragged under this section's header.
    ///
    /// ``Section/today`` is today, ``Section/tomorrow`` is tomorrow, ``Section/next7`` is
    /// two days out (the first day in the window), ``Section/later`` is eight days out
    /// (the first day past it). `nil` for ``Section/someday`` (clears the date) and for
    /// ``Section/done`` (not a drop target - check ``Section/acceptsDrop`` first).
    ///
    /// All returned dates are start-of-day, so dropping always produces an all-day task.
    public static func dropDate(for section: Section, now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        switch section {
        case .today:
            return today
        case .tomorrow:
            return calendar.date(byAdding: .day, value: 1, to: today)
        case .next7:
            return calendar.date(byAdding: .day, value: 2, to: today)
        case .later:
            return calendar.date(byAdding: .day, value: rollingWindowDays + 1, to: today)
        case .someday, .done:
            return nil
        }
    }

    /// The date shown next to the section header, or `nil` for headers that show none.
    ///
    /// Only the two single-day sections resolve to a date; ``Section/next7`` and
    /// ``Section/later`` span a range, and ``Section/someday`` and ``Section/done``
    /// have no date at all.
    public static func headerDate(for section: Section, now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        switch section {
        case .today:
            return today
        case .tomorrow:
            return calendar.date(byAdding: .day, value: 1, to: today)
        case .next7, .later, .someday, .done:
            return nil
        }
    }

    /// `true` when a timed task's hour has already passed today, which is the only case
    /// where the red past-time treatment applies.
    ///
    /// Requires `task.dueHasTime`, an open task, and a `dueAt` earlier than `now` on today's date.
    public static func isPastDue(_ task: Task, now: Date, calendar: Calendar) -> Bool {
        guard task.dueHasTime, !task.isCompleted, let dueAt = task.dueAt else { return false }
        guard calendar.isDate(dueAt, inSameDayAs: now) else { return false }
        return dueAt < now
    }

    // MARK: - Internals

    /// Whole calendar days between the day containing `from` and the day containing `to`.
    ///
    /// All date arithmetic goes through `Calendar`, never through arithmetic on seconds,
    /// so a 23-hour or 25-hour DST day still counts as exactly one day.
    static func dayDelta(from: Date, to: Date, calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: from)
        let end = calendar.startOfDay(for: to)
        return calendar.dateComponents([.day], from: start, to: end).day ?? 0
    }

    /// The one within-section order: open rows first by `sortKey`, then completed rows in
    /// the order they were completed, so a row just ticked off slides to the bottom.
    ///
    /// A completed row keeps its `sortKey`, so reopening it puts it back exactly where it
    /// was among the open rows. `createdAt` and `id` break ties so the order is total and
    /// reproducible rather than dependent on input order.
    public static func isOrderedBefore(_ lhs: Task, _ rhs: Task) -> Bool {
        switch (lhs.completedAt, rhs.completedAt) {
        case (nil, .some):
            return true
        case (.some, nil):
            return false
        case (.some(let left), .some(let right)) where left != right:
            return left < right
        default:
            break
        }
        if lhs.sortKey != rhs.sortKey { return lhs.sortKey < rhs.sortKey }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
