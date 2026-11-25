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
    var captureText: String = "" {
        // An emptied field starts over: a date picked for one draft is not the next one's.
        didSet { if capturePick != nil, captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { capturePick = nil } }
    }

    /// The date picked for the draft from the capture chip's date popover, which wins over
    /// what its words name, or `nil` for the words alone. See ``CapturePick``.
    private(set) var capturePick: CapturePick?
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

    /// The add row a task's `+` opened: an empty subtask row under the task's subtasks,
    /// holding the keyboard.
    struct SubtaskDraft: Equatable {
        /// The task the subtask is added to.
        let parentID: UUID
        /// The id the focus machine knows the row by while it is open
        /// (``FocusMode/editing(taskID:)``). No task has it: the row is an inline edit of a
        /// subtask not yet added, so every route that commits or ends an edit reaches it.
        let rowID: UUID
    }

    /// The open add row, or `nil`. Its draft is ``inlineEditText``, the one draft there is.
    ///
    /// Opened by ``beginAddingSubtask(to:)``, cleared by ``write(_:)`` whenever the focus
    /// leaves the edit, so no route out of it can leave the row standing.
    private(set) var subtaskDraft: SubtaskDraft?

    /// What `Cmd-Z` and `Cmd-Shift-Z` in the empty add row may take back or bring back:
    /// only subtasks added through this opening of the row, and only while the last step
    /// on the history is one of theirs. Anything older is out of the row's reach, so a
    /// `Cmd-Z` there can never reopen a task ticked off before the row opened.
    private struct AddRowHistory {
        /// Subtasks the row added, the newest on top of the undo stack, none in between.
        var undoable = 0
        /// Subtasks the row's `Cmd-Z` took back, the latest on top of the redo stack.
        var redoable = 0
        /// ``TaskStore/undoRevision`` when the counts were last true. Any other step taken,
        /// undone or redone since moves it, and the row lets the history be.
        var revision: Int
    }

    /// The open add row's own steps on the history, or `nil` before it has added any.
    /// Cleared with ``subtaskDraft``.
    private var addRowHistory: AddRowHistory?

    /// The row whose date popover is open, or `nil`.
    ///
    /// Opened by ``requestDatePopover(for:)`` and the `D` key, closed by
    /// ``dismissDatePopover()`` or by choosing a date, so the `popover.open` signpost is
    /// never left open.
    private(set) var datePopoverTaskID: UUID? {
        didSet { holdRemoteChangesWhilePopoverIsOpen() }
    }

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

    /// Whether the date popover is open on the capture chip, for the draft, rather than on
    /// a row. Opened by ``requestCaptureDatePopover()``.
    private(set) var isCaptureDatePopoverOpen = false

    /// `true` while either row popover is open. Each one owns the keyboard, so every
    /// list command waits for it to close.
    var isRowPopoverOpen: Bool { datePopoverTaskID != nil || notesTaskID != nil }

    /// `true` while any popover is open, a row's or the capture chip's, so every other
    /// command waits for it to close.
    var isPopoverOpen: Bool { isRowPopoverOpen || isCaptureDatePopoverOpen }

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

    /// `true` while a field other than the capture and search fields holds the keyboard
    /// in the capturing state: the sidebar's name field.
    var isSideFieldActive: Bool {
        pageNaming != nil || isEditingStudyLength
    }

    /// The page whose Delete Page is waiting on its confirmation.
    private(set) var pageToDelete: String?

    /// The study timer's clock, which the menu bar's label and the window's live study
    /// times keep to. Started by the app; until then a live time shows what it is when
    /// drawn.
    @ObservationIgnored let studyTicker: StudyTicker

    // MARK: The Study view's own state

    /// What the Study view's time by class covers.
    var studyRange: StudyRange = .week

    /// The day whose sessions the Study view lists, picked by a click on its line in the
    /// week's picture or on one of its sessions, or `nil` for the day it lists by itself
    /// (``shownStudyDay``).
    private(set) var studyDay: Date?

    /// The week the Study view's graphic draws, as the start of an earlier week, or `nil`
    /// for this week, which follows the clock.
    private(set) var studyWeek: Date?

    /// The session picked in the Study view's day list or the week's picture, or `nil`.
    private(set) var selectedSessionID: UUID?

    /// `true` while the quick start card's own length field holds the keyboard, which it
    /// does as the sidebar's name field does: the focus machine is capturing, so no single
    /// letter acts on the window while a length is typed.
    var isEditingStudyLength = false

    /// What is typed in the card's length field while it holds the keyboard.
    var studyLengthDraft = ""

    /// `true` once `Return` in the length field met a length it cannot read, until the
    /// text changes or the field closes, so the clock can say what it reads.
    var isStudyLengthRefused = false

    /// `true` while the clock's class picker is open, its find field holding the keyboard
    /// in a popover of its own, so no command runs on the window meanwhile.
    var isClassPickerOpen = false

    /// What is typed in the class picker's find field.
    var classPickerQuery = ""

    /// The classes the picker lists, worked out once as it opens.
    var classPickerChoices: [StudyClassChoice] = []

    /// One more each time the window's list should take the keyboard back from a popover
    /// of the window's own, which the window observes.
    var listKeyboardRequests = 0

    /// Which of the picker's matches is highlighted, which `Return` picks.
    var classPickerHighlight = 0

    /// Says a timer reached zero: the system's notifications in the app, and nothing in a
    /// test, which hands in its own.
    @ObservationIgnored let studyNotifier: any StudyNotifier

    /// Plays the sound a timer makes at zero: the system's `Glass` in the app.
    @ObservationIgnored let studySound: any StudySound

    /// `true` once this launch asked to post notifications, which it does the first time a
    /// timer starts; the system remembers the answer.
    @ObservationIgnored var hasAskedToNotify = false

    /// The session editor's draft while Edit Session… or Add Time… is open, or `nil`.
    ///
    /// Opened by ``beginEditingSession(_:)`` and ``beginAddingTime()``, closed by
    /// ``saveSessionDraft()``, ``deleteSessionInDraft()`` and ``cancelSessionDraft()``.
    /// The editor is a sheet that holds the keyboard, so every other command waits for it,
    /// and so do changes from the other Mac, as under a row's popover.
    var sessionDraft: SessionDraft? {
        didSet {
            if (oldValue == nil) != (sessionDraft == nil) { holdRemoteChangesWhilePopoverIsOpen() }
        }
    }

    /// Says `line` to VoiceOver, as the session editor says why it cannot save the moment
    /// that changes. A test listens in its place.
    @ObservationIgnored var announce: @MainActor (String) -> Void = { line in
        AccessibilityNotification.Announcement(line).post()
    }

    /// `true` while the Study view's Details are open: the totals, the week's calendar
    /// columns, time by class and every session of the week. They start closed, each
    /// launch, so the view stays simple until asked for more.
    var isStudyDetailsOpen = false

    init(store: TaskStore, flavor: AppFlavor = .standard, studyTicker: StudyTicker? = nil,
         studyNotifier: any StudyNotifier = QuietStudyNotifier(), studySound: any StudySound = QuietStudySound()) {
        self.store = store
        self.flavor = flavor
        self.studyTicker = studyTicker ?? StudyTicker(store: store)
        self.studyNotifier = studyNotifier
        self.studySound = studySound
        self.isSidebarVisible = !(store.session?.isSidebarHidden ?? false)
        store.didFinishCountdown = { [weak self] done in self?.countdownDidFinish(done) }
    }

    /// A change from the other Mac never rewrites a row under an open date popover or
    /// notes box, nor a session under its open editor: it waits until they close.
    private func holdRemoteChangesWhilePopoverIsOpen() {
        store.holdsRemoteChanges = isRowPopoverOpen || sessionDraft != nil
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
        // `Cmd-K`, Choose Class…, also closes the picker it opened.
        if action == .openClassPicker, isClassPickerOpen { return acceptsInput }
        guard acceptsInput, !isPopoverOpen, !isShowingShortcuts, pageToDelete == nil, sessionDraft == nil,
              !isClassPickerOpen, FocusMachine.allows(action, in: store.focus) else { return false }
        if action.requiresSelection && store.selectedTaskID == nil { return false }

        switch action {
        case .undo: return store.canUndo && historyBelongsToTheList(redo: false)
        case .redo: return store.canRedo && historyBelongsToTheList(redo: true)
        case .nudge: return selectedTask?.dueAt != nil && !isSubtaskSelected
        case .commitCapture:
            return !captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .clearDeadline: return selectedTask?.deadlineAt != nil && !isSubtaskSelected
        // A subtask has no date, so nothing that dates a row runs on one.
        case .schedule, .openDatePopover: return !isSubtaskSelected
        case .show(.page(let tag)): return store.takenPageTags.contains(tag)
        case .showPage(let number): return numberedPages.indices.contains(number - KeyRouter.pageNumbers.lowerBound)
        case .renamePage, .deletePage: return store.destination.pageTag != nil
        case .stopTimer: return store.studyTimer != .idle
        // The quick start card's keys, only while it is on screen: Return starts while
        // nothing runs, Space is its own button.
        case .startStudy: return isStudyViewShown && store.studyTimer == .idle
        case .toggleStudy: return isStudyViewShown
        // The class picker and the arrows between classes, only while the clock takes
        // choices; an arrow at either end of the classes lets the key through.
        case .openClassPicker: return isStudyViewShown && studyCardFace.takesChoices
        case .stepStudyClass(let delta): return isStudyViewShown && steppedStudyClass(by: delta) != nil
        // The Study view has no capture bar, so a letter typed there is nobody's.
        case .typeIntoCapture: return !isCaptureBarHidden
        // The Study view's arrows and fold, only while it is on screen, as its own
        // controls are; neither arrow steps past today or this week.
        case .stepStudyWeek(let delta): return isStudyViewShown && (delta < 0 || canStepStudyWeekForward)
        case .toggleStudyDetails: return isStudyViewShown
        // The picked session, only while the Study view shows it; time can be added from
        // anywhere.
        case .deleteStudySession, .editStudySession: return isStudyViewShown && pickedSession != nil
        // Search results come from every list, in no order of the user's to change.
        case .moveWithinSection: return !store.isSearching
        default: return true
        }
    }

    /// The sheet is read-only, so it does not wait for storage: a user can read the
    /// shortcuts while saved tasks are still loading. It never stacks on a row popover,
    /// which already owns the keyboard.
    private func canPerformShortcutSheet(_ action: AppAction) -> Bool {
        guard !isPopoverOpen, sessionDraft == nil, FocusMachine.allows(action, in: store.focus) else { return false }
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
    private func historyBelongsToTheList(redo: Bool) -> Bool {
        switch store.focus {
        case .browsing: return true
        // A title being typed owns the key. The empty add row has no text to undo, as the
        // empty capture bar has none, but it reaches only its own subtasks: `Cmd-Z` takes
        // back the one just added and the row stays open for the next, and once they are
        // all taken back, or anything else is the history's last step, the key is the
        // field's.
        case .editing(let id):
            guard id == subtaskDraft?.rowID, inlineEditText.isEmpty,
                  let history = addRowHistory, history.revision == store.undoRevision else { return false }
            return redo ? history.redoable > 0 : history.undoable > 0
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
        // Anything else the window is asked to do moves on from the sidebar's name field,
        // which keeps nothing; the sidebar's own toggle and the study timer, which change
        // nothing in the window, leave it open.
        if ![.toggleSidebar, .toggleTimer, .stopTimer].contains(action) {
            cancelPageName()
            cancelStudyLength()
        }

        switch action {
        case .focusCapture:
            // The Study view has no capture bar: `Cmd-N` there shows the Inbox, where an
            // undated task lands, with the field ready, as Quick Capture does.
            if isCaptureBarHidden { show(.inbox) }
            // `Cmd-N` or a click into the field moves on from an open edit, which keeps
            // what was typed, as a click on another row does.
            finishInlineEdit()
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
            finishInlineEdit()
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
            show(.page(numberedPages[number - KeyRouter.pageNumbers.lowerBound]))

        case .newPage:
            beginNaming(.new)

        case .renamePage:
            guard let tag = store.destination.pageTag else { return }
            beginNaming(.rename(tag))

        case .deletePage:
            guard let tag = store.destination.pageTag else { return }
            requestDeletePage(tag)

        case .moveSelection(let delta):
            moveSelection(by: delta)

        case .toggleComplete:
            guard let id = store.selectedTaskID else { return }
            touch()
            // A task's own row ticks the task; a subtask's row ticks the subtask, the last
            // open one ticking off its task as well.
            store.toggleComplete(id)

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
            noteAddRowReplay(undid: true)

        case .redo:
            touch()
            store.redo()
            noteAddRowReplay(undid: false)

        case .schedule(let shortcut):
            schedule(shortcut)

        case .openDatePopover:
            guard let id = store.selectedTaskID else { return }
            openDatePopover(for: id)

        case .clearDeadline:
            guard let id = store.selectedTaskID else { return }
            touch()
            store.setDeadline(id, to: nil)

        case .openNotes:
            guard let task = selectedTask else { return }
            // A subtask has no notes of its own: `Cmd-I` on one opens its task's.
            openNotes(for: store.isSubtask(task) ? task.parentID ?? task.id : task.id)

        case .nudge(let days):
            guard let id = store.selectedTaskID else { return }
            touch()
            store.nudge(id, byDays: days)

        case .rollDayForward:
            // Deferred while a drag or an inline edit is open: a menu item is not a
            // reason to yank rows out from under the cursor.
            store.requestRollDayForward()

        case .toggleTimer:
            touch()
            toggleTimer()

        case .startStudy:
            touch()
            startStudySetup()

        case .toggleStudy:
            touch()
            switch store.studyTimer {
            case .idle: startStudySetup()
            case .running: store.stopTimer()
            }


        case .openClassPicker:
            toggleClassPicker()

        case .stepStudyClass(let delta):
            touch()
            stepStudyClass(by: delta)

        case .stepStudyWeek(let delta):
            stepStudyWeek(by: delta)

        case .toggleStudyDetails:
            toggleStudyDetails()

        case .deleteStudySession:
            guard let session = pickedSession else { return }
            touch()
            store.deleteSession(session.id)
            letGoOfSession(session.id)

        case .editStudySession:
            guard let session = pickedSession else { return }
            beginEditingSession(session)

        case .addStudyTime:
            beginAddingTime()

        case .stopTimer:
            touch()
            store.stopTimer()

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

    /// `true` when the selected row is a subtask under its task.
    var isSubtaskSelected: Bool {
        selectedTask.map(store.isSubtask) ?? false
    }

    /// The live parse of whatever is in the capture field right now, with the date picked
    /// from the chip in place of the one its words name (``picked(_:)``).
    ///
    /// Recomputed on every keystroke, which is the 4 ms budget in the performance
    /// contract. The chip says where it lands through ``captureChipText(for:)``.
    var capturePreview: DueDateParse {
        let signpost = OSSignpostID(log: TickLog.signposts)
        os_signpost(.begin, log: TickLog.signposts, name: "capture.parse", signpostID: signpost)
        defer { os_signpost(.end, log: TickLog.signposts, name: "capture.parse", signpostID: signpost) }
        return picked(store.parser.parse(captureText, now: store.now))
    }

    /// `parse` with the date picked from the capture chip in place of its own. The title
    /// is the parse's either way, so date words typed as well still come out of it.
    ///
    /// A day picked past the deadline the words name moves the deadline to it, as a day
    /// given to a task does (``TaskStore/movedDeadline(_:givenDay:)``).
    func picked(_ parse: DueDateParse) -> DueDateParse {
        var parse = parse
        switch capturePick {
        case nil:
            break
        case .day(let day):
            parse.deadline = store.movedDeadline(parse.deadline, givenDay: day.date) ?? parse.deadline
            parse.dueAt = day.date
            parse.hasTime = day.hasTime
        case .deadline(let deadline):
            parse.deadline = deadline
        case .noDate:
            parse.dueAt = nil
            parse.hasTime = false
            parse.deadline = nil
        }
        return parse
    }

    /// The task the date popover is open on, or `nil`.
    var datePopoverTask: Task? {
        datePopoverTaskID.flatMap { store.task(id: $0) }
    }

    /// The day to do what the popover is open on: what its grid fills. For the capture
    /// chip, the day the draft would be added with.
    var datePopoverDay: ResolvedDate? {
        if isCaptureDatePopoverOpen {
            let day = captureDay(for: capturePreview)
            return day.date.map { ResolvedDate(date: $0, hasTime: day.hasTime) }
        }
        guard let task = datePopoverTask, let dueAt = task.dueAt else { return nil }
        return ResolvedDate(date: dueAt, hasTime: task.dueHasTime)
    }

    /// The deadline of what the popover is open on: the task's, or the draft's.
    var datePopoverDeadline: ResolvedDate? {
        isCaptureDatePopoverOpen ? capturePreview.deadline : datePopoverTask?.deadline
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

    /// One of the popover's four presets: the day to do the task, all day.
    func applyPopoverPreset(_ shortcut: DateShortcut) {
        guard let date = resolvedDate(for: shortcut) else { return }
        applyPopoverDay(ResolvedDate(date: date, hasTime: false))
    }

    /// The popover's field, read with the same parser as capture: what `Return` would
    /// set, or `nil` when the words name no date.
    func popoverPhrase(for text: String) -> DatePhrase? {
        store.parser.parsePhrase(text, now: store.now)
    }

    /// What `Return` would set for `phrase`, in the words of the sentence on top: the
    /// deadline it names, or the day it names and the deadline that day would move.
    func popoverSentence(for phrase: DatePhrase) -> String {
        let moved = store.movedDeadline(datePopoverDeadline, givenDay: phrase.date.date)
        return DateColumn.sentence(day: phrase.isDeadline ? nil : phrase.date,
                                   deadline: phrase.isDeadline ? phrase.date : moved,
                                   now: store.now, calendar: store.calendar)
    }

    /// A preset or a day in the popover's grid: the day to do the task. The deadline stays
    /// unless the day is past it, when it moves to the day.
    func applyPopoverDay(_ resolved: ResolvedDate) {
        guard acceptsInput else { return }
        if isCaptureDatePopoverOpen { return pickForCapture(.day(resolved)) }
        guard let id = datePopoverTaskID else { return }
        touch()
        store.reschedule(id, to: resolved.date, hasTime: resolved.hasTime, undoName: "Change Date")
        dismissDatePopover()
    }

    /// `Return` in the popover's text field, which reads the words as capture does: a
    /// phrase that says `by`, `due` or `before` sets the deadline and leaves the day to do
    /// it; any other sets the day and leaves the deadline, unless the day is past it.
    func applyPopoverPhrase(_ phrase: DatePhrase) {
        guard acceptsInput else { return }
        guard phrase.isDeadline else { return applyPopoverDay(phrase.date) }
        if isCaptureDatePopoverOpen { return pickForCapture(.deadline(phrase.date)) }
        guard let id = datePopoverTaskID else { return }
        touch()
        store.setDeadline(id, to: phrase.date)
        dismissDatePopover()
    }

    /// The popover's No Date: takes away the day and the deadline, as one undo step.
    func clearPopoverDates() {
        guard acceptsInput else { return }
        if isCaptureDatePopoverOpen { return pickForCapture(.noDate) }
        guard let id = datePopoverTaskID else { return }
        touch()
        store.clearDayAndDeadline(id)
        dismissDatePopover()
    }

    /// A choice in the capture chip's popover: the draft's date, until the field is
    /// emptied. Nothing is added; `Return` in the field still does that.
    private func pickForCapture(_ pick: CapturePick) {
        touch()
        capturePick = pick
        dismissDatePopover()
    }

    /// Open the date popover on the capture chip, for the draft: a click on the chip.
    ///
    /// The keyboard stays with the capture field's draft: a popover on a row closes first,
    /// as do the notes and an inline edit, keeping what was typed in each.
    func requestCaptureDatePopover() {
        guard acceptsInput, !isShowingShortcuts, !isCaptureBarHidden,
              !captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        closeNotes()
        dismissDatePopover()
        if store.focus.editingTaskID != nil {
            finishInlineEdit()
            store.endUndoEntry()
        }
        transition(.focusCapture)
        beginPopoverSignpost()
        isCaptureDatePopoverOpen = true
    }

    /// Close the date popover without choosing anything: `Esc`, a click outside, or
    /// something else taking the window.
    ///
    /// Ends the `popover.open` interval if the popover never got as far as appearing, so
    /// an open that was abandoned is not measured as one that is still in flight.
    func dismissDatePopover() {
        endPopoverSignpost(abandoned: true)
        if isCaptureDatePopoverOpen {
            // The capture field never gave up the window's keyboard, so it has it back.
            isCaptureDatePopoverOpen = false
            return
        }
        guard datePopoverTaskID != nil else { return }
        datePopoverTaskID = nil
        // The list takes the keyboard back from the popover, which had it while open:
        // without this every key after the popover closed went nowhere.
        listKeyboardRequests &+= 1
    }

    /// Close the date popover if it is still open on `id`: SwiftUI's report that the
    /// popover on that row was dismissed. See ``RowPopoverPresenter/close``.
    func dismissDatePopover(on id: UUID) {
        guard datePopoverTaskID == id else { return }
        dismissDatePopover()
    }

    /// `true` between opening the popover and its first appearance, while the
    /// `popover.open` interval is running.
    var isMeasuringDatePopoverOpen: Bool { popoverSignpost != nil }

    /// Open the popover for a specific row. This is what `TaskListView`'s
    /// `onRequestDatePopover` calls when the date cell is clicked.
    func requestDatePopover(for id: UUID) {
        guard acceptsInput, !isShowingShortcuts else { return }
        // A click on a date cell while the notes box is open moves on from the notes, and
        // from an open edit, keeping what was typed.
        closeNotes()
        if store.focus.editingTaskID != nil {
            finishInlineEdit()
            store.endUndoEntry()
        }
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

    /// Close the notes box if it is still open on `id`: SwiftUI's report that the box on
    /// that row was dismissed. See ``RowPopoverPresenter/close``.
    func closeNotes(on id: UUID) {
        guard notesTaskID == id else { return }
        closeNotes()
    }

    /// Close the notes box and save what it holds as one `Edit Notes` undo step.
    ///
    /// `Esc`, a click outside, `Cmd-I` on another row, Quick Capture and quitting all
    /// come here, so typed notes are never thrown away. Nothing is recorded when the
    /// text did not change. No-op when the box is closed.
    func closeNotes() {
        guard let id = notesTaskID else { return }
        let draft = notesDraft
        let changed = draft != notesAtOpen
        notesDraft = ""
        notesAtOpen = ""
        // Saved tasks never loaded, so nothing can be written back.
        if isPersistenceReady {
            touch()
            if changed { store.editNotes(id, to: draft) }
        }
        notesTaskID = nil
        // As the date popover's (``dismissDatePopover()``).
        listKeyboardRequests &+= 1
    }

    // MARK: Views and tags

    /// Show one list: `Cmd-1` to `Cmd-9`, the View menu or a click in the sidebar.
    ///
    /// Whatever the window was in the middle of settles first, as a row click does: an
    /// open inline edit is committed and a popover closed, saving the notes box. A
    /// `Cmd-F` filter belongs to the list it was typed over, so moving to another list
    /// ends it; showing the list already on screen keeps it. The list takes the keyboard,
    /// and a selection the new list does not show moves to its first row.
    private func show(_ destination: Destination) {
        dropPageNaming()
        dropStudyLength()
        closeClassPicker()
        closeNotes()
        dismissDatePopover()
        finishInlineEdit()
        touch()
        if destination != store.destination {
            store.filterText = ""
            isFilterActive = false
            // The Study view opens on today and this week, with nothing picked.
            if destination == .study { resetStudyView() }
        }
        store.showList(destination)
        // The Study view has no capture bar, so the list takes the keyboard there whatever
        // held it, and `Return` and `Space` reach the quick start card.
        if store.focus != .capturing || isCaptureBarHidden { transition(.focusList) }
    }

    // MARK: The study timer

    /// `Shift-Cmd-T` and Study ▸ Start Timer… or Stop Timer: while idle, show the Study
    /// view with its quick start card ready, so `Return` starts the remembered setup; stop
    /// the timer while it runs.
    ///
    /// Running, it leaves whatever the window is in the middle of as it is, an edit or a
    /// capture draft included, since it changes nothing in the list. Idle, it moves on as
    /// showing any list does.
    private func toggleTimer() {
        switch store.studyTimer {
        case .idle: show(.study)
        case .running: store.stopTimer()
        }
    }

    /// The name Study ▸ Start Timer… or Stop Timer has now, for what `Shift-Cmd-T` does:
    /// idle, it opens the card, so it ends in an ellipsis.
    var timerToggleTitle: String {
        switch store.studyTimer {
        case .idle: "Start Timer…"
        case .running: "Stop Timer"
        }
    }

    /// What a page header's timer button does for `tag` now.
    enum PageTimerButton: Equatable {
        /// Start a stopwatch on the page's class.
        case start
        /// Stop the page's session, which is running.
        case stop
    }

    /// What `tag`'s header button does now: stop while this Mac times the page, and start
    /// it otherwise, even while another class runs, which Start ends first.
    func pageTimerButton(for tag: String) -> PageTimerButton {
        switch store.studyTimer {
        case .running(let session) where session.pageTag == tag: .stop
        default: .start
        }
    }

    /// A click on a page header's timer button: Stop when the timer is on the page, else a
    /// stopwatch on the page. One undo step, as from the menu bar; nothing happens while
    /// Tick cannot take input.
    func pressPageTimer(_ tag: String) {
        guard acceptsInput, !isShowingShortcuts, Tags.isName(tag) else { return }
        touch()
        switch pageTimerButton(for: tag) {
        case .stop: store.stopTimer()
        case .start: startStopwatch(page: tag)
        }
    }

    /// `Open Study…` in the menu bar: the Study view with its card ready and the list
    /// holding the keyboard, whatever the window was in the middle of settling first, as
    /// Quick Capture's summon does.
    func summonStudy() {
        if isShowingShortcuts { hideShortcutSheet() }
        guard acceptsInput else { return }
        dismissDatePopover()
        closeNotes()
        cancelPageName()
        pageToDelete = nil
        finishInlineEdit()
        show(.study)
    }

    // MARK: The Study view

    /// What the Study view's time by class covers: this week, this month or all time.
    enum StudyRange: CaseIterable, Hashable {
        case week, month, allTime

        /// The name the period picker shows.
        var title: String {
            switch self {
            case .week: "Week"
            case .month: "Month"
            case .allTime: "All Time"
            }
        }

        /// The period at `now`.
        func period(at now: Date) -> StudyPeriod {
            switch self {
            case .week: .week(containing: now)
            case .month: .month(containing: now)
            case .allTime: .allTime
            }
        }
    }

    /// Read by a view that shows a live study time to the minute, so it redraws once a
    /// minute of this Mac's running session (``StudyTicker/minute``), and with nothing
    /// else: an idle timer changes no total, so nothing redraws for it.
    var studyClock: Void {
        if store.runningSession != nil { _ = studyTicker.minute }
    }

    /// `true` while the Study view is on screen: its destination, with no search showing
    /// tasks in its place.
    var isStudyViewShown: Bool {
        store.destination == .study && !store.isSearching
    }

    /// An instant in the day the Study view lists under the week's picture: the day picked
    /// in the week shown, else today while the week shown is this one, else the latest day
    /// of the week shown with study, else its Sunday.
    var shownStudyDay: Date {
        let calendar = store.calendar
        let week = StudyPeriod.week(containing: shownStudyWeek).interval(in: calendar)
            ?? DateInterval(start: shownStudyWeek, duration: 0)
        // Half open: the next Monday's midnight is the next week's.
        func inWeek(_ date: Date) -> Bool { week.start <= date && date < week.end }
        if let studyDay, inWeek(studyDay), studyDay <= store.now { return studyDay }
        if inWeek(store.now) { return store.now }
        let latest = store.studyWeek(containing: shownStudyWeek).days.last { !$0.blocks.isEmpty }
        return latest?.interval.start ?? week.end.addingTimeInterval(-1)
    }

    /// An instant in the week the graphic draws: this week, or the earlier one chosen,
    /// which is this week again once the clock was set back past it.
    var shownStudyWeek: Date { earlierStudyWeek ?? store.now }

    /// `true` while the graphic draws an earlier week.
    var canStepStudyWeekForward: Bool { earlierStudyWeek != nil }

    /// ``studyWeek`` while it is before this week.
    private var earlierStudyWeek: Date? {
        guard let studyWeek, let thisWeek = StudyPeriod.week(containing: store.now).interval(in: store.calendar) else { return nil }
        return studyWeek < thisWeek.start ? studyWeek : nil
    }

    /// A click on a day's line in the week's picture: its sessions are the ones listed
    /// under it. A picked session is let go, since the list it was in is gone.
    func showStudyDay(_ day: Date) {
        let start = store.calendar.startOfDay(for: day)
        guard start <= store.now else { return }
        if studyDay != start { selectedSessionID = nil }
        studyDay = start
    }

    /// Step the week shown `delta` weeks, Monday to Sunday, never past this week. The day
    /// listed goes back to the week's own.
    func stepStudyWeek(by delta: Int) {
        studyWeek = Self.studyStep(from: shownStudyWeek, by: delta, of: .weekOfYear, now: store.now, calendar: store.calendar)
        studyDay = nil
        selectedSessionID = nil
    }

    /// The week header's This Week.
    func showThisStudyWeek() {
        studyWeek = nil
        studyDay = nil
        selectedSessionID = nil
    }

    /// A click on a session's block or its row: the week holding `day`, the day it sits
    /// on, is shown, its day listed, and the session picked there.
    func selectStudySession(_ id: UUID, on day: Date) {
        let calendar = store.calendar
        let thisWeek = StudyPeriod.week(containing: store.now).interval(in: calendar)
        studyWeek = thisWeek?.contains(day) == true ? nil : day
        studyDay = calendar.startOfDay(for: day)
        selectedSessionID = id
    }

    /// The session picked in the day list or the week's picture, while it is still here.
    var pickedSession: StudySession? {
        selectedSessionID.flatMap { store.sessions[$0] }
    }

    /// Let go of `id` if it is the session picked, as when it is deleted.
    func letGoOfSession(_ id: UUID) {
        if selectedSessionID == id { selectedSessionID = nil }
    }

    /// A session's right-click Edit Session… or Delete Session, in the day list or the
    /// week's picture: pick the session on `day`, as a click would, then run the ordinary
    /// action, so the menu and the key share one path. A capture draft is kept and the
    /// list takes the keyboard, as a row's menu does.
    func perform(_ action: AppAction, onSession id: UUID, on day: Date) {
        guard [.editStudySession, .deleteStudySession].contains(action), acceptsInput, !isShowingShortcuts,
              sessionDraft == nil, store.sessions[id] != nil else { return }
        cancelPageName()
        cancelStudyLength()
        if store.focus == .capturing { transition(.captureDismissed) }
        selectStudySession(id, on: day)
        perform(action)
    }

    /// Open or close the Study view's Details.
    func toggleStudyDetails() {
        isStudyDetailsOpen.toggle()
    }

    /// Today, this week and nothing picked, as the Study view opens.
    private func resetStudyView() {
        studyDay = nil
        studyWeek = nil
        selectedSessionID = nil
    }

    /// The start of the `component` (a day or a Monday-first week) `delta` steps from the
    /// one holding `date`, or `nil` once that reaches the one holding `now`.
    static func studyStep(from date: Date, by delta: Int, of component: Calendar.Component, now: Date, calendar: Calendar) -> Date? {
        var calendar = calendar
        calendar.firstWeekday = 2
        guard let start = calendar.dateInterval(of: component, for: date)?.start,
              let moved = calendar.date(byAdding: component, value: delta, to: start),
              let current = calendar.dateInterval(of: component, for: now)?.start else { return nil }
        // A step is a calendar step, so a DST day moves by its own 23 or 25 hours.
        let target = calendar.dateInterval(of: component, for: moved)?.start ?? moved
        return target >= current ? nil : target
    }

    // MARK: Pages

    /// The pages `Cmd-4` through `Cmd-9` open, in order: the first six pages in the
    /// sidebar that have a record of their own, so a new `#tag` never moves a shortcut.
    var numberedPages: [String] {
        Array(store.sidebarPages().filter(\.hasRecord).prefix(KeyRouter.pageNumbers.count).map(\.tag))
    }

    /// Open the sidebar's name field for a new page or a rename, taking the keyboard.
    /// Whatever the window was in the middle of settles first.
    private func beginNaming(_ naming: PageNaming) {
        closeNotes()
        dismissDatePopover()
        finishInlineEdit()
        touch()
        isSidebarVisible = true
        switch naming {
        case .new: pageNameDraft = ""
        case .rename(let tag): pageNameDraft = store.pageName(tag)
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

    /// Close the name field, if open, leaving the keyboard to whatever takes it next.
    private func dropPageNaming() {
        guard pageNaming != nil else { return }
        pageNaming = nil
        pageNameDraft = ""
        pageNameRefusal = nil
    }

    /// A colour from the page's Color menu.
    func setTagColor(_ tag: String, to slot: Int) {
        guard acceptsInput, !isShowingShortcuts else { return }
        touch()
        store.setTagColor(tag, to: slot)
    }

    /// Ask before Delete Page. The question names how many tasks the page holds.
    func requestDeletePage(_ tag: String) {
        guard acceptsInput, !isShowingShortcuts else { return }
        cancelPageName()
        closeNotes()
        dismissDatePopover()
        finishInlineEdit()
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
        notesTaskID = id
    }

    /// The notes box opening: from `Cmd-I` to the box's first appearance. The 60 ms
    /// popover budget holds for it as for the date popover.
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

    private func openDatePopover(for id: UUID) {
        beginPopoverSignpost()
        // One popover at a time: a row's date takes over from the chip's.
        isCaptureDatePopoverOpen = false
        datePopoverTaskID = id
    }

    private func beginPopoverSignpost() {
        endPopoverSignpost(abandoned: true)
        let signpost = OSSignpostID(log: TickLog.signposts)
        popoverSignpost = signpost
        os_signpost(.begin, log: TickLog.signposts, name: "popover.open", signpostID: signpost)
    }

    // MARK: - Internals

    /// Move focus through the machine.
    private func transition(_ event: FocusEvent) {
        write(FocusMachine.next(store.focus, on: event))
    }

    /// Hand the keyboard to a field of the window's own, as the sidebar's name field and
    /// the quick start card's length field take it.
    func transitionToCapture() {
        transition(.focusCapture)
    }

    /// Hand the keyboard to the list.
    func focusTheList() {
        transition(.focusList)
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
        // The quick start card's length field holds the keyboard only while capturing, so
        // it closes whenever the keyboard goes anywhere else.
        if next != .capturing { dropStudyLength() }
        if store.focus.editingTaskID != nil, next.editingTaskID == nil {
            inlineEditText = ""
            subtaskDraft = nil
            addRowHistory = nil
            store.endInteraction()
        }
        store.focus = next
    }

    /// Focus moved by something other than a command - a click in the list picking a row.
    /// It goes through ``write(_:)`` so it cannot strand an open edit.
    func setFocus(_ mode: FocusMode) {
        // A click on a row or the capture field moves on from the sidebar's name field.
        dropPageNaming()
        write(mode)
    }

    /// Any real interaction dismisses the `Away N days` footer.
    func touch() {
        store.clearAwaySummary()
    }

    private func commitCapture(verbatim: Bool) {
        let trimmed = captureText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // A date picked from the chip is no word, so it holds for a verbatim capture too.
        let parse = picked(verbatim
            ? DueDateParse.verbatim(captureText)
            : store.parser.parse(captureText, now: store.now))

        // `Return` to the new row on screen is a 16 ms budget.
        let signpost = OSSignpostID(log: TickLog.signposts)
        os_signpost(.begin, log: TickLog.signposts, name: "capture.commit", signpostID: signpost)
        defer { os_signpost(.end, log: TickLog.signposts, name: "capture.commit", signpostID: signpost) }

        touch()
        let day = captureDay(for: parse)
        let task = store.add(title: captureTitle(for: parse), dueAt: day.date, hasTime: day.hasTime,
                             deadline: parse.deadline)
        captureText = ""
        // The new row is selected where the list shows it. A capture that lands in another
        // list leaves the selection alone, so no key ever acts on a row that is not on
        // screen; the chip said where it went, and the sidebar counts it there.
        if store.group(of: task) != nil { store.selectedTaskID = task.id }
        // Return adds and keeps focus, so the next thought can go straight in.
        transition(.captureCommitted)
    }

    /// The day a capture is saved with: the one its words name; with no date words at all,
    /// today while Today is on screen, so it lands where it was typed, and none anywhere
    /// else, so it lands under the Inbox's No date, and in its page when it has a tag.
    /// `Option-Return` reads no words, so a verbatim capture is dated as one with no date
    /// words: today in Today, none anywhere else. No Date picked from the chip means none,
    /// in Today as well.
    func captureDay(for parse: DueDateParse) -> (date: Date?, hasTime: Bool) {
        if let day = parse.dueAt { return (day, parse.hasTime) }
        guard store.destination == .today, parse.deadline == nil, capturePick != .noDate else { return (nil, false) }
        return (store.calendar.startOfDay(for: store.now), false)
    }

    /// The title a capture is saved with: the parsed title, plus the page's tag when it is
    /// typed into a page and does not name it already, so it lands in the page on screen.
    func captureTitle(for parse: DueDateParse) -> String {
        guard case .page(let tag) = store.destination, !Tags.names(in: parse.title).contains(tag) else { return parse.title }
        return "\(parse.title) #\(tag)"
    }

    /// What the capture chip says: where the text lands. Outside a page, the day its words
    /// name (`Today`, `Fri`) or the deadline (`due Fri`), `Today` for text with no date words
    /// in Today, and with neither, the page its tag files it into (`School`), else `No date`
    /// in the Inbox, the group it lands in there, and `Inbox` from the Study view. Inside a
    /// page, the page, with the day or deadline when the text names one (`School · Fri`,
    /// `School · due Fri`).
    func captureChip(for parse: DueDateParse) -> CaptureChip {
        let captured = captureDay(for: parse)
        let day = parse.deadline.map { "due " + InputDateFormatting.resolved($0, now: store.now, calendar: store.calendar) }
            ?? captured.date.map { InputDateFormatting.resolved(ResolvedDate(date: $0, hasTime: captured.hasTime), now: store.now,
                                                                 calendar: store.calendar) }
        let tag = store.destination.pageTag ?? Tags.names(in: parse.title).first
        guard let tag else {
            guard day == nil else { return CaptureChip(place: nil, day: day) }
            return CaptureChip(place: store.destination == .inbox ? ListGroup.noDate.title : "Inbox", day: nil)
        }
        // As the field writes the tag: once added, the task is the newest to write it, so
        // that is what the page will be called.
        let typed = Tags.occurrences(in: parse.title).first { $0.name == tag }?.spelling
        let name = typed.map { Page.displayName(title: store.page(tag)?.title, tag: tag, spelling: $0) } ?? store.pageName(tag)
        guard store.destination.pageTag != nil, let day else {
            return day.map { CaptureChip(place: nil, day: $0) } ?? CaptureChip(place: name, day: nil)
        }
        return CaptureChip(place: name, day: day)
    }

    /// The capture chip's words as one line. See ``captureChip(for:)``.
    func captureChipText(for parse: DueDateParse) -> String {
        captureChip(for: parse).text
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
    /// - Settling the edit lets in changes from the other Mac that waited for it, so the
    ///   row may be gone, or Complete may now be on a task already ticked off there: then
    ///   the item does nothing rather than act on a row the user no longer sees.
    func perform(_ action: AppAction, onRow taskID: UUID) {
        guard acceptsInput, !isPopoverOpen, !isShowingShortcuts, action.requiresSelection,
              let shown = store.task(id: taskID) else { return }
        if let editingID = store.focus.editingTaskID {
            if action == .beginInlineEdit, editingID == taskID { return }
            finishInlineEdit()
            store.endUndoEntry()
            guard let settled = store.task(id: taskID),
                  action != .toggleComplete || settled.isCompleted == shown.isCompleted else { return }
        }
        store.selectedTaskID = taskID
        if store.focus == .capturing { transition(.captureDismissed) }
        perform(action)
    }

    /// A click on a row's checkbox, a task's or a subtask's: tick the row off. A list shows
    /// only open rows, so a checkbox only ever ticks off.
    ///
    /// It moves on from an open edit first, as a click on a row does, so what was typed is
    /// kept: a title, or the add row's draft as a subtask, added before the tick lands, so
    /// nothing is ever added to a task already ticked off. The tick is an undo step of its
    /// own. The add row therefore closes whenever a checkbox is clicked, its own task's and
    /// the one of a last open subtask that ticks off its task included, so it never stays
    /// open under a task that has been ticked off.
    ///
    /// Changes from the other Mac wait while an edit is open, and settling it lets them in.
    /// When they have already ticked the task off there, or deleted the row, the click does
    /// nothing: a click that meant "done" never reopens a task.
    ///
    /// While Tick takes no input (``acceptsInput`` is `false`: the saved tasks are still
    /// loading or could not be, or Tick is quitting) the click does nothing at all: it
    /// ticks nothing off, and does not move on from an open edit, whose draft waits for a
    /// click that counts, as every other command waits.
    ///
    /// The row leaves the list, and when it held the selection the store moves it to the
    /// row that takes its place (``TaskStore/keepingSelectionOnScreen(_:)``).
    func tickOff(_ id: UUID) {
        guard acceptsInput else { return }
        touch()
        if store.focus.editingTaskID != nil {
            finishInlineEdit()
            store.endUndoEntry()
        }
        guard store.task(id: id)?.isCompleted == false else { return }
        store.toggleComplete(id)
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
        cancelPageName()
        pageToDelete = nil
        finishInlineEdit()
        // A thought captured from another app with no date lands in the Inbox, never
        // silently in a page chosen days ago, so the Inbox is what the window shows.
        if store.destination != .inbox { show(.inbox) }
        perform(.focusCapture)
    }

    private func beginInlineEdit() {
        guard let task = selectedTask else { return }
        inlineEditText = task.title
        // A day roll arriving mid-edit is deferred rather than yanking the row away.
        store.beginInteraction()
        transition(.beginEditing(taskID: task.id))
    }

    /// `Return` in an edit. In the add row it adds the subtask and leaves the row open,
    /// empty, for the next; on an empty row it closes it.
    private func commitInlineEdit() {
        guard let id = store.focus.editingTaskID else { return }
        if let draft = subtaskDraft, draft.rowID == id {
            return addSubtask(from: draft, keepingTheRowOpen: true)
        }
        let text = inlineEditText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            touch()
            // Committing re-runs the parser, which is reschedule path five.
            store.editTitle(id, to: inlineEditText)
        }
        endInlineEdit()
    }

    /// The window moving on from an open edit: a click on another row or another `+`,
    /// another list, the capture field, a menu. What was typed is kept, as a title or, in
    /// the add row, as a subtask, and the edit ends. No-op with no edit open.
    func finishInlineEdit() {
        guard let id = store.focus.editingTaskID else { return }
        if let draft = subtaskDraft, draft.rowID == id {
            return addSubtask(from: draft, keepingTheRowOpen: false)
        }
        commitInlineEdit()
    }

    // MARK: Adding subtasks

    /// A click on a task's `+`: open an empty subtask row under its last subtask, holding
    /// the keyboard. The task is selected, as a click on its row selects it.
    ///
    /// Whatever the window was in the middle of settles first, as a row click does: an open
    /// edit is kept, another add row included, a popover closes and a capture draft stays
    /// in its field.
    func beginAddingSubtask(to parentID: UUID) {
        guard acceptsInput, !isShowingShortcuts, pageToDelete == nil, canTakeSubtasks(parentID) else { return }
        if subtaskDraft?.parentID == parentID { return }
        closeNotes()
        dismissDatePopover()
        cancelPageName()
        if store.focus.editingTaskID != nil {
            finishInlineEdit()
            store.endUndoEntry()
        }
        // Changes from the other Mac wait while an edit or a popover is open, and settling
        // it lets them in: they may have deleted the task or ticked it off, and then there
        // is nothing to add to. Once the row is open they wait for it in turn.
        guard canTakeSubtasks(parentID) else { return }
        touch()
        store.selectedTaskID = parentID
        if store.focus != .browsing { transition(.focusList) }
        let draft = SubtaskDraft(parentID: parentID, rowID: UUID())
        inlineEditText = ""
        addRowHistory = nil
        // A day roll arriving while the row is open waits, as it does for an inline edit.
        store.beginInteraction()
        transition(.beginEditing(taskID: draft.rowID))
        subtaskDraft = draft
    }

    /// `true` when the task can take a subtask from its `+`: it is here, it is a task and
    /// not a subtask, and it is still open.
    private func canTakeSubtasks(_ id: UUID) -> Bool {
        guard let task = store.task(id: id) else { return false }
        return !store.isSubtask(task) && !task.isCompleted
    }

    /// Add the add row's draft as a subtask, its words kept as typed: one undo step, sent
    /// to the other Mac like any change. An empty draft adds nothing and closes the row.
    private func addSubtask(from draft: SubtaskDraft, keepingTheRowOpen keepsOpen: Bool) {
        let title = inlineEditText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return endInlineEdit() }
        touch()
        let before = store.undoRevision
        guard store.addStep(to: draft.parentID, title: title) != nil, keepsOpen else { return endInlineEdit() }
        inlineEditText = ""
        // On top of the row's earlier subtasks only when nothing came between them.
        let earlier = addRowHistory.flatMap { $0.revision == before ? $0.undoable : nil } ?? 0
        addRowHistory = AddRowHistory(undoable: earlier + 1, revision: store.undoRevision)
    }

    /// The empty add row's `Cmd-Z` took back one of its subtasks, or its `Cmd-Shift-Z`
    /// brought one back. No-op with the row closed.
    private func noteAddRowReplay(undid: Bool) {
        guard subtaskDraft != nil, var history = addRowHistory else { return }
        if undid {
            history.undoable -= 1
            history.redoable += 1
        } else {
            history.redoable -= 1
            history.undoable += 1
        }
        history.revision = store.undoRevision
        addRowHistory = history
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
            if acceptsInput { finishInlineEdit() } else { endInlineEdit() }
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
        // No Date takes away the day and the deadline, as the popover's No date does.
        guard let date = resolvedDate(for: shortcut) else {
            store.clearDayAndDeadline(id)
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
            item("Inbox", .show(.inbox), key: "1")
            item("Today", .show(.today), key: "2")
            item("Study", .show(.study), key: "3")
            Divider()
            item(controller.isSidebarVisible ? "Hide Sidebar" : "Show Sidebar", .toggleSidebar, key: "s", modifiers: [.control, .command])
            Divider()
        }

        CommandMenu("Page") {
            item("Rename Page…", .renamePage)
            item("Delete Page…", .deletePage)
        }

        CommandMenu("Task") {
            item("Complete  (Space)", .toggleComplete)
            item("Edit Title  (Return)", .beginInlineEdit)
            item("Notes…", .openNotes, key: "i")
            item("Delete Task", .deleteSelection, key: .delete)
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
            item("Clear Deadline", .clearDeadline)
            Divider()
            item("Later by a Day", .nudge(days: 1), key: .rightArrow)
            item("Earlier by a Day", .nudge(days: -1), key: .leftArrow)
            item("Later by a Week", .nudge(days: 7), key: .rightArrow, modifiers: [.command, .shift])
            item("Earlier by a Week", .nudge(days: -7), key: .leftArrow, modifiers: [.command, .shift])
            Divider()
            item("Roll Day Forward", .rollDayForward)
        }

        CommandMenu("Study") {
            item(controller.timerToggleTitle, .toggleTimer, key: "t", modifiers: [.command, .shift])
            item(MenuTitle.with(controller.store.studyTimer == .idle ? "Start" : "Stop", key: "Return"), .toggleStudy)
            Divider()
            item("Choose Class…", .openClassPicker, key: "k")
            item(MenuTitle.with("Previous Class", key: "Left"), .stepStudyClass(delta: -1))
            item(MenuTitle.with("Next Class", key: "Right"), .stepStudyClass(delta: 1))
            Divider()
            item("Add Time…", .addStudyTime)
            item("Edit Session…", .editStudySession)
            item("Delete Session", .deleteStudySession, key: .delete)
            Divider()
            item(controller.isStudyDetailsOpen ? "Hide Details" : "Show Details", .toggleStudyDetails)
            item(MenuTitle.with("Earlier Week", key: "Shift-Left"), .stepStudyWeek(delta: -1))
            item(MenuTitle.with("Later Week", key: "Shift-Right"), .stepStudyWeek(delta: 1))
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
