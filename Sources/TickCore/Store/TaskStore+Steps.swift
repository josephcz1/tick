import Foundation

/// One row of a list as the window draws it: a task, and its open steps under it in order.
///
/// A list's groups hold tasks; each task brings its steps with it, so a step is on screen
/// exactly when its task is, and never alone. See ``TaskStore/entries(of:)``.
public struct ListEntry: Identifiable, Equatable, Sendable {
    public let task: Task
    /// The task's open steps, in the order they show under it. Empty for most tasks.
    public let steps: [Task]

    public var id: UUID { task.id }

    public init(task: Task, steps: [Task]) {
        self.task = task
        self.steps = steps
    }
}

/// Steps: a task's subtasks, stored as tasks whose ``Task/parentID`` names it.
///
/// A step shows as a small indented row under its task, in every list that shows the
/// task, and never on its own (see ``entries(of:)``); it is never a row of a group, a
/// count or a badge (see ``listRows()``). It has no day, deadline or notes, and is
/// ordered among its siblings by `sortKey`. A ticked-off step leaves the list, as a
/// ticked-off task does, and keeps its key, so undoing the tick puts it back in place.
/// Deleting a task deletes its steps in the same undo step, on every path; ticking off a
/// task's last open step ticks off the task too, in the same undo step. A step whose
/// parent is missing is an orphan and shows as a loose task.
extension TaskStore {
    /// `parent`'s steps, in order, ticked off or not.
    public func steps(of parent: UUID) -> [Task] {
        stepIndex.byParent[parent] ?? []
    }

    /// `true` when `task` is a step shown under its task: a step whose task is here. A
    /// step whose task is missing is a loose task, and this is `false`.
    public func isSubtask(_ task: Task) -> Bool {
        !isListRow(task)
    }

    /// `tasks`, each with its open steps: what a list draws for a group's rows. One lookup
    /// in the step index per task, so a list never walks every task per row.
    public func entries(of tasks: [Task]) -> [ListEntry] {
        let index = stepIndex.byParent
        guard !index.isEmpty else { return tasks.map { ListEntry(task: $0, steps: []) } }
        return tasks.map { task in
            let steps = index[task.id] ?? []
            return ListEntry(task: task, steps: steps.contains { $0.isCompleted } ? steps.filter { !$0.isCompleted } : steps)
        }
    }

    /// ``groupedTasks()`` with each task's steps: every visible group with its entries,
    /// top to bottom. What the list renders and `Up` / `Down` walk.
    ///
    /// Worked out once per change to what it is drawn from (``shownCache``); every one of
    /// those is read first, so a view that asks is redrawn when any of them changes.
    public func groupedEntries() -> [(group: ListGroup, entries: [ListEntry])] {
        _ = (tasks.count, sectionContext, filterText, destination)
        if let shownCache { return shownCache }
        let shown = groupedTasks().map { ($0.group, entries(of: $0.tasks)) }
        shownCache = shown
        return shown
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
            perform(CompositeCommand(undoName: "Add Subtask", [rebalance, add]))
        } else {
            perform(CompositeCommand(undoName: "Add Subtask", [add]))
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

    /// `Cmd-Up` / `Cmd-Down` on a step: past the open sibling above or below it, the ones
    /// on screen, never past the first or the last.
    public func moveStep(_ id: UUID, by delta: Int) {
        guard delta != 0, let step = task(id: id), let parent = step.parentID else { return }
        let shown = steps(of: parent).filter { !$0.isCompleted }
        guard let index = shown.firstIndex(where: { $0.id == id }), shown.indices.contains(index + delta) else { return }
        let passed = shown[index + delta].id
        guard let place = steps(of: parent).filter({ $0.id != id }).firstIndex(where: { $0.id == passed }) else { return }
        moveStep(id, toIndex: delta < 0 ? place : place + 1)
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
