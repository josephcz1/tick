import Foundation

/// What a single day roll will do, computed before anything is mutated.
///
/// Empty plans are cheap and common: the app recomputes on every wake and clock change.
public struct RollPlan: Hashable, Sendable {
    /// One open task whose due date is before today, with the values needed to revert.
    public struct Carry: Hashable, Sendable {
        public let taskID: UUID
        public let previousDueAt: Date?
        public let previousDueHasTime: Bool
        /// Always start of today.
        public let newDueAt: Date

        public init(taskID: UUID, previousDueAt: Date?, previousDueHasTime: Bool, newDueAt: Date) {
            self.taskID = taskID
            self.previousDueAt = previousDueAt
            self.previousDueHasTime = previousDueHasTime
            self.newDueAt = newDueAt
        }
    }

    /// Open tasks due before today, to be pulled forward.
    public let carries: [Carry]

    /// Completed tasks older than ``DayBoundary/donePruneDays``, to be removed.
    /// Full snapshots, so one Cmd-Z restores them.
    public let pruned: [Task]

    /// How many tasks were completed on the previous calendar day, for the
    /// `N done yesterday` footer.
    public let doneYesterdayCount: Int

    public init(carries: [Carry], pruned: [Task], doneYesterdayCount: Int) {
        self.carries = carries
        self.pruned = pruned
        self.doneYesterdayCount = doneYesterdayCount
    }

    /// `true` when the roll would change nothing, so no command is registered and no
    /// undo entry appears.
    public var isEmpty: Bool { carries.isEmpty && pruned.isEmpty }
}

/// The `Away N days · M carried` footer shown after a long absence, until the first
/// interaction. Never a modal, never a notification.
public struct AwaySummary: Hashable, Sendable {
    public let days: Int
    public let carried: Int

    public init(days: Int, carried: Int) {
        self.days = days
        self.carried = carried
    }
}

/// The midnight roll, as pure arithmetic over an array.
///
/// Driven by three notifications and no timer, so idle CPU stays at 0.0 %:
/// `.NSCalendarDayChanged`, `.NSSystemClockDidChange`, `NSWorkspace.didWakeNotification`.
/// Those observers live in the app target; this type holds the rule.
public enum DayBoundary {
    /// Completed entries older than this many days are pruned at the boundary.
    /// Completed work is never otherwise deleted by the app.
    public static let donePruneDays = 7

    /// What the roll would do, given the current tasks and clock. Mutates nothing.
    ///
    /// For every open task whose due date is before today:
    /// 1. `dueAt` is set to the start of today.
    /// 2. `dueHasTime` is cleared to `false` - a carried task becomes all-day, because
    ///    the 9:30 appointment did not happen and keeping the hour would show a red row
    ///    the user could not have avoided.
    /// 3. `plannedFor` is NOT touched. This is what keeps the carry counter derived.
    public static func plan(tasks: [Task], now: Date, calendar: Calendar) -> RollPlan {
        fatalError("unimplemented")
    }

    /// Whole calendar days between `lastSeen` and `now`, clamped at 0.
    ///
    /// `nil` `lastSeen` means the app has no record and the summary is suppressed.
    public static func awayDays(since lastSeen: Date?, now: Date, calendar: Calendar) -> Int {
        fatalError("unimplemented")
    }

    /// `true` when `now` falls on a later calendar day than `lastSeen`, i.e. a roll is due.
    public static func needsRoll(lastSeen: Date?, now: Date, calendar: Calendar) -> Bool {
        fatalError("unimplemented")
    }
}
