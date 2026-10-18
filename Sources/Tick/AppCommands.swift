import SwiftUI
import TickCore
import os

// MARK: - The controller

/// The single funnel every command runs through, whether it came from a key press, a
/// menu item or a click.
///
/// It owns the small amount of state that is genuinely about the window rather than
/// about the data: the capture field's text, whether the filter field is showing, the
/// inline editor's draft, which row has the date popover open, and which row has the
/// notes box open along with its unsaved draft. Everything else lives
/// in `TaskStore`.
///
/// It is free of SwiftUI views, so every command in the app can be exercised in a test
/// without a window.
@MainActor
@Observable
final class AppController {
    /// The data.
    let store: TaskStore

    /// The capture field's text, re-parsed on every keystroke by the field itself.
    var captureText: String = ""
    var persistenceMessage: String?
    /// What is wrong with sync, for the footer, or `nil` while it works or is off.
    var syncProblem: SyncProblem?
    /// What the footer says about updating Tick, or `nil` for nothing.
    var updateLine: UpdateLine?
    /// Installs the update the footer offers. Set by the environment that can.
    var installUpdate: (() -> Void)?
    var isPersistenceReady = true
    var isShuttingDown = false
    var acceptsInput: Bool { isPersistenceReady && !isShuttingDown }

    /// `true` while the `Cmd-F` filter field is showing.
    var isFilterActive: Bool = false

    /// The inline editor's draft title.
    ///
    /// Seeded by ``AppAction/beginInlineEdit`` and committed by
    /// ``AppAction/commitInlineEdit``. The list's inline `TextField` binds to this, so
    /// the text and the focus state can never disagree.
    var inlineEditText: String = ""

    /// The row whose date popover is open, or `nil`.
    ///
    /// Opened by ``requestDatePopover(for:)`` and the `D` key, closed by
    /// ``dismissDatePopover()`` or by choosing a date, so the `popover.open` signpost is
    /// never left open.
    private(set) var datePopoverTaskID: UUID? {
        didSet { holdRemoteChangesWhilePopoverIsOpen() }
    }

    /// What the date popover sets: the day to do the task, or its deadline. `Tab` in the
    /// popover switches.
    enum DateMode: Hashable {
        case doDay
        case deadline
    }

    private(set) var datePopoverMode: DateMode = .doDay

    /// The row whose notes box is open, or `nil`.
    ///
    /// Opened by ``requestNotes(for:)`` and `Cmd-I`, closed by ``closeNotes()``, which
    /// is also what `Esc` and a click outside the box do: closing always saves.
    private(set) var notesTaskID: UUID? {
        didSet { holdRemoteChangesWhilePopoverIsOpen() }
    }

    /// What the notes box holds while it is open.
    ///
    /// Seeded from the task when the box opens and written to it once, as a single
    /// `Edit Notes` undo step, when the box closes. Saving per keystroke would bury
    /// every other command under one undo entry per letter.
    var notesDraft: String = ""

    /// The notes the box opened with. Closing it with the draft unchanged writes nothing.
    private var notesAtOpen: String = ""

    /// One line of the notes box's checklist while the box is open. `id` is the line's
    /// own, for focus and SwiftUI; `stepID` the step it stands for, `nil` for a new one.
    struct StepDraft: Identifiable, Equatable {
        let id: UUID
        var stepID: UUID?
        var title: String
        var isDone: Bool
    }

    /// The checklist as the box shows it. Like the notes, nothing is written until the
    /// box closes, when every change is one undo step.
    var stepDrafts: [StepDraft] = []
    private var stepsAtOpen: [StepDraft] = []

    /// Where the keyboard is in the box: a step's line, the Add a step line, or `nil` for
    /// the notes.
    enum StepFocus: Hashable {
        case step(UUID)
        case adder
    }

    var stepFocus: StepFocus?

    /// Bumped to hand the notes the keyboard once: `Down` from the checklist's last line.
    private(set) var notesKeyboardRequest = 0

    /// What is typed in the Add a step line.
    var newStepText = ""

    /// `true` while either row popover is open. Each one owns the keyboard, so every
    /// list command waits for it to close.
    var isRowPopoverOpen: Bool { datePopoverTaskID != nil || notesTaskID != nil }

    /// `true` while the keyboard shortcut sheet covers the window.
    ///
    /// Written only by ``showShortcutSheet()`` and ``hideShortcutSheet()``. Like an open
    /// date popover, it blocks every other command in ``canPerform(_:)``, so a letter
    /// pressed while the user is reading the sheet cannot reschedule the row hidden
    /// behind it.
    private(set) var isShowingShortcuts = false

    /// Where the keyboard goes back to when the shortcut sheet closes.
    ///
    /// The sheet borrows the keyboard for the list so `Esc` and `?` reach
    /// ``handle(_:)``. Handing it back matters: a user who opened Help mid-capture and
    /// pressed `Esc` keeps typing, and without this the next letter would land on the
    /// list as a single-letter command - the `t` of "tomorrow" rescheduling a row.
    @ObservationIgnored
    private var focusBeforeShortcuts: FocusMode = .browsing

    /// Open interval for the popover's 60 ms budget, closed by
    /// ``didPresentDatePopover()``.
    @ObservationIgnored
    private var popoverSignpost: OSSignpostID?

    /// Which Tick this is, for the chords the menu and the shortcut sheet show.
    let flavor: AppFlavor

    /// Whether the sidebar is showing. Remembered between launches.
    var isSidebarVisible: Bool {
        didSet { store.session?.isSidebarHidden = !isSidebarVisible }
    }

    /// A page name being typed into the sidebar: a new page's, or a page's new name.
    enum PageNaming: Equatable {
        case new
        case rename(String)
    }

    /// The sidebar's name field, while it shows. It holds the keyboard as the capture
    /// field does, so the focus machine is ``FocusMode/capturing``.
    private(set) var pageNaming: PageNaming?
    var pageNameDraft = ""
    /// Why the name typed cannot be a page, shown under the field.
    private(set) var pageNameRefusal: String?

    /// `true` while `Command` is held, when the sidebar shows each numbered page's key.
    var isCommandHeld = false

    /// What a page header's field sets: its goal or its timeframe.
    enum HeaderFieldKind: Hashable {
        case goal
        case timeframe
    }

    /// A page header's field, while it shows. Like the sidebar's name field it holds the
    /// keyboard as the capture field does.
    struct HeaderField: Hashable {
        let tag: String
        let kind: HeaderFieldKind
    }

    private(set) var headerField: HeaderField?
    var headerDraft = ""
    /// Why the phrase typed names no goal or timeframe, shown under the field.
    private(set) var headerRefusal: String?

    /// The page whose goal field shows, if one does.
    var goalEditingTag: String? { headerField?.kind == .goal ? headerField?.tag : nil }

