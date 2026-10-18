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
        /// The start of the day it is carried to: today for an open task.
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

    /// Completed tasks older than ``DayBoundary/donePruneDays``, to hide from memory.
    /// Full snapshots, so one Cmd-Z restores visibility. Disk records are retained.
    public let pruned: [Task]

    public init(carries: [Carry], pruned: [Task]) {
        self.carries = carries
        self.pruned = pruned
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
/// Notification wiring lives in `AppEnvironment.observeDayBoundary()` in the app
/// target; this type holds the rule. See `docs/PLAN.md` for boundary mechanics.
public enum DayBoundary {
    /// Completed entries older than this many days are hidden at the boundary.
    /// Completed work is never deleted from disk by the boundary.
    public static let donePruneDays = 7

    /// What the roll would do, given the current tasks and clock. Mutates nothing.
    ///
    /// For every open task whose due date is before today:
    /// 1. `dueAt` is set to the start of today.
    /// 2. `dueHasTime` is cleared to `false` - a carried task becomes all-day, because
    ///    the 9:30 appointment did not happen and keeping the hour would show a red row
    ///    the user could not have avoided.
    /// 3. `plannedFor` is NOT touched. This is what keeps the carry counter derived.
    ///
    /// A completed task due before the day it was completed is settled on that day, as
    /// ``carried(_:now:calendar:)`` says. One the roll carried before it was ticked off
    /// is there already; this catches one ticked off before a roll reached it, so every
    /// row is the same pure function of its synced values on both Macs after a roll.
    public static func plan(tasks: [Task], now: Date, calendar: Calendar) -> RollPlan {
        var carries: [RollPlan.Carry] = []
        var pruned: [Task] = []
        let hidden = hiddenIDs(in: tasks, now: now, calendar: calendar)

        for task in tasks {
            // Trim the visible history without deleting completed work on disk.
            if hidden.contains(task.id) {
                pruned.append(task)
                continue
            }

            guard let day = carryDay(of: task, now: now, calendar: calendar), let dueAt = task.dueAt else { continue }

            carries.append(
                RollPlan.Carry(
                    taskID: task.id,
                    previousDueAt: dueAt,
                    previousDueHasTime: task.dueHasTime,
                    newDueAt: day
                )
            )
        }

        return RollPlan(carries: carries, pruned: pruned)
    }

    /// The start of the day `task` is carried to on the day containing `now`, or `nil`
    /// when it is not carried.
    ///
    /// An open task due before today is carried to today. A completed task was carried
    /// until the day it was completed, so one due before that day sits on that day.
    /// Someday tasks are never carried.
    public static func carryDay(of task: Task, now: Date, calendar: Calendar) -> Date? {
        carryDay(of: task, today: calendar.startOfDay(for: now), calendar: calendar)
    }

    /// ``carryDay(of:now:calendar:)`` with the start of today already worked out, for a
    /// batch: an open task is one comparison, with no `Calendar` work at all.
    ///
    /// Due before the start of a day is the same as due on an earlier day, because the
    /// start of a day is itself `Calendar`'s answer, DST-shortened days included.
    public static func carryDay(of task: Task, today: Date, calendar: Calendar) -> Date? {
        guard let dueAt = task.dueAt else { return nil }
        // An open task is carried up to today; a completed one up to the day it was ticked
        // off, but never past today, whatever the other Mac's clock said.
        var day = today
        if let completedAt = task.completedAt, completedAt < today {
            day = calendar.startOfDay(for: completedAt)
        }
        return dueAt < day ? day : nil
    }

    /// `task` as the list shows it on the day containing `now`: carried, all-day, to the
    /// day ``carryDay(of:now:calendar:)`` gives, or unchanged.
    ///
    /// The rule the roll applies, as a pure function of a task's synced values, so a Mac
    /// derives the carry for a change that arrives from the other Mac instead of
    /// receiving one: carries are never sent. `plannedFor` is untouched, so the carry
    /// badge comes out the same on both Macs.
    public static func carried(_ task: Task, now: Date, calendar: Calendar) -> Task {
        carried(task, today: calendar.startOfDay(for: now), calendar: calendar)
    }

    /// ``carried(_:now:calendar:)`` with the start of today already worked out.
    public static func carried(_ task: Task, today: Date, calendar: Calendar) -> Task {
        guard let day = carryDay(of: task, today: today, calendar: calendar) else { return task }
        var carried = task
        carried.dueAt = day
        carried.dueHasTime = false
        return carried
    }

    /// The tasks of `tasks` hidden from memory: those ``isHidden(_:now:calendar:)`` hides,
    /// and the steps of those, which go and come back with their task.
    public static func hiddenIDs(in tasks: [Task], now: Date, calendar: Calendar) -> Set<UUID> {
        var hidden: Set<UUID> = []
        for task in tasks where isHidden(task, now: now, calendar: calendar) { hidden.insert(task.id) }
        guard !hidden.isEmpty else { return hidden }
        for task in tasks where task.parentID.map(hidden.contains) ?? false { hidden.insert(task.id) }
        return hidden
    }

    /// `true` for a task completed more than ``donePruneDays`` calendar days before `now`:
    /// kept on disk, hidden from the list. A step is never hidden on its own account; see
    /// ``hiddenIDs(in:now:calendar:)``.
    public static func isHidden(_ task: Task, now: Date, calendar: Calendar) -> Bool {
        // A page keeps its whole history, so its goal, its Done and Delete Page see every
        // task ever ticked off in it; a step is shown with its task.
        guard let completedAt = task.completedAt, task.parentID == nil, task.tags.isEmpty else { return false }
        return Sectioning.dayDelta(from: completedAt, to: now, calendar: calendar) > donePruneDays
    }

    /// Whole calendar days between `lastSeen` and `now`, clamped at 0.
    ///
    /// `nil` `lastSeen` means the app has no record and the summary is suppressed.
    public static func awayDays(since lastSeen: Date?, now: Date, calendar: Calendar) -> Int {
        guard let lastSeen else { return 0 }
        return max(0, Sectioning.dayDelta(from: lastSeen, to: now, calendar: calendar))
    }

    /// `true` when `now` falls on a later calendar day than `lastSeen`, i.e. a roll is due.
    ///
    /// A `nil` `lastSeen` means the app has no record of when it last ran, so a roll is
    /// due: rows loaded from disk may have been sitting there for days.
    public static func needsRoll(lastSeen: Date?, now: Date, calendar: Calendar) -> Bool {
        guard let lastSeen else { return true }
        return Sectioning.dayDelta(from: lastSeen, to: now, calendar: calendar) > 0
    }

    /// The derived carry counter:
    ///
    /// ```
    /// carriedDays = max(0, calendarDays(from: startOfDay(plannedFor), to: startOfDay(dueAt)))
    /// ```
    ///
    /// Derived on every read, never stored, so it cannot drift when the app misses a
    /// midnight or sleeps for a week: there is nothing to catch up. `max(0, ...)` clamps
    /// a westward timezone hop rather than going negative.
    ///
    /// ``Task/carriedDays(calendar:)`` is the public spelling; this is the rule it uses.
    public static func carriedDays(plannedFor: Date?, dueAt: Date?, calendar: Calendar) -> Int {
        guard let plannedFor, let dueAt else { return 0 }
        return max(0, Sectioning.dayDelta(from: plannedFor, to: dueAt, calendar: calendar))
    }
}
