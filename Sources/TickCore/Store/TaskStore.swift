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
    public private(set) var tasks: [Task] {
        didSet {
            stepIndexCache = nil
            shownCache = nil
        }
    }

    /// The list on screen as ``groupedEntries()`` last worked it out, until anything it is
    /// drawn from changes: ``tasks``, the tag index, ``sectionContext``, ``filterText`` or
    /// ``destination``, each of which drops it. The window draws it after every change, so
    /// a command that asks where the selected row was finds it already worked out.
    @ObservationIgnored var shownCache: [(group: ListGroup, entries: [ListEntry])]?

    /// Every task's id and every task's steps, in order, worked out once per change to
    /// ``tasks``: what keeps ``listRows()`` and a list's subtask rows from walking the
    /// array per row.
    struct StepIndex {
        var ids: Set<UUID> = []
        /// Each task's steps, in the order they show under it (``Lens/byHand``).
        var byParent: [UUID: [Task]] = [:]
    }

    @ObservationIgnored private var stepIndexCache: StepIndex?

    var stepIndex: StepIndex {
        if let stepIndexCache { return stepIndexCache }
        var index = StepIndex()
        index.ids.reserveCapacity(tasks.count)
        for task in tasks {
            index.ids.insert(task.id)
            if let parent = task.parentID { index.byParent[parent, default: []].append(task) }
        }
        for (parent, steps) in index.byParent where steps.count > 1 {
            index.byParent[parent] = steps.sorted(by: Lens.byHand)
        }
        stepIndexCache = index
        return index
    }

    /// Every page record, by tag. A tag with no record is still a page; see ``Page``.
    public private(set) var pages: [String: Page] = [:]

    /// Every study session, by id, the running ones included. Never hidden from memory:
    /// sessions are small, and every total reads them all.
    public private(set) var sessions: [UUID: StudySession] = [:] {
        didSet { studyWeekCache = [:] }
    }

    /// The weeks ``studyWeek(containing:)`` last worked out, by their Monday, until a
    /// session changes: so the Study view's parts, which each ask for the week as they
    /// draw, share one working-out per pass.
    @ObservationIgnored var studyWeekCache: [Date: StudyWeekMemo] = [:]

    /// How many times a week was worked out rather than found in ``studyWeekCache``: for
    /// the tests that hold the Study view to one per pass.
    @ObservationIgnored var studyWeekBuilds = 0

    /// The ids of the sessions this Mac's timer is running: what ``runningSession`` reads,
    /// so the menu bar's reading once a second never walks every session.
    ///
    /// The session primitives and the load are the only writers of ``sessions`` and keep
    /// this in step, so every path that changes a session - an intent, an undo or a redo,
    /// a load, a merge from the other Mac - moves it.
    /// It holds one id at most in normal use, since starting a session ends the one
    /// running here first.
    /// Observed, so a view reading ``runningSession`` hears a session start or stop even
    /// when none was running.
    private(set) var runningHereIDs: Set<UUID> = []

    /// The last instant this Mac's timer was seen running its session, written at most once
    /// a minute by ``noteTimerSeen()`` and through to ``session``. Not observed: nothing on
    /// screen shows it, and the menu bar notes it as its clock ticks.
    @ObservationIgnored
    public internal(set) var timerSeen: TimerSeen? {
        didSet { session?.timerSeen = timerSeen }
    }

    /// What the Study view's quick start card starts: the class, mode and length
    /// last chosen or last started on this Mac. Written through to ``session``, so it
    /// survives a quit, and never synced.
    ///
    /// Every start records its class and mode here (see ``startStudy(_:)``), so the
    /// card and `Return` start what was used last; the card's own choices write it too.
    public var studySetup: StudySetup {
        didSet { if studySetup != oldValue { session?.studySetup = studySetup } }
    }

    /// The run the study clock is on, or `nil`: the timer's length and the session it
    /// started, so the card counts a countdown down from its length. Written through to
    /// ``session``, and never synced.
    ///
    /// Changed only by the timer's intents and their undo, through ``setStudyRun(_:)``, and
    /// by a countdown reaching zero (``finishCountdownIfDue()``).
    public private(set) var studyRun: StudyRun? {
        didSet { session?.studyRun = studyRun }
    }

    /// Called when a timer reaches zero and ends its run, wherever that is noticed: a beat,
    /// a timer action, or the launch after it passed while Tick was not running. The app
    /// plays its sound and posts its notification from here.
    @ObservationIgnored
    public var didFinishCountdown: ((StudyCountdownDone) -> Void)?

    /// Where every study timer step is filed on the undo stacks, every run's Start and
    /// Stop, the ending of a run a Start replaced, and every edit, Set End or
    /// delete of a session while it runs: one target for them all, so a timer reaching zero
    /// takes every one of them off both stacks, and no undo or redo can delete time a run
    /// recorded, the timer's or one before it, or bring a session back running past zero
    /// (``finishCountdownIfDue()``). Task edits, and fixes to sessions already ended, are
    /// filed under the store, and keep their undo.
    ///
    /// Held for the life of the store, since the undo manager does not retain its targets.
    @ObservationIgnored
    let timerUndo = TimerUndo()

    /// The last reading of the wall clock beside the clock that is never set, which
    /// ``followClockSetting()`` compares the next reading with to tell the time that really
    /// passed from the Mac's clock being set.
    @ObservationIgnored
    var clockReading: (wall: Date, uptime: TimeInterval)

    /// Which colour each `#tag` wears. Kept up to date by the storage primitives, so
    /// every path that brings a tag in - capture, an edit, an undo, a load - colours it.
    public private(set) var tagColors: TagColors

    /// Every task's tags by id, each also as the title first writes it, with the title they
    /// were read from.
    ///
    /// The sidebar's pages and every narrowing by tag ask every row for its tags on every
    /// pass, and reading 5,000 titles character by character each time costs more than a
    /// frame.
    /// The storage primitives are the only writers of ``tasks`` and keep this up to date
    /// as they do ``tagColors``, so a title is read once per change instead.
    @ObservationIgnored
    private var tagIndex: [UUID: (title: String, tags: [String], spellings: [String])] = [:] {
        didSet { shownCache = nil; spellingCache = nil }
    }

    /// ``tagSpellings()``, until ``tagIndex`` next changes.
    @ObservationIgnored
    var spellingCache: [String: String]?

    public private(set) var sectionContext: Sectioning.DayContext {
        didSet { shownCache = nil }
    }
    public var sectionDate: Date { sectionContext.date }
    public var sectionCalendar: Calendar { sectionContext.calendar }
    private var lastBoundaryContext: Sectioning.DayContext
    public private(set) var boundaryRevision = 0
    @ObservationIgnored
    private var hydrationChanges: [SyncSubject: TaskChange]?

    /// The injected clock. Assign a new value to move time in a test; nothing here
    /// ever reads the wall clock directly.
    public var clock: any TickClock

    /// Free-text filter from `Cmd-F`, applied to the rows ``groupedTasks()`` returns.
    /// Empty means no filtering.
    public var filterText: String {
        didSet { shownCache = nil }
    }

    /// Which list the window shows. Tick always opens on the Inbox, so it is not kept
    /// between launches.
    public var destination: Destination {
        didSet { shownCache = nil }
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

    /// Bumped each time a task or subtask in memory goes from open to ticked off, by this
    /// Mac, an undo or redo, or the other Mac: what a list keys the fade of a ticked-off
    /// row on, so an add, a delete or an edit never fades anything.
    public private(set) var tickedOffRevision = 0

    /// Bumped each time a task or subtask in memory goes from ticked off back to open, as
    /// undoing a tick does: what a list keys a row's coming back on.
    public private(set) var reopenedRevision = 0

    /// How many of the list's motions after a tick or its undo are running: the other
    /// Mac's changes wait for them (``holdWhileRowsMove()``).
    @ObservationIgnored var rowMotions = 0

    /// How long the list's rows move after a tick or its undo, set by the list; `nil` while
    /// nothing moves, as with Reduce Motion on, so nothing waits.
    @ObservationIgnored public var rowMotionDuration: Duration?

    /// Runs `release` once `duration` has passed: a sleep in the app, by hand in a test.
    @ObservationIgnored public var afterRowMotion: @MainActor (Duration, @escaping @MainActor () -> Void) -> Void = { duration, release in
        _Concurrency.Task { @MainActor in
            try? await _Concurrency.Task.sleep(for: duration)
            release()
        }
    }

    /// `true` while ``keepingSelectionOnScreen(_:)`` runs a change, so a change it causes
    /// inside, such as the winners an edit settles, is judged once, with the whole.
    @ObservationIgnored private var isKeepingSelection = false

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
        self.timerSeen = session?.timerSeen
        self.studySetup = session?.studySetup ?? .standard
        self.studyRun = session?.studyRun
        self.clockReading = (clock.now, clock.uptime)
        let context = Sectioning.DayContext(now: clock.now, calendar: clock.calendar)
        self.sectionContext = context
        self.lastBoundaryContext = context
        self.hydrationChanges = database == nil ? nil : [:]
        self.filterText = ""
        // Tick always opens on the Inbox, the capture field holding the keyboard, whatever
        // list was on screen at the last quit.
        self.destination = .inbox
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
                    (try database.loadAll(), try database.loadPages(), try database.loadSessions())
                }.value
            }
        }
        // Seeded *before* the roll decision: `lastSeenAt` is how the roll knows how many
        // days were missed, and a launch that forgets it can never show `Away N days`.
        if let remembered = session?.lastSeenAt { lastSeenAt = remembered }
        // Before the roll, which moves `lastSeenAt` on to now.
        settleClockSetBackWhileAway()
        // A timer whose zero passed while Tick was not running ends at its zero now.
        finishCountdownIfDue()
        noteTimerSeen()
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

    func hydrate(using read: () async throws -> (tasks: [Task], pages: [Page], sessions: [StudySession])) async throws {
        if hydrationChanges == nil { hydrationChanges = [:] }
        let loaded = try await read()
        var merged = Dictionary(loaded.tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var mergedPages = Dictionary(loaded.pages.map { ($0.tag, $0) }, uniquingKeysWith: { _, last in last })
        var mergedSessions = Dictionary(loaded.sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for change in (hydrationChanges ?? [:]).values {
            switch change {
            case .upsert(let task, _): merged[task.id] = task
            case .delete(let id): merged[id] = nil
            case .upsertPage(let page, _): mergedPages[page.tag] = page
            case .deletePage(let tag): mergedPages[tag] = nil
            case .upsertSession(let session, _): mergedSessions[session.id] = session
            case .deleteSession(let id): mergedSessions[id] = nil
            }
        }
        replaceAll(Array(merged.values))
        pages = mergedPages
        replaceAllSessions(mergedSessions)
        colorPageTags(Array(mergedPages.keys))
        hydrationChanges = nil
        leaveVanishedPage()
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
    /// Within a section, rows sort by `sortKey`: a new task gets a key placing it
    /// chronologically among its peers, and after that any manual drag is authoritative
    /// forever. A ticked-off row is in no section's rows, as it is in no list.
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

    /// `true` while `Cmd-F` narrows the list.
    public var isNarrowed: Bool {
        !filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

    /// Open rows in the Today view: deadlines due today or missed, rows carried from an
    /// earlier day and rows planned for today. This is the number the Dock badge shows.
    ///
    /// Deliberately ignores ``filterText``: the badge is about the day, not the search.
    ///
    /// Reads only ``tasks`` and ``sectionContext``, so observing this property tracks
    /// exactly the two things that can change the answer and nothing a keystroke touches.
    /// It classifies against the section date rather than ``now``, so it agrees with
    /// what the Today header shows even while a day roll is deferred.
    public var openTodayCount: Int {
        let window = Lens.Window(today: sectionDate, calendar: sectionCalendar)
        let rows = listRows()
        var count = 0
        for task in rows where !task.isCompleted && window.group(of: task) != nil {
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

    /// The flat, header-aware ordering used by `Up`/`Down`, skipping headers: every row on
    /// screen top to bottom, each task's subtasks right after it.
    public func orderedTaskIDs() -> [UUID] {
        groupedEntries().flatMap { $0.entries.flatMap { [$0.task.id] + $0.steps.map(\.id) } }
    }

    /// One section's open rows, in display order and *not* filtered.
    ///
    /// Placement arithmetic works on this, never on ``tasks(in:)``: a drop index means a
    /// position in the real section, not in whatever the filter happens to show.
    func rows(in section: Section) -> [Task] {
        let window = Sectioning.DayWindow(now: sectionDate, calendar: sectionCalendar)
        return listRows()
            .filter { !$0.isCompleted && window.section(for: $0) == section }
            .sorted { Sectioning.isOrderedBefore($0, $1) }
    }

    /// ``Task/tags``, from ``tagIndex``.
    func tags(of task: Task) -> [String] {
        tagIndex[task.id]?.tags ?? task.tags
    }

    /// `task`'s tags as its title first writes them, `PSet` for `#PSet`, in the order of
    /// ``tags(of:)``, from ``tagIndex``.
    func tagSpellings(of task: Task) -> [String] {
        tagIndex[task.id]?.spellings ?? Self.spellings(in: task.title)
    }

    /// The distinct tags in `title`, each as it is first written.
    private static func spellings(in title: String) -> [String] {
        var seen: Set<String> = []
        return Tags.occurrences(in: title).filter { seen.insert($0.name).inserted }.map(\.spelling)
    }

    /// Every open task that passes the filter, grouped by section and sorted within it.
    ///
    /// One walk of the array, one `DayWindow`, one trim of the filter text.
    func groupedFilteredTasks() -> [Section: [Task]] {
        let window = Sectioning.DayWindow(now: sectionDate, calendar: sectionCalendar)
        let query = filterQuery
        var grouped: [Section: [Task]] = [:]
        for task in listRows() where !task.isCompleted && matchesFilter(task, query: query) {
            grouped[window.section(for: task), default: []].append(task)
        }
        return grouped.mapValues { $0.sorted { Sectioning.isOrderedBefore($0, $1) } }
    }

    /// What ``filterText`` asks for, resolved once per read rather than once per task:
    /// trimming and recognising a tag inside the predicate would allocate for every row
    /// in the list on every pass.
    enum FilterQuery {
        /// No filter: everything shows.
        case everything
        /// The filter is exactly one tag, such as `#pset`: tasks with that tag, and only
        /// that tag, so `#pset` does not also show `#psets`.
        case tag(String)
        /// Anything else: the text anywhere in the title or notes.
        case text(String)
    }

    var filterQuery: FilterQuery {
        let needle = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return .everything }
        if let tag = Tags.query(needle) { return .tag(tag) }
        return .text(needle)
    }

    /// `true` when ``filterText`` is empty, is a single tag the task carries, or
    /// otherwise is in its title or notes.
    ///
    /// The single definition of what `Cmd-F` shows. Views must not reimplement it: a
    /// second copy is a second answer the moment either one changes.
    public func matchesFilter(_ task: Task) -> Bool {
        matchesFilter(task, query: filterQuery)
    }

    func matchesFilter(_ task: Task, query: FilterQuery) -> Bool {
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

    /// Add a task from a parse: the day and the deadline its words name, and nothing else.
    ///
    /// The new task's `plannedFor` is set to its `dueAt`, so it starts at zero carried days.
    /// Its `sortKey` places it chronologically among its section's peers.
    /// - Returns: the task as it was inserted.
    @discardableResult
    public func add(_ parse: DueDateParse) -> Task {
        add(title: parse.title, dueAt: parse.dueAt, hasTime: parse.hasTime, deadline: parse.deadline)
    }

    /// Add a task from explicit values. Capture adds the page's tag on screen to the title
    /// in `AppController.captureTitle(for:)` before calling this overload.
    @discardableResult
    public func add(
        title: String, dueAt: Date? = nil, hasTime: Bool = false, deadline: ResolvedDate? = nil, notes: String? = nil
    ) -> Task {
        var task = Task(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes,
            dueAt: dueAt,
            dueHasTime: hasTime,
            // The user just chose this date, so the carry counter starts at zero.
            plannedFor: dueAt,
            createdAt: now,
            updatedAt: now,
            deadlineAt: deadline?.date,
            deadlineHasTime: deadline?.hasTime ?? false
        )

        let peers = dayPeers(of: task)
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
    /// A ticked-off task leaves every list, its steps with it, while its row stays on disk
    /// and in sync. Undoing the tick puts it back where it was, because its `sortKey` never
    /// changed.
    public func toggleComplete(_ id: UUID) {
        guard let task = task(id: id) else { return }
        // A step's tick can complete its task too.
        if task.isStep, self.task(id: task.parentID ?? id) != nil { return toggleStep(id) }
        perform(toggling(task))
    }

    /// The one funnel every reschedule path goes through: the `T`/`M`/`W`/`N` keys, the
    /// nudge arrows, the date popover, a cross-section drag, and an inline edit whose
    /// re-parse moved the date.
    ///
    /// Always sets `plannedFor` to `date`, which is what resets the carry counter to zero.
    /// Passing `nil` clears the day, which ``clearDayAndDeadline(_:)`` does with the deadline.
    /// A day after the deadline moves the deadline too, in the same undo step
    /// (``movedDeadline(of:givenDay:)``).
    ///
    /// - Parameter undoName: Lets each entry point name itself in the Edit menu while
    ///   sharing one command, one counter reset and one test.
    public func reschedule(_ id: UUID, to date: Date?, hasTime: Bool, undoName: String = "Reschedule") {
        // A step has no day; a loose one, whose task is missing, is a task like any other.
        guard let task = task(id: id), isListRow(task) else { return }
        let move = rescheduling(task, to: .chosen(date, hasTime: hasTime), undoName: undoName)
        guard let follow = deadlineFollowing(task, to: date, undoName: undoName) else { return perform(move) }
        perform(CompositeCommand(undoName: undoName, [move, follow]))
    }

    /// The ``SetDeadline`` that moves `task`'s deadline when it is given `day`, as
    /// ``movedDeadline(of:givenDay:)`` says, or `nil` when the deadline stays.
    func deadlineFollowing(_ task: Task, to day: Date?, undoName: String) -> SetDeadline? {
        movedDeadline(of: task, givenDay: day).map { settingDeadline(task, to: $0, undoName: undoName) }
    }

    /// Where `task`'s deadline goes when it is given `day`: giving a day after the deadline
    /// moves the deadline to that day. `nil` when the day is on or before the deadline's,
    /// or there is none.
    ///
    /// A timed deadline keeps its time of day, unless that time would already be past at
    /// ``now``, when it moves as an all-day deadline, so a deadline just moved to today
    /// reads `due today` rather than missed.
    public func movedDeadline(of task: Task, givenDay day: Date?) -> ResolvedDate? {
        movedDeadline(task.deadline, givenDay: day)
    }

    /// The same for a deadline no task has yet: the one a capture's words name, given the
    /// day picked for it from the capture chip.
    public func movedDeadline(_ deadline: ResolvedDate?, givenDay day: Date?) -> ResolvedDate? {
        guard let day, let deadline else { return nil }
        let start = calendar.startOfDay(for: day)
        guard start > calendar.startOfDay(for: deadline.date) else { return nil }
        let allDay = ResolvedDate(date: start, hasTime: false)
        guard deadline.hasTime else { return allDay }
        let time = calendar.dateComponents([.hour, .minute, .second], from: deadline.date)
        guard let moved = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0,
                                        second: time.second ?? 0, of: start) else { return allDay }
        let timed = ResolvedDate(date: moved, hasTime: true)
        return DeadlineState(deadline: timed, now: now, calendar: calendar).isMissed ? allDay : timed
    }

    /// The ``Reschedule`` that moves `task` to `schedule`, placing it one gap below the
    /// last open row of the day it lands in when that is a day it was not already planned
    /// for. See ``keyChange(for:to:)``.
    func rescheduling(_ task: Task, to schedule: Reschedule.Schedule, undoName: String) -> Reschedule {
        Reschedule(
            taskID: task.id,
            before: Reschedule.Schedule(of: task),
            after: schedule,
            sortKey: keyChange(for: task, to: schedule),
            previousUpdatedAt: task.updatedAt,
            newUpdatedAt: now,
            undoName: undoName
        )
    }

    /// Take away both the day to do it and the deadline, as one undo step: No Date, which
    /// means one thing everywhere - the `X` key, the row menu, the Date menu and the date
    /// popover. Only what the task has is cleared and sent, and a task with neither records
    /// nothing. The task then goes to the Inbox, or lives only in its pages when it carries
    /// a tag. Clear Deadline is the way to take away only a deadline.
    public func clearDayAndDeadline(_ id: UUID) {
        guard let task = task(id: id), isListRow(task) else { return }
        let commands = clearingDates(of: task, undoName: "Clear Date")
        guard !commands.isEmpty else { return }
        perform(CompositeCommand(undoName: "Clear Date", commands))
    }

    /// `task` losing its day and its deadline, only what it has: No Date's commands, which
    /// a drop under the Inbox's No date performs as well.
    func clearingDates(of task: Task, undoName: String) -> [any Command] {
        var commands: [any Command] = []
        if task.dueAt != nil || task.plannedFor != nil {
            commands.append(rescheduling(task, to: .chosen(nil, hasTime: false), undoName: undoName))
        }
        if task.deadline != nil {
            commands.append(settingDeadline(task, to: nil, undoName: undoName))
        }
        return commands
    }

    /// Move a task's due date by whole days, keeping its time of day.
    /// `Cmd-Right` / `Cmd-Left` pass ±1, `Cmd-Shift-Right` / `Cmd-Shift-Left` pass ±7.
    ///
    /// No-op on a task with no date.
    public func nudge(_ id: UUID, byDays days: Int) {
        guard let task = task(id: id), isListRow(task), let dueAt = task.dueAt else { return }
        guard let moved = calendar.date(byAdding: .day, value: days, to: dueAt) else { return }
        reschedule(id, to: moved, hasTime: task.dueHasTime, undoName: "Change Date")
    }

    /// Delete recoverably. `Cmd-Delete`. One Cmd-Z restores the row exactly.
    public func delete(_ id: UUID) {
        guard let task = task(id: id) else { return }
        if selectedTaskID == id { selectedTaskID = nil }
        perform(CompositeCommand(undoName: "Delete Task", deleting(task)))
    }

    /// Commit an inline title edit.
    ///
    /// - Parameter reparse: When `true` (the default, matching `Return` on an inline edit)
    ///   the parser re-runs on the new text and any date it finds is applied inside one
    ///   composite undo entry: a day to do it through ``reschedule(_:to:hasTime:undoName:)``,
    ///   a deadline (`by friday`) through ``setDeadline(_:to:undoName:)``, leaving the day
    ///   to do it as it was.
    public func editTitle(_ id: UUID, to newTitle: String, reparse wantsReparse: Bool = true) {
        guard let task = task(id: id) else { return }
        // The parser never runs on a step's title: a step has no day.
        let reparse = wantsReparse && isListRow(task)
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

        // Naming the deadline the task already has is no deadline edit: re-stamping it
        // could overrule a change the other Mac made meanwhile.
        if let deadline = parse.deadline, deadline != task.deadline {
            perform(CompositeCommand(undoName: edit.undoName, [edit, settingDeadline(task, to: deadline, undoName: edit.undoName)]))
            return
        }
        if parse.deadline != nil {
            guard title != task.title else { return }
            perform(edit)
            return
        }
        guard let resolved = parse.resolved else {
            guard title != task.title else { return }
            perform(edit)
            return
        }

        let reschedule = rescheduling(task, to: .chosen(resolved.date, hasTime: resolved.hasTime), undoName: edit.undoName)
        let follow = deadlineFollowing(task, to: resolved.date, undoName: edit.undoName)
        perform(CompositeCommand(undoName: edit.undoName, [edit, reschedule] + (follow.map { [$0] } ?? [])))
    }

    /// Set the task's deadline, or clear it with `nil`. The day to do it stays as it is.
    /// Setting the deadline it already has records nothing.
    public func setDeadline(_ id: UUID, to deadline: ResolvedDate?, undoName: String? = nil) {
        guard let task = task(id: id), isListRow(task), task.deadline != deadline else { return }
        perform(settingDeadline(task, to: deadline, undoName: undoName))
    }

    func settingDeadline(_ task: Task, to deadline: ResolvedDate?, undoName: String?) -> SetDeadline {
        SetDeadline(taskID: task.id, before: task.deadline, after: deadline,
                    previousUpdatedAt: task.updatedAt, newUpdatedAt: now, undoName: undoName)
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
    ///
    /// The clock-change, wake and day-change notifications the app watches all land here,
    /// so it first keeps the study timer true to a clock that was set
    /// (``followClockSetting()``).
    public func rollDayForwardIfNeeded() {
        followClockSetting()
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
        perform(command, undoTarget: nil)
    }

    /// ``perform(_:)``, with its undo filed under `undoTarget` rather than the store, so the
    /// steps filed under one target can be taken off the stacks together
    /// (``forgetUndo(of:)``), as the study timer's steps are once any timer reaches zero
    /// (``timerUndo``).
    func perform(_ command: any Command, undoTarget: TimerUndo?) {
        keepingSelectionOnScreen {
            let changes = command.apply(to: self)
            register(command, replaying: .backward, target: undoTarget)
            enqueue(changes)
            leaveVanishedPage()
        }
    }

    /// Run `change`, and when it takes the selected row off the screen the selection
    /// moves to the row that takes its place: the next one shown below it, else the last
    /// one above, else none. Whatever takes the row away - a tick, a reschedule, an undo, a
    /// redo, the day roll or the other Mac's change - the selection is never left on a row
    /// no longer shown, where `Space` would reopen it and `Cmd-Delete` delete it unseen.
    ///
    /// A selection already off screen before the change is left where it is, unless the
    /// change deletes its row. A change that moves the selection itself, or shows another
    /// list (``showList(_:)``), is left to do so.
    ///
    /// It costs a change no read of the list. The list before is the one the window last
    /// drew (``shownCache``). After the change only the selected row is asked whether it is
    /// still on screen, and only when it left are the rows next to it found, in place, and
    /// asked in turn. Only when every row near it left too, as a batch from the other Mac
    /// can make happen, is the list read whole.
    func keepingSelectionOnScreen(_ change: () -> Void) {
        guard !isKeepingSelection, let selected = selectedTaskID else { return change() }
        isKeepingSelection = true
        defer { isKeepingSelection = false }
        let before = groupedEntries()
        let list = destination
        change()
        guard selectedTaskID == selected, destination == list else { return }
        let onScreen = OnScreen(self)
        guard !onScreen.shows(selected) else { return }
        guard let around = Self.rows(around: selected, in: before) else {
            if task(id: selected) == nil { selectedTaskID = nil }
            return
        }
        if let next = around.below.first(where: { onScreen.shows($0) }) {
            selectedTaskID = next
        } else if around.belowIsAll, let next = around.above.first(where: { onScreen.shows($0) }) {
            selectedTaskID = next
        } else {
            let shown = before.flatMap { $0.entries.flatMap { [$0.task.id] + $0.steps.map(\.id) } }
            let remaining = Set(orderedTaskIDs())
            guard let index = shown.firstIndex(of: selected) else { return }
            selectedTaskID = shown[index...].first(where: remaining.contains) ?? shown[..<index].last(where: remaining.contains)
        }
    }

    /// How many rows on each side of the selected one ``keepingSelectionOnScreen(_:)``
    /// asks about before it reads the list whole.
    static let selectionReach = 8

    /// The rows next to `id` in `shown`, top to bottom as the list draws them, each side
    /// nearest first: up to ``selectionReach`` below and above, and whether `below` holds
    /// every row below. `nil` when `shown` does not hold `id`. Walks the groups in place,
    /// so finding a row costs no copy of the list.
    static func rows(around id: UUID, in shown: [(group: ListGroup, entries: [ListEntry])])
        -> (below: [UUID], above: [UUID], belowIsAll: Bool)? {
        // Where it is: its group, its task's entry, and its place among the steps, if a step.
        var place: (group: Int, entry: Int, step: Int?)?
        search: for (g, group) in shown.enumerated() {
            for (e, entry) in group.entries.enumerated() {
                if entry.task.id == id {
                    place = (g, e, nil)
                    break search
                }
                if !entry.steps.isEmpty, let s = entry.steps.firstIndex(where: { $0.id == id }) {
                    place = (g, e, s)
                    break search
                }
            }
        }
        guard let place else { return nil }
        // Each entry's rows: its task, then its steps.
        func rows(of entry: ListEntry) -> [UUID] { [entry.task.id] + entry.steps.map(\.id) }
        let own = rows(of: shown[place.group].entries[place.entry])
        let at = place.step.map { $0 + 1 } ?? 0

        var below = Array(own[(at + 1)...].prefix(selectionReach + 1))
        var g = place.group
        var e = place.entry + 1
        while below.count <= selectionReach, g < shown.count {
            if e < shown[g].entries.count {
                below += rows(of: shown[g].entries[e])
                e += 1
            } else {
                g += 1
                e = 0
            }
        }
        var above = Array(own[..<at].reversed().prefix(selectionReach))
        g = place.group
        e = place.entry - 1
        while above.count < selectionReach, g >= 0 {
            if e >= 0 {
                above += rows(of: shown[g].entries[e]).reversed()
                e -= 1
            } else {
                g -= 1
                e = g >= 0 ? shown[g].entries.count - 1 : 0
            }
        }
        return (Array(below.prefix(selectionReach)), Array(above.prefix(selectionReach)), below.count <= selectionReach)
    }

    /// Show `list`, and when the selected row is not on it, select its first row: what
    /// showing another list does, from the sidebar, a key or a page that went away, so the
    /// selection never stays on a row out of sight.
    public func showList(_ list: Destination) {
        destination = list
        guard let selected = selectedTaskID, !OnScreen(self).shows(selected) else { return }
        selectedTaskID = orderedTaskIDs().first
    }

    /// Whether a row, a task's or a subtask's, is on screen now, asked of a few rows
    /// without reading the whole list: each row's group in the list on screen, or a
    /// search's matches, worked out once when first asked. A subtask is on screen exactly
    /// when its task is.
    @MainActor
    final class OnScreen {
        private let store: TaskStore
        /// The search's matches once asked: `.some(nil)` with no search.
        private var matches: Set<UUID>??

        init(_ store: TaskStore) {
            self.store = store
        }

        func shows(_ id: UUID) -> Bool {
            guard let row = store.task(id: id), !row.isCompleted else { return false }
            guard store.isListRow(row) else { return row.parentID.flatMap { store.task(id: $0) }.map(showsRow) ?? false }
            return showsRow(row)
        }

        private func showsRow(_ task: Task) -> Bool {
            guard !task.isCompleted else { return false }
            if matches == nil {
                let query = store.filterQuery
                if case .everything = query { matches = .some(nil) } else { matches = .some(store.searchMatches(query)) }
            }
            if let matched = matches ?? nil { return matched.contains(task.id) }
            return store.group(of: task) != nil
        }
    }

    /// Take every undo and redo step filed under `target` off the stacks.
    func forgetUndo(of target: TimerUndo) {
        undoRevision &+= 1
        undoManager?.removeAllActions(withTarget: target)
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
    ///
    /// The step is filed under `target`, or the store when it is `nil`, and its opposite
    /// under the same, so a target's steps can be forgotten together.
    private func register(_ command: any Command, replaying direction: Replay, target: TimerUndo? = nil) {
        // Every registration and every replay passes through here, so this is the one
        // place the stacks can change: bump the revision the menu observes.
        undoRevision &+= 1
        guard let undoManager else { return }
        let opensGroup = !undoManager.groupsByEvent && undoManager.groupingLevel == 0
        if opensGroup { undoManager.beginUndoGrouping() }
        if let target {
            undoManager.registerUndo(withTarget: target) { [weak self] target in
                MainActor.assumeIsolated {
                    self?.replay(command, direction, target: target)
                }
            }
        } else {
            undoManager.registerUndo(withTarget: self) { store in
                MainActor.assumeIsolated {
                    store.replay(command, direction, target: nil)
                }
            }
        }
        undoManager.setActionName(command.undoName)
        if opensGroup { undoManager.endUndoGrouping() }
    }

    /// Run one replay step and register the opposite one, which the undo manager files
    /// on the other stack because it is mid-undo or mid-redo.
    private func replay(_ command: any Command, _ direction: Replay, target: TimerUndo?) {
        keepingSelectionOnScreen {
            switch direction {
            case .backward:
                let changes = command.revert(in: self)
                register(command, replaying: .forward, target: target)
                enqueue(changes)
            case .forward:
                let changes = command.reapply(to: self)
                register(command, replaying: .backward, target: target)
                enqueue(changes)
            }
            leaveVanishedPage()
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
        let winners = settle(sync.overruled) + settlePages(sync.overruledPages)
            + settleSessions(sync.overruledSessions, newIntervals: sync.overruledIntervals)
        persist(changes + winners, sync: sync)
        if !sync.ops.isEmpty { didQueueSyncWork?() }
        // An undo or redo can delete a task the other Mac has since given steps.
        deleteStepsOfDeletedParents()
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
                noteCompletion(from: next[index], to: task)
                noteCreation(from: next[index], to: task)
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
            noteCompletion(from: tasks[index], to: task)
            noteCreation(from: tasks[index], to: task)
            tasks[index] = task
        } else {
            tasks.append(task)
        }
        indexTags(of: [task])
        colorTags(of: [task])
    }

    /// Forget ``tagSpellings()`` when a row in memory changes the moment it was made, as a
    /// sync op can with the title left as it was: the newest task's way of writing a tag
    /// wins, so which task is newest is as much a part of the answer as the titles
    /// ``tagIndex`` watches.
    private func noteCreation(from before: Task, to after: Task) {
        guard before.createdAt != after.createdAt else { return }
        spellingCache = nil
    }

    /// Bump ``tickedOffRevision`` or ``reopenedRevision`` when a row in memory changes from
    /// open to ticked off, or back, and hold the other Mac's changes while the list's rows
    /// move for it.
    private func noteCompletion(from before: Task, to after: Task) {
        guard before.isCompleted != after.isCompleted else { return }
        if after.isCompleted { tickedOffRevision &+= 1 } else { reopenedRevision &+= 1 }
        holdWhileRowsMoveAfterATick()
    }

    /// Hold the other Mac's changes from the moment of a tick or its undo, not from the
    /// list's next redraw, for as long as the list says its rows move
    /// (``rowMotionDuration``): a batch arriving before the redraw would otherwise land
    /// mid-fade, over a row that has not moved yet.
    private func holdWhileRowsMoveAfterATick() {
        guard let duration = rowMotionDuration else { return }
        holdWhileRowsMove()
        afterRowMotion(duration) { [weak self] in self?.rowsStoppedMoving() }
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
        let before = tasks[index]
        body(&tasks[index])
        noteCompletion(from: before, to: tasks[index])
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
            tagIndex[task.id] = (task.title, tags, Self.spellings(in: task.title))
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
    private func colorTags(of rows: [Task], choosing: Bool = true) {
        // A step's tags make no page, so they take no colour.
        let changed = rows.filter { isListRow($0) }
        // From the tag index where it has them, so a title read once is not read again.
        let found = changed.flatMap { tags(of: $0) }
        guard !tagColors.hasSlots(for: found) else { return }
        let ordered = changed
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            .flatMap(\.tags)
        color(ordered, choosing: choosing)
    }

    /// Gives a page's tag its colour when no task carries it yet, so a page made with New
    /// Page has its own colour from the start. The same rule as a task's new tag.
    func colorPageTags(_ tags: [String], choosing: Bool = true) {
        guard !tagColors.hasSlots(for: tags) else { return }
        color(tags.sorted(), choosing: choosing)
    }

    /// Every tag in use now: on some task, or a page's own. Only these count as using a
    /// colour.
    private var liveTags: Set<String> {
        var live = Set(pages.keys)
        for task in listRows() {
            live.formUnion(tags(of: task))
        }
        return live
    }

    private func color(_ ordered: [String], choosing: Bool) {
        let live = liveTags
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

    /// Wear `changed`, the user's choice of colour or its undo: remembered on this Mac and,
    /// with sync on, chosen anew for the other Mac to hear about. See ``SetTagColors``.
    func wearTagColors(_ changed: [String: Int]) {
        tagColors.wear(changed)
        session?.tagColorSlots = tagColors.slots
        guard let syncReplica else { return }
        persist([], sync: syncReplica.chooseTagColors(changed, now: now))
        didQueueSyncWork?()
        refreshTagColors()
    }

    /// Show the colours sync resolves from both Macs' choices and the tags live now.
    func refreshTagColors() {
        guard let syncReplica else { return }
        // From the tag index, not the titles: reading 5,000 titles here would cost more
        // than the import that called it.
        var slots = TagColors.resolving(syncReplica.tagColors, live: liveTags)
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
    /// redo cannot bring the task back. A row that is merely not in memory, such as an old
    /// completed row the day boundary hid, is still deleted on disk and sent.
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

    /// Insert or replace a page record in memory. A page from the other Mac is not this
    /// Mac's to colour, as for a task's tag: see `colorTags(of:choosing:)`.
    public func upsertPage(_ page: Page, choosingColor: Bool = true) {
        pages[page.tag] = page
        colorPageTags([page.tag], choosing: choosingColor)
    }

    /// Remove a page record from memory, returning it.
    @discardableResult
    public func removePage(tag: String) -> Page? {
        pages.removeValue(forKey: tag)
    }

    // MARK: - Study session primitives
    //
    // Session commands change ``sessions`` through these, as task commands use the task
    // ones.

    /// Insert or replace a study session in memory.
    public func upsertSession(_ session: StudySession) {
        sessions[session.id] = session
        noteRunningHere(session.id, session.timedHere && session.isRunning)
    }

    /// Remove a study session from memory, returning it.
    @discardableResult
    public func removeSession(id: UUID) -> StudySession? {
        let removed = sessions.removeValue(forKey: id)
        noteRunningHere(id, false)
        return removed
    }

    /// Set or clear the study clock's run. Only the timer's commands call this.
    func setStudyRun(_ studyRun: StudyRun?) {
        guard self.studyRun != studyRun else { return }
        self.studyRun = studyRun
    }

    /// Replace every study session in memory, as a load does.
    private func replaceAllSessions(_ newSessions: [UUID: StudySession]) {
        sessions = newSessions
        runningHereIDs = Set(newSessions.values.lazy.filter { $0.timedHere && $0.isRunning }.map(\.id))
    }

    /// Keep ``runningHereIDs`` in step with one session, writing it only when the session
    /// joins or leaves, so an edit to a running session does not tell observers the set
    /// changed.
    private func noteRunningHere(_ id: UUID, _ isRunningHere: Bool) {
        guard runningHereIDs.contains(id) != isRunningHere else { return }
        if isRunningHere {
            runningHereIDs.insert(id)
        } else {
            runningHereIDs.remove(id)
        }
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
    struct Placement {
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
    func placement(atIndex index: Int, among rows: [Task]) -> Placement {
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