    /// `true` while a field other than the capture and search fields holds the keyboard
    /// in the capturing state: the sidebar's name field or a page header's field. A header
    /// field counts only while its page is on screen: a page that vanished took the field
    /// with it.
    var isSideFieldActive: Bool {
        pageNaming != nil || (headerField != nil && headerField?.tag == store.destination.pageTag)
    }

    /// The page whose Delete Page is waiting on its confirmation.
    private(set) var pageToDelete: String?

    /// `true` while the page header's notes box holds the keyboard. Like the notes box, it
    /// owns the keyboard then: no list command runs.
    private(set) var isEditingPageNotes = false
    /// What the page's notes box holds while it is being edited; saved when it lets go.
    var pageNotesDraft = ""
    private var pageNotesTag: String?

    init(store: TaskStore, flavor: AppFlavor = .standard) {
        self.store = store
        self.flavor = flavor
        self.isSidebarVisible = !(store.session?.isSidebarHidden ?? false)
        store.willRemoveRemotely = { [weak self] removed in self?.moveSelection(awayFrom: removed) }
    }

    /// A change from the other Mac never rewrites a row under an open date popover or
    /// notes box: it waits until the popover closes.
    private func holdRemoteChangesWhilePopoverIsOpen() {
        store.holdsRemoteChanges = isRowPopoverOpen
    }

    /// The other Mac deleted rows: if the selected one is among them, the selection moves
    /// to the row that takes its place, as deleting it here with `Cmd-Delete` would.
    func moveSelection(awayFrom removed: Set<UUID>) {
        guard let id = store.selectedTaskID, removed.contains(id) else { return }
        let ids = store.orderedTaskIDs()
        let index = ids.firstIndex(of: id) ?? 0
        let remaining = ids.filter { !removed.contains($0) }
        let above = ids[..<index].filter { !removed.contains($0) }.count
        store.selectedTaskID = remaining.isEmpty ? nil : remaining[min(above, remaining.count - 1)]
    }

    // MARK: Key entry

    /// Route one key press.
    /// - Returns: `true` when the key was consumed, `false` to let it through to
    ///   whatever text field is focused. This return value is the whole reason typing
    ///   `T` into a title is safe.
    @discardableResult
    func handle(_ chord: KeyChord) -> Bool {
        guard let action = KeyRouter.action(
            for: chord,
            in: store.focus,
            hasSelection: store.selectedTaskID != nil,
            showingShortcuts: isShowingShortcuts
        ) else { return false }
        // A command that cannot run right now must not swallow the key either: `Cmd-Z`
        // with a half-typed capture belongs to the field editor, not to the undo stack.
        guard canPerform(action) else { return false }
        perform(action)
        return true
    }

    // MARK: Validation

    /// `true` when `action` can run right now. The menu bar uses this for its enabled
    /// state, so a disabled item's key equivalent falls through to the focused field.
    func canPerform(_ action: AppAction) -> Bool {
        if action.isShortcutSheetAction { return canPerformShortcutSheet(action) }
        guard acceptsInput, !isRowPopoverOpen, !isShowingShortcuts, pageToDelete == nil,
              !isEditingPageNotes || leavesPageNotes(action),
              FocusMachine.allows(action, in: store.focus) else { return false }
        if action.requiresSelection && store.selectedTaskID == nil { return false }

        switch action {
        case .undo: return store.canUndo && undoBelongsToTheList
        case .redo: return store.canRedo && undoBelongsToTheList
        case .nudge: return selectedTask?.dueAt != nil
        case .commitCapture:
            return !captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .clearDeadline: return selectedTask?.deadlineAt != nil
        case .turnIntoPage: return selectedTask.map { store.canTurnIntoPage($0) } ?? false
        // Today's Done is the only one Clear Done empties, so it is offered only there.
        case .clearDone: return store.destination == .today && !store.isSearching && store.hasTodayDoneRows
        case .show(.page(let tag)): return store.takenPageTags.contains(tag)
        case .showPage(let number): return numberedPages.indices.contains(number - 3)
        case .renamePage, .deletePage, .editGoal: return store.destination.pageTag != nil
        case .removeGoal: return store.destination.pageTag.flatMap { store.page($0)?.goal } != nil
        case .editTimeframe, .toggleIdeasPage: return store.destination.pageTag != nil
        case .removeTimeframe: return store.destination.pageTag.flatMap { store.page($0)?.timeframe } != nil
        case .makeItATask: return selectedTask.map { store.isIdea($0) } ?? false
        // An idea has no checkbox: Make it a Task is how it moves on.
        case .toggleComplete: return !(selectedTask.map { store.isIdea($0) } ?? false)
        // Search results come from every list, in no order of the user's to change.
        case .moveWithinSection: return !store.isSearching
        default: return true
        }
    }

    /// The sheet is read-only, so it does not wait for storage: a user can read the
    /// shortcuts while saved tasks are still loading. It never stacks on a row popover,
    /// which already owns the keyboard.
    /// What the page's notes box lets through while it holds the keyboard: going to
    /// another list, the capture field or the search, each of which lets go of the box and
    /// so saves it, and the sidebar. Every other key is the box's own, `Cmd-Z` included.
    private func leavesPageNotes(_ action: AppAction) -> Bool {
        switch action {
        case .show, .showPage, .newPage, .focusCapture, .beginFilter, .toggleSidebar: true
        default: false
        }
    }

    private func canPerformShortcutSheet(_ action: AppAction) -> Bool {
        guard !isRowPopoverOpen, FocusMachine.allows(action, in: store.focus) else { return false }
        switch action {
        case .showShortcutSheet: return !isShowingShortcuts
        case .hideShortcutSheet: return isShowingShortcuts
        default: return true
        }
    }

    /// `false` when `Cmd-Z` belongs to the text the user is typing rather than to the
    /// app's command history.
    ///
    /// An enabled menu item's key equivalent is matched before the focused field editor
    /// ever sees the key, so leaving Undo enabled mid-typing means `Cmd-Z` deletes the
    /// last task instead of the last typo. Mid inline edit it is worse: the row undo
    /// removes can be the row being edited. Disabled, the key falls through to the field.
    private var undoBelongsToTheList: Bool {
        switch store.focus {
        case .browsing: return true
        case .editing: return false
        // An empty capture bar has no text to undo, so the history is the only sensible
        // meaning of the key. A filter field showing at all means the same as typing.
        case .capturing: return captureText.isEmpty && !isFilterActive && !isSideFieldActive
        }
    }

    // MARK: Execution

