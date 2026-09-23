import Foundation

/// The whole day boundary as one command, animated with `.snappy(duration: 0.22)`,
/// so one Cmd-Z reverses an entire day.
///
/// Carrying sets `dueAt` to the start of today and clears `dueHasTime`, and never
/// touches `plannedFor` - that is what keeps the carry counter derived and drift-free.
public struct RollDayForward: Command {
    /// The tasks pulled forward, with the values needed to put them back.
    public let carries: [RollPlan.Carry]

    /// Completed rows older than ``DayBoundary/donePruneDays``, as full snapshots.
    public let pruned: [Task]

    /// `updatedAt` of each carried task before the roll, keyed by id.
    public let previousUpdatedAt: [UUID: Date]

    /// `updatedAt` written to every carried task by the roll.
    public let newUpdatedAt: Date

    /// Number of tasks completed on the previous calendar day, for the footer.
    public let doneYesterdayCount: Int

    /// Whole days the app was away, `0` when it was running. Drives the
    /// `Away N days · M carried` footer.
    public let awayDays: Int

    public init(
        carries: [RollPlan.Carry],
        pruned: [Task],
        previousUpdatedAt: [UUID: Date],
        newUpdatedAt: Date,
        doneYesterdayCount: Int,
        awayDays: Int
    ) {
        self.carries = carries
        self.pruned = pruned
        self.previousUpdatedAt = previousUpdatedAt
        self.newUpdatedAt = newUpdatedAt
        self.doneYesterdayCount = doneYesterdayCount
        self.awayDays = awayDays
    }

    /// Build the command from a plan. `now` stamps `updatedAt` on every carried row.
    public init(plan: RollPlan, tasks: [Task], now: Date, awayDays: Int) {
        fatalError("unimplemented")
    }

    public var undoName: String { "Roll Day Forward" }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        fatalError("unimplemented")
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        fatalError("unimplemented")
    }
}
