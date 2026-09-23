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

    /// The injected clock. Assign a new value to move time in a test; nothing here
    /// ever reads the wall clock directly.
    public var clock: any TickClock

    /// Free-text filter from `Cmd-F`, applied across all sections by ``tasks(in:)``.
    /// Empty means no filtering.
    public var filterText: String

    /// Which of the three focus states the window is in.
    public var focus: FocusMode

    /// The selected row, or `nil`. Scroll position anchors on this row across a day roll.
    public var selectedTaskID: UUID?

    /// `true` while a drag or an inline edit is in progress.
    ///
    /// A day roll arriving during an interaction is deferred rather than applied, so
    /// rows are never yanked out from under the cursor. Drive it through
    /// ``beginInteraction()`` and ``endInteraction()`` so the deferred roll actually runs.
    public private(set) var isInteracting: Bool

    /// `true` when a day roll arrived during an interaction and is still waiting.
    public private(set) var hasPendingRoll: Bool

    /// Set by the last roll when the app had been away more than a day.
    /// Shown in the footer until the first interaction, then cleared.
    public private(set) var awaySummary: AwaySummary?

    /// The last instant the app was known to be running, used to decide whether a roll
    /// is due and how many days were missed.
    public var lastSeenAt: Date?

    /// Number of tasks completed on the previous calendar day, for the
    /// `N done yesterday` footer.
    public private(set) var doneYesterdayCount: Int

    // MARK: - Collaborators

    /// The durable store, or `nil` for a pure in-memory store (tests, previews).
    @ObservationIgnored
    public let database: TaskDatabase?

    /// The debounced writer, or `nil` when there is no database.
    @ObservationIgnored
    public let writeQueue: WriteQueue?

    /// The window's undo manager. Weak: the window owns it, not the store.
    /// `nil` in tests that do not exercise undo.
    @ObservationIgnored
    public weak var undoManager: UndoManager?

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
    ///   - tasks: Seed rows, for tests and previews. Production starts empty and calls ``load()``.
    public init(
        clock: any TickClock,
        database: TaskDatabase? = nil,
        writeQueue: WriteQueue? = nil,
        tasks: [Task] = []
    ) {
        self.clock = clock
        self.database = database
        self.writeQueue = writeQueue
        self.tasks = tasks
        self.filterText = ""
        self.focus = .capturing
        self.selectedTaskID = nil
        self.isInteracting = false
        self.hasPendingRoll = false
        self.awaySummary = nil
        self.lastSeenAt = nil
        self.doneYesterdayCount = 0
    }

    /// Read the whole table into memory with one unordered `SELECT *`, then run any
    /// day roll that is due. No-op when ``database`` is `nil`.
    public func load() async throws {
        fatalError("unimplemented")
    }

    /// Write everything pending to disk and wait. Called at termination and by tests
    /// that assert on disk state.
    public func flush() async throws {
        fatalError("unimplemented")
    }

    // MARK: - Reads

    /// The task with this id, or `nil`.
    public func task(id: UUID) -> Task? {
        tasks.first { $0.id == id }
    }

    /// The rows of one section, sorted by `sortKey` ascending and filtered by
    /// ``filterText``.
    ///
    /// Within a section, tasks sort by `sortKey` only: a new task gets a key placing it
    /// chronologically among its peers, and after that any manual drag is authoritative
    /// forever.
    public func tasks(in section: Section) -> [Task] {
        fatalError("unimplemented")
    }

    /// Sections to render, top to bottom.
    ///
    /// Empty sections are omitted, except ``Section/today`` which is always present.
    public func visibleSections() -> [Section] {
        fatalError("unimplemented")
    }

    /// Row count in a section after filtering.
    public func count(in section: Section) -> Int {
        tasks(in: section).count
    }

    /// The section a given task is currently in.
    public func section(of task: Task) -> Section {
        Sectioning.section(for: task, now: now, calendar: calendar)
    }

    /// Derived carry count for the `↻ n` marker. See ``Task/carriedDays(calendar:)``.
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
        fatalError("unimplemented")
    }

    // MARK: - Intents
    //
    // Each builds a Command, applies it, registers undo and enqueues the writes.

    /// Add a task from a parse. Used by `Return` in the capture bar.
    ///
    /// The new task's `plannedFor` is set to its `dueAt`, so it starts at zero carried days.
    /// Its `sortKey` places it chronologically among its section's peers.
    /// - Returns: the task as it was inserted.
    @discardableResult
    public func add(_ parse: DueDateParse) -> Task {
        fatalError("unimplemented")
    }

    /// Add a task from explicit values. Used by `Option-Return` (verbatim, no parsing)
    /// and by tests.
    @discardableResult
    public func add(title: String, dueAt: Date? = nil, hasTime: Bool = false, notes: String? = nil) -> Task {
        fatalError("unimplemented")
    }

    /// Toggle completion. Completing sets `completedAt` to `now`; clearing sets it to `nil`.
    ///
    /// The row does not move or disappear: it dims and strikes through and stays exactly
    /// where it is until the next day boundary.
    public func toggleComplete(_ id: UUID) {
        fatalError("unimplemented")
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
        fatalError("unimplemented")
    }

    /// Clear the date, sending the task to Someday. The `X` key.
    public func clearDate(_ id: UUID) {
        fatalError("unimplemented")
    }

    /// Move a task's due date by whole days, keeping its time of day.
    /// `Cmd-Right` / `Cmd-Left` pass ±1, `Cmd-Shift-Right` / `Cmd-Shift-Left` pass ±7.
    ///
    /// No-op on a task with no date.
    public func nudge(_ id: UUID, byDays days: Int) {
        fatalError("unimplemented")
    }

    /// Move a task to `index` within `section`.
    ///
    /// Dropping within the task's current section is a pure reorder and never touches
    /// the date. Dropping into a different section also applies that section's date
    /// (``Sectioning/dropDate(for:now:calendar:)``) as one composite undo entry.
    ///
    /// `index` is the destination position among that section's rows, after removal.
    public func move(_ id: UUID, toIndex index: Int, in section: Section) {
        fatalError("unimplemented")
    }

    /// Delete recoverably. `Cmd-Delete`. One Cmd-Z restores the row exactly.
    public func delete(_ id: UUID) {
        fatalError("unimplemented")
    }

    /// Commit an inline title edit.
    ///
    /// - Parameter reparse: When `true` (the default, matching `Return` on an inline edit)
    ///   the parser re-runs on the new text and any date it finds is applied through
    ///   ``reschedule(_:to:hasTime:undoName:)`` inside one composite undo entry.
    public func editTitle(_ id: UUID, to newTitle: String, reparse: Bool = true) {
        fatalError("unimplemented")
    }

    /// Set or clear a task's notes.
    public func editNotes(_ id: UUID, to notes: String?) {
        fatalError("unimplemented")
    }

    // MARK: - Day boundary

    /// Run the day roll if one is due.
    ///
    /// Called from the `.NSCalendarDayChanged`, `.NSSystemClockDidChange` and
    /// `NSWorkspace.didWakeNotification` observers in the app target, and from ``load()``.
    /// Defers to ``hasPendingRoll`` when ``isInteracting`` is `true`.
    /// The whole boundary is a single ``RollDayForward`` command, so one Cmd-Z reverses
    /// an entire day.
    public func rollDayForwardIfNeeded() {
        fatalError("unimplemented")
    }

    /// Force the roll, ignoring ``lastSeenAt``. Used by tests and by the menu item.
    public func rollDayForward() {
        fatalError("unimplemented")
    }

    /// Dismiss the `Away N days · M carried` footer. Called on the first interaction.
    public func clearAwaySummary() {
        fatalError("unimplemented")
    }

    /// Mark the start of a drag or an inline edit, so a day roll arriving now is deferred.
    public func beginInteraction() {
        isInteracting = true
    }

    /// Mark the end of a drag or an inline edit, running any roll that was deferred.
    public func endInteraction() {
        fatalError("unimplemented")
    }

    // MARK: - Commands and undo

    /// Apply a command, register its inverse with ``undoManager``, and enqueue its writes.
    /// This is the single path every intent method funnels through.
    public func perform(_ command: any Command) {
        fatalError("unimplemented")
    }

    /// Register `command` with ``undoManager`` so Cmd-Z reverts it and Cmd-Shift-Z
    /// re-applies it, naming the action ``Command/undoName``.
    ///
    /// No-op when ``undoManager`` is `nil`.
    public func registerUndo(for command: any Command) {
        fatalError("unimplemented")
    }

    /// Hand row changes to the write queue. No-op when there is no queue.
    public func enqueue(_ changes: [TaskChange]) {
        fatalError("unimplemented")
    }

    /// `true` when the undo manager has something to undo.
    public var canUndo: Bool { undoManager?.canUndo ?? false }

    /// `true` when the undo manager has something to redo.
    public var canRedo: Bool { undoManager?.canRedo ?? false }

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
    }

    /// Insert a task, or replace the existing row with the same id.
    public func upsert(_ task: Task) {
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index] = task
        } else {
            tasks.append(task)
        }
    }

    /// Remove the row with this id, if present.
    /// - Returns: the removed task, or `nil` when there was none.
    @discardableResult
    public func remove(id: UUID) -> Task? {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return nil }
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
        return tasks[index]
    }
}
