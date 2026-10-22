import Foundation

/// Scheduled's groups, how rows move among them, and where a reschedule puts a row.
///
/// Scheduled holds exactly the tasks with a day after today, or with no day and a
/// deadline after today (``Task/scheduledDate``): one group per day from tomorrow through
/// seven days out, then one per month. A task with no day and no deadline is never here:
/// it is the Inbox's, or only its pages' when it carries a tag. A task Today shows for a
/// deadline close by is here too, under its day, since Scheduled is everything ahead.
extension TaskStore {
    /// The day boundaries Scheduled groups against, resolved once per pass.
    struct ScheduledWindow {
        /// The starts of tomorrow through eight days out: the first seven are Scheduled's
        /// day groups, the last is where its months begin.
        let dayStarts: [Date]

        init(today: Date, calendar: Calendar) {
            dayStarts = (1...Sectioning.rollingWindowDays + 1).map { calendar.date(byAdding: .day, value: $0, to: today) ?? today }
        }

        var tomorrow: Date { dayStarts[0] }
        var monthsStart: Date { dayStarts[dayStarts.count - 1] }

        /// The day group a date before ``monthsStart`` falls in.
        func day(of date: Date) -> Date? {
            guard date >= tomorrow, date < monthsStart else { return nil }
            var start = tomorrow
            for next in dayStarts.dropFirst() {
                if date < next { return start }
                start = next
            }
            return nil
        }
    }

    /// Scheduled's groups, top to bottom, each in its order, narrowed by `query`. Empty
    /// groups are left out.
    func scheduledGroups(query: FilterQuery) -> [(group: ListGroup, tasks: [Task])] {
        let window = ScheduledWindow(today: sectionDate, calendar: sectionCalendar)
        let start = sectionDate
        var days: [Date: [Task]] = [:]
        var later: [Task] = []
        for task in listRows() where matchesFilter(task, query: query) {
            if let completed = task.completedAt, completed < start { continue }
            guard let due = task.scheduledDate else { continue }
            if let day = window.day(of: due) {
                days[day, default: []].append(task)
            } else if due >= window.monthsStart {
                later.append(task)
            }
        }

        var result: [(group: ListGroup, tasks: [Task])] = []
        for day in window.dayStarts.dropLast() {
            if let rows = days[day] { result.append((.day(day), rows.sorted(by: Sectioning.isOrderedBefore))) }
        }
        for (month, rows) in months(of: later) {
            result.append((.month(month), Self.byDayThenHand(rows, calendar: sectionCalendar)))
        }
        return result
    }

    /// `rows` grouped by the month they are due in, in order, asking `Calendar` once per
    /// month rather than once per row.
    private func months(of rows: [Task]) -> [(month: Date, rows: [Task])] {
        var result: [(month: Date, rows: [Task])] = []
        var monthEnd = Date.distantPast
        for task in rows.sorted(by: { ($0.scheduledDate ?? .distantPast) < ($1.scheduledDate ?? .distantPast) }) {
            let due = task.scheduledDate ?? .distantPast
            if result.isEmpty || due >= monthEnd {
                let month = sectionCalendar.dateInterval(of: .month, for: due)?.start ?? due
                monthEnd = sectionCalendar.date(byAdding: .month, value: 1, to: month) ?? due
                result.append((month, []))
            }
            result[result.count - 1].rows.append(task)
        }
        return result
    }

    /// A month's rows: open ones by the day they are due, then by hand; then the ones
    /// ticked off today, in the order they were.
    static func byDayThenHand(_ rows: [Task], calendar: Calendar) -> [Task] {
        let open = rows.filter { !$0.isCompleted }
        let completed = rows.filter(\.isCompleted).sorted(by: Sectioning.isOrderedBefore)
        return Lens.byDay(open, of: \.scheduledDate, calendar: calendar) + completed
    }

    /// The Scheduled group `task` sits in, or `nil` when Scheduled does not show it.
    func scheduledGroup(of task: Task) -> ListGroup? {
        guard isListRow(task) else { return nil }
        if let completed = task.completedAt, completed < sectionDate { return nil }
        guard let due = task.scheduledDate else { return nil }
        let window = ScheduledWindow(today: sectionDate, calendar: sectionCalendar)
        if let day = window.day(of: due) { return .day(day) }
        guard due >= window.monthsStart else { return nil }
        return .month(sectionCalendar.dateInterval(of: .month, for: due)?.start ?? due)
    }

    /// The open rows of one of Scheduled's groups, in the order it shows them, not
    /// filtered.
    func openRows(of group: ListGroup) -> [Task] {
        scheduledGroups(query: .everything).first { $0.group == group }?.tasks.filter { !$0.isCompleted } ?? []
    }

    // MARK: - Drop dates

    /// The date a row takes when it is dropped under, or steps into, `group`: the day for
    /// a day; the first day a month's group holds for a month, which is the first of the
    /// month or, for a month the week's days reach into, the first day past them. `nil` for
    /// a group that sets no date: no drop ever takes a row's date away, so nothing a drag
    /// does sends a row out of the list it was dragged in.
    func dropDate(for group: ListGroup) -> Date? {
        switch group {
        case .day(let day): return day
        case .month(let month):
            let window = ScheduledWindow(today: sectionDate, calendar: sectionCalendar)
            return max(month, window.monthsStart)
        case .section, .inbox, .page: return nil
        }
    }

