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
        fatalError("unimplemented")
    }

    /// Group tasks into sections, each section's array sorted by `sortKey` ascending.
    ///
    /// Sections with no rows are absent from the result; ``Section/today`` is the
    /// caller's responsibility to show anyway.
    public static func group(_ tasks: [Task], now: Date, calendar: Calendar) -> [Section: [Task]] {
        fatalError("unimplemented")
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
        fatalError("unimplemented")
    }

    /// The date shown next to the section header, or `nil` for headers that show none.
    public static func headerDate(for section: Section, now: Date, calendar: Calendar) -> Date? {
        fatalError("unimplemented")
    }

    /// `true` when a timed task's hour has already passed today, which is the only case
    /// where the red past-time treatment applies.
    ///
    /// Requires `task.dueHasTime`, an open task, and a `dueAt` earlier than `now` on today's date.
    public static func isPastDue(_ task: Task, now: Date, calendar: Calendar) -> Bool {
        fatalError("unimplemented")
    }
}
