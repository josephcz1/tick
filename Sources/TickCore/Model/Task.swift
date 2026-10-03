import Foundation

/// A single todo.
///
/// Mirrors the ten columns of the `task` table one-for-one, in Swift-native types.
/// The SQLite representation (unix seconds for dates, `INTEGER` for `due_has_time`,
/// a UUID string for `id`) is an encoding detail owned by `TaskDatabase`.
///
/// - Note: This type shadows `_Concurrency.Task` inside this module and inside any
///   file that imports `TickCore`. Write `_Concurrency.Task { ... }` when you mean
///   a concurrency task, and `TickCore.Task` when the context is ambiguous.
public struct Task: Identifiable, Hashable, Sendable {
    /// `task.id` - stable for the life of the row, never reused.
    public var id: UUID

    /// `task.title` - the user's text with any parsed date phrase already removed.
    public var title: String

    /// `task.notes` - free text, `nil` when the user has not written any.
    public var notes: String?

    /// `task.due_at` - the day (and optionally the time) the task is currently due.
    ///
    /// `nil` means Someday. The day boundary rewrites this for carried tasks.
    public var dueAt: Date?

    /// `task.due_has_time` - `false` for an all-day task, `true` for a timed one.
    ///
    /// Date display and initial placement follow the `due_has_time` contract in
    /// `docs/PLAN.md`; ``SortKey`` preserves manual ordering after insertion.
    /// Carry-forward always clears this to `false`.
    public var dueHasTime: Bool

    /// `task.planned_for` - the day the user last *chose*, carrying its original time of day.
    ///
    /// The midnight roll never touches it; every reschedule path sets it to the new date.
    /// This is what makes ``carriedDays(calendar:)`` a derived value that cannot drift.
    public var plannedFor: Date?

    /// `task.completed_at` - `nil` while the task is open.
    public var completedAt: Date?

    /// `task.sort_key` - position within the task's section. See ``SortKey``.
    public var sortKey: Double

    /// `task.created_at`.
    public var createdAt: Date

    /// `task.updated_at`.
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        notes: String? = nil,
        dueAt: Date? = nil,
        dueHasTime: Bool = false,
        plannedFor: Date? = nil,
        completedAt: Date? = nil,
        sortKey: Double = 0,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.dueAt = dueAt
        self.dueHasTime = dueHasTime
        self.plannedFor = plannedFor
        self.completedAt = completedAt
        self.sortKey = sortKey
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// `true` once ``completedAt`` is set. Completing sorts the row below the open rows of
    /// its section and does not hide it until the next day boundary.
    public var isCompleted: Bool { completedAt != nil }

    /// `true` when ``dueAt`` is `nil`, i.e. the task belongs to Someday.
    public var isSomeday: Bool { dueAt == nil }

    /// How many calendar days this task has been carried past the day the user chose.
    ///
    /// ```
    /// carriedDays = max(0, calendarDays(from: startOfDay(plannedFor), to: startOfDay(dueAt)))
    /// ```
    ///
    /// Derived, never stored, so it cannot drift if the app misses a midnight or sleeps
    /// for a week. `max(0, ...)` clamps a westward timezone hop rather than going negative.
    /// Returns `0` when either date is missing.
    ///
    /// Display: nothing at 0, otherwise the number in a box that is pale yellow at 1 day and
    /// turns a step warmer each day until it is red at 7.
    public func carriedDays(calendar: Calendar) -> Int {
        DayBoundary.carriedDays(plannedFor: plannedFor, dueAt: dueAt, calendar: calendar)
    }
}
