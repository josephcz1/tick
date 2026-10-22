import Foundation

/// The Inbox's groups, how rows move among them, and where a reschedule puts a row.
///
/// The Inbox holds every open task that is not a subtask, each in exactly one group, top
/// to bottom: Today, exactly the rows the Today view shows in its order; one group per day
/// from tomorrow through seven days out and one per month after that, by
/// ``Task/inboxDate``, the day to do it or else the deadline; then No date, every task
/// with neither, tagged or not, by hand.
extension TaskStore {
    /// The day boundaries the Inbox groups against, resolved once per pass.
    struct InboxWindow {
        /// The starts of tomorrow through eight days out: the first seven are the Inbox's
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

    /// The Inbox's groups for the open rows `includes` lets in, top to bottom, each in its
    /// order: Today, as the Today view orders it; the days of the week ahead, each by hand;
    /// the months after them, by day and then by hand; and No date, by hand, so captures
    /// land at its bottom in the order they were added. Empty groups are left out.
    ///
    /// One walk of the tasks: each is asked the lens's question first, so a task Today
    /// shows is under Today alone, then filed by its date.
    func inboxGroups(including includes: (Task) -> Bool = { _ in true }) -> [(group: ListGroup, tasks: [Task])] {
        let pass = inboxPass(including: includes)
        let todayRows = [TodayGroup.deadline, .carried, .planned].flatMap { pass.today[$0] ?? [] }
        return (todayRows.isEmpty ? [] : [(.section(.today), todayRows)]) + pass.after
    }

    /// The Inbox's rows in one walk: Today's by the Today view's groups, each in its order,
    /// and the groups after Today, top to bottom, empty ones left out. A drag's rule reads
    /// all of them from this one pass.
    func inboxPass(including includes: (Task) -> Bool = { _ in true })
        -> (today: [TodayGroup: [Task]], after: [(group: ListGroup, tasks: [Task])]) {
        let lens = Lens.Window(today: sectionDate, calendar: sectionCalendar)
        let window = InboxWindow(today: sectionDate, calendar: sectionCalendar)
        var today: [(task: Task, group: TodayGroup)] = []
        var days: [Date: [Task]] = [:]
        var later: [Task] = []
        var undated: [Task] = []
        for task in listRows() where !task.isCompleted && includes(task) {
            if let group = lens.group(of: task) {
                today.append((task, group))
            } else if let date = task.inboxDate {
                // Not Today's, so its date is after today: a day of the week, or later.
                if let day = window.day(of: date) { days[day, default: []].append(task) } else { later.append(task) }
            } else {
                undated.append(task)
            }
        }

        var result: [(group: ListGroup, tasks: [Task])] = []
        for day in window.dayStarts.dropLast() {
            if let rows = days[day] { result.append((.day(day), rows.sorted(by: Sectioning.isOrderedBefore))) }
        }
        for (month, rows) in months(of: later) {
            result.append((.month(month), Lens.byDay(rows, of: \.inboxDate, calendar: sectionCalendar)))
        }
        if !undated.isEmpty { result.append((.noDate, undated.sorted(by: Sectioning.isOrderedBefore))) }
        return (Lens.ordered(today, calendar: sectionCalendar), result)
    }

    /// The Inbox's No date: every open task with no day and no deadline, tagged or not, by
    /// hand, not filtered.
    func noDateRows() -> [Task] {
        listRows().filter { !$0.isCompleted && $0.isUndated }.sorted(by: Sectioning.isOrderedBefore)
    }

    /// `rows` grouped by the month they are due in, in order, asking `Calendar` once per
    /// month rather than once per row.
    private func months(of rows: [Task]) -> [(month: Date, rows: [Task])] {
        var result: [(month: Date, rows: [Task])] = []
        var monthEnd = Date.distantPast
        for task in rows.sorted(by: { ($0.inboxDate ?? .distantPast) < ($1.inboxDate ?? .distantPast) }) {
            let due = task.inboxDate ?? .distantPast
            if result.isEmpty || due >= monthEnd {
                let month = sectionCalendar.dateInterval(of: .month, for: due)?.start ?? due
                monthEnd = sectionCalendar.date(byAdding: .month, value: 1, to: month) ?? due
                result.append((month, []))
            }
            result[result.count - 1].rows.append(task)
        }
        return result
    }

