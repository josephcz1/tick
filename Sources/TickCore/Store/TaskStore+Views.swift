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

    /// The Today view's rows top to bottom, not filtered: deadlines due today or missed,
    /// rows carried from earlier days, then rows planned for today.
    public func todayRows() -> [Task] {
        let groups = todayGroups()
        return [TodayGroup.deadline, .carried, .planned].flatMap { groups[$0] ?? [] }
    }

    /// One group of the Today view, in order, not filtered.
    func todayRows(in group: TodayGroup) -> [Task] {
        todayGroups()[group] ?? []
    }

    // MARK: - The Inbox

    /// How many open tasks the Inbox holds, every one that is not a subtask: what the
    /// sidebar counts beside it.
    public var openInboxCount: Int {
        listRows().lazy.filter { !$0.isCompleted }.count
    }

    /// The open tasks carrying `tag`, by hand: a page's rows, not filtered.
    func pageRows(_ tag: String) -> [Task] {
        listRows().filter { !$0.isCompleted && tags(of: $0).contains(tag) }.sorted(by: Sectioning.isOrderedBefore)
    }

    // MARK: - Views

    /// Every visible group with its rows, top to bottom: what the list renders for
    /// ``destination``, narrowed by ``filterText``. No group holds a ticked-off task: a
    /// tick takes a row out of every list at once, and only `Cmd-Z` brings it back.
    ///
    /// - The Inbox: every open task, Today's, then a group per day through seven days out,
    ///   one per month after that, and No date (``inboxGroups(including:)``). Empty groups
    ///   are left out.
    /// - Today: one group.
    /// - A page: its tasks.
    /// - The Study view: no group, since it shows study time rather than tasks.
    ///
    /// While a search holds text it replaces all of these with the matches from every list,
    /// grouped as the Inbox groups them: see ``searchGroups(_:)``.
    public func groupedTasks() -> [(group: ListGroup, tasks: [Task])] {
        let query = filterQuery
        if case .everything = query {} else { return searchGroups(query) }
        switch destination {
        case .inbox: return inboxGroups()
        case .today: return [(.section(.today), todayRows())]
        case .study: return []
        case .page(let tag): return [(.page(tag), pageRows(tag))]
        }
    }

    /// The group a task sits under in the current view, or `nil` when the view does not
    /// show it, as for every ticked-off task.
    public func group(of task: Task) -> ListGroup? {
        guard isListRow(task), !task.isCompleted else { return nil }
        switch destination {
        case .today:
            return todayGroup(of: task) != nil ? .section(.today) : nil
        case .inbox:
            return inboxGroup(of: task)
        case .study:
            return nil
        case .page(let tag):
            return tags(of: task).contains(tag) ? .page(tag) : nil
        }
    }

    /// A page on screen that no longer exists - its record and its last task gone, here or
    /// on the other Mac - gives way to Today, so the window never shows a page the sidebar
    /// does not list.
    func leaveVanishedPage() {
        guard case .page(let tag) = destination, pages[tag] == nil,
              !listRows().contains(where: { tags(of: $0).contains(tag) }) else { return }
        showList(.today)
    }

    /// Open tasks in the list on screen: the destination's, or a search's results while one
    /// holds text. What the footer counts.
    public var openCountOnScreen: Int {
        if isSearching { return groupedTasks().reduce(0) { $0 + $1.tasks.count } }
        switch destination {
        case .today:
            return openTodayCount
        case .inbox:
            return openInboxCount
        case .study:
            return 0
        case .page(let tag):
            return listRows().lazy.filter { !$0.isCompleted && self.tags(of: $0).contains(tag) }.count
        }
    }

    /// What the page for `tag` is called wherever it shows: the name it was given, or the
    /// tag as the tasks write it. See ``Page/displayName(title:tag:spelling:)``.
    public func pageName(_ tag: String) -> String {
        Page.displayName(title: pages[tag]?.title, tag: tag, spelling: tagSpellings()[tag])
    }

    /// Each tag as the tasks write it: as the newest task carrying it writes it, so writing
    /// `#SBP` once renames the page made from `#sbp`. Read once per change to the tasks'
    /// tags, since every page name on screen asks for it.
    func tagSpellings() -> [String: String] {
        // Read first, cached or not, so a view naming a page redraws when a title changes.
        let rows = tasks
        if let spellingCache { return spellingCache }
        var newest: [String: (spelling: String, createdAt: Date)] = [:]
        for task in rows {
            for (tag, spelling) in zip(tags(of: task), tagSpellings(of: task)) {
                if let kept = newest[tag], kept.createdAt >= task.createdAt { continue }
                newest[tag] = (spelling, task.createdAt)
            }
        }
        let spellings = newest.mapValues(\.spelling)
        spellingCache = spellings
        return spellings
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
        let spellings = tagSpellings()
        return open
            .map { SidebarPage(tag: $0.key, displayName: Page.displayName(title: pages[$0.key]?.title, tag: $0.key,
                                                                          spelling: spellings[$0.key]),
                               openCount: $0.value, hasRecord: pages[$0.key] != nil) }
            .sorted { lhs, rhs in
                let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
                return order == .orderedSame ? lhs.tag < rhs.tag : order == .orderedAscending
            }
    }

    // MARK: - Moving rows

    /// `Cmd-Up` / `Cmd-Down`: move a row one step within its group in the list on screen,
    /// re-dating it when it crosses into the day or month next to it in the Inbox. Only
    /// open rows move. A subtask moves past the subtask on screen above or below it
    /// instead.
    public func moveWithinSection(_ id: UUID, by delta: Int) {
        guard delta != 0, let task = task(id: id) else { return }
        if isSubtask(task) { return moveStep(id, by: delta) }
        guard !task.isCompleted else { return }
        switch destination {
        case .inbox: moveInInbox(id, by: delta)
        case .today: moveInToday(id, by: delta)
        case .study: return
        case .page(let tag):
            let rows = pageRows(tag)
            guard let index = rows.firstIndex(where: { $0.id == id }), rows.indices.contains(index + delta) else { return }
            perform(reorder(task, among: rows.filter { $0.id != id }, at: index + delta))
        }
    }

    /// The open rows of the Inbox's No date or of a page, in the order it shows them, not
    /// filtered: the groups ordered by hand alone.
    func openRowsByHand(of group: ListGroup) -> [Task] {
        switch group {
        case .noDate: return openRows(of: .noDate)
        case .page(let tag): return pageRows(tag)
        default: return []
        }
    }

    // MARK: - Moving rows in Today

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
        case .deadline:
            return
        }
    }

    func isSamePlannedDay(_ lhs: Task, _ rhs: Task) -> Bool {
        guard let left = lhs.plannedFor, let right = rhs.plannedFor else { return lhs.plannedFor == rhs.plannedFor }
        return sectionCalendar.isDate(left, inSameDayAs: right)
    }

    /// A carried row rescheduled to today and placed among the rows planned for today, as
    /// one undo step, as a drop there does.
    private func moveIntoToday(_ task: Task, among planned: [Task], at position: Int) {
        perform(command(dropping: task, .reorder(peers: planned, position: min(max(0, position), planned.count), day: sectionDate)))
    }

    /// `task` given the key that puts it at `position` among `peers`, which do not include
    /// it, renumbering them first when there is no room between neighbours.
    func reorder(_ task: Task, among peers: [Task], at position: Int) -> MoveTask {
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
