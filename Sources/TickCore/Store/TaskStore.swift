import Foundation
import Observation

/// The three-state focus machine.
///
/// Single-letter shortcuts fire ONLY in ``browsing``. Every single-letter command
/// asserts the state before running, which is why this is one explicit enum and not
/// scattered `@FocusState` booleans. Typing each single letter during an inline edit
/// must change nothing.
public enum FocusMode: Hashable, Sendable {
    /// The capture field has the keyboard.
    case capturing

    /// The list has the keyboard and no row is being edited.
    case browsing

    /// A row's title is being edited inline.
    case editing(taskID: UUID)

    /// `true` only in ``browsing``.
    public var allowsSingleLetterShortcuts: Bool { self == .browsing }

    /// The row being edited, if any.
    public var editingTaskID: UUID? {
        if case .editing(let id) = self { return id }
        return nil
    }
}

/// The one place tasks live at runtime.
///
/// `@MainActor` and `@Observable`, holding the whole table in memory. A mutation
/// changes ``tasks`` synchronously so the view re-renders in the same frame; the
/// matching ``TaskChange`` values go to ``writeQueue`` to be written behind the user.
///
/// Call the intent methods (``add(_:)``, ``toggleComplete(_:)``, ...) from the UI. Each
/// builds the matching ``Command``, applies it, registers it with ``undoManager`` and
/// enqueues its changes. Commands call the storage primitives
/// (``upsert(_:)``, ``remove(id:)``, ``mutate(id:_:)``) directly.
@MainActor
@Observable
public final class TaskStore {
    // MARK: - State

    /// Every task, in no particular order. Sorting and grouping happen in ``tasks(in:)``.
    public private(set) var tasks: [Task]

    /// Every page record, by tag. A tag with no record is still a page; see ``Page``.
    public private(set) var pages: [String: Page] = [:]

    /// Which colour each `#tag` wears. Kept up to date by the storage primitives, so
    /// every path that brings a tag in - capture, an edit, an undo, a load - colours it.
    public private(set) var tagColors: TagColors

    /// Every task's tags by id, with the title they were read from.
    ///
    /// The tag bar and the tag layout ask every row for its tags on every pass, and
    /// reading 5,000 titles character by character each time costs more than a frame.
    /// The storage primitives are the only writers of ``tasks`` and keep this up to date
    /// as they do ``tagColors``, so a title is read once per change instead.
    @ObservationIgnored
    private var tagIndex: [UUID: (title: String, tags: [String])] = [:]

    public private(set) var sectionContext: Sectioning.DayContext
    public var sectionDate: Date { sectionContext.date }
    public var sectionCalendar: Calendar { sectionContext.calendar }
    private var lastBoundaryContext: Sectioning.DayContext
    public private(set) var boundaryRevision = 0
    @ObservationIgnored
    private var hydrationChanges: [SyncSubject: TaskChange]?

    /// The injected clock. Assign a new value to move time in a test; nothing here
    /// ever reads the wall clock directly.
    public var clock: any TickClock

    /// Free-text filter from `Cmd-F`, applied across all sections by ``tasks(in:)``.
    /// Empty means no filtering.
    public var filterText: String

    /// The tag the tag bar is showing, or `nil` for every task.
    ///
    /// It narrows the list exactly as ``filterText`` does and combines with it, so a
    /// `Cmd-F` search inside one tag's tasks works. Not remembered between launches: like
    /// a search, it is about this sitting.
    public var shownTag: String?

    /// Whether the list is grouped by day or by tag. Remembered in ``session``.
    public var grouping: ListGrouping {
        didSet { session?.listGrouping = grouping }
    }

    /// Which of the three focus states the window is in.
    public var focus: FocusMode

    /// The selected row, or `nil`. Scroll position anchors on this row across a day roll.
    public var selectedTaskID: UUID?

    /// How many interactions are open right now.
    ///
    /// A counter and not a flag, because interactions overlap: starting a drag on one row
    /// closes an inline edit on another, and a flag would let that close release the
    /// drag's own guard mid-gesture.
    private var interactionDepth: Int

    /// `true` while a drag or an inline edit is in progress.
    ///
    /// A day roll arriving during an interaction is deferred rather than applied, so
    /// rows are never yanked out from under the cursor. Drive it through
    /// ``beginInteraction()`` and ``endInteraction()`` so the deferred roll actually runs.
    public var isInteracting: Bool { interactionDepth > 0 }

    /// `true` when a day roll arrived during an interaction and is still waiting.
    public private(set) var hasPendingRoll: Bool

    /// Set by the last roll when the app had been away more than a day.
    /// Shown in the footer until the first interaction, then cleared.
    public private(set) var awaySummary: AwaySummary?

    /// The last instant the app was known to be running, used to decide whether a roll
    /// is due and how many days were missed.
    ///
    /// Written through to ``session`` on every assignment, so it survives a quit: without
    /// that, every launch looks like the first one and `Away N days · M carried` - the
    /// footer that exists for a long absence - could never appear after a relaunch.
    public var lastSeenAt: Date? {
        didSet { session?.lastSeenAt = lastSeenAt }
    }

    // MARK: - Collaborators

    /// The durable store, or `nil` for a pure in-memory store (tests, previews).
    @ObservationIgnored
    public let database: TaskDatabase?

    /// The debounced writer, or `nil` when there is no database.
    @ObservationIgnored
    public let writeQueue: WriteQueue?

    /// Where ``lastSeenAt`` and ``tagColors`` are remembered between launches, or `nil` for a store that
    /// forgets (tests, previews).
    @ObservationIgnored
    public let session: (any SessionState)?

    /// This Mac's side of sync, or `nil` while sync is off, which is how the app ships
    /// until sync is switched on. When set, every row change is also turned into ops for
    /// the other Mac, saved in the same transaction as the row.
    @ObservationIgnored
    public var syncReplica: SyncReplica?

    /// Changes from the other Mac that arrived while the store could not apply them -
    /// still loading, mid-drag, mid-inline-edit, a popover open, a day roll waiting - in
    /// one batch, applied as soon as nothing holds them.
    @ObservationIgnored
    var heldIncoming: SyncIncoming?

    /// Set by the app while the user has a popover or the notes box open, so a change from
    /// the other Mac never rewrites a row under them. Releasing it applies what waited.
    @ObservationIgnored
    public var holdsRemoteChanges = false {
        didSet {
            if !holdsRemoteChanges { applyHeldIncoming() }
        }
    }