    /// Run one command.
    ///
    /// The second of the two focus assertions: even if a key event or a stale menu item
    /// gets here in the wrong state, the command does not run.
    func perform(_ action: AppAction) {
        guard canPerform(action) else {
            TickLog.app.debug("refused \(String(describing: action)) in focus \(String(describing: self.store.focus))")
            return
        }
        // Anything else the window is asked to do moves on from the page's notes box and
        // from the sidebar's name field, which keeps nothing.
        if action != .toggleSidebar {
            endPageNotes()
            cancelPageName()
            cancelHeaderField()
        }

        switch action {
        case .focusCapture:
            isFilterActive = false
            store.filterText = ""
            transition(.focusCapture)

        case .typeIntoCapture(let letter):
            captureText.append(letter)
            transition(.focusCapture)

        case .commitCapture(let verbatim):
            commitCapture(verbatim: verbatim)

        case .clearCaptureAndBrowse:
            captureText = ""
            transition(.captureDismissed)

        case .beginFilter:
            isFilterActive = true
            transition(.focusCapture)

        case .clearFilter:
            // One thing at a time: the search's text, then the search itself.
            if !store.filterText.isEmpty {
                store.filterText = ""
                keepSelectionOnScreen()
            } else {
                isFilterActive = false
                transition(.focusList)
            }

        case .show(let destination):
            show(destination)

        case .toggleSidebar:
            isSidebarVisible.toggle()

        case .showPage(let number):
            show(.page(numberedPages[number - 3]))

        case .newPage:
            beginNaming(.new)

        case .renamePage:
            guard let tag = store.destination.pageTag else { return }
            beginNaming(.rename(tag))

        case .editGoal:
            guard let tag = store.destination.pageTag else { return }
            beginHeaderField(.goal, for: tag)

        case .removeGoal:
            guard let tag = store.destination.pageTag else { return }
            removeGoal(of: tag)

        case .editTimeframe:
            guard let tag = store.destination.pageTag else { return }
            beginHeaderField(.timeframe, for: tag)

        case .removeTimeframe:
            guard let tag = store.destination.pageTag else { return }
            removeTimeframe(of: tag)

        case .toggleIdeasPage:
            guard let tag = store.destination.pageTag else { return }
            touch()
            store.setPageKind(tag, to: store.page(tag)?.isIdeas == true ? .list : .ideas)

        case .makeItATask:
            guard let id = store.selectedTaskID else { return }
            touch()
            store.makeItATask(id)

        case .deletePage:
            guard let tag = store.destination.pageTag else { return }
            requestDeletePage(tag)

        case .moveSelection(let delta):
            moveSelection(by: delta)

        case .toggleComplete:
            guard let id = store.selectedTaskID, let task = store.task(id: id) else { return }
            touch()
            // In Today a row with steps ticks its next one, as its checkbox does.
            store.toggleComplete(store.tickTarget(of: task, inToday: store.destination == .today && !store.isSearching))

        case .turnIntoPage:
            guard let id = store.selectedTaskID else { return }
            touch()
            guard let tag = store.turnIntoPage(id) else { return }
            show(.page(tag))

        case .beginInlineEdit:
            beginInlineEdit()

        case .commitInlineEdit:
            commitInlineEdit()

        case .cancelInlineEdit:
            endInlineEdit()

        case .moveWithinSection(let delta):
            moveWithinSection(by: delta)

        case .deleteSelection:
            deleteSelection()

        case .undo:
            touch()
            store.undo()

        case .redo:
            touch()
            store.redo()

        case .schedule(let shortcut):
            schedule(shortcut)

        case .openDatePopover:
            guard let id = store.selectedTaskID else { return }
            openDatePopover(for: id)

        case .setDeadline:
            guard let id = store.selectedTaskID else { return }
            openDatePopover(for: id, mode: .deadline)

        case .clearDeadline:
            guard let id = store.selectedTaskID else { return }
            touch()
            store.setDeadline(id, to: nil)

        case .openNotes:
            guard let id = store.selectedTaskID else { return }
            openNotes(for: id)

        case .nudge(let days):
            guard let id = store.selectedTaskID else { return }
            touch()
            store.nudge(id, byDays: days)

        case .rollDayForward:
            // Deferred while a drag or an inline edit is open: a menu item is not a
            // reason to yank rows out from under the cursor.
            store.requestRollDayForward()

        case .clearDone:
            // The row being edited may be one of the rows about to go.
            if store.focus.editingTaskID != nil { endInlineEdit() }
            touch()
            store.clearDone()

        case .toggleShortcutSheet:
            if isShowingShortcuts { hideShortcutSheet() } else { showShortcutSheet() }

        case .showShortcutSheet:
            showShortcutSheet()

        case .hideShortcutSheet:
            hideShortcutSheet()
        }
    }

    // MARK: Reads for the views

    /// The selected task, or `nil`.
    var selectedTask: Task? {
        store.selectedTaskID.flatMap { store.task(id: $0) }
    }

    /// The live parse of whatever is in the capture field right now.
    ///
    /// Recomputed on every keystroke, which is the 4 ms budget in the performance
    /// contract. The chip resolves this through ``captureDestination(for:)``.
    var capturePreview: DueDateParse {
        let signpost = OSSignpostID(log: TickLog.signposts)
        os_signpost(.begin, log: TickLog.signposts, name: "capture.parse", signpostID: signpost)
        defer { os_signpost(.end, log: TickLog.signposts, name: "capture.parse", signpostID: signpost) }
        return store.parser.parse(captureText, now: store.now)
    }

    /// Where a capture lands: the parsed date, or, when the text named none, today, or no
    /// date at all inside a page or when it named only a deadline.
    ///
    /// A thought typed with no date into Today or Upcoming is something to do now, not
    /// something to file away; Someday is still one `X` away on the new row. One typed into
    /// a page belongs to the page and stays undated there. One with a deadline
    /// (`by friday`) shows up as the deadline nears, so it needs no day of its own.
    /// `Option-Return` takes this path too, since verbatim means "do not parse the title",
    /// not "do not schedule it".
    func captureDestination(for parse: DueDateParse) -> ResolvedDate? {
        if let resolved = parse.resolved { return resolved }
        if parse.deadline != nil { return nil }
        if case .page = store.destination { return nil }
        return ResolvedDate(date: store.calendar.startOfDay(for: store.now), hasTime: false)
    }

    /// The date the row opening the popover currently holds, in the popover's mode.
    var datePopoverValue: ResolvedDate? {
        guard let id = datePopoverTaskID, let task = store.task(id: id) else { return nil }
        switch datePopoverMode {
        case .doDay: return task.dueAt.map { ResolvedDate(date: $0, hasTime: task.dueHasTime) }
        case .deadline: return task.deadline
        }
    }

    /// `Tab` in the date popover, or a click on its Do | Due switch.
    func setDatePopoverMode(_ mode: DateMode) {
        guard datePopoverTaskID != nil else { return }
        datePopoverMode = mode
    }

    /// Resolve one of the four presets against the store's clock, so the popover can
    /// show what "next week" actually means rather than making the user guess.
    func resolvedDate(for shortcut: DateShortcut) -> Date? {
        let today = store.calendar.startOfDay(for: store.now)
        switch shortcut {
        case .today: return today
        case .tomorrow: return store.calendar.date(byAdding: .day, value: 1, to: today)
        case .thisWeekend: return store.parser.thisWeekend(from: store.now)
        case .nextWeek: return store.parser.nextWeek(from: store.now)
        case .clear: return nil
        }
    }

