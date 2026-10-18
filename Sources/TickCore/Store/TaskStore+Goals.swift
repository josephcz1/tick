import Foundation

extension Page {
    /// The page's goal, or `nil` when it has none, or only part of one.
    public var goal: Goal? {
        guard let goalTarget, let goalStart, let goalEnd else { return nil }
        return Goal(target: goalTarget, start: goalStart, end: goalEnd)
    }
}

/// Goals: a count of a page's tasks to tick off within a period.
///
/// Progress is counted from the tasks in memory, which hold every task ever ticked off
/// in a page (they are never hidden, see ``DayBoundary/isHidden(_:now:calendar:)``), so it
/// is right after every write - a command, a batch from the other Mac, the roll, a load -
/// with no count of its own to keep up to date.
extension TaskStore {
    /// Every page goal's progress, by tag, in one walk of the tasks.
    public func goalProgress() -> [String: GoalProgress] {
        let goals = pages.compactMapValues(\.goal)
        guard !goals.isEmpty else { return [:] }
        var done: [String: Int] = [:]
        for task in listRows() {
            guard let completed = task.completedAt else { continue }
            for tag in tags(of: task) {
                guard let goal = goals[tag], completed >= goal.start, completed < goal.end else { continue }
                done[tag, default: 0] += 1
            }
        }
        return goals.reduce(into: [:]) { result, entry in
            result[entry.key] = GoalProgress(goal: entry.value, done: done[entry.key] ?? 0, now: now)
        }
    }

    /// One page's goal progress, or `nil` when it has no goal.
    public func goalProgress(of tag: String) -> GoalProgress? {
        guard pages[tag]?.goal != nil else { return nil }
        return goalProgress()[tag]
    }

    /// The goal furthest behind pace, by whole tasks, or `nil` when none is behind; a goal
    /// whose period is over is behind no longer. Ties go to the page whose name sorts
    /// first, so the choice is the same on every render.
    public func goalFurthestBehind() -> (tag: String, progress: GoalProgress)? {
        goalProgress()
            .filter { $0.value.behind >= 1 }
            .min { lhs, rhs in
                if lhs.value.behind != rhs.value.behind { return lhs.value.behind > rhs.value.behind }
                let left = Page.displayName(title: pages[lhs.key]?.title, tag: lhs.key)
                let right = Page.displayName(title: pages[rhs.key]?.title, tag: rhs.key)
                return left.localizedStandardCompare(right) == .orderedAscending
            }
            .map { ($0.key, $0.value) }
    }

    /// Set `tag`'s goal from a phrase such as `12 this year` or `10 by nov 15`. `false`
    /// when the phrase names no goal; nothing changes then.
    @discardableResult
    public func setPageGoal(_ tag: String, phrase: String) -> Bool {
        guard let goal = GoalParser(calendar: calendar).parse(phrase, now: now) else { return false }
        setPageGoal(tag, target: goal.target, start: goal.start, end: goal.end)
        return true
    }
}
