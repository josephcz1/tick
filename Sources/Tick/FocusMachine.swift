import Foundation
import TickCore

// MARK: - Focus

// `FocusMode` is NOT redefined here. It is `TickCore.FocusMode`, which is already the
// three-state machine this file drives (`capturing`, `browsing`, `editing(taskID:)`) and
// is already stored on `TaskStore.focus`. Declaring a second `FocusMode` in this target
// would shadow it ambiguously in every file that imports `TickCore`.

/// The events that can move the window between the three focus states.
///
/// Focus changes go through ``FocusMachine/next(_:on:)`` and nowhere else, so the set of
/// legal transitions is one readable table rather than a scattering of `@FocusState`
/// booleans that can disagree with each other.
enum FocusEvent: Hashable, Sendable {
    /// `Cmd-N`, a click in the capture field, or a bare letter typed while browsing.
    case focusCapture

    /// `Return` or `Option-Return` in the capture field: the field keeps the keyboard.
    case captureCommitted

    /// `Esc` in the capture field: the text is cleared and the list takes the keyboard.
    case captureDismissed

    /// `Return` on a selected row, or a double-click.
    case beginEditing(taskID: UUID)

    /// `Return` or `Esc` while editing, or the field losing the keyboard.
    case editingEnded

    /// Anything that hands the keyboard to the list without going through the capture bar.
    case focusList
}

/// The explicit three-state focus machine.
///
/// This exists because "a single letter did something while I was typing" is the most
/// infuriating class of bug in a keyboard-first app. Two rules make it impossible:
///
/// 1. ``next(_:on:)`` is the only way focus changes, so the state is always exactly one
///    of the three cases.
/// 2. ``allows(_:in:)`` is asserted by ``KeyRouter`` *and* again by ``AppController``
///    before any command runs, so a single-letter command cannot fire outside
///    ``FocusMode/browsing`` even if a key event reaches the wrong place.
enum FocusMachine {
    /// The state `mode` moves to when `event` happens.
    ///
    /// Illegal combinations are identities rather than traps: an event arriving in a
    /// state that cannot accept it leaves focus exactly where it was.
    static func next(_ mode: FocusMode, on event: FocusEvent) -> FocusMode {
        switch event {
        case .focusCapture:
            return .capturing

        case .captureCommitted:
            // Return adds and *keeps* focus, so the user can type the next thought.
            return mode == .capturing ? .capturing : mode

        case .captureDismissed:
            return mode == .capturing ? .browsing : mode

        case .beginEditing(let taskID):
            // Only the list can start an inline edit; the capture bar cannot.
            return mode == .browsing ? .editing(taskID: taskID) : mode

        case .editingEnded:
            return mode.editingTaskID == nil ? mode : .browsing

        case .focusList:
            return .browsing
        }
    }

    /// `true` when `action` is legal in `mode`.
    ///
    /// The one rule that matters: ``AppAction/requiresBrowsing`` actions - every
    /// single-letter command - are legal only in ``FocusMode/browsing``.
    static func allows(_ action: AppAction, in mode: FocusMode) -> Bool {
        if action.requiresBrowsing { return mode.allowsSingleLetterShortcuts }

        switch action {
        case .commitCapture, .clearCaptureAndBrowse:
            return mode == .capturing
        case .typeIntoCapture:
            // Produced while browsing, and harmless once the field already has the
            // keyboard. Never legal mid-edit: there the letter belongs to the title.
            return mode.editingTaskID == nil
        case .commitInlineEdit, .cancelInlineEdit:
            return mode.editingTaskID != nil
        case .undo, .redo:
            // Whether `Cmd-Z` belongs to the history or to the text being typed needs the
            // text, which this machine cannot see: the capture bar's and the add row's
            // empty drafts give it to the history, a half-typed one and a title being
            // edited keep it. `AppController.canPerform` decides, and refuses mid inline
            // edit, where the app's undo could delete the very row being edited.
            return true
        default:
            return true
        }
    }
}

// MARK: - Key chords

/// The modifier keys the router distinguishes.
///
/// Deliberately not SwiftUI's `EventModifiers`: keeping the router free of SwiftUI is
/// what lets every row of the keyboard table be unit tested without a window.
struct KeyModifiers: OptionSet, Hashable, Sendable {
    let rawValue: Int