    /// Called when this Mac queued something for the other Mac - an edit's ops, or a tag
    /// colour it chose - so the app can publish it soon. Never called for changes that
    /// came from the other Mac.
    @ObservationIgnored
    public var didQueueSyncWork: (() -> Void)?

    /// Called just before changes from the other Mac remove rows, so the app can move the
    /// selection off a row that is going, as deleting it here would. When `nil`, a
    /// selection on a removed row is simply cleared.
    @ObservationIgnored
    public var willRemoveRemotely: ((Set<UUID>) -> Void)?

    /// The undo manager retained by the app environment; the store holds it weakly.
    /// `nil` in tests that do not exercise undo.
    @ObservationIgnored
    public weak var undoManager: UndoManager?

    /// The tail of the chain of hand-offs to ``writeQueue``.
    ///
    /// Every ``enqueue(_:)`` awaits the previous hand-off before making its own, so
    /// changes reach the actor in the order the user made them. Without it two rapid
    /// edits to one row could arrive out of order and persist the older value.
    @ObservationIgnored
    private var writeChain: _Concurrency.Task<Void, Never>?

    /// Bumped by every ``enqueue(_:)``, so ``flush()`` can tell whether more work
    /// arrived while it was waiting on the tail it had already seen.
    @ObservationIgnored
    private var writeChainGeneration = 0

    // MARK: - Derived

    /// `now` from the injected clock.
    public var now: Date { clock.now }

    /// The calendar from the injected clock. Every date rule runs through it.
    public var calendar: Calendar { clock.calendar }

    /// A parser bound to this store's calendar.
    public var parser: DueDateParser { DueDateParser(calendar: calendar) }

    // MARK: - Lifecycle

    /// - Parameters:
    ///   - clock: The clock every date rule reads. Tests pass a ``FixedClock``.
    ///   - database: `nil` for an in-memory-only store.
    ///   - writeQueue: `nil` for an in-memory-only store.
    ///   - session: Where ``lastSeenAt`` and ``tagColors`` survive a quit. `nil` for a store that forgets.
    ///   - tasks: Seed rows, for tests and previews. Production starts empty and calls ``load()``.
    public init(
        clock: any TickClock,
        database: TaskDatabase? = nil,
        writeQueue: WriteQueue? = nil,
        session: (any SessionState)? = nil,
        tasks: [Task] = []
    ) {
        self.clock = clock
        self.database = database
        self.writeQueue = writeQueue
        self.session = session
        self.tasks = tasks
        self.tagColors = TagColors(slots: session?.tagColorSlots ?? [:])
        let context = Sectioning.DayContext(now: clock.now, calendar: clock.calendar)
        self.sectionContext = context
        self.lastBoundaryContext = context
        self.hydrationChanges = database == nil ? nil : [:]
        self.filterText = ""
        self.shownTag = nil
        self.grouping = session?.listGrouping ?? .day
        self.focus = .capturing
        self.selectedTaskID = nil
        self.interactionDepth = 0
        self.hasPendingRoll = false
        self.awaySummary = nil
        // `lastSeenAt` is deliberately not assigned: it defaults to `nil`, and once every
        // other property is set an assignment here runs its `didSet`, which would wipe the
        // session's remembered instant before `load()` gets to read it.
        indexTags(of: tasks)
        colorTags(of: tasks)
    }

    /// Read the whole table into memory with one unordered `SELECT *`, then run any
    /// day roll that is due. No-op when ``database`` is `nil`.
    public func load() async throws {
        if let database {
            try await hydrate {
                try await _Concurrency.Task.detached(priority: .userInitiated) {
                    (try database.loadAll(), try database.loadPages())
                }.value
            }
        }
        // Seeded *before* the roll decision: `lastSeenAt` is how the roll knows how many
        // days were missed, and a launch that forgets it can never show `Away N days`.
        if let remembered = session?.lastSeenAt { lastSeenAt = remembered }
        rollDayForwardIfNeeded()
        applyHeldIncoming()
    }

    /// Record that the app is running right now, so the next launch can tell how long it
    /// was away. Called at termination.
    public func markSeen() {
        lastSeenAt = now
    }

    /// `true` until ``load()`` has read the table, while edits are buffered so the read
    /// cannot wipe them.
    var isHydrating: Bool { hydrationChanges != nil }