    /// Apply a date chosen in the popover to the row the popover belongs to: its day to do
    /// it in Do mode, its deadline in Due mode.
    func applyPopoverDate(_ resolved: ResolvedDate?) {
        guard acceptsInput, let id = datePopoverTaskID else { return }
        touch()
        switch datePopoverMode {
        case .doDay:
            if let resolved {
                store.reschedule(id, to: resolved.date, hasTime: resolved.hasTime, undoName: "Change Date")
            } else {
                store.clearDate(id)
            }
        case .deadline:
            store.setDeadline(id, to: resolved)
        }
        dismissDatePopover()
    }

    /// `Return` in the popover's text field. A phrase that says `by`, `due` or `before`
    /// sets the deadline whichever mode the popover is in; any other sets what the mode
    /// says.
    func applyPopoverPhrase(_ phrase: DatePhrase) {
        guard acceptsInput, datePopoverTaskID != nil else { return }
        if phrase.isDeadline { datePopoverMode = .deadline }
        applyPopoverDate(phrase.date)
    }

    /// Close the date popover without choosing anything: `Esc`, a click outside, or
    /// something else taking the window.
    ///
    /// Ends the `popover.open` interval if the popover never got as far as appearing, so
    /// an open that was abandoned is not measured as one that is still in flight.
    func dismissDatePopover() {
        endPopoverSignpost(abandoned: true)
        datePopoverTaskID = nil
    }

    /// `true` between opening the popover and its first appearance, while the
    /// `popover.open` interval is running.
    var isMeasuringDatePopoverOpen: Bool { popoverSignpost != nil }

    /// Open the popover for a specific row. This is what `TaskListView`'s
    /// `onRequestDatePopover` calls when the date cell is clicked.
    func requestDatePopover(for id: UUID) {
        guard acceptsInput, !isShowingShortcuts else { return }
        // A click on a date cell while the notes box is open moves on from the notes.
        closeNotes()
        store.selectedTaskID = id
        openDatePopover(for: id)
    }

    // MARK: Notes

    /// Open the notes box for a specific row: a click on the row's note icon.
    ///
    /// Any popover already open closes first, the notes box saving what it holds, and
    /// then the ordinary `Cmd-I` action runs on the row, so an open inline edit is
    /// committed and a capture is set aside exactly as the row menu would.
    func requestNotes(for id: UUID) {
        guard acceptsInput, !isShowingShortcuts else { return }
        closeNotes()
        dismissDatePopover()
        perform(.openNotes, onRow: id)
    }

    /// Close the notes box and save what it holds as one `Edit Notes` undo step.
    ///
    /// `Esc`, a click outside, `Cmd-I` on another row, Quick Capture and quitting all
    /// come here, so typed notes are never thrown away. Nothing is recorded when the
    /// text did not change. No-op when the box is closed.
    func closeNotes() {
        guard let id = notesTaskID else { return }
        let draft = notesDraft
        // A step typed into Add a step and not yet entered is kept, as typed notes are.
        if !newStepText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { commitNewStep() }
        let steps = stepDrafts
        let opened = Set(stepsAtOpen.compactMap(\.stepID))
        let changed = draft != notesAtOpen || steps != stepsAtOpen
        notesDraft = ""
        notesAtOpen = ""
        stepDrafts = []
        stepsAtOpen = []
        stepFocus = nil
        newStepText = ""
        // Saved tasks never loaded, so nothing can be written back.
        if isPersistenceReady {
            touch()
            if changed {
                store.editStepsAndNotes(of: id, steps: steps.map { .init(id: $0.stepID, title: $0.title, isDone: $0.isDone) },
                                        notes: draft, openedWith: opened)
            }
        }
        notesTaskID = nil
    }

    // MARK: Steps in the notes box

    /// `Return` in a step's line: a new empty step below it, which takes the keyboard.
    func insertStep(after line: UUID) {
        guard let index = stepDrafts.firstIndex(where: { $0.id == line }) else { return }
        let draft = StepDraft(id: UUID(), stepID: nil, title: "", isDone: false)
        stepDrafts.insert(draft, at: index + 1)
        stepFocus = .step(draft.id)
    }

    /// `Return` in the Add a step line: what it holds becomes the last step, and the line
    /// stays ready for the next.
    func commitNewStep() {
        let title = newStepText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        stepDrafts.append(StepDraft(id: UUID(), stepID: nil, title: title, isDone: false))
        newStepText = ""
    }

    /// `Backspace` in an empty step's line: the step goes and the line above takes the
    /// keyboard, or the next one when it was the first.
    func deleteEmptyStep(_ line: UUID) {
        guard let index = stepDrafts.firstIndex(where: { $0.id == line }), stepDrafts[index].title.isEmpty else { return }
        stepDrafts.remove(at: index)
        if index > 0 {
            stepFocus = .step(stepDrafts[index - 1].id)
        } else {
            stepFocus = stepDrafts.first.map { .step($0.id) } ?? .adder
        }
    }

    /// `Up` / `Down` from a line of the checklist: the line above or below, `Down` from the
    /// last step to Add a step and from there to the notes. `false` when there is nowhere
    /// to go, so the key does what it would.
    func moveStepFocus(from focus: StepFocus, by delta: Int) -> Bool {
        let lines: [StepFocus] = stepDrafts.map { .step($0.id) } + [.adder]
        guard let index = lines.firstIndex(of: focus) else { return false }
        let target = index + delta
        if target >= lines.count {
            stepFocus = nil
            notesKeyboardRequest += 1
            return true
        }
        guard target >= 0 else { return false }
        stepFocus = lines[target]
        return true
    }

    /// `Backspace` in an empty Add a step line: back to the last step, if there is one.
    func leaveEmptyAdder() -> Bool {
        guard newStepText.isEmpty, let last = stepDrafts.last else { return false }
        stepFocus = .step(last.id)
        return true
    }

    /// `Up` on the notes' first line: into the checklist's Add a step line.
    func moveUpFromNotes() {
        stepFocus = .adder
    }

    /// A click on a step's circle, or `Command-Return` in its line.
    func toggleStepDraft(_ line: UUID) {
        guard let index = stepDrafts.firstIndex(where: { $0.id == line }) else { return }
        stepDrafts[index].isDone.toggle()
    }

    /// Clicking into a line of the box hands it the keyboard; the notes take it back.
    ///
    /// Written only on a real change: a line taking the keyboard reports it from inside
    /// AppKit's hand-over, and an unchanged write would still re-render the box mid-way,
    /// sending the line to take the keyboard again before it holds it.
    func setStepFocus(_ focus: StepFocus?) {
        guard stepFocus != focus else { return }
        stepFocus = focus
    }

    // MARK: Views and tags