    static let command = KeyModifiers(rawValue: 1 << 0)
    static let shift = KeyModifiers(rawValue: 1 << 1)
    static let option = KeyModifiers(rawValue: 1 << 2)
    static let control = KeyModifiers(rawValue: 1 << 3)

    /// `true` when no modifier that could turn a letter into a command is held.
    /// `shift` is not one of those: `Shift-T` is still the letter T.
    var isTypingModifiersOnly: Bool {
        isDisjoint(with: [.command, .option, .control])
    }
}

/// One key press, reduced to the only two things the router cares about.
struct KeyChord: Hashable, Sendable {
    enum Key: Hashable, Sendable {
        case character(Character)
        case upArrow
        case downArrow
        case leftArrow
        case rightArrow
        case space
        case `return`
        case escape
        case delete
        case tab
    }

    var key: Key
    var modifiers: KeyModifiers

    init(_ key: Key, _ modifiers: KeyModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// A plain letter chord, for tests and for the keyboard table below.
    static func letter(_ character: Character, _ modifiers: KeyModifiers = []) -> KeyChord {
        KeyChord(.character(character), modifiers)
    }

    /// The lowercased letter this chord types, or `nil` when it is not a bare letter.
    ///
    /// Returns `nil` as soon as Command, Option or Control is held, because then the key
    /// is a command and not a character the user meant to insert.
    var typedLetter: Character? {
        guard modifiers.isTypingModifiersOnly, case .character(let character) = key else { return nil }
        guard character.isLetter else { return nil }
        return Character(character.lowercased())
    }
}

// MARK: - Actions

/// The five single-letter reschedule keys, which all funnel into `TaskStore.reschedule`.
enum DateShortcut: String, CaseIterable, Hashable, Sendable, Identifiable {
    case today
    case tomorrow
    case thisWeekend
    case nextWeek
    case clear

    var id: String { rawValue }

    /// The key that triggers it while browsing.
    var key: Character {
        switch self {
        case .today: "t"
        case .tomorrow: "m"
        case .thisWeekend: "w"
        case .nextWeek: "n"
        case .clear: "x"
        }
    }

    /// The menu item title.
    var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .thisWeekend: "This Weekend"
        case .nextWeek: "Next Week"
        case .clear: "No Date"
        }
    }

    /// The Edit-menu name of the undo entry this shortcut produces.
    var undoName: String {
        self == .clear ? "Clear Date" : "Reschedule"
    }

    /// The shortcut this letter stands for, or `nil` when the letter is just a letter.
    static func forKey(_ character: Character) -> DateShortcut? {
        allCases.first { $0.key == character }
    }
}

/// Every command in the app, as one value type.
///
/// The menu bar, the key router and the tests all produce these, and ``AppController``
/// is the only thing that executes them.
enum AppAction: Hashable, Sendable {
    /// `Cmd-N`, or any non-command letter typed while browsing.
    case focusCapture

    /// A bare letter typed while browsing: focus the field and insert the letter.
    case typeIntoCapture(Character)

    /// `Return` (parsed) or `Option-Return` (verbatim) in the capture field.
    case commitCapture(verbatim: Bool)

    /// `Esc` in the capture field: clear the text and hand the keyboard to the list.
    case clearCaptureAndBrowse

    /// `Cmd-F`.
    case beginFilter

    /// `Esc` while browsing: ends a `Cmd-F` filter, or with none open, stops showing
    /// only one tag.
    case clearFilter

    /// `Cmd-1` Inbox, `Cmd-2` Today, `Cmd-3` Study, or a click in the sidebar: show that
    /// list.
    case show(Destination)

    /// `Control-Command-S` or View ▸ Show/Hide Sidebar.
    case toggleSidebar

    /// `Cmd-4` through `Cmd-9`: the page with that number in the sidebar, counting the
    /// pages with a record of their own from 4 (``KeyRouter/pageNumbers``).
    case showPage(number: Int)

    /// `Shift-Cmd-N`, File ▸ New Page or the sidebar's New Page row.
    case newPage

    /// Page ▸ Rename Page: the page on screen.
    case renamePage

    /// Page ▸ Delete Page: the page on screen, after asking.
    case deletePage

    /// `Up` / `Down`, skipping headers.
    case moveSelection(delta: Int)

    /// `Space`.
    case toggleComplete

    /// `Return` on a selected row.
    case beginInlineEdit

