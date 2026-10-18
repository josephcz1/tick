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

    /// What `Space` and the checkbox tick on `task`'s row in the Today view: its next open
    /// step when it has one, else the task. Elsewhere a row's tick is the task's.
    public func tickTarget(of task: Task, inToday: Bool) -> UUID {
        guard inToday, !task.isCompleted else { return task.id }
        return steps(of: task.id).first { !$0.isCompleted }?.id ?? task.id
    }

    /// How many of `parent`'s steps are ticked off, and how many it has.
    public func stepProgress(of parent: UUID) -> (done: Int, total: Int) {
        let steps = stepIndex.byParent[parent] ?? []
        return (steps.lazy.filter(\.isCompleted).count, steps.count)
    }

    /// What a row shows of its steps: `done/total`, and the next open one.
    public struct StepSummary: Equatable, Sendable {
        public var done: Int
        public var total: Int
        /// The first open step in order, or `nil` when every step is ticked off.
        public var next: Task?
    }

    /// Every task's step summary, in one walk of ``tasks``: what a list hands its rows, so
    /// no row walks the array itself. Tasks without steps are left out.
    public func stepSummaries() -> [UUID: StepSummary] {
        stepIndex.byParent.mapValues { steps in
            let done = steps.lazy.filter(\.isCompleted).count
            let next = steps.filter { !$0.isCompleted }.min(by: Lens.byHand)
            return StepSummary(done: done, total: steps.count, next: next)
        }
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

    /// One line of the notes box's checklist as it stands when the box closes: an
    /// existing step by its id, or a new one with none.
    public struct StepEdit: Equatable, Sendable {
        public var id: UUID?
        public var title: String
        public var isDone: Bool

        public init(id: UUID?, title: String, isDone: Bool) {
            self.id = id
            self.title = title
            self.isDone = isDone
        }
    }

    /// Close the notes box: write every change to `parent`'s steps and its notes as one
    /// undo step. Steps come in the order the box shows them; a step the box opened with
    /// and left out is deleted, a blank one is left out. When the box leaves every step
    /// ticked off and it ticked one off, the task is ticked off too. Nothing changed
    /// records nothing.
    ///
    /// `openedWith` names the steps the box showed when it opened. A step the other Mac
    /// added while it was open is not the box's to delete, and one the other Mac deleted
    /// meanwhile is not brought back. `nil` means the steps there are now.
    public func editStepsAndNotes(of parent: UUID, steps edits: [StepEdit], notes: String?, openedWith: Set<UUID>? = nil) {
        guard let owner = task(id: parent) else { return }
        let before = steps(of: parent)
        let opened = openedWith ?? Set(before.map(\.id))
        let present = Set(before.map(\.id))
        let kept = edits.map { StepEdit(id: $0.id, title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines), isDone: $0.isDone) }
            // A blank line is no step, and a step gone since the box opened stays gone.
            .filter { !$0.title.isEmpty && ($0.id.map(present.contains) ?? true) }
        let keptIDs = Set(kept.compactMap(\.id))
        var commands: [any Command] = []

        // Steps the box opened with and the user deleted.
        for step in before where opened.contains(step.id) && !keptIDs.contains(step.id) { commands.append(DeleteTask(task: step)) }

        // Keys in the order shown: existing keys where they still run upward, new ones
        // between their neighbours, everything renumbered when a step moved.
        let existing = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
        let keys = Self.stepKeys(for: kept.map { $0.id.flatMap { existing[$0]?.sortKey } })
        var tickedOff = false
        for (index, edit) in kept.enumerated() {
            guard let id = edit.id, let step = existing[id] else {
                var step = Task(title: edit.title, sortKey: keys[index], createdAt: now, updatedAt: now, parentID: parent)
                if edit.isDone { step.completedAt = now; tickedOff = true }
                commands.append(AddTask(task: step))
                continue
            }
            if edit.title != step.title {
                commands.append(EditTitle(taskID: id, previousTitle: step.title, newTitle: edit.title,
                                          previousUpdatedAt: step.updatedAt, newUpdatedAt: now))
            }
            if edit.isDone != step.isCompleted {
                commands.append(toggling(step))
                if edit.isDone { tickedOff = true }
            }
            if keys[index] != step.sortKey {
                commands.append(MoveTask(taskID: id, previousSortKey: step.sortKey, newSortKey: keys[index],
                                         previousUpdatedAt: step.updatedAt, newUpdatedAt: now))
            }
        }

        let cleaned = notes.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if cleaned != owner.notes {
            commands.append(EditTitle(taskID: parent, previousTitle: owner.title, newTitle: owner.title,
                                      previousNotes: owner.notes, newNotes: cleaned, touchesNotes: true,
                                      previousUpdatedAt: owner.updatedAt, newUpdatedAt: now))
        }
        if tickedOff, !owner.isCompleted, !kept.isEmpty, kept.allSatisfy(\.isDone) {
            commands.append(toggling(owner))
        }
        guard !commands.isEmpty else { return }
        perform(CompositeCommand(undoName: cleaned != owner.notes && commands.count == 1 ? "Edit Notes" : "Edit Steps", commands))
    }

    /// The keys for steps shown in this order, `existing` holding each one's current key
    /// or `nil` for a new step. Existing keys are kept while they still run upward, so an
    /// untouched list sends no key; new steps go between their neighbours; a move, or no
    /// room left, renumbers them all.
    static func stepKeys(for existing: [Double?]) -> [Double] {
        let known = existing.compactMap { $0 }
        let ascending = zip(known, known.dropFirst()).allSatisfy { $0 < $1 }
        guard ascending else { return SortKey.rebalanced(count: existing.count) }
        var keys: [Double] = []
        var index = 0
        while index < existing.count {
            if let key = existing[index] {
                keys.append(key)
                index += 1
                continue
            }
            // A run of new steps between the last key and the next one.
            var end = index
            while end < existing.count, existing[end] == nil { end += 1 }
            let low = keys.last
            let high = end < existing.count ? existing[end] : nil
            let count = end - index
            let lower = low ?? ((high ?? Double(count + 1) * SortKey.gap) - Double(count + 1) * SortKey.gap)
            let upper = high ?? (lower + Double(count + 1) * SortKey.gap)
            let step = (upper - lower) / Double(count + 1)
            guard step > SortKey.minimumGap else { return SortKey.rebalanced(count: existing.count) }
            for offset in 1...count { keys.append(lower + step * Double(offset)) }
            index = end
        }
        return keys
    }

    // MARK: - Turn into Page

    /// Turn a big task into a page: a page named after its title, its tags left out; the
    /// task's notes become the page's; each step becomes a task in the page, undated, in
    /// the same order; the task itself carries the page's tag and keeps its day and
    /// deadline. One undo step. Returns the page's tag, or `nil` for a step or a title
    /// with nothing a page can be named.
    @discardableResult
    public func turnIntoPage(_ id: UUID) -> String? {
        guard let owner = task(id: id), canTurnIntoPage(owner) else { return nil }
        let name = Tags.strippingTags(from: owner.title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .success(let tag) = PageSlug.tag(for: name, taken: takenPageTags) else { return nil }
        let page = Page(tag: tag, title: name, notes: owner.notes, createdAt: now, updatedAt: now)
        var fields: Set<PageField> = [.title, .createdAt]
        if page.notes != nil { fields.insert(.notes) }
        var commands: [any Command] = [EditPage(tag: tag, previous: nil, new: page, fields: fields, undoName: "Turn into Page")]

        var task = owner
        task.title = owner.title + " #" + tag
        task.notes = nil
        task.updatedAt = now
        commands.append(EditTask(before: owner, after: task, undoName: "Turn into Page"))
        for step in steps(of: id) {
            var loose = step
            loose.parentID = nil
            loose.title = step.title + " #" + tag
            loose.updatedAt = now
            commands.append(EditTask(before: step, after: loose, undoName: "Turn into Page"))
        }
        perform(CompositeCommand(undoName: "Turn into Page", commands))
        return tag
    }

    /// `true` when `task` can become a page: a task, not a step, whose title names one
    /// once its tags are left out.
    public func canTurnIntoPage(_ task: Task) -> Bool {
        guard isListRow(task) else { return false }
        let name = Tags.strippingTags(from: task.title).trimmingCharacters(in: .whitespacesAndNewlines)
        if case .success = PageSlug.tag(for: name, taken: []) { return true }
        return false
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
