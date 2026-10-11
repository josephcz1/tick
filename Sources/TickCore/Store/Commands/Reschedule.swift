import Foundation

/// The one command behind all five reschedule paths, so they share one undo, one
/// counter reset and one test.
///
/// 1. `T` today, `M` tomorrow, `W` this weekend, `N` next week, `X` clear the date.
/// 2. `Cmd-Right`/`Cmd-Left` nudge a day, `Cmd-Shift-Right`/`Cmd-Shift-Left` nudge a week.
/// 3. `D` or a click on the date cell opens the date popover.
/// 4. Dragging a row under a different section header.
/// 5. Editing a title inline re-runs the parser on commit.
public struct Reschedule: Command {
    /// The three date columns that move together.
    public struct Schedule: Hashable, Sendable {
        /// `nil` means Someday.
        public var dueAt: Date?

        /// `false` for an all-day task.
        public var dueHasTime: Bool

        /// The day the user chose. Every reschedule sets this to ``dueAt``, which is
        /// what resets the carry counter to zero.
        public var plannedFor: Date?

        public init(dueAt: Date?, dueHasTime: Bool, plannedFor: Date?) {
            self.dueAt = dueAt
            self.dueHasTime = dueHasTime
            self.plannedFor = plannedFor
        }

        /// The schedule of a task as it stands now.
        public init(of task: Task) {
            self.init(dueAt: task.dueAt, dueHasTime: task.dueHasTime, plannedFor: task.plannedFor)
        }

        /// The schedule produced by a user choosing `date`: `plannedFor` follows `dueAt`.
        public static func chosen(_ date: Date?, hasTime: Bool) -> Schedule {
            Schedule(dueAt: date, dueHasTime: hasTime, plannedFor: date)
        }
    }

    public let taskID: UUID
    public let before: Schedule
    public let after: Schedule
    public let previousUpdatedAt: Date
    public let newUpdatedAt: Date
    public let undoName: String

    public init(
        taskID: UUID,
        before: Schedule,
        after: Schedule,
        previousUpdatedAt: Date,
        newUpdatedAt: Date,
        undoName: String = "Reschedule"
    ) {
        self.taskID = taskID
        self.before = before
        self.after = after
        self.previousUpdatedAt = previousUpdatedAt
        self.newUpdatedAt = newUpdatedAt
        self.undoName = undoName
    }

    /// The three date columns move together, so sync sends all three, and only these.
    static let touched = SyncProvenance.user([.dueAt, .dueHasTime, .plannedFor])

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.changes(mutating: taskID, sync: Self.touched) { task in
            task.dueAt = after.dueAt
            task.dueHasTime = after.dueHasTime
            task.plannedFor = after.plannedFor
            task.updatedAt = newUpdatedAt
        }
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.changes(mutating: taskID, sync: Self.touched) { task in
            task.dueAt = before.dueAt
            task.dueHasTime = before.dueHasTime
            task.plannedFor = before.plannedFor
            task.updatedAt = previousUpdatedAt
        }
    }
}
