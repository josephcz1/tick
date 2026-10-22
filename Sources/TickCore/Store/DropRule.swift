import Foundation

/// A place a dragged row is dropped at, or lands at: an index among a group's rows with the
/// dragged one taken out, which is what ``TaskStore/move(_:toIndex:in:)`` takes.
public struct DropPlan: Hashable, Sendable {
    public let group: ListGroup
    public let index: Int

    public init(group: ListGroup, index: Int) {
        self.group = group
        self.index = index
    }
}

/// Where a drop at each place puts one dragged row: the one rule
/// ``TaskStore/move(_:toIndex:in:)`` performs and the list shows while the row is carried,
/// so the gap a drag opens is always where the row lands.
///
/// Not every place is one a row can take. In Today a row planned for today stays among
/// those, below the deadlines and the carried rows; a carried row stays among the rows
/// carried from its own day, or joins today's, rescheduled. A month of Scheduled orders its
/// rows by day first, so a row lands among the rows due its day. A drop at a place the row
/// cannot take lands at the nearest one it can, or does nothing.
///
/// Built once from the store (``TaskStore/dropRule(for:into:)``), so a list can ask it about
/// every place a drag passes without walking the tasks again.
public struct DropRule: Sendable {
    /// The row being dropped.
    public let taskID: UUID

    /// For each group the row may be dropped in, how a place there resolves.
    let targets: [ListGroup: Target]

    /// How the places of one group resolve.
    struct Target: Sendable {
        /// The group a drop here lands in: the group itself, unless the date it gives files
        /// the row under another, where it lands last.
        let landsIn: ListGroup
        /// The places top to bottom: a place belongs to the first zone whose ``Zone/end``
        /// is past it.
        let zones: [Zone]
    }

    /// A run of places that resolve alike.
    struct Zone: Sendable {
        /// Places before this one belong to the zone; `nil` for every place left.
        let end: Int?
        let rule: Rule
    }

    /// What a drop in a zone does.
    enum Rule: Sendable {
        /// Nothing: there is nothing there to order the row against.
        case refused
        /// The row is placed among `peers`, the group's rows from place `first` on, at the
        /// place dropped at, held to them; it takes `day` first, all-day, when there is one.
        case among(first: Int, peers: [Task], day: Date?)
        /// The row takes `day`, all-day, and lands at `place`, where its day sorts, its
        /// order by hand unchanged.
        case byDay(place: Int, day: Date)
    }

    /// What a drop does, once resolved: what ``TaskStore/move(_:toIndex:in:)`` performs.
    enum Outcome {
        /// Placed at `position` among `peers`, after taking `day`, all-day, when there is one.
        case reorder(peers: [Task], position: Int, day: Date?)
        /// Takes `day`, all-day, and nothing else.
        case takeDay(Date)
    }

    /// Where a drop at `index` among `group`'s rows lands, or `nil` when it does nothing:
    /// a group that takes no drop, a row that cannot move, or a place it cannot take with
    /// none near it that it can.
    public func landing(at index: Int, in group: ListGroup) -> DropPlan? {
        resolve(index, in: group)?.plan
    }

    /// Where a drop at `index` among `group`'s rows lands, and what it does there.
    func resolve(_ index: Int, in group: ListGroup) -> (plan: DropPlan, outcome: Outcome)? {
        guard let target = targets[group] else { return nil }
        // Every drop date files the row under its own group; should one ever not, the row
        // lands last there, rather than at a place meant for another group.
        let proposed = target.landsIn == group ? index : Int.max
        guard let zone = target.zones.first(where: { zone in zone.end.map { proposed < $0 } ?? true }) else { return nil }
        switch zone.rule {
        case .refused:
            return nil
        case .among(let first, let peers, let day):
            let place = min(max(proposed, first), first + peers.count)
            return (DropPlan(group: target.landsIn, index: place), .reorder(peers: peers, position: place - first, day: day))
        case .byDay(let place, let day):
            return (DropPlan(group: target.landsIn, index: place), .takeDay(day))
        }
    }
}

extension TaskStore {
    // MARK: - Dropping a row

