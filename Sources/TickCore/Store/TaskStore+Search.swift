import Foundation

/// `Cmd-F`: search every task, whatever list is on screen.
///
/// While the search holds text, the list shows the open matches grouped as the Inbox
/// groups them: Today, the days of the week ahead, the months after them, then No date,
/// so no row is on screen twice. An open step that matches brings in the task it belongs
/// to, which shows with its open steps under it, as everywhere. A ticked-off task or step
/// is never a match.
extension TaskStore {
    /// `true` while a search narrows the list. See ``filterText``.
    public var isSearching: Bool { isNarrowed }

    /// The rows a search shows, by id: every open task row that matches `query`, and the
    /// task each matching open step belongs to.
    func searchMatches(_ query: FilterQuery) -> Set<UUID> {
        let rows = Set(listRows().map(\.id))
        var matched: Set<UUID> = []
        for task in tasks where !task.isCompleted && matchesFilter(task, query: query) {
            if rows.contains(task.id) {
                matched.insert(task.id)
            } else if let parent = task.parentID, rows.contains(parent) {
                matched.insert(parent)
            }
        }
        return matched
    }

    /// The search's groups, top to bottom: the Inbox's, holding only the matches. Empty
    /// groups are left out.
    func searchGroups(_ query: FilterQuery) -> [(group: ListGroup, tasks: [Task])] {
        let matched = searchMatches(query)
        guard !matched.isEmpty else { return [] }
        return inboxGroups { matched.contains($0.id) }
    }
}