    /// `Return` while editing.
    case commitInlineEdit

    /// `Esc` while editing.
    case cancelInlineEdit

    /// `Cmd-Up` / `Cmd-Down`: move within the section, re-dating when crossing an edge.
    case moveWithinSection(delta: Int)

    /// `Cmd-Delete`.
    case deleteSelection

    case undo
    case redo

    /// `T`, `M`, `W`, `N`, `X`.
    case schedule(DateShortcut)

    /// `D`, or a click on the date cell.
    case openDatePopover

    /// Date ▸ Clear Deadline or the row menu: the one way to take away only a deadline.
    case clearDeadline

    /// `Cmd-I`, the row menu's Notes item, or a click on a row's note icon: open the
    /// notes box, where links, emails and anything else the task needs are kept.
    case openNotes

    /// `Cmd-Left` / `Cmd-Right` (±1) and `Cmd-Shift-Left` / `Cmd-Shift-Right` (±7).
    case nudge(days: Int)

    /// The menu item that forces a day roll. Not bound to a key.
    case rollDayForward

    /// `Shift-Cmd-T` or Study ▸ Start Timer… or Stop Timer, from any focus: while idle,
    /// show the Study view with its quick start card ready for `Return`; stop the timer
    /// while it runs.
    case toggleTimer

    /// The clock's Start button: start the remembered setup. Only while the timer is idle.
    case startStudy

    /// `Return` or `Space` on the Study view, which lists no task, or Study ▸ Start or Stop:
    /// the clock's own button, Start while idle and Stop while running.
    case toggleStudy

    /// `Cmd-K` on the Study view, Study ▸ Choose Class…, or a click on the class button:
    /// open the clock's class picker, its find field holding the keyboard.
    case openClassPicker

    /// `Left` / `Right` on the Study view, or Study ▸ Previous Class and Next Class: the
    /// class before or after the one picked, in the picker's order, while it is closed.
    case stepStudyClass(delta: Int)

    /// The card's Stop: end the running session. Not bound to a key of its own.
    case stopTimer

    /// Study ▸ Earlier Day and Later Day: the day list's arrows. Never past today.
    case stepStudyDay(delta: Int)

    /// `Shift-Left` / `Shift-Right` in the Study view while its week graphic is open, or
    /// Study ▸ Earlier Week and Later Week: the graphic's arrows. Never past this week.
    case stepStudyWeek(delta: Int)

    /// Study ▸ Show Week or Hide Week: open or close the Study view's week graphic, as a
    /// click on its header does. Not bound to a key.
    case toggleStudyWeek

    /// `Cmd-Delete` in the Study view, as for a task, Study ▸ Delete Session, or a
    /// session's right-click Delete Session: delete the session picked in the day list or
    /// the week graphic. A bare `Delete` destroys nothing, here as in the list.
    case deleteStudySession

    /// Study ▸ Edit Session… or a session's right-click Edit Session…: open the session
    /// editor on the picked session. Not bound to a key.
    case editStudySession

    /// Study ▸ Add Time… or the day list's Add Time… row: open the session editor on time
    /// studied without the timer. Not bound to a key.
    case addStudyTime

    /// `?` while browsing: show the keyboard shortcut sheet, or close it when it is open.
    ///
    /// A single printable key, so it is browsing-only like every single-letter command:
    /// in the capture field or an inline edit `?` is text.
    case toggleShortcutSheet

    /// Help ▸ Keyboard Shortcuts. Works from any focus, so a mouse user can find it
    /// mid-capture; showing the sheet hands the keyboard to the list first.
    case showShortcutSheet

    /// `Esc` or a click outside the sheet.
    case hideShortcutSheet

    /// `true` for the actions that act on the selected row and must never fire while the
    /// user is typing. Every single-letter command is in this set.
    var requiresBrowsing: Bool {
        switch self {
        case .schedule, .openDatePopover, .clearDeadline, .openNotes, .nudge,
             .toggleComplete, .beginInlineEdit, .moveWithinSection, .deleteSelection, .moveSelection,
             .toggleShortcutSheet, .deleteStudySession, .startStudy, .toggleStudy, .openClassPicker, .stepStudyClass:
            true
        case .focusCapture, .typeIntoCapture, .commitCapture, .clearCaptureAndBrowse,
             .beginFilter, .clearFilter, .show, .toggleSidebar, .showPage, .newPage, .renamePage, .deletePage,
             .commitInlineEdit, .cancelInlineEdit,
             .undo, .redo, .rollDayForward, .toggleTimer, .stopTimer,
             .stepStudyDay, .stepStudyWeek, .toggleStudyWeek, .editStudySession, .addStudyTime,
             .showShortcutSheet, .hideShortcutSheet:
            false
        }
    }

