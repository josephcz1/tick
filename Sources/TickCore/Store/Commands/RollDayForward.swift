import Foundation
import os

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
        let carriedIDs = Set(plan.carries.map(\.taskID))
        var stamps: [UUID: Date] = [:]
        stamps.reserveCapacity(plan.carries.count)
        for task in tasks where carriedIDs.contains(task.id) {
            stamps[task.id] = task.updatedAt
        }

        self.init(
            carries: plan.carries,
            pruned: plan.pruned,
            previousUpdatedAt: stamps,
            newUpdatedAt: now,
            doneYesterdayCount: plan.doneYesterdayCount,
            awayDays: awayDays
        )
    }

    public var undoName: String { "Roll Day Forward" }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        var changes: [TaskChange] = []
        changes.reserveCapacity(carries.count + pruned.count)

        for carry in carries {
            let updated = store.mutate(id: carry.taskID) { task in
                task.dueAt = carry.newDueAt
                // A carried task becomes all-day, deliberately: the 9:30 appointment
                // did not happen, and keeping the hour would show a red row the user
                // could not have avoided.
                task.dueHasTime = false
                // `plannedFor` is NOT touched. That is what keeps the carry counter
                // derived rather than stored, so it cannot drift.
                task.updatedAt = newUpdatedAt
            }
            if let updated {
                changes.append(.upsert(updated))
            }
        }

        for task in pruned where store.remove(id: task.id) != nil {
            changes.append(.delete(id: task.id))
        }

        TickLog.boundary.debug("roll applied: carried \(self.carries.count), pruned \(self.pruned.count)")
        return changes
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        var changes: [TaskChange] = []
        changes.reserveCapacity(carries.count + pruned.count)

        // The mirror image of `apply`: put the pruned rows back first, then hand every
        // carried row its exact previous date, time flag and stamp.
        for task in pruned {
            store.upsert(task)
            changes.append(.upsert(task))
        }

        for carry in carries.reversed() {
            let previousStamp = previousUpdatedAt[carry.taskID]
            let reverted = store.mutate(id: carry.taskID) { task in
                task.dueAt = carry.previousDueAt
                task.dueHasTime = carry.previousDueHasTime
                if let previousStamp {
                    task.updatedAt = previousStamp
                }
            }
            if let reverted {
                changes.append(.upsert(reverted))
            }
        }

        TickLog.boundary.debug("roll reverted: carried \(self.carries.count), pruned \(self.pruned.count)")
        return changes
    }
}