    /// Show one list: `Cmd-1`, `Cmd-2`, the View menu or a click in the sidebar.
    ///
    /// Whatever the window was in the middle of settles first, as a row click does: an
    /// open inline edit is committed and a popover closed, saving the notes box. A
    /// `Cmd-F` filter belongs to the list it was typed over, so moving to another list
    /// ends it; showing the list already on screen keeps it. The list takes the keyboard,
    /// and a selection the new list does not show moves to its first row.
    private func show(_ destination: Destination) {
        dropPageNaming()
        dropHeaderField()
        closeNotes()
        dismissDatePopover()
        endPageNotes()
        if store.focus.editingTaskID != nil { commitInlineEdit() }
        touch()
        if destination != store.destination {
            store.filterText = ""
            isFilterActive = false
        }
        store.destination = destination
        keepSelectionOnScreen()
        if store.focus != .capturing { transition(.focusList) }
    }

    // MARK: Pages

    /// The pages `Cmd-3` through `Cmd-9` open, in order: the first seven pages in the
    /// sidebar that have a record of their own, so a new `#tag` never moves a shortcut.
    var numberedPages: [String] {
        Array(store.sidebarPages().filter(\.hasRecord).prefix(7).map(\.tag))
    }

    /// Open the sidebar's name field for a new page or a rename, taking the keyboard.
    /// Whatever the window was in the middle of settles first.
    private func beginNaming(_ naming: PageNaming) {
        dropHeaderField()
        closeNotes()
        dismissDatePopover()
        endPageNotes()
        if store.focus.editingTaskID != nil { commitInlineEdit() }
        touch()
        isSidebarVisible = true
        switch naming {
        case .new: pageNameDraft = ""
        case .rename(let tag): pageNameDraft = store.page(tag)?.title ?? Page.displayName(title: nil, tag: tag)
        }
        pageNameRefusal = nil
        pageNaming = naming
        transition(.focusCapture)
    }

    /// Start renaming a page from its sidebar row's menu.
    func beginRenamingPage(_ tag: String) {
        guard acceptsInput, !isShowingShortcuts else { return }
        beginNaming(.rename(tag))
    }

    /// `Return` in the name field. A new page is made from the name and shown; a name a
    /// page cannot have keeps the field open and says why. A rename changes the name the
    /// page shows, never its tag.
    func commitPageName() {
        guard let naming = pageNaming else { return }
        switch naming {
        case .new:
            switch store.createPage(named: pageNameDraft) {
            case .success(let tag):
                endNaming()
                show(.page(tag))
            case .failure(let refusal):
                pageNameRefusal = refusal.message
            }
        case .rename(let tag):
            store.renamePage(tag, to: pageNameDraft)
            endNaming()
        }
    }

    /// `Esc` in the name field, or the window moving on to anything else: nothing is made
    /// or renamed, and the list takes the keyboard.
    func cancelPageName() {
        guard pageNaming != nil else { return }
        endNaming()
    }

    private func endNaming() {
        dropPageNaming()
        transition(.focusList)
    }

    // MARK: Goals and timeframes

    /// "Add goal", "Add timeframe", their Change items and the Page menu: the page
    /// header's field for it, holding the keyboard, empty to begin with.
    func beginHeaderField(_ kind: HeaderFieldKind, for tag: String) {
        guard acceptsInput, !isShowingShortcuts else { return }
        closeNotes()
        dismissDatePopover()
        endPageNotes()
        dropPageNaming()
        if store.focus.editingTaskID != nil { commitInlineEdit() }
        touch()
        headerDraft = ""
        headerRefusal = nil
        headerField = HeaderField(tag: tag, kind: kind)
        transition(.focusCapture)
    }

    /// `Return` in the header's field: a phrase that names a goal, or a timeframe, sets it
    /// as one undo step; one that names none keeps the field open and says what would.
    func commitHeaderField() {
        guard let field = headerField else { return }
        switch field.kind {
        case .goal:
            guard store.setPageGoal(field.tag, phrase: headerDraft) else {
                headerRefusal = "Try a count and a time: 12 this year, 4 this month, 10 by Nov 15."
                return
            }
        case .timeframe:
            guard store.setPageTimeframe(field.tag, phrase: headerDraft) else {
                headerRefusal = "Try a season or a month: this fall, next summer, spring 2027, by December."
                return
            }
        }
        cancelHeaderField()
    }

    /// `Esc` in the header's field, or the window moving on: nothing changes, and the list
    /// takes the keyboard.
    func cancelHeaderField() {
        guard headerField != nil else { return }
        dropHeaderField()
        transition(.focusList)
    }

    private func dropHeaderField() {
        guard headerField != nil else { return }
        headerField = nil
        headerDraft = ""
        headerRefusal = nil
    }

    /// Remove Goal in a page's header menu or the Page menu: one undo step.
    func removeGoal(of tag: String) {
        guard acceptsInput, store.page(tag)?.goal != nil else { return }
        touch()
        store.setPageGoal(tag, target: nil, start: nil, end: nil)
    }

    /// Remove Timeframe in a page's header menu or the Page menu: one undo step.
    func removeTimeframe(of tag: String) {
        guard acceptsInput, store.page(tag)?.timeframe != nil else { return }
        touch()
        store.setPageTimeframe(tag, label: nil, end: nil)
    }

    /// Close the name field, if open, leaving the keyboard to whatever takes it next.
    private func dropPageNaming() {
        guard pageNaming != nil else { return }
        pageNaming = nil
        pageNameDraft = ""
        pageNameRefusal = nil
    }

    /// Ask before Delete Page. The question names how many tasks the page holds.
    func requestDeletePage(_ tag: String) {
        guard acceptsInput, !isShowingShortcuts else { return }
        cancelPageName()
        closeNotes()
        dismissDatePopover()
        endPageNotes()
        if store.focus.editingTaskID != nil { commitInlineEdit() }
        pageToDelete = tag
    }

    /// Delete Page, confirmed: one undo step. See ``TaskStore/deletePage(_:)``.
    func confirmDeletePage() {
        guard let tag = pageToDelete else { return }
        pageToDelete = nil
        touch()
        store.deletePage(tag)
        keepSelectionOnScreen()
    }

    func cancelDeletePage() {
        pageToDelete = nil
    }

    /// The page header's notes box took the keyboard. The capture field and the name
    /// field stand aside while it holds it (see `CaptureBar`), so neither takes it back.
    func beginPageNotes() {
        guard let tag = store.destination.pageTag, acceptsInput else { return }
        // First: SwiftUI can re-render on the very next change, inside the box's own
        // `becomeFirstResponder`, and a capture field that saw the box closed would take
        // the keyboard straight back.
        isEditingPageNotes = true
        dropPageNaming()
        dropHeaderField()
        pageNotesTag = tag
        pageNotesDraft = store.page(tag)?.notes ?? ""
    }

    /// The notes box let go of the keyboard, or the window moved on: save what it holds as
    /// one undo step. Nothing is recorded when it did not change.
    func endPageNotes() {
        guard isEditingPageNotes, let tag = pageNotesTag else { return }
        isEditingPageNotes = false
        pageNotesTag = nil
        if isPersistenceReady { store.editPageNotes(tag, to: pageNotesDraft) }
        pageNotesDraft = ""
    }

