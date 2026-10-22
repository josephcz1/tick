import Foundation

/// A page as the sidebar lists it.
public struct SidebarPage: Identifiable, Hashable, Sendable {
    /// The page's tag.
    public let tag: String
    /// What the sidebar shows: the page's own name, or one made from the tag.
    public let displayName: String
    /// Open tasks carrying the tag.
    public let openCount: Int
    /// `true` when the page has a record of its own, not only tasks carrying its tag.
    public let hasRecord: Bool

    public var id: String { tag }

    public init(tag: String, displayName: String, openCount: Int, hasRecord: Bool) {
        self.tag = tag
        self.displayName = displayName
        self.openCount = openCount
        self.hasRecord = hasRecord
    }
}

/// What each view shows, and how rows move in the Today view.
extension TaskStore {
    // MARK: - Rows

    /// Every task that shows as a row of its own: every task but a step whose parent is
    /// here, which shows under its task instead (``entries(of:)``). A step whose parent is
    /// missing is an orphan, and shows as a task.
    ///
    /// The one predicate the views, the counts and the badge leave steps out through.
    func listRows() -> [Task] {
        let index = stepIndex
        guard !index.byParent.isEmpty else { return tasks }
        return tasks.filter { task in task.parentID.map { !index.ids.contains($0) } ?? true }
    }

    /// `true` when `task` shows as a row of its own. See ``listRows()``.
    public func isListRow(_ task: Task) -> Bool {
        guard let parent = task.parentID else { return true }
        return !stepIndex.ids.contains(parent)
    }

    /// The task's group in the Today view, or `nil` when Today does not show it.
    public func todayGroup(of task: Task) -> TodayGroup? {
        guard isListRow(task) else { return nil }
        return Lens.Window(today: sectionDate, calendar: sectionCalendar).group(of: task)
    }

    /// Every row the Today view shows, grouped and in order, not filtered.
    func todayGroups() -> [TodayGroup: [Task]] {
        let window = Lens.Window(today: sectionDate, calendar: sectionCalendar)
        var rows: [(task: Task, group: TodayGroup)] = []
        for task in listRows() {
            if let group = window.group(of: task) { rows.append((task, group)) }
        }
        return Lens.ordered(rows, calendar: sectionCalendar)
    }

    /// The Today view's rows top to bottom, not filtered: due-soon and missed deadlines,
    /// rows carried from earlier days, rows planned for today, then rows ticked off today.
    public func todayRows() -> [Task] {
        let groups = todayGroups()
        return [TodayGroup.deadline, .carried, .planned, .completed].flatMap { groups[$0] ?? [] }
    }

    /// One group of the Today view, in order, not filtered.
    func todayRows(in group: TodayGroup) -> [Task] {
        todayGroups()[group] ?? []
    }

    // MARK: - The Inbox

    /// The Inbox's rows, not filtered: its open tasks by hand, so new captures land at the
    /// bottom in the order they were added, then the ones ticked off today in the order
    /// they were; and its Done, what was ticked off on an earlier day.
    func inboxGroups() -> (rows: [Task], done: [Task]) {
        var rows: [Task] = []
        var done: [Task] = []
        for task in listRows() where isInboxTask(task) {
            if isEarlierDone(task) { done.append(task) } else { rows.append(task) }
        }
        return (rows.sorted(by: Sectioning.isOrderedBefore), done.sorted(by: Sectioning.isOrderedBefore))
    }

    /// How many open tasks the Inbox holds: what the sidebar counts beside it.
    public var openInboxCount: Int {
        listRows().lazy.filter { !$0.isCompleted && self.isInboxTask($0) }.count
    }

    /// `true` when `task` is the Inbox's: no day, no deadline and no tag.
    private func isInboxTask(_ task: Task) -> Bool {
        task.isUndated && tags(of: task).isEmpty
    }

    /// `true` when `task` was ticked off on an earlier day, so it sits in a Done.
    private func isEarlierDone(_ task: Task) -> Bool {
        guard let completed = task.completedAt else { return false }
        return completed < sectionDate
    }

    // MARK: - Views

