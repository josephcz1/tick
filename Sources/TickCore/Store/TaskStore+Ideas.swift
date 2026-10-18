import Foundation

/// Timeframes and ideas pages.
///
/// A timeframe is a label with an end, typed as a phrase (``TimeframeParser``); it moves
/// nothing. An ideas page shows its undated tasks as ideas, bullets without a checkbox,
/// until Make it a Task gives one a day.
extension TaskStore {
    /// Set `tag`'s timeframe from a phrase such as `next summer` or `by december`. `false`
    /// when the phrase names no timeframe; nothing changes then.
    @discardableResult
    public func setPageTimeframe(_ tag: String, phrase: String) -> Bool {
        guard let timeframe = TimeframeParser(calendar: calendar).parse(phrase, now: now) else { return false }
        setPageTimeframe(tag, label: timeframe.label, end: timeframe.end)
        return true
    }

    /// `true` when `task` shows as an idea on screen: an idea in the ideas page on screen.
    /// The same task is a task in any other list.
    public func isIdea(_ task: Task) -> Bool {
        guard case .page(let tag) = destination, !isSearching else { return false }
        return isIdea(task, inPage: tag)
    }

    /// `true` when `task` is an idea in `tag`'s page: an open task in it with no date and no
    /// deadline, when it is an ideas page. One ticked off before the page became an ideas
    /// page stays done, and can be reopened.
    public func isIdea(_ task: Task, inPage tag: String) -> Bool {
        pages[tag]?.isIdeas == true && Self.hasIdeaShape(task) && isListRow(task) && tags(of: task).contains(tag)
    }

    /// Open, with no date and no deadline: what an idea is, in an ideas page.
    static func hasIdeaShape(_ task: Task) -> Bool {
        !task.isCompleted && task.dueAt == nil && task.deadlineAt == nil
    }

    /// Make it a Task: the idea is planned for today, and shows as a task from then on. One
    /// undo step.
    public func makeItATask(_ id: UUID) {
        guard let task = task(id: id), task.dueAt == nil else { return }
        reschedule(id, to: calendar.startOfDay(for: now), hasTime: false, undoName: "Make it a Task")
    }
}