    /// The notes the page header shows: the draft while it is being edited.
    func pageNotesText(for tag: String) -> String {
        isEditingPageNotes && pageNotesTag == tag ? pageNotesDraft : store.page(tag)?.notes ?? ""
    }

    /// `Return` in the search field: the results take the keyboard with the first one
    /// selected, unless a result already is, so the arrows walk them; the search stays.
    func focusSearchResults() {
        guard isFilterActive else { return }
        if store.selectedTaskID == nil { store.selectedTaskID = store.orderedTaskIDs().first }
        keepSelectionOnScreen()
        transition(.focusList)
    }

    /// A click on a row's `#tag` label: open that tag's page, ending a search. A
    /// half-typed capture is kept, and the list takes the keyboard so the arrows walk the
    /// page.
    func openPage(_ tag: String) {
        guard acceptsInput, !isShowingShortcuts else { return }
        store.filterText = ""
        isFilterActive = false
        show(.page(tag))
        transition(.focusList)
    }

    /// After the list narrows, a selected row that is no longer on screen gives way to
    /// the first row that is, so the arrows and `Space` never act on something hidden.
    private func keepSelectionOnScreen() {
        let ids = store.orderedTaskIDs()
        guard let selected = store.selectedTaskID, !ids.contains(selected) else { return }
        store.selectedTaskID = ids.first
    }

    private func openNotes(for id: UUID) {
        guard let task = store.task(id: id) else { return }
        let signpost = OSSignpostID(log: TickLog.signposts)
        notesOpen = (signpost, ContinuousClock.now)
        os_signpost(.begin, log: TickLog.signposts, name: "notes.open", signpostID: signpost)
        notesDraft = task.notes ?? ""
        notesAtOpen = notesDraft
        stepDrafts = store.steps(of: id).map { StepDraft(id: $0.id, stepID: $0.id, title: $0.title, isDone: $0.isCompleted) }
        stepsAtOpen = stepDrafts
        stepFocus = nil
        newStepText = ""
        notesTaskID = id
    }

    /// The notes box opening: from `Cmd-I` to the box's first appearance, its steps laid
    /// out. The 60 ms popover budget holds for it as for the date popover.
    private var notesOpen: (signpost: OSSignpostID, start: ContinuousClock.Instant)?

    /// How long the last notes box took to open, for the evidence that holds it to its
    /// budget.
    private(set) var lastNotesOpenDuration: Duration?

    /// Called from the notes box's `onAppear`.
    func didPresentNotes() {
        guard let open = notesOpen else { return }
        notesOpen = nil
        lastNotesOpenDuration = ContinuousClock.now - open.start
        os_signpost(.end, log: TickLog.signposts, name: "notes.open", signpostID: open.signpost)
    }

    /// Called from the popover's `onAppear`; see `docs/performance-contract.md` for
    /// the instrumentation limits.
    func didPresentDatePopover() {
        endPopoverSignpost(abandoned: false)
    }

    private func endPopoverSignpost(abandoned: Bool) {
        guard let signpost = popoverSignpost else { return }
        popoverSignpost = nil
        if abandoned {
            os_signpost(.end, log: TickLog.signposts, name: "popover.open", signpostID: signpost, "dismissed")
        } else {
            os_signpost(.end, log: TickLog.signposts, name: "popover.open", signpostID: signpost)
        }
    }

    private func openDatePopover(for id: UUID, mode: DateMode = .doDay) {
        endPopoverSignpost(abandoned: true)
        datePopoverMode = mode
        let signpost = OSSignpostID(log: TickLog.signposts)
        popoverSignpost = signpost
        os_signpost(.begin, log: TickLog.signposts, name: "popover.open", signpostID: signpost)
        datePopoverTaskID = id
    }

    // MARK: - Internals

    /// Move focus through the machine.
    private func transition(_ event: FocusEvent) {
        write(FocusMachine.next(store.focus, on: event))
    }

    /// The only writer of `store.focus`.
    ///
    /// An inline edit holds a ``TaskStore/beginInteraction()`` open so a day roll cannot
    /// yank the row out from under the cursor. Closing it lives here, in the single
    /// place focus can change, rather than in each command that happens to end an edit:
    /// `Cmd-N` mid-edit, a click on another row, `Esc`, `Return` and the menu's Edit
    /// Title item all leave `.editing` by different routes, and an interaction left open
    /// by any one of them would defer the day roll forever.
    private func write(_ next: FocusMode) {
        guard next != store.focus else { return }
        if store.focus.editingTaskID != nil, next.editingTaskID == nil {
            inlineEditText = ""
            store.endInteraction()
        }
        store.focus = next
    }

    /// Focus moved by something other than a command - a click in the list picking a row.
    /// It goes through ``write(_:)`` so it cannot strand an open edit.
    func setFocus(_ mode: FocusMode) {
        // A click on a row or the capture field moves on from the page's notes box and
        // from the sidebar's name field and a page's goal field.
        endPageNotes()
        dropPageNaming()
        dropHeaderField()
        write(mode)
    }

    /// Any real interaction dismisses the `Away N days` footer.
    private func touch() {
        store.clearAwaySummary()
    }

    private func commitCapture(verbatim: Bool) {
        let trimmed = captureText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let parse = verbatim
            ? DueDateParse.verbatim(captureText)
            : store.parser.parse(captureText, now: store.now)

        // `Return` to the new row on screen is a 16 ms budget.
        let signpost = OSSignpostID(log: TickLog.signposts)
        os_signpost(.begin, log: TickLog.signposts, name: "capture.commit", signpostID: signpost)
        defer { os_signpost(.end, log: TickLog.signposts, name: "capture.commit", signpostID: signpost) }

        touch()
        let destination = captureDestination(for: parse)
        let task = store.add(title: captureTitle(for: parse), dueAt: destination?.date, hasTime: destination?.hasTime ?? false,
                             deadline: parse.deadline)
        captureText = ""
        store.selectedTaskID = task.id
        // Return adds and keeps focus, so the next thought can go straight in.
        transition(.captureCommitted)
    }

    /// The title a capture is saved with: the parsed title, plus the page's tag when it is
    /// typed into a page and does not name it already, so it lands in the page on screen.
    func captureTitle(for parse: DueDateParse) -> String {
        guard case .page(let tag) = store.destination, !Tags.names(in: parse.title).contains(tag) else { return parse.title }
        return "\(parse.title) #\(tag)"
    }

    /// What the capture chip says: where the text lands. The day for Today and Upcoming
    /// (`Today`, `Fri`), or the deadline (`due Fri`); the page inside one (`School`), with
    /// the day or deadline when the text names one (`School · Fri`, `School · due Fri`).
    func captureChipText(for parse: DueDateParse) -> String {
        let day = parse.deadline.map { "due " + InputDateFormatting.resolved($0, now: store.now, calendar: store.calendar) }
            ?? captureDestination(for: parse).map {
                InputDateFormatting.resolved($0, now: store.now, calendar: store.calendar)
            }
        guard case .page(let tag) = store.destination else { return day ?? "" }
        let name = Page.displayName(title: store.page(tag)?.title, tag: tag)
        return day.map { "\(name) · \($0)" } ?? name
    }