    /// The Inbox's group `task` sits in, or `nil` for a subtask and a ticked-off task, which
    /// it does not show. The one answer ``inboxGroups(including:)`` files by.
    func inboxGroup(of task: Task) -> ListGroup? {
        guard isListRow(task), !task.isCompleted else { return nil }
        if todayGroup(of: task) != nil { return .section(.today) }
        guard let date = task.inboxDate else { return .noDate }
        let window = InboxWindow(today: sectionDate, calendar: sectionCalendar)
        if let day = window.day(of: date) { return .day(day) }
        return .month(sectionCalendar.dateInterval(of: .month, for: date)?.start ?? date)
    }

    /// The rows of one of the Inbox's groups, in the order it shows them, not filtered.
    func openRows(of group: ListGroup) -> [Task] {
        inboxGroups().first { $0.group == group }?.tasks ?? []
    }

    // MARK: - Drop dates

    /// The date a row takes when it is dropped under, or steps into, `group`: the day for
    /// a day; the first day a month's group holds for a month, which is the first of the
    /// month or, for a month the week's days reach into, the first day past them. `nil` for
    /// a group whose drop is not a date of its own: Today's gives today by the Today rule,
    /// No date's takes the dates away, and a page's only reorders.
    func dropDate(for group: ListGroup) -> Date? {
        switch group {
        case .day(let day): return day
        case .month(let month):
            let window = InboxWindow(today: sectionDate, calendar: sectionCalendar)
            return max(month, window.monthsStart)
        case .section, .noDate, .page: return nil
        }
    }

    /// The group a row steps into from `group` with `Cmd-Up` (`delta < 0`) or `Cmd-Down`:
    /// the next day or month, whether or not it holds rows yet. Up from tomorrow there is
    /// none, and down from a month is always the next month.
    func neighbour(of group: ListGroup, by delta: Int) -> ListGroup? {
        let window = InboxWindow(today: sectionDate, calendar: sectionCalendar)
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
        case .section, .noDate, .page:
            return nil
        }
    }

    // MARK: - Moving rows in the Inbox

    /// `Cmd-Up` / `Cmd-Down` in the Inbox: within Today as the Today view steps; within a
    /// day or a month and across its edges into the next, as ``moveAmongDays(_:by:)``
    /// steps; and within No date, by hand. Nothing steps between Today, the days and No
    /// date: a date key or a drag gives a row another group's date.
    func moveInInbox(_ id: UUID, by delta: Int) {
        guard let task = task(id: id) else { return }
        switch inboxGroup(of: task) {
        case .section(.today): moveInToday(id, by: delta)
        case .day, .month: moveAmongDays(id, by: delta)
        case .noDate:
            let rows = noDateRows()
            guard let index = rows.firstIndex(where: { $0.id == id }), rows.indices.contains(index + delta) else { return }
            perform(reorder(task, among: rows.filter { $0.id != id }, at: index + delta))
        case .section, .page, nil: return
        }
    }

    /// `Cmd-Up` / `Cmd-Down` on a row of the week's days or the months after them: one
    /// step within its group, and across a group edge into the next day or month
    /// (``neighbour(of:by:)``), taking its drop date: stepping up lands below that group's
    /// rows, stepping down above them. Nothing is above tomorrow.
    func moveAmongDays(_ id: UUID, by delta: Int) {
        guard let task = task(id: id), let origin = inboxGroup(of: task), isDayOrMonth(origin) else { return }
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

    func isDayOrMonth(_ group: ListGroup) -> Bool {
        switch group {
        case .day, .month: true
        case .section, .noDate, .page: false
        }
    }

    func sameDueDay(_ lhs: Task, _ rhs: Task) -> Bool {
        guard let left = lhs.inboxDate, let right = rhs.inboxDate else { return lhs.inboxDate == rhs.inboxDate }
        return sectionCalendar.isDate(left, inSameDayAs: right)
    }

    // MARK: - Where a reschedule puts a row

    /// The open rows planned for the day `task` is due, other than `task`: the peers its
    /// `sortKey` orders it among, rows with only a deadline that day included, since they
    /// share its group. Rows carried into that day from earlier are ordered among their own
    /// day's rows, not these. No date: the open rows with no day and no deadline.
    func dayPeers(of task: Task) -> [Task] {
        guard let due = task.inboxDate else {
            return listRows().filter { $0.id != task.id && !$0.isCompleted && $0.inboxDate == nil }
        }
        let start = sectionCalendar.startOfDay(for: due)
        let end = sectionCalendar.date(byAdding: .day, value: 1, to: start) ?? due
        return listRows().filter { peer in
            guard peer.id != task.id, !peer.isCompleted, let peerDue = peer.inboxDate, peerDue >= start, peerDue < end else {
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
