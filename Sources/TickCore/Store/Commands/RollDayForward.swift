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

    /// Completed rows hidden from memory after ``DayBoundary/donePruneDays``.
    /// Full snapshots let undo restore visibility; their durable records are retained.
    public let pruned: [Task]

    /// `updatedAt` of each carried task before the roll, keyed by id.
    public let previousUpdatedAt: [UUID: Date]

    /// `updatedAt` written to every carried task by the roll.
    public let newUpdatedAt: Date

    /// Whole days the app was away, `0` when it was running. Drives the
    /// `Away N days · M carried` footer.
    public let awayDays: Int

    /// The `Away N days · M carried` summary before the roll, so `revert` restores what
    /// it found instead of blanking it. Every other command in the package captures both
    /// sides; so does this.
    public let previousAwaySummary: AwaySummary?
    public let previousSectionContext: Sectioning.DayContext?
    public let sectionContext: Sectioning.DayContext?

    /// The stamp sync held for each carried task's `dueAt` when the roll ran. Empty with
    /// sync off.
    ///
    /// Undoing the roll skips any task whose stamp has moved since: the other Mac
    /// rescheduled it, and putting the old date back would undo their choice with a date
    /// this Mac only derived.
    public let syncedDueAtStamps: [UUID: SyncStamp]

    public init(
        carries: [RollPlan.Carry],
        pruned: [Task],
        previousUpdatedAt: [UUID: Date],
        newUpdatedAt: Date,
        awayDays: Int,
        previousAwaySummary: AwaySummary? = nil,
        previousSectionContext: Sectioning.DayContext? = nil,
        sectionContext: Sectioning.DayContext? = nil,
        syncedDueAtStamps: [UUID: SyncStamp] = [:]
    ) {
        self.carries = carries
        self.pruned = pruned
        self.previousUpdatedAt = previousUpdatedAt
        self.newUpdatedAt = newUpdatedAt
        self.awayDays = awayDays
        self.previousAwaySummary = previousAwaySummary
        self.previousSectionContext = previousSectionContext
        self.sectionContext = sectionContext
        self.syncedDueAtStamps = syncedDueAtStamps
    }

    /// Build the command from a plan. `now` stamps `updatedAt` on every carried row.
    public init(
        plan: RollPlan,
        tasks: [Task],
        now: Date,
        awayDays: Int,
        previousAwaySummary: AwaySummary? = nil,
        previousSectionContext: Sectioning.DayContext? = nil,
        sectionContext: Sectioning.DayContext? = nil,
        syncedDueAtStamps: [UUID: SyncStamp] = [:]
    ) {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var stamps: [UUID: Date] = [:]
        for carry in plan.carries {
            stamps[carry.taskID] = byID[carry.taskID]?.updatedAt
        }
        self.init(
            carries: plan.carries,
            pruned: plan.pruned,
            previousUpdatedAt: stamps,
            newUpdatedAt: now,
            awayDays: awayDays,
            previousAwaySummary: previousAwaySummary,
            previousSectionContext: previousSectionContext,
            sectionContext: sectionContext,
            syncedDueAtStamps: syncedDueAtStamps
        )
    }

    public var undoName: String { "Roll Day Forward" }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        // The boundary's 220 ms budget at 500 carried tasks, as an interval Instruments
        // can see next to the ones the capture bar and the popover emit.
        let signpost = OSSignpostID(log: TickLog.signposts)
        os_signpost(.begin, log: TickLog.signposts, name: "boundary.roll", signpostID: signpost)
        defer { os_signpost(.end, log: TickLog.signposts, name: "boundary.roll", signpostID: signpost) }

        // `Away N days · M carried` counts the open tasks pulled into today, not completed
        // ones settled on the day they were ticked off.
        let carriedOpen = carries.filter { store.task(id: $0.taskID)?.isCompleted == false }.count
        var changes: [TaskChange] = []
        for carry in carries {
            changes += store.changes(mutating: carry.taskID, sync: .local) { task in
                task.dueAt = carry.newDueAt
                // A carried task becomes all-day: the 9:30 appointment did not happen,
                // and keeping the hour would show a red row nobody could have avoided.
                task.dueHasTime = false
                // plannedFor is deliberately untouched. That is what keeps the carry
                // counter a derived value that cannot drift.
                task.updatedAt = newUpdatedAt
            }
        }
        // Pruning only trims the visible Done history. Completed records remain on
        // disk, so neither pruning nor undoing it produces persistence changes.
        for task in pruned {
            store.remove(id: task.id)
        }
        store.applySectionContext(sectionContext ?? Sectioning.DayContext(now: newUpdatedAt, calendar: store.calendar))
        store.applyAwaySummary(awayDays > 0 ? AwaySummary(days: awayDays, carried: carriedOpen) : nil)
        TickLog.boundary.info("rolled forward: carried \(carries.count), pruned \(pruned.count)")
        return changes
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        var changes: [TaskChange] = []
        // The other Mac rescheduled it since the roll: its date is theirs, not ours to undo.
        for carry in carries where store.dueAtIsUnchangedSinceRoll(carry.taskID, captured: syncedDueAtStamps[carry.taskID]) {
            changes += store.changes(mutating: carry.taskID, sync: .local) { task in
                task.dueAt = carry.previousDueAt
                task.dueHasTime = carry.previousDueHasTime
                task.updatedAt = previousUpdatedAt[carry.taskID] ?? task.updatedAt
            }
        }
        for task in pruned {
            store.restoreHidden(task)
        }
        if let previousSectionContext { store.applySectionContext(previousSectionContext) }
        store.applyAwaySummary(previousAwaySummary)
        return changes
    }
}