    /// `true` for the three actions that drive the shortcut sheet itself. While the
    /// sheet is open these are the only actions that can run.
    var isShortcutSheetAction: Bool {
        switch self {
        case .toggleShortcutSheet, .showShortcutSheet, .hideShortcutSheet: true
        default: false
        }
    }

    /// `true` when the action is meaningless without a selected row.
    var requiresSelection: Bool {
        switch self {
        case .schedule, .openDatePopover, .clearDeadline, .openNotes, .nudge,
             .toggleComplete, .beginInlineEdit, .moveWithinSection, .deleteSelection:
            true
        default:
            false
        }
    }
}

// MARK: - The keyboard table

/// The whole keyboard surface, as one pure function.
///
/// `nil` means "not a command in this state", which is precisely what makes typing safe:
/// while editing a title, `T` resolves to `nil`, so the key press is not consumed and the
/// text field inserts the letter.
enum KeyRouter {
    /// - Parameters:
    ///   - chord: The key press.
    ///   - mode: The current focus state.
    ///   - hasSelection: Whether a row is selected, so row commands can decline cleanly.
    ///   - showingShortcuts: Whether the shortcut sheet is covering the window. While it
    ///     is, only the keys that close it mean anything; nothing reaches the list.
    /// - Returns: The action to run, or `nil` to let the key through untouched.
    static func action(
        for chord: KeyChord,
        in mode: FocusMode,
        hasSelection: Bool,
        showingShortcuts: Bool = false
    ) -> AppAction? {
        let resolved = showingShortcuts ? shortcutSheet(chord) : unchecked(chord, mode)
        guard var action = resolved else { return nil }
        // `Cmd-Delete`, `Return` and `Space` with no task selected are the Study view's,
        // which lists no task: its picked session, and its clock's Start or Stop. Elsewhere
        // `AppController.canPerform` lets the key through.
        if !hasSelection {
            switch action {
            case .deleteSelection: action = .deleteStudySession
            case .beginInlineEdit: action = .toggleStudy
            case .toggleComplete: action = .toggleStudy
            default: break
            }
        }
        // The first of the two state assertions. `AppController.perform` repeats it.
        guard FocusMachine.allows(action, in: mode) else { return nil }
        guard !action.requiresSelection || hasSelection else { return nil }
        return action
    }

    /// The raw table, before the focus assertion.
    private static func unchecked(_ chord: KeyChord, _ mode: FocusMode) -> AppAction? {
        if let command = global(chord) { return command }

        switch mode {
        case .capturing: return capturing(chord)
        case .browsing: return browsing(chord)
        case .editing: return editing(chord)
        }
    }

    /// Commands that mean the same thing in all three states.
    private static func global(_ chord: KeyChord) -> AppAction? {
        guard chord.modifiers.contains(.command) else { return nil }
        // Mail's, Notes' and Finder's sidebar key.
        if chord.modifiers == [.command, .control], chord.key == .character("s") { return .toggleSidebar }
        guard !chord.modifiers.contains(.control) else { return nil }

        switch chord.key {
        case .character("n") where chord.modifiers == [.command, .shift]:
            return .newPage
        case .character("n") where !chord.modifiers.contains(.option):
            return .focusCapture
        case .character("f"):
            return .beginFilter
        // The sidebar's first three rows, from any focus, then its numbered pages.
        case .character("1") where chord.modifiers == .command:
            return .show(.inbox)
        case .character("2") where chord.modifiers == .command:
            return .show(.today)
        case .character("3") where chord.modifiers == .command:
            return .show(.study)
        // ASCII digits only: `wholeNumberValue` also reads `٤` and `４` as 4, and no key
        // the sidebar shows is either.
        case .character(let digit) where chord.modifiers == .command && digit.isASCII
            && digit.wholeNumberValue.map(pageNumbers.contains) == true:
            return digit.wholeNumberValue.map { .showPage(number: $0) }
        case .character("z"):
            return chord.modifiers.contains(.shift) ? .redo : .undo
        // The study timer. Shift may arrive as the capital the key types.
        case .character("t"), .character("T"):
            return chord.modifiers == [.command, .shift] ? .toggleTimer : nil
        default:
            return nil
        }
    }