    private func moveSelection(by delta: Int) {
        let ids = store.orderedTaskIDs()
        guard !ids.isEmpty else { return }
        guard let current = store.selectedTaskID, let index = ids.firstIndex(of: current) else {
            store.selectedTaskID = delta < 0 ? ids[ids.count - 1] : ids[0]
            return
        }
        let target = min(max(index + delta, 0), ids.count - 1)
        store.selectedTaskID = ids[target]
    }

    /// Run a row command on a specific row, which is what the mouse means: a double-click,
    /// or an item in the row's right-click menu.
    ///
    /// It selects the row and settles focus first, then runs the ordinary action, so the
    /// mouse and the key reach the identical state through one code path instead of the
    /// mouse writing `focus` behind the focus machine's back.
    ///
    /// - An open inline edit, on this row or another, is committed, exactly as clicking
    ///   away from it does. Typed work is never thrown away. The commit is its own undo
    ///   entry and the menu item's command the next, so the first `Cmd-Z` reverts what
    ///   the user picked from the menu and the second the title.
    /// - Edit Title on the row already being edited changes nothing: the user is already
    ///   where they asked to be, and restarting would lose the caret.
    /// - Capture focus is dismissed *without* clearing the half-typed draft.
    func perform(_ action: AppAction, onRow taskID: UUID) {
        guard acceptsInput, !isRowPopoverOpen, !isShowingShortcuts, action.requiresSelection,
              store.task(id: taskID) != nil else { return }
        if let editingID = store.focus.editingTaskID {
            if action == .beginInlineEdit, editingID == taskID { return }
            perform(.commitInlineEdit)
            store.endUndoEntry()
        }
        store.selectedTaskID = taskID
        if store.focus == .capturing { transition(.captureDismissed) }
        perform(action)
    }

    /// Start an inline edit on a specific row: a double-click, or the row menu's Edit Title.
    func beginInlineEdit(for taskID: UUID) {
        perform(.beginInlineEdit, onRow: taskID)
    }

    /// Delete a specific row: the row menu's Delete, sharing `Cmd-Delete`'s path and undo.
    func deleteTask(_ taskID: UUID) {
        perform(.deleteSelection, onRow: taskID)
    }

    /// Quick Capture: the global `Control-Option-T` and its File menu item.
    ///
    /// Settles whatever the window was in the middle of and then runs the ordinary
    /// `Cmd-N` action, so the focus machine stays the only thing that moves focus. The
    /// window itself is brought forward by ``AppEnvironment/summonQuickCapture()``; this
    /// is the part that can be tested without one.
    ///
    /// - The half-typed capture draft is kept. It is the thought the user was having.
    /// - An open inline edit is committed, not cancelled. The user may have left Tick
    ///   mid-edit minutes ago, and a global key must never throw away typed work.
    ///   Committing is one undoable command, exactly as `Return` would have been.
    /// - An open date popover is dismissed without applying anything.
    /// - An open notes box is closed, saving what it holds.
    /// - An open shortcut cheat sheet is closed: the user asked to type, not to read.
    ///   That holds even while saved tasks are still loading, when nothing else here
    ///   can run: the window comes forward regardless, and a stale sheet should not.
    /// - Pressing it again with capture already focused changes nothing.
    func summonCapture() {
        if isShowingShortcuts { hideShortcutSheet() }
        guard acceptsInput else { return }
        dismissDatePopover()
        closeNotes()
        endPageNotes()
        cancelPageName()
        pageToDelete = nil
        if store.focus.editingTaskID != nil { perform(.commitInlineEdit) }
        // A thought captured from another app lands in Today, never silently in a list
        // chosen days ago, so Today is what the window shows.
        if store.destination != .today { show(.today) }
        perform(.focusCapture)
    }

    private func beginInlineEdit() {
        guard let task = selectedTask else { return }
        inlineEditText = task.title
        // A day roll arriving mid-edit is deferred rather than yanking the row away.
        store.beginInteraction()
        transition(.beginEditing(taskID: task.id))
    }

    private func commitInlineEdit() {
        guard let id = store.focus.editingTaskID else { return }
        let text = inlineEditText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            touch()
            // Committing re-runs the parser, which is reschedule path five.
            store.editTitle(id, to: inlineEditText)
        }
        endInlineEdit()
    }

    /// Ending the edit is exactly the focus transition; `write(_:)` does the rest.
    private func endInlineEdit() {
        transition(.editingEnded)
    }

    /// `Cmd-Up` / `Cmd-Down`. The index arithmetic lives in the store, on the unfiltered
    /// section: a `Cmd-F` filter changes what is on screen, not where the row sits.
    private func moveWithinSection(by delta: Int) {
        guard let id = store.selectedTaskID else { return }
        touch()
        store.moveWithinSection(id, by: delta)
    }

    private func deleteSelection() {
        guard let id = store.selectedTaskID else { return }
        let ids = store.orderedTaskIDs()
        let index = ids.firstIndex(of: id) ?? 0

        touch()
        store.delete(id)

        // Keep the cursor where the row was, so Cmd-Delete twice deletes two neighbours.
        let remaining = store.orderedTaskIDs()
        guard !remaining.isEmpty else { return }
        store.selectedTaskID = remaining[min(index, remaining.count - 1)]
    }

    /// The sheet always opens over the list, whatever had the keyboard, and hands the
    /// keyboard back when it closes.
    ///
    /// The menu item can arrive mid-capture or mid-edit. A capture draft is kept, and
    /// closing the sheet puts the caret back in the field it came from, so the user
    /// carries on typing. An open inline edit is committed, the way clicking away from
    /// it commits, so the draft is neither lost nor left holding the day roll; there is
    /// no edit left to return to, so the list keeps the keyboard. While the sheet is
    /// open the list holds it, so `Esc` and `?` reach ``handle(_:)`` and no text field
    /// sits behind the sheet taking keys the user cannot see land.
    private func showShortcutSheet() {
        focusBeforeShortcuts = store.focus == .capturing ? .capturing : .browsing
        if store.focus.editingTaskID != nil {
            // Mid-shutdown the title cannot be saved, so the edit only ends.
            if acceptsInput { commitInlineEdit() } else { endInlineEdit() }
        }
        transition(.focusList)
        isShowingShortcuts = true
    }

    /// `Esc`, `?`, a click outside the card, or Quick Capture.
    private func hideShortcutSheet() {
        isShowingShortcuts = false
        if focusBeforeShortcuts == .capturing { transition(.focusCapture) }
        focusBeforeShortcuts = .browsing
    }

    private func schedule(_ shortcut: DateShortcut) {
        guard let id = store.selectedTaskID else { return }
        // A date key to the row settled in its new section is a 180 ms budget.
        let signpost = OSSignpostID(log: TickLog.signposts)
        os_signpost(.begin, log: TickLog.signposts, name: "date.reschedule", signpostID: signpost)
        defer { os_signpost(.end, log: TickLog.signposts, name: "date.reschedule", signpostID: signpost) }

        touch()
        guard let date = resolvedDate(for: shortcut) else {
            store.clearDate(id)
            return
        }
        // Every single-letter date lands all-day: the user named a day, not an hour.
        store.reschedule(id, to: date, hasTime: false, undoName: shortcut.undoName)
    }
}