    /// Every visible group with its rows, top to bottom: what the list renders for
    /// ``destination``, narrowed by ``filterText``.
    ///
    /// - Today: one group, then Done collapsed at the bottom.
    /// - The Inbox: one group, then Done.
    /// - Scheduled: a group per day through seven days out, then a group per month. Empty
    ///   groups are left out.
    /// - A page: its tasks, then Done.
    ///
    /// While a search holds text it replaces all of these with the matches from every list:
    /// see ``searchGroups(_:)``.
    public func groupedTasks() -> [(group: ListGroup, tasks: [Task])] {
        let query = filterQuery
        if case .everything = query {} else { return searchGroups(query) }
        switch destination {
        case .today:
            var result: [(group: ListGroup, tasks: [Task])] = [(.section(.today), todayRows())]
            let done = todayDoneRows()
            if !done.isEmpty { result.append((.section(.done), done)) }
            return result
        case .inbox:
            let inbox = inboxGroups()
            var result: [(group: ListGroup, tasks: [Task])] = [(.inbox, inbox.rows)]
            if !inbox.done.isEmpty { result.append((.section(.done), inbox.done)) }
            return result
        case .scheduled:
            return scheduledGroups(query: query)
        case .page(let tag):
            let dayWindow = Sectioning.DayWindow(now: sectionDate, calendar: sectionCalendar)
            var open: [Task] = []
            var done: [Task] = []
            for task in listRows() where tags(of: task).contains(tag) {
                if dayWindow.section(for: task) == .done { done.append(task) } else { open.append(task) }
            }
            var result: [(group: ListGroup, tasks: [Task])] = [(.page(tag), open.sorted(by: Sectioning.isOrderedBefore))]
            if !done.isEmpty { result.append((.section(.done), done.sorted(by: Sectioning.isOrderedBefore))) }
            return result
        }
    }

    /// The group a task sits under in the current view, or `nil` when the view does not
    /// show it.
    public func group(of task: Task) -> ListGroup? {
        guard isListRow(task) else { return nil }
        let section = section(of: task)
        switch destination {
        case .today:
            if todayGroup(of: task) != nil { return .section(.today) }
            return section == .done && isTodayHistory(task) ? .section(.done) : nil
        case .inbox:
            guard task.isUndated, tags(of: task).isEmpty else { return nil }
            return section == .done ? .section(.done) : .inbox
        case .scheduled:
            return scheduledGroup(of: task)
        case .page(let tag):
            guard tags(of: task).contains(tag) else { return nil }
            return section == .done ? .section(.done) : .page(tag)
        }
    }

    /// The Today view's Done: tasks with a day or a deadline and no tag, ticked off on an
    /// earlier day, in the order they were. Every ticked-off task shows in exactly one
    /// Done: an undated one with no tag in the Inbox's, a tagged one in its pages', so
    /// Clear Done never deletes a page's history.
    ///
    /// Only Done, not every section: sorting all of them to keep one would cost more than
    /// the rest of the Today view's read.
    public func todayDoneRows() -> [Task] {
        listRows().filter { isTodayHistory($0) }.sorted(by: Sectioning.isOrderedBefore)
    }

    /// `true` when `task` belongs in Today's Done: ticked off on an earlier day, with a day
    /// or a deadline and no tag.
    private func isTodayHistory(_ task: Task) -> Bool {
        isEarlierDone(task) && !task.isUndated && tags(of: task).isEmpty
    }

    // MARK: - Clear Done

    /// The rows Clear Done deletes in the list on screen: Today's Done in Today, the Inbox's
    /// in the Inbox, and none anywhere else, since a page's Done is its history and a
    /// search's is only the matches.
    public func clearableDoneRows() -> [Task] {
        guard offersClearDone else { return [] }
        return listRows().filter { isClearableDone($0) }.sorted(by: Sectioning.isOrderedBefore)
    }

    /// `true` when the list on screen has a Done that Clear Done empties, whatever it holds:
    /// what puts Clear on its header.
    public var offersClearDone: Bool {
        !isSearching && (destination == .today || destination == .inbox)
    }

    /// `true` when Clear Done has a row to delete in the list on screen: what enables it.
    /// The menu bar reads it often, so it stops at the first row and neither copies nor
    /// sorts; it asks the same question of each row as ``clearableDoneRows()``.
    public var hasClearableDoneRows: Bool {
        guard offersClearDone else { return false }
        return tasks.contains { isClearableDone($0) && isListRow($0) }
    }

    /// `true` when Clear Done in the list on screen deletes `task`, once ``offersClearDone``
    /// holds: the one predicate ``clearableDoneRows()`` and ``hasClearableDoneRows`` share,
    /// made of the ones Today's Done and the Inbox's are drawn with.
    private func isClearableDone(_ task: Task) -> Bool {
        switch destination {
        case .today: isTodayHistory(task)
        case .inbox: isEarlierDone(task) && isInboxTask(task)
        case .scheduled, .page: false
        }
    }