    func hydrate(using read: () async throws -> (tasks: [Task], pages: [Page])) async throws {
        if hydrationChanges == nil { hydrationChanges = [:] }
        let loaded = try await read()
        var merged = Dictionary(loaded.tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var mergedPages = Dictionary(loaded.pages.map { ($0.tag, $0) }, uniquingKeysWith: { _, last in last })
        for change in (hydrationChanges ?? [:]).values {
            switch change {
            case .upsert(let task, _): merged[task.id] = task
            case .delete(let id): merged[id] = nil
            case .upsertPage(let page, _): mergedPages[page.tag] = page
            case .deletePage(let tag): mergedPages[tag] = nil
            }
        }
        replaceAll(Array(merged.values))
        pages = mergedPages
        hydrationChanges = nil
    }

    /// Write everything pending to disk and wait. Called at termination and by tests
    /// that assert on disk state.
    public func flush() async throws {
        while true {
            let flushedGeneration = writeChainGeneration
            while let chain = writeChain {
                let generation = writeChainGeneration
                await chain.value
                guard writeChainGeneration == generation else { continue }
                writeChain = nil
            }
            try await writeQueue?.flush()
            if flushedGeneration == writeChainGeneration { return }
        }
    }

    // MARK: - Reads

    /// The task with this id, or `nil`.
    public func task(id: UUID) -> Task? {
        tasks.first { $0.id == id }
    }

    /// The rows of one section, in display order and filtered by ``filterText``.
    ///
    /// Within a section, open rows sort by `sortKey`: a new task gets a key placing it
    /// chronologically among its peers, and after that any manual drag is authoritative
    /// forever. Completed rows follow, in the order they were completed.
    public func tasks(in section: Section) -> [Task] {
        let query = filterQuery
        return rows(in: section).filter { matchesFilter($0, query: query) }
    }

    /// Every visible section with its rows, in display order, in one pass.
    ///
    /// This is the read the list renders from. Calling ``tasks(in:)`` once per section
    /// walks the whole array six times and re-resolves the day boundaries for every task
    /// on every pass; at 5,000 tasks that is ~300 ms, an order of magnitude over the
    /// spec's 16 ms "Return to new row on screen" budget. One pass with the boundaries
    /// hoisted is ~0.2 ms and returns exactly the same rows in exactly the same order.
    ///
    /// Empty sections are omitted, except ``Section/today`` which is always shown.
    public func sectionedTasks() -> [(section: Section, tasks: [Task])] {
        let grouped = groupedFilteredTasks()
        return Section.displayOrder.compactMap { section in
            let rows = grouped[section] ?? []
            guard section.isAlwaysVisible || !rows.isEmpty else { return nil }
            return (section, rows)
        }
    }

    /// Every visible group with its rows, top to bottom: what the list renders.
    ///
    /// Grouped by day it is ``sectionedTasks()``, one group per section. Grouped by tag it
    /// is one group per tag in alphabetical order, then the untagged rows, then Done. A
    /// task sits under one group only, its first tag's, so a row is never on screen twice;
    /// while the tag bar shows a tag, every row is under that one. Inside a tag group the
    /// rows keep the order the day grouping shows them in, read top to bottom, and a row
    /// ticked off today sinks below the open ones. No tag group is shown when empty.
    public func groupedTasks() -> [(group: ListGroup, tasks: [Task])] {
        switch grouping {
        case .day:
            return sectionedTasks().map { (group: .section($0.section), tasks: $0.tasks) }
        case .tag:
            return tagGroupedTasks()
        }
    }

    /// The group a task sits under right now, in the current grouping.
    public func group(of task: Task) -> ListGroup {
        let section = section(of: task)
        guard grouping == .tag, section != .done else { return .section(section) }
        return tagGroup(of: task)
    }

    /// `true` while the list shows only part of itself: a `Cmd-F` filter, or a tag shown
    /// from the tag bar.
    public var isNarrowed: Bool {
        shownTag != nil || !filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Every tag on a task outside Done, alphabetically, with how many open tasks carry
    /// it: what the tag bar offers.
    ///
    /// Deliberately ignores ``filterText`` and ``shownTag``, so the bar always offers
    /// every group rather than only the one on screen. The shown tag is offered even when
    /// no task carries it any more, so the bar never loses its selection.
    public func tagCounts() -> [TagCount] {
        let window = Sectioning.DayWindow(now: sectionDate, calendar: sectionCalendar)
        var open: [String: Int] = [:]
        for task in tasks where window.section(for: task) != .done {
            for tag in tags(of: task) {
                open[tag, default: 0] += task.isCompleted ? 0 : 1
            }
        }
        if let shownTag, open[shownTag] == nil { open[shownTag] = 0 }
        return open.keys
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { TagCount(tag: $0, openCount: open[$0] ?? 0) }
    }

    /// Open tasks outside Done, whatever their tag: the tag bar's `All` count.
    public var openCount: Int {
        let window = Sectioning.DayWindow(now: sectionDate, calendar: sectionCalendar)
        var count = 0
        for task in tasks where !task.isCompleted && window.section(for: task) != .done {
            count += 1
        }
        return count
    }

    /// Sections to render, top to bottom.
    ///
    /// Empty sections are omitted, except ``Section/today`` which is always present.
    public func visibleSections() -> [Section] {
        sectionedTasks().map(\.section)
    }

    /// Row count in a section after filtering.
    public func count(in section: Section) -> Int {
        tasks(in: section).count
    }

    /// Open tasks in ``Section/today``: due today plus everything carried forward.
    /// This is the number the Dock badge shows.
    ///
    /// Deliberately ignores ``filterText``: the badge is about the day, not the search.
    /// Rows completed today stay in Today, dimmed, but do not count.
    ///
    /// Reads only ``tasks`` and ``sectionContext``, so observing this property tracks
    /// exactly the two things that can change the answer and nothing a keystroke touches.
    /// It classifies against the section date rather than ``now``, so it agrees with
    /// what the Today header shows even while a day roll is deferred.
    public var openTodayCount: Int {
        let window = Sectioning.DayWindow(now: sectionDate, calendar: sectionCalendar)
        var count = 0
        for task in tasks where !task.isCompleted && window.section(for: task) == .today {
            count += 1
        }
        return count
    }

    /// The section a given task is currently in.
    public func section(of task: Task) -> Section {
        Sectioning.section(for: task, now: sectionDate, calendar: sectionCalendar)
    }

    /// Derived carry count for the row's carry badge. See ``Task/carriedDays(calendar:)``.
    public func carriedDays(for task: Task) -> Int {
        task.carriedDays(calendar: calendar)
    }

    /// `true` when this row should render its time in red: a timed, open task whose
    /// hour has already passed today.
    public func isPastDue(_ task: Task) -> Bool {
        Sectioning.isPastDue(task, now: now, calendar: calendar)
    }

    /// The flat, header-aware ordering used by `Up`/`Down`, skipping headers.
    public func orderedTaskIDs() -> [UUID] {
        groupedTasks().flatMap { $0.tasks.map(\.id) }
    }

    /// One section's rows, in display order and *not* filtered.
    ///
    /// Placement arithmetic works on this, never on ``tasks(in:)``: a drop index means a
    /// position in the real section, not in whatever the filter happens to show.
    func rows(in section: Section) -> [Task] {
        let window = Sectioning.DayWindow(now: sectionDate, calendar: sectionCalendar)
        return tasks
            .filter { window.section(for: $0) == section }
            .sorted { Sectioning.isOrderedBefore($0, $1) }
    }

    /// One section's open rows, in `sortKey` order and *not* filtered.
    ///
    /// The only rows a `sortKey` orders, so every placement is computed against these:
    /// completed rows sit below them by completion time, and bisecting against one would
    /// produce a key that means nothing.
    func openRows(in section: Section) -> [Task] {
        rows(in: section).filter { !$0.isCompleted }
    }

    /// ``groupedTasks()`` for ``ListGrouping/tag``.
    ///
    /// Built from the day layout's rows rather than sorted afresh: walking the sections
    /// top to bottom and appending each row to its tag's group leaves every group in the
    /// day order already. Only the ticked-off rows, which sink below the open ones in the
    /// order they were completed, need sorting, and there are few of those. Sorting all
    /// 5,000 rows again cost several times the day layout's whole read.
    private func tagGroupedTasks() -> [(group: ListGroup, tasks: [Task])] {
        let bySection = groupedFilteredTasks()
        var open: [ListGroup: [Task]] = [:]
        var completed: [ListGroup: [Task]] = [:]
        for section in Section.displayOrder where section != .done {
            for task in bySection[section] ?? [] {
                let group = tagGroup(of: task)
                if task.isCompleted {
                    completed[group, default: []].append(task)
                } else {
                    open[group, default: []].append(task)
                }
            }
        }

        let tags = Set(open.keys).union(completed.keys).compactMap(\.tag)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var result: [(group: ListGroup, tasks: [Task])] = []
        for group in tags.map(ListGroup.tag) + [.untagged] {
            let rows = (open[group] ?? []) + (completed[group] ?? []).sorted(by: Sectioning.isOrderedBefore)
            if !rows.isEmpty { result.append((group: group, tasks: rows)) }
        }
        if let done = bySection[.done], !done.isEmpty {
            result.append((group: .section(.done), tasks: done))
        }
        return result
    }

    /// The tag group an open task belongs under: the shown tag when it carries it, so a
    /// row with `#email #lab` sits under `#lab` while `#lab` is shown, and otherwise its
    /// first tag.
    private func tagGroup(of task: Task) -> ListGroup {
        let tags = tags(of: task)
        if let shownTag, tags.contains(shownTag) { return .tag(shownTag) }
        return tags.first.map(ListGroup.tag) ?? .untagged
    }

    /// ``Task/tags``, from ``tagIndex``.
    func tags(of task: Task) -> [String] {
        tagIndex[task.id]?.tags ?? task.tags
    }

    /// Every task that passes the filter, grouped by section and sorted within it.
    ///
    /// One walk of the array, one `DayWindow`, one trim of the filter text.
    private func groupedFilteredTasks() -> [Section: [Task]] {
        let window = Sectioning.DayWindow(now: sectionDate, calendar: sectionCalendar)
        let query = filterQuery
        var grouped: [Section: [Task]] = [:]
        for task in tasks where matchesFilter(task, query: query) {
            grouped[window.section(for: task), default: []].append(task)
        }
        return grouped.mapValues { $0.sorted { Sectioning.isOrderedBefore($0, $1) } }
    }

    /// What ``filterText`` asks for, resolved once per read rather than once per task:
    /// trimming and recognising a tag inside the predicate would allocate for every row
    /// in the list on every pass.
    private enum FilterQuery {
        /// No filter: everything shows.
        case everything
        /// The filter is exactly one tag, such as `#pset`: tasks with that tag, and only
        /// that tag, so `#pset` does not also show `#psets`.
        case tag(String)
        /// Anything else: the text anywhere in the title or notes.
        case text(String)
    }

    private var filterQuery: FilterQuery {
        let needle = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return .everything }
        if let tag = Tags.query(needle) { return .tag(tag) }
        return .text(needle)
    }

    /// `true` when the task carries ``shownTag`` (or none is shown) and ``filterText`` is
    /// empty, is a single tag the task carries, or otherwise is in its title or notes.
    ///
    /// The single definition of what `Cmd-F` and the tag bar show. Views must not reimplement it:
    /// a second copy is a second answer the moment either one changes.
    public func matchesFilter(_ task: Task) -> Bool {
        matchesFilter(task, query: filterQuery)
    }

    private func matchesFilter(_ task: Task, query: FilterQuery) -> Bool {
        if let shownTag, !tags(of: task).contains(shownTag) { return false }
        switch query {
        case .everything:
            return true
        case .tag(let tag):
            return tags(of: task).contains(tag)
        case .text(let needle):
            if task.title.localizedCaseInsensitiveContains(needle) { return true }
            if let notes = task.notes, notes.localizedCaseInsensitiveContains(needle) { return true }
            return false
        }
    }

    // MARK: - Intents
    //
    // Each builds a Command, applies it, registers undo and enqueues the writes.

    /// Add a task from a parse without applying a capture destination default.
    ///
    /// The new task's `plannedFor` is set to its `dueAt`, so it starts at zero carried days.
    /// Its `sortKey` places it chronologically among its section's peers.
    /// - Returns: the task as it was inserted.
    @discardableResult
    public func add(_ parse: DueDateParse) -> Task {
        add(title: parse.title, dueAt: parse.dueAt, hasTime: parse.hasTime)
    }

    /// Add a task from explicit values. Capture callers resolve their destination
    /// in `AppController.captureDestination(for:)` before calling this overload.
    @discardableResult
    public func add(title: String, dueAt: Date? = nil, hasTime: Bool = false, notes: String? = nil) -> Task {
        var task = Task(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes,
            dueAt: dueAt,
            dueHasTime: hasTime,
            // The user just chose this date, so the carry counter starts at zero.
            plannedFor: dueAt,
            createdAt: now,
            updatedAt: now
        )

        let peers = openRows(in: Sectioning.section(for: task, now: sectionDate, calendar: sectionCalendar))
        let placed = placement(atIndex: SortKey.chronologicalIndex(of: task, among: peers), among: peers)
        task.sortKey = placed.sortKey

        let add = AddTask(task: task)
        if let rebalance = placed.command {
            perform(CompositeCommand(undoName: add.undoName, [rebalance, add]))
        } else {
            perform(add)
        }
        return task
    }

    /// Toggle completion. Completing sets `completedAt` to `now`; clearing sets it to `nil`.
    ///
    /// The row does not disappear: it dims, strikes through and slides below the open rows
    /// of its section, where it stays until the next day boundary moves it to Done.
    /// Reopening it puts it back where it was, because its `sortKey` never changed.
    public func toggleComplete(_ id: UUID) {
        guard let task = task(id: id) else { return }
        perform(
            ToggleComplete(
                taskID: id,
                previousCompletedAt: task.completedAt,
                newCompletedAt: task.isCompleted ? nil : now,
                previousDueAt: task.dueAt,
                previousDueHasTime: task.dueHasTime,
                syncedDueAtStamp: syncStamp(of: id, .dueAt),
                previousUpdatedAt: task.updatedAt,
                newUpdatedAt: now
            )
        )
    }

    /// The one funnel every reschedule path goes through: the `T`/`M`/`W`/`N` keys, the
    /// nudge arrows, the date popover, a cross-section drag, and an inline edit whose
    /// re-parse moved the date.
    ///
    /// Always sets `plannedFor` to `date`, which is what resets the carry counter to zero.
    /// Passing `nil` clears the date (Someday) and is what ``clearDate(_:)`` calls.
    ///
    /// - Parameter undoName: Lets each entry point name itself in the Edit menu while
    ///   sharing one command, one counter reset and one test.
    public func reschedule(_ id: UUID, to date: Date?, hasTime: Bool, undoName: String = "Reschedule") {
        guard let task = task(id: id) else { return }
        perform(
            Reschedule(
                taskID: id,
                before: Reschedule.Schedule(of: task),
                after: .chosen(date, hasTime: hasTime),
                previousUpdatedAt: task.updatedAt,
                newUpdatedAt: now,
                undoName: undoName
            )
        )
    }

    /// Clear the date, sending the task to Someday. The `X` key.
    public func clearDate(_ id: UUID) {
        reschedule(id, to: nil, hasTime: false, undoName: "Clear Date")
    }

    /// Move a task's due date by whole days, keeping its time of day.
    /// `Cmd-Right` / `Cmd-Left` pass ±1, `Cmd-Shift-Right` / `Cmd-Shift-Left` pass ±7.
    ///
    /// No-op on a task with no date.
    public func nudge(_ id: UUID, byDays days: Int) {
        guard let task = task(id: id), let dueAt = task.dueAt else { return }
        guard let moved = calendar.date(byAdding: .day, value: days, to: dueAt) else { return }
        reschedule(id, to: moved, hasTime: task.dueHasTime, undoName: "Change Date")
    }

    /// Move a task to `index` within `section`.
    ///
    /// Dropping within the task's current section is a pure reorder and never touches
    /// the date. Dropping into a different section also applies that section's date
    /// (``Sectioning/dropDate(for:now:calendar:)``) as one composite undo entry.
    ///
    /// `index` is the destination position among that section's open rows, after
    /// removal; an index past them clamps to the last open slot. Completed rows are
    /// ordered by when they were completed, so there is nothing to reorder and moving
    /// one is a no-op.
    public func move(_ id: UUID, toIndex index: Int, in section: Section) {
        // Grouped by tag, rows run by due date: there is no hand-made order on screen to
        // change, and a section index would mean nothing there.
        guard grouping == .day else { return }
        guard let task = task(id: id), !task.isCompleted else { return }
        let origin = self.section(of: task)
        guard section == origin || section.acceptsDrop else { return }

        let destination = openRows(in: section).filter { $0.id != id }
        let placed = placement(atIndex: index, among: destination)
        let move = MoveTask(
            taskID: id,
            previousSortKey: task.sortKey,
            newSortKey: placed.sortKey,
            rebalance: placed.keys,
            previousKeys: placed.previousKeys,
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now
        )

        guard section != origin else {
            perform(move)
            return
        }

        // Dropping under a different header applies that section's date. The date always
        // lands all-day, because `dropDate` returns a start of day.
        let reschedule = Reschedule(
            taskID: id,
            before: Reschedule.Schedule(of: task),
            after: .chosen(Sectioning.dropDate(for: section, now: now, calendar: calendar), hasTime: false),
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now,
            undoName: move.undoName
        )
        perform(CompositeCommand(undoName: move.undoName, [reschedule, move]))
    }

    /// `Cmd-Up` / `Cmd-Down`: move a row within its section, re-dating it when it crosses
    /// a section edge.
    ///
    /// The index arithmetic runs on ``rows(in:)`` and never on ``tasks(in:)``, for the
    /// same reason a drop index does: a `Cmd-F` filter changes what is on screen, not
    /// where the row actually sits. Computing the move from the filtered list would place
    /// it against the wrong neighbours, and - worse - would read the last *visible* row as
    /// the last row of the section and re-date it into the next one. An edge the filter
    /// invented is not an edge.
    ///
    /// Only open rows move, and only among each other: the completed rows below them are
    /// ordered by completion time, so stepping past the last open row crosses the edge.
    public func moveWithinSection(_ id: UUID, by delta: Int) {
        guard delta != 0, let task = task(id: id), !task.isCompleted else { return }
        let section = self.section(of: task)
        let peers = openRows(in: section)
        guard let index = peers.firstIndex(where: { $0.id == id }) else { return }

        let target = index + delta
        if peers.indices.contains(target) {
            // A pure reorder: it never touches the date.
            move(id, toIndex: target, in: section)
            return
        }

        // Crossing a real section edge re-dates the row to the neighbouring section's date.
        guard let position = Section.displayOrder.firstIndex(of: section) else { return }
        let neighbourPosition = position + (delta < 0 ? -1 : 1)
        guard Section.displayOrder.indices.contains(neighbourPosition) else { return }
        let neighbour = Section.displayOrder[neighbourPosition]
        guard neighbour.acceptsDrop else { return }

        // Up lands below the last open row of the section above; down lands at the top of
        // the one below.
        let destination = delta < 0 ? openRows(in: neighbour).count : 0
        move(id, toIndex: destination, in: neighbour)
    }

    /// Delete recoverably. `Cmd-Delete`. One Cmd-Z restores the row exactly.
    public func delete(_ id: UUID) {
        guard let task = task(id: id) else { return }
        if selectedTaskID == id { selectedTaskID = nil }
        perform(DeleteTask(task: task))
    }

    /// Delete every row the Done section shows, as one undo step.
    ///
    /// Only what is on screen goes: a `Cmd-F` filter narrows it, and rows the day boundary
    /// already hid from memory are left alone.
    public func clearDone() {
        let done = tasks(in: .done)
        guard !done.isEmpty else { return }
        if let selectedTaskID, done.contains(where: { $0.id == selectedTaskID }) {
            self.selectedTaskID = nil
        }
        perform(CompositeCommand(undoName: "Clear Done", done.map { DeleteTask(task: $0) }))
    }

    /// Commit an inline title edit.
    ///
    /// - Parameter reparse: When `true` (the default, matching `Return` on an inline edit)
    ///   the parser re-runs on the new text and any date it finds is applied through
    ///   ``reschedule(_:to:hasTime:undoName:)`` inside one composite undo entry.
    public func editTitle(_ id: UUID, to newTitle: String, reparse: Bool = true) {
        guard let task = task(id: id) else { return }
        let verbatim = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !verbatim.isEmpty else { return }

        let parse = reparse ? parser.parse(newTitle, now: now) : DueDateParse.verbatim(newTitle)
        let title = parse.title.isEmpty ? verbatim : parse.title
        let edit = EditTitle(
            taskID: id,
            previousTitle: task.title,
            newTitle: title,
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now
        )

        guard let resolved = parse.resolved else {
            guard title != task.title else { return }
            perform(edit)
            return
        }

        let reschedule = Reschedule(
            taskID: id,
            before: Reschedule.Schedule(of: task),
            after: .chosen(resolved.date, hasTime: resolved.hasTime),
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now,
            undoName: edit.undoName
        )
        perform(CompositeCommand(undoName: edit.undoName, [edit, reschedule]))
    }

    /// Set or clear a task's notes.
    public func editNotes(_ id: UUID, to notes: String?) {
        guard let task = task(id: id) else { return }
        let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = (trimmed?.isEmpty ?? true) ? nil : trimmed
        guard cleaned != task.notes else { return }
        perform(
            EditTitle(
                taskID: id,
                previousTitle: task.title,
                newTitle: task.title,
                previousNotes: task.notes,
                newNotes: cleaned,
                touchesNotes: true,
                previousUpdatedAt: task.updatedAt,
                newUpdatedAt: now
            )
        )
    }

    // MARK: - Day boundary

    /// Run the day roll if one is due.
    ///
    /// Called from the app target's `AppEnvironment.observeDayBoundary()` observers
    /// and from ``load()``. See `docs/PLAN.md` for the notification contract.
    /// Defers to ``hasPendingRoll`` when ``isInteracting`` is `true`.
    /// The whole boundary is a single ``RollDayForward`` command, so one Cmd-Z reverses
    /// an entire day.
    public func rollDayForwardIfNeeded() {
        // A `nil` `lastSeenAt` means this is the first look of the session, so the rows
        // just read from disk may have been sitting there for days: `needsRoll` says yes.
        // `awayDays` still returns 0 for that case, so no `Away N days` footer is invented.
        let context = Sectioning.DayContext(now: now, calendar: calendar)
        guard context != lastBoundaryContext
            || DayBoundary.needsRoll(lastSeen: lastSeenAt, now: now, calendar: context.calendar) else { return }
        guard !isInteracting else {
            // Never yank rows out from under a drag or an inline edit.
            hasPendingRoll = true
            TickLog.boundary.debug("roll deferred until the interaction ends")
            return
        }
        rollDayForward()
    }

    /// Force the roll, ignoring ``lastSeenAt``. Used by tests and by the menu item.
    public func rollDayForward() {
        let rollNow = now
        let context = Sectioning.DayContext(now: rollNow, calendar: calendar)
        let plan = DayBoundary.plan(tasks: tasks, now: rollNow, calendar: context.calendar)
        let away = DayBoundary.awayDays(since: lastSeenAt, now: rollNow, calendar: context.calendar)
        lastSeenAt = rollNow
        lastBoundaryContext = context
        hasPendingRoll = false

        guard !plan.isEmpty || sectionContext != context else {
            // Nothing moved, so no command and no undo entry. A long absence with nothing
            // to carry still says so.
            applyAwaySummary(away > 0 ? AwaySummary(days: away, carried: 0) : awaySummary)
            return
        }
        perform(
            RollDayForward(
                plan: plan,
                tasks: tasks,
                now: rollNow,
                awayDays: away,
                // Captured so undo restores the footer it found, rather than blanking it.
                previousAwaySummary: awaySummary,
                previousSectionContext: sectionContext,
                sectionContext: context,
                syncedDueAtStamps: syncedDueAtStamps(of: plan.carries.map(\.taskID))
            )
        )
    }

    /// The stamp sync holds for each task's `dueAt`, for the roll to compare at undo.
    private func syncedDueAtStamps(of ids: [UUID]) -> [UUID: SyncStamp] {
        var stamps: [UUID: SyncStamp] = [:]
        for id in ids {
            stamps[id] = syncStamp(of: id, .dueAt)
        }
        return stamps
    }

    /// Force the roll from the `Date ▸ Roll Day Forward` menu item.
    ///
    /// Like ``rollDayForward()`` it ignores ``lastSeenAt``, but unlike it the roll is
    /// still deferred while a drag or an inline edit is open: a menu item is not a reason
    /// to yank rows out from under the cursor.
    public func requestRollDayForward() {
        guard !isInteracting else {
            hasPendingRoll = true
            TickLog.boundary.debug("forced roll deferred until the interaction ends")
            return
        }
        rollDayForward()
    }

    /// Dismiss the `Away N days · M carried` footer. Called on the first interaction.
    public func clearAwaySummary() {
        awaySummary = nil
    }

    /// Mark the start of a drag or an inline edit, so a day roll arriving now is deferred.
    ///
    /// Balanced by ``endInteraction()``. Interactions nest: a drag begun while an inline
    /// edit is open opens a second one, and the edit's close must not release the drag's
    /// guard.
    public func beginInteraction() {
        interactionDepth += 1
    }

    /// Mark the end of a drag or an inline edit, running any roll that was deferred, then
    /// any changes from the other Mac that waited, once the last open interaction closes.
    public func endInteraction() {
        guard interactionDepth > 0 else { return }
        interactionDepth -= 1
        guard interactionDepth == 0 else { return }
        if hasPendingRoll {
            hasPendingRoll = false
            rollDayForward()
        }
        applyHeldIncoming()
    }

    // MARK: - Commands and undo

    /// Apply a command, register its inverse with ``undoManager``, and enqueue its writes.
    /// This is the single path every intent method funnels through.
    public func perform(_ command: any Command) {
        let changes = command.apply(to: self)
        registerUndo(for: command)
        enqueue(changes)
    }

    /// Register `command` with ``undoManager`` so Cmd-Z reverts it and Cmd-Shift-Z
    /// re-applies it, naming the action ``Command/undoName``.
    ///
    /// No-op when ``undoManager`` is `nil`.
    public func registerUndo(for command: any Command) {
        register(command, replaying: .backward)
    }

    /// Close the undo entry the current event has been filling, so the next command in
    /// the same event gets an entry of its own.
    ///
    /// A grouping-by-event manager - the app's - files everything one click registers
    /// under a single `Cmd-Z`. That is usually right, and wrong when one click means two
    /// things the user thinks of separately: a row menu item that first commits the
    /// inline edit it interrupts. Undoing the menu item must not silently take the typed
    /// title with it.
    ///
    /// The event's group is closed and a fresh one opened at the same level, so the run
    /// loop still finds exactly the one open group it expects to close when the event
    /// ends. An empty group is discarded by the manager, so calling this when nothing
    /// follows is harmless.
    ///
    /// No-op when no event group is open, and when the manager does not group by event,
    /// since then every command already closes its own group.
    public func endUndoEntry() {
        guard let undoManager, undoManager.groupsByEvent, undoManager.groupingLevel == 1 else { return }
        undoManager.endUndoGrouping()
        undoManager.beginUndoGrouping()
    }

    /// Which way the registered handler will replay the command.
    private enum Replay {
        /// Cmd-Z: run ``Command/revert(in:)``.
        case backward
        /// Cmd-Shift-Z: run ``Command/apply(to:)`` again.
        case forward
    }

    /// Put one replay step on whichever of the undo manager's stacks is currently open.
    ///
    /// When the manager does not group by event - which is how tests drive it - each
    /// step gets its own group, so one `undo()` reverses exactly one command.
    private func register(_ command: any Command, replaying direction: Replay) {
        // Every registration and every replay passes through here, so this is the one
        // place the stacks can change: bump the revision the menu observes.
        undoRevision &+= 1
        guard let undoManager else { return }
        let opensGroup = !undoManager.groupsByEvent && undoManager.groupingLevel == 0
        if opensGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                store.replay(command, direction)
            }
        }
        undoManager.setActionName(command.undoName)
        if opensGroup { undoManager.endUndoGrouping() }
    }

    /// Run one replay step and register the opposite one, which the undo manager files
    /// on the other stack because it is mid-undo or mid-redo.
    private func replay(_ command: any Command, _ direction: Replay) {
        switch direction {
        case .backward:
            let changes = command.revert(in: self)
            register(command, replaying: .forward)
            enqueue(changes)
        case .forward:
            let changes = command.reapply(to: self)
            register(command, replaying: .backward)
            enqueue(changes)
        }
    }

    /// Hand row changes to the write queue, with the ops they mean for sync when sync is
    /// on. No-op when there is no queue.
    ///
    /// Every path that changes a row reaches this - an intent through ``perform(_:)``,
    /// an undo or a redo through `replay` - which is why the sync exporter lives here and
    /// not in ``perform(_:)``.
    public func enqueue(_ changes: [TaskChange]) {
        if hydrationChanges != nil {
            for change in changes { hydrationChanges?[change.key] = change }
        }
        guard !changes.isEmpty else { return }
        let sync = syncReplica?.export(changes, now: now) ?? SyncWrite()
        // An edit that lost to a newer stamp already merged shows the winner instead,
        // saved after the edit it replaces.
        persist(changes + settle(sync.overruled) + settlePages(sync.overruledPages), sync: sync)
        if !sync.ops.isEmpty { didQueueSyncWork?() }
    }

    /// Hand row changes and their sync bookkeeping to the write queue, behind every earlier
    /// hand-off, without exporting anything: the caller has decided what sync sends.
    ///
    /// A store with no queue persists nothing, sync bookkeeping included; only tests build
    /// one, and they read the replica's state directly.
    func persist(_ changes: [TaskChange], sync: SyncWrite) {
        guard let writeQueue, !changes.isEmpty || !sync.isEmpty else { return }
        writeChainGeneration += 1
        let previous = writeChain
        writeChain = _Concurrency.Task {
            await previous?.value
            await writeQueue.enqueue(changes, sync: sync)
        }
    }

    /// Bumped whenever the undo stacks could have changed.
    ///
    /// `UndoManager` is not `@Observable`, so a menu item that asks ``canUndo`` inside a
    /// SwiftUI `Commands` body is built once and then keeps whatever enabled state it had
    /// at launch - disabled, for ever. Reading this inside ``canUndo`` and ``canRedo``
    /// gives that body something observable to depend on.
    public private(set) var undoRevision: Int = 0

    /// `true` when the undo manager has something to undo.
    public var canUndo: Bool {
        observeUndoStacks()
        return undoManager?.canUndo ?? false
    }

    /// `true` when the undo manager has something to redo.
    public var canRedo: Bool {
        observeUndoStacks()
        return undoManager?.canRedo ?? false
    }

    /// Take the observation dependency on ``undoRevision`` without doing anything else.
    private func observeUndoStacks() {
        _ = undoRevision
    }

    /// Undo the last command. `Cmd-Z`.
    public func undo() {
        undoManager?.undo()
    }

    /// Redo the last undone command. `Cmd-Shift-Z`.
    public func redo() {
        undoManager?.redo()
    }

    // MARK: - Storage primitives
    //
    // Commands mutate the array through these. UI code should use the intent methods
    // above instead: these do not register undo and do not enqueue writes.

    /// Replace the whole array, e.g. after ``load()``.
    public func replaceAll(_ newTasks: [Task]) {
        tasks = newTasks
        tagIndex = [:]
        indexTags(of: newTasks)
        colorTags(of: newTasks)
    }

    /// Apply many row changes as one change to ``tasks``: one assignment, so the list
    /// re-renders once, and only the changed rows' tags read and coloured.
    ///
    /// What a batch from the other Mac uses: upserting a thousand rows one by one would
    /// be a thousand changes to the array the list observes.
    ///
    /// - Parameter positions: Each row's index in ``tasks``, when the caller already built
    ///   it, so a batch builds it once.
    /// - Returns: `true` when some row's tags changed or a row went, so the tag colours may
    ///   need resolving again.
    @discardableResult
    func applyRows(upserting upserts: [Task], removing removals: Set<UUID>, positions: [UUID: Int]? = nil) -> Bool {
        guard !upserts.isEmpty || !removals.isEmpty else { return false }
        var next = tasks
        var position = positions ?? rowPositions()
        for task in upserts {
            if let index = position[task.id] {
                next[index] = task
            } else {
                position[task.id] = next.count
                next.append(task)
            }
        }
        if !removals.isEmpty {
            next.removeAll { removals.contains($0.id) }
            for id in removals { tagIndex[id] = nil }
        }
        tasks = next
        let tagsChanged = indexTags(of: upserts)
        // These rows come from the other Mac (or are its winning values): it colours
        // their tags.
        colorTags(of: upserts, choosing: false)
        return tagsChanged || !removals.isEmpty
    }

    /// Each row's index in ``tasks``, by id.
    func rowPositions() -> [UUID: Int] {
        var positions: [UUID: Int] = [:]
        positions.reserveCapacity(tasks.count)
        for (index, task) in tasks.enumerated() where positions[task.id] == nil {
            positions[task.id] = index
        }
        return positions
    }

    /// Insert a task, or replace the existing row with the same id.
    public func upsert(_ task: Task) {
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index] = task
        } else {
            tasks.append(task)
        }
        indexTags(of: [task])
        colorTags(of: [task])
    }

    /// Remove the row with this id, if present.
    /// - Returns: the removed task, or `nil` when there was none.
    @discardableResult
    public func remove(id: UUID) -> Task? {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        tagIndex[id] = nil
        return tasks.remove(at: index)
    }

    /// Mutate one row in place. `body` is not called when no row has this id.
    ///
    /// Does NOT touch `updatedAt`; the calling command owns that so revert restores the
    /// original stamp.
    /// - Returns: the task after mutation, or `nil` when there was none.
    @discardableResult
    public func mutate(id: UUID, _ body: (inout Task) -> Void) -> Task? {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        body(&tasks[index])
        indexTags(of: [tasks[index]])
        colorTags(of: [tasks[index]])
        return tasks[index]
    }

    /// Reads `changed`'s titles into ``tagIndex``, skipping any whose title it already
    /// read: most changes are a tick or a date, not a new title.
    /// - Returns: `true` when some task's tags changed.
    @discardableResult
    private func indexTags(of changed: [Task]) -> Bool {
        var tagsChanged = false
        for task in changed where tagIndex[task.id]?.title != task.title {
            let tags = task.tags
            if tagIndex[task.id]?.tags != tags { tagsChanged = true }
            tagIndex[task.id] = (task.title, tags)
        }
        return tagsChanged
    }

    /// Gives any tag on `changed` that has no colour yet its colour, oldest task first.
    ///
    /// The common case, every tag already coloured, reads only `changed`'s titles, so a
    /// 500-row day roll stays one title scan per row. Only a brand new tag pays for the
    /// scan of every task that finds which colours are in use.
    ///
    /// - Parameter choosing: `false` for rows from the other Mac. A tag first seen there is
    ///   the other Mac's to colour: it is lent a colour to show until that choice arrives,
    ///   and this Mac never records a choice that would outrank it.
    private func colorTags(of changed: [Task], choosing: Bool = true) {
        // From the tag index where it has them, so a title read once is not read again.
        let found = changed.flatMap { tags(of: $0) }
        guard !tagColors.hasSlots(for: found) else { return }
        let ordered = changed
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            .flatMap(\.tags)
        let live = Set(tasks.flatMap(\.tags))
        let before = tagColors.slots
        guard tagColors.assign(ordered, live: live) else { return }
        session?.tagColorSlots = tagColors.slots
        if let syncReplica, choosing {
            // With sync on, a new tag's colour is a choice the other Mac hears about.
            let chosen = tagColors.slots.filter { before[$0.key] == nil && syncReplica.tagColors[$0.key] == nil }
            persist([], sync: syncReplica.chooseTagColors(chosen, now: now))
            if !chosen.isEmpty { didQueueSyncWork?() }
            refreshTagColors()
        }
    }

    /// Show the colours sync resolves from both Macs' choices and the tags live now.
    func refreshTagColors() {
        guard let syncReplica else { return }
        // From the tag index, not the titles: reading 5,000 titles here would cost more
        // than the import that called it.
        var live: Set<String> = []
        for task in tasks {
            live.formUnion(tags(of: task))
        }
        var slots = TagColors.resolving(syncReplica.tagColors, live: live)
        // A tag seen only in rows from the other Mac, whose choice has not arrived yet,
        // keeps the colour it was lent.
        for (tag, slot) in tagColors.slots where syncReplica.tagColors[tag] == nil {
            slots[tag] = slot
        }
        let resolved = TagColors(slots: slots)
        guard resolved != tagColors else { return }
        tagColors = resolved
        session?.tagColorSlots = tagColors.slots
    }

    // MARK: - Command support

    /// ``remove(id:)`` reported as the delete to persist and send.
    ///
    /// A row already gone because sync holds a newer delete - the other Mac deleted it -
    /// changes nothing, so this Mac never stamps a delete over the other Mac's and a later
    /// redo cannot bring the task back. A row that is merely not in memory, such as hidden
    /// Done history, is still deleted on disk and sent.
    func changes(deleting id: UUID) -> [TaskChange] {
        if remove(id: id) == nil, syncReplica?.state[id]?.isDeleted == true { return [] }
        return [.delete(id: id)]
    }

    /// ``mutate(id:_:)`` reported as the row change to persist, with what sync should send
    /// for it.
    ///
    /// Commands return this straight out of `apply` and `revert`; a missing row yields
    /// no change rather than a crash, which is what makes replaying a stale command safe.
    func changes(mutating id: UUID, sync provenance: SyncProvenance, _ body: (inout Task) -> Void) -> [TaskChange] {
        guard let updated = mutate(id: id, body) else { return [] }
        return [.upsert(updated, provenance)]
    }

    // MARK: - Page primitives
    //
    // Page commands change ``pages`` through these, as task commands use the task ones.

    /// Insert or replace a page record in memory.
    public func upsertPage(_ page: Page) {
        pages[page.tag] = page
    }

    /// Remove a page record from memory, returning it.
    @discardableResult
    public func removePage(tag: String) -> Page? {
        pages.removeValue(forKey: tag)
    }

    func applySectionContext(_ context: Sectioning.DayContext) {
        sectionContext = context
        boundaryRevision &+= 1
    }

    /// Write the `Away N days` footer state a day roll produced.
    func applyAwaySummary(_ awaySummary: AwaySummary?) {
        self.awaySummary = awaySummary
    }

    // MARK: - Placement

    /// Where a row is about to land, and the renumbering that had to happen first.
    private struct Placement {
        /// The key to give the row.
        var sortKey: Double

        /// Fresh keys for the section's other rows. Empty in the common case.
        var keys: [UUID: Double] = [:]

        /// The keys ``keys`` replaced. Empty in the common case.
        var previousKeys: [UUID: Double] = [:]

        /// The renumbering as a command, or `nil` when none was needed.
        var command: RebalanceSection? {
            keys.isEmpty ? nil : RebalanceSection(keys: keys, previousKeys: previousKeys)
        }
    }

    /// The key that puts a row at `index` among `rows`, renumbering the section first if
    /// the neighbours have run out of room to bisect.
    private func placement(atIndex index: Int, among rows: [Task]) -> Placement {
        if let key = SortKey.key(forInserting: index, into: rows, jitter: sortJitter) {
            return Placement(sortKey: key)
        }

        TickLog.store.notice("rebalancing \(rows.count) row(s): no room left between neighbours")
        let fresh = SortKey.rebalanced(count: rows.count)
        var renumbered = rows
        var keys: [UUID: Double] = [:]
        var previousKeys: [UUID: Double] = [:]
        for position in rows.indices {
            keys[rows[position].id] = fresh[position]
            previousKeys[rows[position].id] = rows[position].sortKey
            renumbered[position].sortKey = fresh[position]
        }
        // After renumbering every neighbour is a full gap apart, so this cannot fail.
        let key = SortKey.key(forInserting: index, into: renumbered, jitter: sortJitter) ?? Double(index) * SortKey.gap
        return Placement(sortKey: key, keys: keys, previousKeys: previousKeys)
    }
}