    /// Move a task to `index` among `group`'s open rows, counted after taking it out, by
    /// the rule a drag shows (``dropRule(for:into:)``): where it lands is where the list
    /// opened its gap.
    ///
    /// Within its own group a drop only reorders and never touches the date. Under another
    /// of Scheduled's groups it also takes that group's drop date (``dropDate(for:)``) as
    /// one undo step, and so does a carried row dropped among today's in Today. No drop
    /// takes a date away, so a row never leaves the list it was dragged in. Completed rows
    /// are ordered by when they were completed, so moving one does nothing.
    public func move(_ id: UUID, toIndex index: Int, in group: ListGroup) {
        guard let task = task(id: id), let resolved = dropRule(for: id, into: [group]).resolve(index, in: group) else { return }
        perform(command(dropping: task, resolved.outcome))
    }

    /// The rule a drop of `id` into each of `groups` follows: where it lands from each
    /// place, and what it does there. One walk of the tasks however many groups are asked
    /// about, so a list builds it once when a drag begins.
    ///
    /// - Today: due-soon and missed deadlines are ordered by deadline and never move. A row
    ///   planned for today lands among those, held below the deadlines and the carried
    ///   rows. A carried row dropped among the carried rows lands among the rows carried
    ///   from its own day, which are ordered by that day first, and does nothing when it is
    ///   alone on its day; dropped among today's, it is rescheduled to today, as `T` does.
    /// - The Inbox and a page: among their open rows, by hand.
    /// - Scheduled: within its own day, by hand; within its own month, among the rows due
    ///   its day, and nothing when it is alone on its day. Into another group it takes that
    ///   group's drop date and lands among the rows due that day, or where that day sorts
    ///   when none are.
    /// - Done, and any group the row cannot reach: nowhere.
    public func dropRule(for id: UUID, into groups: [ListGroup]) -> DropRule {
        guard let task = task(id: id), !task.isCompleted, isListRow(task) else { return DropRule(taskID: id, targets: [:]) }
        var today: [TodayGroup: [Task]]?
        var scheduled: [ListGroup: [Task]]?
        var targets: [ListGroup: DropRule.Target] = [:]
        for group in groups where targets[group] == nil {
            switch group {
            case .section(.today):
                let rows = today ?? todayGroups()
                today = rows
                targets[group] = todayTarget(for: task, among: rows)
            case .inbox, .page:
                targets[group] = byHandTarget(for: task, in: group)
            case .day, .month:
                let rows = scheduled ?? openScheduledRows()
                scheduled = rows
                targets[group] = scheduledTarget(for: task, in: group, rows: rows)
            case .section:
                continue
            }
        }
        return DropRule(taskID: id, targets: targets)
    }

    /// The command a drop performs: a reorder, a reschedule, or both as one undo step.
    func command(dropping task: Task, _ outcome: DropRule.Outcome) -> any Command {
        switch outcome {
        case .reorder(let peers, let position, nil):
            return reorder(task, among: peers, at: position)
        case .reorder(let peers, let position, let day?):
            let move = reorder(task, among: peers, at: position)
            return CompositeCommand(undoName: move.undoName, [reschedule(task, to: day), move])
        case .takeDay(let day):
            return reschedule(task, to: day)
        }
    }

    /// `task` given `day`, all-day: the date half of a drop that re-dates it.
    private func reschedule(_ task: Task, to day: Date) -> Reschedule {
        Reschedule(
            taskID: task.id,
            before: Reschedule.Schedule(of: task),
            after: .chosen(day, hasTime: false),
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now,
            undoName: "Move Task"
        )
    }

    // MARK: - The rule, list by list