    /// A page on screen that no longer exists - its record and its last task gone, here or
    /// on the other Mac - gives way to Today, so the window never shows a page the sidebar
    /// does not list.
    func leaveVanishedPage() {
        guard case .page(let tag) = destination, pages[tag] == nil,
              !listRows().contains(where: { tags(of: $0).contains(tag) }) else { return }
        destination = .today
    }

    /// Open tasks in the list on screen: the destination's, or a search's results while one
    /// holds text. What the footer counts.
    public var openCountOnScreen: Int {
        if isSearching { return groupedTasks().reduce(0) { $0 + $1.tasks.lazy.filter { !$0.isCompleted }.count } }
        switch destination {
        case .today:
            return openTodayCount
        case .inbox:
            return openInboxCount
        case .scheduled:
            return scheduledGroups(query: .everything).reduce(0) { $0 + $1.tasks.lazy.filter { !$0.isCompleted }.count }
        case .page(let tag):
            return listRows().lazy.filter { !$0.isCompleted && self.tags(of: $0).contains(tag) }.count
        }
    }

    /// Every page the sidebar lists: every tag on a task here, and every page with a record
    /// of its own, alphabetically by the name it shows. Each counts its open tasks.
    public func sidebarPages() -> [SidebarPage] {
        var open: [String: Int] = [:]
        for task in listRows() {
            for tag in tags(of: task) {
                open[tag, default: 0] += task.isCompleted ? 0 : 1
            }
        }
        for tag in pages.keys where open[tag] == nil { open[tag] = 0 }
        return open
            .map { SidebarPage(tag: $0.key, displayName: Page.displayName(title: pages[$0.key]?.title, tag: $0.key),
                               openCount: $0.value, hasRecord: pages[$0.key] != nil) }
            .sorted { lhs, rhs in
                let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
                return order == .orderedSame ? lhs.tag < rhs.tag : order == .orderedAscending
            }
    }

    // MARK: - Moving rows

    /// Move a task to `index` among `group`'s open rows, counted after taking it out.
    ///
    /// Within its own group a drop only reorders and never touches the date. Under another
    /// of Scheduled's groups it also takes that group's drop date (``dropDate(for:)``) as
    /// one undo step. No drop takes a date away, so a row never leaves the list it was
    /// dragged in. Completed rows are ordered by when they were completed, so moving one
    /// does nothing. See ``moveInToday(_:toIndex:)`` for the Today view's own rules.
    public func move(_ id: UUID, toIndex index: Int, in group: ListGroup) {
        guard let task = task(id: id), !task.isCompleted else { return }
        switch group {
        case .section(.today):
            moveInToday(id, toIndex: index)
        case .inbox, .page:
            // Only the Inbox's own rows and the page's own tasks reorder here.
            let rows = openRowsByHand(of: group)
            guard rows.contains(where: { $0.id == id }) else { return }
            let peers = rows.filter { $0.id != id }
            perform(reorder(task, among: peers, at: min(max(0, index), peers.count)))
        case .day, .month:
            moveInScheduled(id, toIndex: index, in: group)
        case .section:
            return
        }
    }

    /// `Cmd-Up` / `Cmd-Down`: move a row one step within its group in the list on screen,
    /// re-dating it when it crosses into the group next to it in Scheduled. Only open rows
    /// move. A subtask moves one place among its task's subtasks instead, ticked off or
    /// not, since they keep their places.
    public func moveWithinSection(_ id: UUID, by delta: Int) {
        guard delta != 0, let task = task(id: id) else { return }
        if isSubtask(task) { return moveStep(id, by: delta) }
        guard !task.isCompleted else { return }
        switch destination {
        case .today: moveInToday(id, by: delta)
        case .scheduled: moveInScheduled(id, by: delta)
        case .inbox, .page:
            let group: ListGroup = destination.pageTag.map(ListGroup.page) ?? .inbox
            let rows = openRowsByHand(of: group)
            guard let index = rows.firstIndex(where: { $0.id == id }), rows.indices.contains(index + delta) else { return }
            perform(reorder(task, among: rows.filter { $0.id != id }, at: index + delta))
        }
    }

    /// The open rows of the Inbox or of a page, in the order it shows them, not filtered.
    private func openRowsByHand(of group: ListGroup) -> [Task] {
        switch group {
        case .inbox:
            return inboxGroups().rows.filter { !$0.isCompleted }
        case .page(let tag):
            return listRows().filter { !$0.isCompleted && tags(of: $0).contains(tag) }.sorted(by: Sectioning.isOrderedBefore)
        default:
            return []
        }
    }

