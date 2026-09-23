import Foundation

/// Sections are a pure function of a task's date and the current clock.
/// Nothing about section membership is ever stored.
public enum Sectioning {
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
    /// A task completed *today* stays in its date section, dimmed and struck through,
    /// until the next day boundary moves it to ``Section/done``.
    public static func section(for task: Task, now: Date, calendar: Calendar) -> Section {
        if let completedAt = task.completedAt, dayDelta(from: completedAt, to: now, calendar: calendar) > 0 {
            return .done
        }
        guard let dueAt = task.dueAt else { return .someday }

        let days = dayDelta(from: now, to: dueAt, calendar: calendar)
        switch days {
        case ..<1:
            // Today, plus everything carried forward from any earlier day.
            // There is deliberately no Overdue section.
            return .today
        case 1:
            return .tomorrow
        case 2...rollingWindowDays:
            // Rolling window: seven days from *today*, never the calendar week.
            return .next7
        default:
            return .later
        }
    }

    /// Group tasks into sections, each section's array sorted by `sortKey` ascending.
    ///
    /// Sections with no rows are absent from the result; ``Section/today`` is the
    /// caller's responsibility to show anyway.
    public static func group(_ tasks: [Task], now: Date, calendar: Calendar) -> [Section: [Task]] {
        let grouped = Dictionary(grouping: tasks) { section(for: $0, now: now, calendar: calendar) }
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

    /// Within a section, tasks sort by `sortKey` only. `createdAt` and `id` break ties
    /// so the order is total and reproducible rather than dependent on input order.
    private static func isOrderedBefore(_ lhs: Task, _ rhs: Task) -> Bool {
        if lhs.sortKey != rhs.sortKey { return lhs.sortKey < rhs.sortKey }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
