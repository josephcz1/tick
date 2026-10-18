import Foundation

/// Steps: checklist lines inside a task, stored as tasks whose ``Task/parentID`` names
/// it.
///
/// A step is never a row of its own (see ``listRows()``), has no day, deadline or notes,
/// and is ordered among its siblings by `sortKey`. Deleting a task deletes its steps in
/// the same undo step, on every path; ticking off a task's last open step ticks off the
/// task too, in the same undo step. A step whose parent is missing is an orphan and shows
/// as a loose task.
extension TaskStore {
    /// `parent`'s steps, in order.
    public func steps(of parent: UUID) -> [Task] {
        (stepIndex.byParent[parent] ?? []).sorted(by: Lens.byHand)
    }

    /// How many of `parent`'s steps are ticked off, and how many it has.
    public func stepProgress(of parent: UUID) -> (done: Int, total: Int) {
        let steps = stepIndex.byParent[parent] ?? []
        return (steps.lazy.filter(\.isCompleted).count, steps.count)
    }

    // MARK: - Intents

    /// Add a step to `parent` at `index` among its steps, the end by default.
    @discardableResult
    public func addStep(to parent: UUID, title: String, at index: Int? = nil) -> Task? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let owner = task(id: parent), !owner.isStep else { return nil }
        let siblings = steps(of: parent)
        let placed = placement(atIndex: min(index ?? siblings.count, siblings.count), among: siblings)
        let step = Task(title: trimmed, sortKey: placed.sortKey, createdAt: now, updatedAt: now, parentID: parent)
        let add = AddTask(task: step)
        if let rebalance = placed.command {
            perform(CompositeCommand(undoName: "Add Step", [rebalance, add]))
        } else {
            perform(CompositeCommand(undoName: "Add Step", [add]))
        }
        return step
    }

    /// Retitle a step. Blank leaves it as it was; the parser never runs on a step, which
    /// has no day.
    public func editStep(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let step = task(id: id), step.isStep, !trimmed.isEmpty, trimmed != step.title else { return }
        perform(EditTitle(taskID: id, previousTitle: step.title, newTitle: trimmed,
                          previousUpdatedAt: step.updatedAt, newUpdatedAt: now))
    }

    /// Move a step to `index` among its siblings, counted after taking it out.
    public func moveStep(_ id: UUID, toIndex index: Int) {
        guard let step = task(id: id), let parent = step.parentID else { return }
        let siblings = steps(of: parent).filter { $0.id != id }
        let placed = placement(atIndex: min(max(0, index), siblings.count), among: siblings)
        guard placed.sortKey != step.sortKey else { return }
        perform(MoveTask(taskID: id, previousSortKey: step.sortKey, newSortKey: placed.sortKey,
                         rebalance: placed.keys, previousKeys: placed.previousKeys,
                         previousUpdatedAt: step.updatedAt, newUpdatedAt: now))
    }

    /// Tick a step off, or back on. Ticking off the last open step of an open task ticks
    /// the task off too, as one undo step.
    public func toggleStep(_ id: UUID) {
        guard let step = task(id: id), let parent = step.parentID else { return }
        let toggle = toggling(step)
        guard !step.isCompleted, let owner = task(id: parent), !owner.isCompleted,
              steps(of: parent).allSatisfy({ $0.id == id || $0.isCompleted }) else {
            perform(toggle)
            return
        }
        perform(CompositeCommand(undoName: "Complete", [toggle, toggling(owner)]))
    }

    /// Delete a step.
    public func deleteStep(_ id: UUID) {
        guard let step = task(id: id), step.isStep else { return }
        perform(DeleteTask(task: step))
    }

    /// `true` when `id` is a task sync holds, not deleted, that the day boundary keeps
    /// out of memory: its steps stay out with it.
    func isHiddenFromMemory(_ id: UUID) -> Bool {
        guard task(id: id) == nil, let record = syncReplica?.state[id], !record.isDeleted,
              let synced = record.syncedTask(id: id, updatedAt: now) else { return false }
        return DayBoundary.isHidden(synced, now: sectionDate, calendar: sectionCalendar)
    }

    // MARK: - Building blocks

    /// The ``ToggleComplete`` that ticks `task` off, or back on.
    func toggling(_ task: Task) -> ToggleComplete {
        ToggleComplete(
            taskID: task.id,
            previousCompletedAt: task.completedAt,
            newCompletedAt: task.isCompleted ? nil : now,
            previousDueAt: task.dueAt,
            previousDueHasTime: task.dueHasTime,
            syncedDueAtStamp: syncStamp(of: task.id, .dueAt),
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now
        )
    }

    /// Deleting `task` and its steps, steps first, so undo brings the task back before
    /// them. Every path that deletes a task builds its delete here.
    func deleting(_ task: Task) -> [any Command] {
        steps(of: task.id).map { DeleteTask(task: $0) } + [DeleteTask(task: task)]
    }

    /// Delete every step whose parent sync holds as deleted - the other Mac deleted it, or
    /// a step arrived for a task deleted here - as this Mac's own deletes, so the other
    /// Mac hears of steps it never saw. Not undoable: the delete that caused it was not
    /// this Mac's to undo.
    func deleteStepsOfDeletedParents() {
        guard let replica = syncReplica else { return }
        let index = stepIndex
        let orphaned = index.byParent.filter { parent, _ in
            !index.ids.contains(parent) && replica.state[parent]?.isDeleted == true
        }.values.flatMap { $0 }
        guard !orphaned.isEmpty else { return }
        enqueue(orphaned.flatMap { changes(deleting: $0.id) })
    }

    /// `true` when `step`'s task is gone for good: not here, and deleted in sync. Such a
    /// step is never brought back, by an undo or otherwise.
    func isStepOfDeletedTask(_ step: Task) -> Bool {
        guard let parent = step.parentID, !stepIndex.ids.contains(parent) else { return false }
        return syncReplica?.state[parent]?.isDeleted == true
    }
}