    /// The group a row steps into from `group` with `Cmd-Up` (`delta < 0`) or `Cmd-Down`:
    /// the next day or month, whether or not it holds rows yet. Up from tomorrow there is
    /// none, and down from a month is always the next month.
    func neighbour(of group: ListGroup, by delta: Int) -> ListGroup? {
        let window = ScheduledWindow(today: sectionDate, calendar: sectionCalendar)
        let calendar = sectionCalendar
        func month(of date: Date) -> Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }
        switch group {
        case .day(let day):
            // By position in the week's own day starts, so the next day is exactly the
            // group the window makes, whatever a daylight saving change does to midnight.
            guard let index = window.dayStarts.firstIndex(of: day) else { return nil }
            let next = index + (delta < 0 ? -1 : 1)
            guard next >= 0 else { return nil }
            return next >= window.dayStarts.count - 1 ? .month(month(of: window.monthsStart)) : .day(window.dayStarts[next])
        case .month(let start):
            let next = calendar.date(byAdding: .month, value: delta < 0 ? -1 : 1, to: start) ?? start
            if delta > 0 { return .month(next) }
            let nextEnd = calendar.date(byAdding: .month, value: 1, to: next) ?? next
            // A month that ends inside the week has no days of its own left: the week's
            // last day is above.
            return nextEnd <= window.monthsStart ? .day(window.dayStarts[window.dayStarts.count - 2]) : .month(next)
        case .section, .inbox, .page:
            return nil
        }
    }

    // MARK: - Moving rows in Scheduled

    /// `Cmd-Up` / `Cmd-Down` in Scheduled: one step within the row's group, and across a
    /// group edge into the next day or month (``neighbour(of:by:among:)``), taking its drop
    /// date: stepping up lands below that group's rows, stepping down above them.
    func moveInScheduled(_ id: UUID, by delta: Int) {
        guard let task = task(id: id), !task.isCompleted, let origin = scheduledGroup(of: task) else { return }
        let rows = openRows(of: origin)
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let target = index + delta
        if rows.indices.contains(target) {
            // A month steps only among the rows due the same day.
            guard !isMonth(origin) || sameDueDay(rows[target], task) else { return }
            perform(reorder(task, among: rows.filter { $0.id != id }, at: target))
            return
        }
        // Into the next group, as a drop at its end or its top would land there.
        guard let neighbour = neighbour(of: origin, by: delta) else { return }
        move(id, toIndex: delta < 0 ? Int.max : 0, in: neighbour)
    }

    func isMonth(_ group: ListGroup) -> Bool {
        if case .month = group { return true }
        return false
    }

    func sameDueDay(_ lhs: Task, _ rhs: Task) -> Bool {
        guard let left = lhs.scheduledDate, let right = rhs.scheduledDate else { return lhs.scheduledDate == rhs.scheduledDate }
        return sectionCalendar.isDate(left, inSameDayAs: right)
    }

    // MARK: - Where a reschedule puts a row

    /// The open rows planned for the day `task` is due, other than `task`: the peers its
    /// `sortKey` orders it among, rows with only a deadline that day included, since they
    /// share its group. Rows carried into that day from earlier are ordered among their own
    /// day's rows, not these. No date: the open rows with no day and no deadline.
    func dayPeers(of task: Task) -> [Task] {
        guard let due = task.scheduledDate else {
            return listRows().filter { $0.id != task.id && !$0.isCompleted && $0.scheduledDate == nil }
        }
        let start = sectionCalendar.startOfDay(for: due)
        let end = sectionCalendar.date(byAdding: .day, value: 1, to: start) ?? due
        return listRows().filter { peer in
            guard peer.id != task.id, !peer.isCompleted, let peerDue = peer.scheduledDate, peerDue >= start, peerDue < end else {
                return false
            }
            return peer.plannedFor.map { $0 >= start } ?? true
        }.sorted(by: Lens.byHand)
    }

    /// The key a reschedule gives `task`: one gap below the last open row planned for the
    /// day it lands on, computed here and sent with the dates, so the other Mac stores the
    /// same key. `nil` when the task stays on a day it is already planned for, loses its
    /// day, or lands on a day with nothing else planned: its key then means nothing new.
    func keyChange(for task: Task, to schedule: Reschedule.Schedule) -> Reschedule.KeyChange? {
        guard let due = schedule.dueAt else { return nil }
        let start = sectionCalendar.startOfDay(for: due)
        if let current = task.dueAt, let planned = task.plannedFor,
           sectionCalendar.isDate(current, inSameDayAs: due), planned >= start {
            return nil
        }
        var landed = task
        landed.dueAt = due
        landed.plannedFor = schedule.plannedFor
        guard let last = dayPeers(of: landed).last?.sortKey else { return nil }
        let key = last + SortKey.gap
        return key == task.sortKey ? nil : Reschedule.KeyChange(before: task.sortKey, after: key)
    }
}