    // MARK: - Moving rows in Today

    /// Drop an open row of the Today view at `index` among its open rows, counted after
    /// taking it out.
    ///
    /// - A due-soon or missed deadline row is ordered by its deadline and never moves.
    /// - A carried row reorders among the rows carried from the same day, since carried
    ///   rows are ordered by the day they were planned for first. Dropped among the rows
    ///   planned for today, it is rescheduled to today, as `T` does, which resets its carry.
    /// - A row planned for today reorders among those; dropped above them, it lands at the
    ///   top of its group rather than among the carried rows.
    func moveInToday(_ id: UUID, toIndex index: Int) {
        guard let task = task(id: id), let group = todayGroup(of: task) else { return }
        let groups = todayGroups()
        let deadlines = groups[.deadline] ?? []
        let carried = (groups[.carried] ?? []).filter { $0.id != id }
        let planned = (groups[.planned] ?? []).filter { $0.id != id }
        let afterDeadlines = index - deadlines.count

        switch group {
        case .carried where afterDeadlines < carried.count:
            let position = max(0, afterDeadlines)
            let sameDay = carried.indices.filter { isSamePlannedDay(carried[$0], task) }
            guard let first = sameDay.first, let last = sameDay.last else { return }
            let clamped = min(max(position, first), last + 1)
            perform(reorder(task, among: Array(carried[first...last]), at: clamped - first))
        case .carried:
            moveIntoToday(task, among: planned, at: afterDeadlines - carried.count)
        case .planned:
            perform(reorder(task, among: planned, at: min(max(0, afterDeadlines - carried.count), planned.count)))
        case .deadline, .completed:
            return
        }
    }

    /// `Cmd-Up` / `Cmd-Down` in the Today view: one step within the row's group. A row
    /// carried from the latest carried day stepping down past it joins the top of today's,
    /// rescheduled to today, as it crosses into them; rows carried from an earlier day stay
    /// among their own. Nothing steps up into the carried rows or out of Today.
    func moveInToday(_ id: UUID, by delta: Int) {
        guard let task = task(id: id), let group = todayGroup(of: task) else { return }
        let groups = todayGroups()
        switch group {
        case .carried:
            let sameDay = (groups[.carried] ?? []).filter { isSamePlannedDay($0, task) }
            guard let index = sameDay.firstIndex(where: { $0.id == id }) else { return }
            let target = index + delta
            if sameDay.indices.contains(target) {
                perform(reorder(task, among: sameDay.filter { $0.id != id }, at: target))
            } else if delta > 0, groups[.carried]?.last.map({ isSamePlannedDay($0, task) }) == true {
                moveIntoToday(task, among: groups[.planned] ?? [], at: 0)
            }
        case .planned:
            let planned = groups[.planned] ?? []
            guard let index = planned.firstIndex(where: { $0.id == id }) else { return }
            let target = index + delta
            guard planned.indices.contains(target) else { return }
            perform(reorder(task, among: planned.filter { $0.id != id }, at: target))
        case .deadline, .completed:
            return
        }
    }

    private func isSamePlannedDay(_ lhs: Task, _ rhs: Task) -> Bool {
        guard let left = lhs.plannedFor, let right = rhs.plannedFor else { return lhs.plannedFor == rhs.plannedFor }
        return sectionCalendar.isDate(left, inSameDayAs: right)
    }

    /// A carried row rescheduled to today and placed among the rows planned for today, as
    /// one undo step.
    private func moveIntoToday(_ task: Task, among planned: [Task], at position: Int) {
        let reschedule = Reschedule(
            taskID: task.id,
            before: Reschedule.Schedule(of: task),
            after: .chosen(sectionDate, hasTime: false),
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now,
            undoName: "Move Task"
        )
        let move = reorder(task, among: planned, at: min(max(0, position), planned.count))
        perform(CompositeCommand(undoName: move.undoName, [reschedule, move]))
    }

    /// `task` given the key that puts it at `position` among `peers`, which do not include
    /// it, renumbering them first when there is no room between neighbours.
    private func reorder(_ task: Task, among peers: [Task], at position: Int) -> MoveTask {
        let placed = placement(atIndex: position, among: peers)
        return MoveTask(
            taskID: task.id,
            previousSortKey: task.sortKey,
            newSortKey: placed.sortKey,
            rebalance: placed.keys,
            previousKeys: placed.previousKeys,
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now
        )
    }
}