// MARK: - SwiftUI bridge

extension KeyChord {
    /// Reduce a SwiftUI `KeyPress` to the chord the router understands.
    ///
    /// This is the only place SwiftUI's key types touch the routing layer, which is what
    /// lets the whole keyboard table be tested without a window.
    init(_ press: KeyPress) {
        let key: Key
        switch press.key {
        case .upArrow: key = .upArrow
        case .downArrow: key = .downArrow
        case .leftArrow: key = .leftArrow
        case .rightArrow: key = .rightArrow
        case .space: key = .space
        case .return: key = .return
        case .escape: key = .escape
        case .delete: key = .delete
        case .tab: key = .tab
        default: key = .character(press.key.character)
        }

        var modifiers: KeyModifiers = []
        if press.modifiers.contains(.command) { modifiers.insert(.command) }
        if press.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if press.modifiers.contains(.option) { modifiers.insert(.option) }
        if press.modifiers.contains(.control) { modifiers.insert(.control) }

        self.init(key, modifiers)
    }
}

// MARK: - The menu bar

/// The menu bar, which is how a user discovers that `M` exists.
///
/// Two deliberate rules:
///
/// - Commands driven by a bare letter (`T`, `M`, `W`, `N`, `X`, `D`) and by bare
///   `Space`, `Return` and the arrows carry **no** key equivalent. A no-modifier key
///   equivalent is matched by AppKit before the responder chain sees it, so it would
///   steal the letter from every text field in the app. Those items name their key in
///   the title instead, and the key itself is routed by ``KeyRouter``.
/// - Commands that do carry a key equivalent are disabled while the user is typing, so
///   `Cmd-Z` and `Cmd-Left` still mean text editing there. `Cmd-Delete` and the nudge
///   arrows are browsing-only; Undo and Redo are disabled mid inline edit and while the
///   capture or filter field holds text, and enabled again once it does not.
///
/// Quick Capture is the one item whose key is not Command-based. Its `Control-Option`
/// chord, the flavor's, is safe as a key equivalent because no text field types
/// anything for it. The global hot key claims the chord before any menu sees it, so the
/// key equivalent here is for display, and the item itself is the click path to the
/// same summon.
struct TickCommands: Commands {
    let controller: AppController

    /// Brings the window forward and focuses capture. See
    /// ``AppEnvironment/summonQuickCapture()``.
    let quickCapture: () -> Void

    /// The chord the File menu shows for Quick Capture, which is the one this flavor
    /// registers.
    var quickCaptureShortcut: KeyboardShortcut { controller.flavor.quickCaptureShortcut }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item("New Task", .focusCapture, key: "n")
            item("New Page", .newPage, key: "n", modifiers: [.command, .shift])
            Button("Quick Capture", action: quickCapture)
                .keyboardShortcut(quickCaptureShortcut)
        }

        CommandGroup(replacing: .undoRedo) {
            item("Undo", .undo, key: "z")
            item("Redo", .redo, key: "z", modifiers: [.command, .shift])
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            item("Search", .beginFilter, key: "f")
        }

        CommandGroup(before: .toolbar) {
            item("Today", .show(.today), key: "1")
            item("Upcoming", .show(.upcoming), key: "2")
            Divider()
            item(controller.isSidebarVisible ? "Hide Sidebar" : "Show Sidebar", .toggleSidebar, key: "s", modifiers: [.control, .command])
            Divider()
        }

        CommandMenu("Page") {
            item("Rename Page…", .renamePage)
            item("Delete Page…", .deletePage)
            Divider()
            item("Set Goal…", .editGoal)
            item("Remove Goal", .removeGoal)
            item("Set Timeframe…", .editTimeframe)
            item("Remove Timeframe", .removeTimeframe)
            Divider()
            item(controller.store.destination.pageTag.flatMap { controller.store.page($0)?.isIdeas } == true
                 ? "Use as Task List" : "Use as Ideas Page", .toggleIdeasPage)
        }

        CommandMenu("Task") {
            item("Toggle Complete  (Space)", .toggleComplete)
            item("Make it a Task", .makeItATask)
            item("Edit Title  (Return)", .beginInlineEdit)
            item("Notes…", .openNotes, key: "i")
            item("Delete Task", .deleteSelection, key: .delete)
            item("Clear Done", .clearDone)
            item("Turn into Page", .turnIntoPage)
            Divider()
            item("Move Up in Section", .moveWithinSection(delta: -1), key: .upArrow)
            item("Move Down in Section", .moveWithinSection(delta: 1), key: .downArrow)
            Divider()
            item("Select Previous  (Up)", .moveSelection(delta: -1))
            item("Select Next  (Down)", .moveSelection(delta: 1))
        }

        CommandMenu("Date") {
            ForEach(DateShortcut.allCases) { shortcut in
                item(MenuTitle.with(shortcut.title, key: shortcut.keyLabel), .schedule(shortcut))
            }
            Divider()
            item("Choose Date…  (D)", .openDatePopover)
            item("Set Deadline…", .setDeadline)
            item("Clear Deadline", .clearDeadline)
            Divider()
            item("Later by a Day", .nudge(days: 1), key: .rightArrow)
            item("Earlier by a Day", .nudge(days: -1), key: .leftArrow)
            item("Later by a Week", .nudge(days: 7), key: .rightArrow, modifiers: [.command, .shift])
            item("Earlier by a Week", .nudge(days: -7), key: .leftArrow, modifiers: [.command, .shift])
            Divider()
            item("Roll Day Forward", .rollDayForward)
        }

        // Tick ships no help book, so the default "Tick Help" item would only report
        // that none exists. The shortcut sheet is the help there is.
        CommandGroup(replacing: .help) {
            item("Keyboard Shortcuts  (?)", .showShortcutSheet)
        }
    }

    // MARK: Item builders

    /// A menu item with no key equivalent. Its title carries the key hint.
    @ViewBuilder
    private func item(_ title: String, _ action: AppAction) -> some View {
        Button(title) { controller.perform(action) }
            .disabled(!controller.canPerform(action))
    }

    /// A menu item with a Command-based key equivalent.
    @ViewBuilder
    private func item(
        _ title: String,
        _ action: AppAction,
        key: KeyEquivalent,
        modifiers: EventModifiers = .command
    ) -> some View {
        Button(title) { controller.perform(action) }
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(!controller.canPerform(action))
    }
}