    /// The capture field's table. Everything not listed falls through to the field.
    private static func capturing(_ chord: KeyChord) -> AppAction? {
        switch (chord.key, chord.modifiers) {
        case (.return, let modifiers) where modifiers.isDisjoint(with: [.command, .control]):
            // Option-Return commits verbatim, with no parsing at all.
            return .commitCapture(verbatim: modifiers.contains(.option))
        case (.escape, []):
            return .clearCaptureAndBrowse
        default:
            return nil
        }
    }

    /// The list's table, including every single-letter command.
    private static func browsing(_ chord: KeyChord) -> AppAction? {
        if chord.modifiers.contains(.command) {
            switch chord.key {
            case .upArrow: return .moveWithinSection(delta: -1)
            case .downArrow: return .moveWithinSection(delta: 1)
            case .leftArrow: return .nudge(days: chord.modifiers.contains(.shift) ? -7 : -1)
            case .rightArrow: return .nudge(days: chord.modifiers.contains(.shift) ? 7 : 1)
            case .delete: return .deleteSelection
            case .character("i") where chord.modifiers == .command: return .openNotes
            case .character("k") where chord.modifiers == .command: return .openClassPicker
            default: return nil
            }
        }
        guard chord.modifiers.isTypingModifiersOnly else { return nil }

        switch chord.key {
        case .upArrow: return .moveSelection(delta: -1)
        case .downArrow: return .moveSelection(delta: 1)
        // The Study view's classes, and with Shift its weeks; elsewhere nothing, and
        // `AppController.canPerform` lets the key through.
        case .leftArrow: return chord.modifiers.contains(.shift) ? .stepStudyWeek(delta: -1) : .stepStudyClass(delta: -1)
        case .rightArrow: return chord.modifiers.contains(.shift) ? .stepStudyWeek(delta: 1) : .stepStudyClass(delta: 1)
        case .space: return .toggleComplete
        case .return: return .beginInlineEdit
        case .escape: return .clearFilter
        case .character(Self.shortcutSheetKey):
            return .toggleShortcutSheet
        case .character:
            guard let letter = chord.typedLetter else { return nil }
            if let shortcut = DateShortcut.forKey(letter) { return .schedule(shortcut) }
            if letter == "d" { return .openDatePopover }
            // Any other letter starts a capture with that letter already typed.
            return .typeIntoCapture(letter)
        default:
            return nil
        }
    }

    /// The character that shows the shortcut sheet. Matched as the typed character, not a
    /// key position, so it follows the user's keyboard layout (`Shift-/` on US English).
    static let shortcutSheetKey: Character = "?"

    /// The `Cmd` digits that open the sidebar's numbered pages: the first six pages with a
    /// record of their own, after the Inbox, Today and Study take `Cmd-1` to `Cmd-3`.
    static let pageNumbers = 4...9

    /// The table while the shortcut sheet is open, whatever the focus.
    ///
    /// Exactly two keys close it. Everything else returns `nil`, and
    /// ``AppController/canPerform(_:)`` refuses anything a menu item tries, so no command
    /// can act on the list hidden behind the sheet.
    private static func shortcutSheet(_ chord: KeyChord) -> AppAction? {
        guard chord.modifiers.isTypingModifiersOnly else { return nil }
        switch chord.key {
        case .escape where chord.modifiers.isEmpty: return .hideShortcutSheet
        case .character(shortcutSheetKey): return .toggleShortcutSheet
        default: return nil
        }
    }

    /// The inline editor's table.
    ///
    /// Exactly two keys. Everything else - `T`, `M`, `W`, `N`, `X`, `D` very much
    /// included - returns `nil` and is inserted as text.
    private static func editing(_ chord: KeyChord) -> AppAction? {
        switch (chord.key, chord.modifiers) {
        case (.return, let modifiers) where modifiers.isDisjoint(with: [.command, .option, .control]):
            return .commitInlineEdit
        case (.escape, []):
            return .cancelInlineEdit
        default:
            return nil
        }
    }
}
