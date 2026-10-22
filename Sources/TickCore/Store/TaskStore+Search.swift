import Foundation

/// `Cmd-F`: search every task, whatever list is on screen.
///
/// While the search holds text, the list shows the matches grouped by where they live:
/// Today, the Inbox, Scheduled's groups, one group per page for what lives only in its
/// pages (an undated task, or one ticked off on an earlier day), then Done, what was ticked
/// off on an earlier day with no tag, whether Today's or the Inbox's. No row
/// is on screen twice: a task Today shows is left out of Scheduled, and a task with
/// several tags shows under its first. A step that matches brings in the task it
/// belongs to, which shows with all its steps under it, as everywhere.
extension TaskStore {
    /// `true` while a search narrows the list. See ``filterText``.
    public var isSearching: Bool { isNarrowed }

    /// The rows a search shows, by id: every task row that matches `query`, and the task
    /// each matching step belongs to.
    func searchMatches(_ query: FilterQuery) -> Set<UUID> {
        let rows = Set(listRows().map(\.id))
        var matched: Set<UUID> = []
        for task in tasks where matchesFilter(task, query: query) {
            if rows.contains(task.id) {
                matched.insert(task.id)
            } else if let parent = task.parentID, rows.contains(parent) {
                matched.insert(parent)
            }
        }
        return matched
    }

    /// The search's groups, top to bottom. Empty groups are left out.
    func searchGroups(_ query: FilterQuery) -> [(group: ListGroup, tasks: [Task])] {
        let matched = searchMatches(query)
        guard !matched.isEmpty else { return [] }
        var result: [(group: ListGroup, tasks: [Task])] = []

        let today = todayRows().filter { matched.contains($0.id) }
        if !today.isEmpty { result.append((.section(.today), today)) }

        let inbox = inboxGroups().rows.filter { matched.contains($0.id) }
        if !inbox.isEmpty { result.append((.inbox, inbox)) }

        let inToday = Set(today.map(\.id))
        for (group, rows) in scheduledGroups(query: .everything) {
            let found = rows.filter { matched.contains($0.id) && !inToday.contains($0.id) }
            if !found.isEmpty { result.append((group, found)) }
        }

        // An undated task with a tag lives only in its pages: under its first one here, so
        // no row is on screen twice.
        var pages: [String: [Task]] = [:]
        let start = sectionDate
        var done: [Task] = []
        for task in listRows() where matched.contains(task.id) {
            let tag = tags(of: task).first
            if let completed = task.completedAt, completed < start {
                // A page's history is its own; untagged history, Today's and the Inbox's,
                // is the search's one Done.
                if let tag { pages[tag, default: []].append(task) } else { done.append(task) }
            } else if task.scheduledDate == nil, todayGroup(of: task) == nil, let tag {
                pages[tag, default: []].append(task)
            }
        }
        let named = pages.keys.map { (tag: $0, name: Page.displayName(title: self.pages[$0]?.title, tag: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for page in named {
            result.append((.page(page.tag), (pages[page.tag] ?? []).sorted(by: Sectioning.isOrderedBefore)))
        }
        if !done.isEmpty { result.append((.section(.done), done.sorted(by: Sectioning.isOrderedBefore))) }
        return result
    }
}
