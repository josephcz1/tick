import Foundation

/// Upcoming's groups, how rows move among them, and where a reschedule puts a row.
///
/// Upcoming has one group per day from tomorrow through seven days out, one per month
/// after that, then Someday. A dated row sits under its day or month, a row with only a
/// deadline under the deadline's (``Task/upcomingDate``); an undated row with no tag sits
/// in Someday, and an undated row that carries a tag lives only in its pages. Whatever
/// Today shows, Upcoming leaves out.
extension TaskStore {
    /// The day boundaries Upcoming groups against, resolved once per pass.
    struct UpcomingWindow {
        /// The starts of tomorrow through eight days out: the first seven are Upcoming's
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

    /// Upcoming's groups, top to bottom, each in its order, narrowed by `query`. Empty
    /// groups are left out.
    func upcomingGroups(query: FilterQuery) -> [(group: ListGroup, tasks: [Task])] {
        let lens = Lens.Window(today: sectionDate, calendar: sectionCalendar)
        let window = UpcomingWindow(today: sectionDate, calendar: sectionCalendar)
        let start = sectionDate
        var days: [Date: [Task]] = [:]
        var later: [Task] = []
        var someday: [Task] = []
        for task in listRows() where matchesFilter(task, query: query) {
            if let completed = task.completedAt, completed < start { continue }
            if lens.group(of: task) != nil { continue }
            guard let due = task.upcomingDate else {
                if tags(of: task).isEmpty { someday.append(task) }
                continue
            }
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
        if !someday.isEmpty { result.append((.section(.someday), someday.sorted(by: Sectioning.isOrderedBefore))) }
        return result
    }

    /// `rows` grouped by the month they are due in, in order, asking `Calendar` once per
    /// month rather than once per row.
    private func months(of rows: [Task]) -> [(month: Date, rows: [Task])] {
        var result: [(month: Date, rows: [Task])] = []
        var monthEnd = Date.distantPast
        for task in rows.sorted(by: { ($0.upcomingDate ?? .distantPast) < ($1.upcomingDate ?? .distantPast) }) {
            let due = task.upcomingDate ?? .distantPast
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
        return Lens.byDay(open, of: \.upcomingDate, calendar: calendar) + completed
    }

    /// The Upcoming group `task` sits in, or `nil` when Upcoming does not show it.
    func upcomingGroup(of task: Task) -> ListGroup? {
        guard isListRow(task), todayGroup(of: task) == nil else { return nil }
        if let completed = task.completedAt, completed < sectionDate { return nil }
        guard let due = task.upcomingDate else { return tags(of: task).isEmpty ? .section(.someday) : nil }
        let window = UpcomingWindow(today: sectionDate, calendar: sectionCalendar)
        if let day = window.day(of: due) { return .day(day) }
        guard due >= window.monthsStart else { return nil }
        return .month(sectionCalendar.dateInterval(of: .month, for: due)?.start ?? due)
    }

    /// The open rows of one of Upcoming's groups, in the order it shows them, not
    /// filtered.
    func openRows(of group: ListGroup) -> [Task] {
        upcomingGroups(query: .everything).first { $0.group == group }?.tasks.filter { !$0.isCompleted } ?? []
    }

    // MARK: - Drop dates

    /// The date a row takes when it is dropped under, or steps into, `group`: the day for
    /// a day; the first day a month's group holds for a month, which is the first of the
    /// month or, for a month the week's days reach into, the first day past them; no date
    /// for Someday; today for Today. `nil` for a group that sets no date.
    func dropDate(for group: ListGroup) -> Date?? {
        switch group {
        case .day(let day): return .some(day)
        case .month(let month):
            let window = UpcomingWindow(today: sectionDate, calendar: sectionCalendar)
            return .some(max(month, window.monthsStart))
        case .section(.someday): return .some(nil)
        case .section(.today): return .some(sectionDate)
        case .section, .page: return nil
        }
    }

    /// The group a row steps into from `group` with `Cmd-Up` (`delta < 0`) or `Cmd-Down`:
    /// the next day or month, whether or not it holds rows yet. Up from tomorrow, or down
    /// from Someday, there is none; up from Someday is the last dated group on screen.
    func neighbour(of group: ListGroup, by delta: Int, among displayed: [ListGroup]) -> ListGroup? {
        let window = UpcomingWindow(today: sectionDate, calendar: sectionCalendar)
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
        case .section(.someday):
            guard delta < 0 else { return nil }
            return displayed.last { $0 != .section(.someday) } ?? .day(window.tomorrow)
        case .section, .page:
            return nil
        }
    }

    // MARK: - Moving rows in Upcoming

    /// Drop an open row of Upcoming at `index` among `group`'s open rows, counted after
    /// taking it out.
    ///
    /// Within its own group a drop only reorders; a month's rows reorder among the rows due
    /// the same day, since a month orders its rows by day first. Dropped under another
    /// group, the row takes that group's drop date, all-day, as one undo step with the move.
    func moveInUpcoming(_ id: UUID, toIndex index: Int, in group: ListGroup) {
        guard let task = task(id: id), !task.isCompleted else { return }
        if group == upcomingGroup(of: task) {
            let peers = openRows(of: group).filter { $0.id != id }
            guard let move = reorder(task, among: peers, at: index, sameDayOnly: isMonth(group)) else { return }
            perform(move)
            return
        }
        guard group.acceptsDrop, let date = dropDate(for: group) else { return }
        // A row with only a deadline has no day for Someday to take away: it would land
        // back under its deadline's day, so the drop changes nothing.
        if date == nil, task.dueAt == nil { return }
        moveAcross(task, to: date, index: index, intended: group)
    }

    /// `Cmd-Up` / `Cmd-Down` in Upcoming: one step within the row's group, and across a
    /// group edge into the next day or month (``neighbour(of:by:among:)``), taking its drop
    /// date: stepping up lands below that group's rows, stepping down above them.
    func moveInUpcoming(_ id: UUID, by delta: Int) {
        guard let task = task(id: id), !task.isCompleted, let origin = upcomingGroup(of: task) else { return }
        let groups = upcomingGroups(query: .everything).map(\.group)
        let rows = openRows(of: origin)
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let target = index + delta
        if rows.indices.contains(target) {
            // A month steps only among the rows due the same day.
            guard !isMonth(origin) || sameDueDay(rows[target], task) else { return }
            if let move = reorder(task, among: rows.filter { $0.id != id }, at: target, sameDayOnly: false) { perform(move) }
            return
        }
        guard let neighbour = neighbour(of: origin, by: delta, among: groups), let date = dropDate(for: neighbour) else { return }
        moveAcross(task, to: date, index: delta < 0 ? Int.max : 0, intended: neighbour)
    }

    /// `task` given `date`, all-day, and placed at `index` among the open rows of the group
    /// it lands in, as one undo step. Every drop date lands in its own group; should one
    /// ever land elsewhere, the row goes below that group's rows rather than at an index
    /// meant for another.
    private func moveAcross(_ task: Task, to date: Date?, index: Int, intended: ListGroup) {
        var moved = task
        moved.dueAt = date
        moved.dueHasTime = false
        moved.plannedFor = date
        let landing = upcomingGroup(of: moved) ?? intended
        let peers = openRows(of: landing).filter { $0.id != task.id }
        let reschedule = Reschedule(
            taskID: task.id,
            before: Reschedule.Schedule(of: task),
            after: .chosen(date, hasTime: false),
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now,
            undoName: "Move Task"
        )
        let placeAt = landing == intended ? index : Int.max
        guard let move = reorder(moved, among: peers, at: placeAt, sameDayOnly: isMonth(landing)) else {
            perform(reschedule)
            return
        }
        perform(CompositeCommand(undoName: move.undoName, [reschedule, move]))
    }

    private func isMonth(_ group: ListGroup) -> Bool {
        if case .month = group { return true }
        return false
    }

    private func sameDueDay(_ lhs: Task, _ rhs: Task) -> Bool {
        guard let left = lhs.upcomingDate, let right = rhs.upcomingDate else { return lhs.upcomingDate == rhs.upcomingDate }
        return sectionCalendar.isDate(left, inSameDayAs: right)
    }

    /// `task` given the key that puts it at `index` among `peers`. With `sameDayOnly`, the
    /// index is clamped to the run of peers due the task's own day, since a month orders by
    /// day first; `nil` when there is no such run to reorder within and nothing to place.
    private func reorder(_ task: Task, among peers: [Task], at index: Int, sameDayOnly: Bool) -> MoveTask? {
        var candidates = peers
        var position = min(max(0, index), peers.count)
        if sameDayOnly {
            let sameDay = peers.indices.filter { sameDueDay(peers[$0], task) }
            // Alone on its day, there is nothing to order it against.
            guard let first = sameDay.first, let last = sameDay.last else { return nil }
            candidates = Array(peers[first...last])
            position = min(max(position, first), last + 1) - first
        }
        let placed = placement(atIndex: position, among: candidates)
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

    // MARK: - Where a reschedule puts a row

    /// The open rows planned for the day `task` is due, other than `task`: the peers its
    /// `sortKey` orders it among, rows with only a deadline that day included, since they
    /// share its group. Rows carried into that day from earlier are ordered among their own
    /// day's rows, not these. No date: the open undated rows.
    func dayPeers(of task: Task) -> [Task] {
        guard let due = task.upcomingDate else {
            return listRows().filter { $0.id != task.id && !$0.isCompleted && $0.upcomingDate == nil }
        }
        let start = sectionCalendar.startOfDay(for: due)
        let end = sectionCalendar.date(byAdding: .day, value: 1, to: start) ?? due
        return listRows().filter { peer in
            guard peer.id != task.id, !peer.isCompleted, let peerDue = peer.upcomingDate, peerDue >= start, peerDue < end else {
                return false
            }
            return peer.plannedFor.map { $0 >= start } ?? true
        }.sorted(by: Lens.byHand)
    }

    /// The key a reschedule gives `task`: one gap below the last open row planned for the
    /// day it lands on, computed here and sent with the dates, so the other Mac stores the
    /// same key. `nil` when the task stays on a day it is already planned for, goes to
    /// Someday, or lands on a day with nothing else planned: its key then means nothing new.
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