    private func todayTarget(for task: Task, among groups: [TodayGroup: [Task]]) -> DropRule.Target? {
        let deadlines = groups[.deadline]?.count ?? 0
        let carried = (groups[.carried] ?? []).filter { $0.id != task.id }
        let planned = (groups[.planned] ?? []).filter { $0.id != task.id }
        let todays = DropRule.Rule.among(first: deadlines + carried.count, peers: planned, day: nil)
        switch todayGroup(of: task) {
        case .planned:
            return DropRule.Target(landsIn: .section(.today), zones: [.init(end: nil, rule: todays)])
        case .carried:
            let onItsDay = onDay(of: task.plannedFor)
            let sameDay = carried.indices.filter { onItsDay(carried[$0].plannedFor) }
            let own: DropRule.Rule
            if let first = sameDay.first, let last = sameDay.last {
                own = .among(first: deadlines + first, peers: Array(carried[first...last]), day: nil)
            } else {
                own = .refused
            }
            return DropRule.Target(landsIn: .section(.today), zones: [
                .init(end: deadlines + carried.count, rule: own),
                .init(end: nil, rule: .among(first: deadlines + carried.count, peers: planned, day: sectionDate)),
            ])
        case .deadline, .completed, nil:
            return nil
        }
    }

    /// The Inbox's or a page's: its own open rows reorder by hand.
    private func byHandTarget(for task: Task, in group: ListGroup) -> DropRule.Target? {
        let rows = openRowsByHand(of: group)
        guard rows.contains(where: { $0.id == task.id }) else { return nil }
        let peers = rows.filter { $0.id != task.id }
        return DropRule.Target(landsIn: group, zones: [.init(end: nil, rule: .among(first: 0, peers: peers, day: nil))])
    }

    private func scheduledTarget(for task: Task, in group: ListGroup, rows: [ListGroup: [Task]]) -> DropRule.Target? {
        if group == scheduledGroup(of: task) {
            let peers = (rows[group] ?? []).filter { $0.id != task.id }
            let rule = isMonth(group) ? sameDayRule(for: task, among: peers, day: nil) : .among(first: 0, peers: peers, day: nil)
            return DropRule.Target(landsIn: group, zones: [.init(end: nil, rule: rule)])
        }
        guard group.acceptsDrop, let date = dropDate(for: group) else { return nil }
        var moved = task
        moved.dueAt = date
        moved.dueHasTime = false
        moved.plannedFor = date
        let landsIn = scheduledGroup(of: moved) ?? group
        let peers = (rows[landsIn] ?? []).filter { $0.id != task.id }
        let rule = isMonth(landsIn) ? sameDayRule(for: moved, among: peers, day: date) : .among(first: 0, peers: peers, day: date)
        return DropRule.Target(landsIn: landsIn, zones: [.init(end: nil, rule: rule)])
    }

    /// A month's rule for `task`: among the rows due its day, since a month orders by day
    /// first. Alone on its day there is nothing to order it against: in its own month
    /// (`day` `nil`) a drop does nothing, and into another it lands where its day sorts.
    private func sameDayRule(for task: Task, among peers: [Task], day: Date?) -> DropRule.Rule {
        let onItsDay = onDay(of: task.scheduledDate)
        let sameDay = peers.indices.filter { onItsDay(peers[$0].scheduledDate) }
        guard let first = sameDay.first, let last = sameDay.last else {
            guard let day else { return .refused }
            return .byDay(place: peers.prefix { ($0.scheduledDate ?? .distantPast) < day }.count, day: day)
        }
        return .among(first: first, peers: Array(peers[first...last]), day: day)
    }

    /// Whether a date falls on the day `date` does, by the list's calendar, as
    /// `Calendar.isDate(_:inSameDayAs:)` says; no date only matches no date. The day is
    /// asked of the calendar once, so testing a month's rows against it is a comparison
    /// each, where asking the calendar for every row cost a drag's start more than a sort.
    private func onDay(of date: Date?) -> (Date?) -> Bool {
        guard let date, let day = sectionCalendar.dateInterval(of: .day, for: date) else { return { $0 == date } }
        return { other in other.map { day.start <= $0 && $0 < day.end } ?? false }
    }

    /// Every one of Scheduled's groups with its open rows, in the order it shows them, not
    /// filtered: one pass for every group a drop is asked about.
    private func openScheduledRows() -> [ListGroup: [Task]] {
        var rows: [ListGroup: [Task]] = [:]
        for (group, tasks) in scheduledGroups(query: .everything) {
            rows[group] = tasks.filter { !$0.isCompleted }
        }
        return rows
    }
}
