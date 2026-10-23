import Foundation
import TickCore

// MARK: - The shortcut table

/// Where a listed shortcut does its work: the three focus states, named without the id
/// of the row being edited.
enum ShortcutContext: Hashable, Sendable, CaseIterable {
    /// The capture or filter field has the keyboard.
    case capture

    /// The list has the keyboard.
    case list

    /// A title is being edited inline.
    case edit

    /// The focus state this context stands for.
    func focusMode(editing taskID: UUID) -> FocusMode {
        switch self {
        case .capture: .capturing
        case .list: .browsing
        case .edit: .editing(taskID: taskID)
        }
    }
}

/// One chord on the sheet, and the promise the sheet makes about it: pressed in each of
/// `contexts`, ``KeyRouter`` resolves it to `action`. A test holds the sheet to that.
///
/// The one exception is Quick Capture: macOS delivers it from any app through
/// ``GlobalHotKey``, never through ``KeyRouter``, so it has no contexts and is held to
/// the flavor's ``AppFlavor/quickCaptureCombo`` instead.
struct ShortcutBinding: Hashable, Sendable {
    let chord: KeyChord
    let action: AppAction
    let contexts: [ShortcutContext]
    var isSystemWide = false
    /// `true` for a chord that means `action` only with no task selected, as on the Study
    /// view, which lists none: `Return` and `Space` there are its quick start card's.
    var withoutSelection = false
}

/// The five headings of the sheet, in display order.
enum ShortcutGroup: String, CaseIterable, Identifiable, Sendable {
    case adding = "Adding"
    case movingAround = "Moving around"
    case dates = "Dates"
    case editing = "Editing"
    case studyTimer = "Study"

    var id: String { rawValue }
    var title: String { rawValue }
}

/// One line of the sheet: what it does, and the chords that do it.
struct ShortcutEntry: Identifiable, Hashable, Sendable {
    let group: ShortcutGroup
    let description: String
    let bindings: [ShortcutBinding]
    /// `true` when the bindings run in order and the sheet draws only the first and the
    /// last, `⌘4 to ⌘9`. Every one of them is still held to its action.
    var isRange = false

    var id: String { "\(group.rawValue)|\(description)" }
}

/// Every shortcut the sheet shows, as one table.
///
/// This is the single source of truth for the sheet. The key caps are drawn from the
/// very ``KeyChord`` values listed here, and `ShortcutGuideTests` runs each of them
/// through ``KeyRouter`` in each listed context, so the sheet cannot advertise a key
/// that does not do what it says.
enum ShortcutGuide {
    /// The standard Tick's sheet.
    static var entries: [ShortcutEntry] { entries(for: .standard) }

    /// The sheet of `flavor`, which differs only in the Quick Capture chord.
    static func entries(for flavor: AppFlavor) -> [ShortcutEntry] {
        adding(quickCapture: flavor.quickCaptureChord) + movingAround + dates + editing + studyTimer
    }

    static func entries(in group: ShortcutGroup, for flavor: AppFlavor = .standard) -> [ShortcutEntry] {
        entries(for: flavor).filter { $0.group == group }
    }

    // MARK: Groups

    private static func adding(quickCapture: KeyChord) -> [ShortcutEntry] { [
        entry(.adding, "New task", bind(.letter("n", .command), .focusCapture, in: ShortcutContext.allCases)),
        entry(.adding, "New page", bind(.letter("n", [.command, .shift]), .newPage, in: ShortcutContext.allCases)),
        entry(.adding, "New task from any app",
              ShortcutBinding(chord: quickCapture, action: .focusCapture, contexts: [], isSystemWide: true)),
        entry(.adding, "Add task", bind(KeyChord(.return), .commitCapture(verbatim: false), in: [.capture])),
        entry(.adding, "Add exactly as typed", bind(KeyChord(.return, .option), .commitCapture(verbatim: true), in: [.capture])),
        entry(.adding, "Clear and go to the list", bind(KeyChord(.escape), .clearCaptureAndBrowse, in: [.capture])),
    ] }

    private static let movingAround: [ShortcutEntry] = [
        entry(.movingAround, "Select previous or next",
              bind(KeyChord(.upArrow), .moveSelection(delta: -1)),
              bind(KeyChord(.downArrow), .moveSelection(delta: 1))),
        entry(.movingAround, "Move up or down in section",
              bind(KeyChord(.upArrow, .command), .moveWithinSection(delta: -1)),
              bind(KeyChord(.downArrow, .command), .moveWithinSection(delta: 1))),
        entry(.movingAround, "Inbox, Today or Study",
              bind(.letter("1", .command), .show(.inbox), in: ShortcutContext.allCases),
              bind(.letter("2", .command), .show(.today), in: ShortcutContext.allCases),
              bind(.letter("3", .command), .show(.study), in: ShortcutContext.allCases)),
        ShortcutEntry(
            group: .movingAround, description: "A numbered page",
            bindings: KeyRouter.pageNumbers.map { bind(.letter(Character("\($0)"), .command), .showPage(number: $0), in: ShortcutContext.allCases) },
            isRange: true),
        entry(.movingAround, "Show or hide the sidebar",
              bind(.letter("s", [.control, .command]), .toggleSidebar, in: ShortcutContext.allCases)),
        entry(.movingAround, "Search all tasks", bind(.letter("f", .command), .beginFilter, in: ShortcutContext.allCases)),
        entry(.movingAround, "Clear the search, then close it", bind(KeyChord(.escape), .clearFilter)),
        entry(.movingAround, "Show or hide these shortcuts",
              bind(KeyChord(.character(KeyRouter.shortcutSheetKey), .shift), .toggleShortcutSheet)),
    ]

    private static let dates: [ShortcutEntry] = [
        entry(.dates, "Today", date(.today)),
        entry(.dates, "Tomorrow", date(.tomorrow)),
        entry(.dates, "This weekend", date(.thisWeekend)),
        entry(.dates, "Next week", date(.nextWeek)),
        entry(.dates, "No date", date(.clear)),
        entry(.dates, "Choose a date", bind(.letter("d"), .openDatePopover)),
        entry(.dates, "A day earlier or later",
              bind(KeyChord(.leftArrow, .command), .nudge(days: -1)),
              bind(KeyChord(.rightArrow, .command), .nudge(days: 1))),
        entry(.dates, "A week earlier or later",
              bind(KeyChord(.leftArrow, [.command, .shift]), .nudge(days: -7)),
              bind(KeyChord(.rightArrow, [.command, .shift]), .nudge(days: 7))),
    ]

    private static let editing: [ShortcutEntry] = [
        entry(.editing, "Complete", bind(KeyChord(.space), .toggleComplete)),
        entry(.editing, "Edit title", bind(KeyChord(.return), .beginInlineEdit)),
        entry(.editing, "Save or cancel the edit",
              bind(KeyChord(.return), .commitInlineEdit, in: [.edit]),
              bind(KeyChord(.escape), .cancelInlineEdit, in: [.edit])),
        entry(.editing, "Notes and links", bind(.letter("i", .command), .openNotes)),
        entry(.editing, "Delete task, or picked session", bind(KeyChord(.delete, .command), .deleteSelection)),
        entry(.editing, "Undo or redo",
              bind(.letter("z", .command), .undo),
              bind(.letter("z", [.command, .shift]), .redo)),
    ]

    private static let studyTimer: [ShortcutEntry] = [
        entry(.studyTimer, "Show the timer, or stop it",
              bind(.letter("t", [.command, .shift]), .toggleTimer, in: ShortcutContext.allCases)),
        // On the Study view, which lists no task: Return and Space are the clock's button.
        entry(.studyTimer, "Start, or stop",
              ShortcutBinding(chord: KeyChord(.return), action: .toggleStudy, contexts: [.list], withoutSelection: true),
              ShortcutBinding(chord: KeyChord(.space), action: .toggleStudy, contexts: [.list], withoutSelection: true)),
        entry(.studyTimer, "Choose a class",
              bind(.letter("k", .command), .openClassPicker)),
        entry(.studyTimer, "Previous or next class",
              bind(KeyChord(.leftArrow), .stepStudyClass(delta: -1)),
              bind(KeyChord(.rightArrow), .stepStudyClass(delta: 1))),
        entry(.studyTimer, "Earlier or later week",
              bind(KeyChord(.leftArrow, .shift), .stepStudyWeek(delta: -1)),
              bind(KeyChord(.rightArrow, .shift), .stepStudyWeek(delta: 1))),
    ]

    // MARK: Builders

    private static func entry(
        _ group: ShortcutGroup,
        _ description: String,
        _ bindings: ShortcutBinding...
    ) -> ShortcutEntry {
        ShortcutEntry(group: group, description: description, bindings: bindings)
    }

    /// Most of the table is the list's, so that is the default context.
    private static func bind(
        _ chord: KeyChord,
        _ action: AppAction,
        in contexts: [ShortcutContext] = [.list]
    ) -> ShortcutBinding {
        ShortcutBinding(chord: chord, action: action, contexts: contexts)
    }

    /// A date letter, read from ``DateShortcut`` so the key cannot differ from the menu's.
    private static func date(_ shortcut: DateShortcut) -> ShortcutBinding {
        bind(.letter(shortcut.key), .schedule(shortcut))
    }
}

// MARK: - Key cap text

extension KeyChord {
    /// The text on this chord's key cap, in Apple's modifier order: `⇧⌘→`, `⌥↩`, `T`.
    ///
    /// Shift is left off a character that already implies it, so `?` reads as `?` rather
    /// than `⇧?`; on a letter or a special key it is shown, because there it is a choice.
    var capLabel: String {
        var label = ""
        if modifiers.contains(.control) { label += "⌃" }
        if modifiers.contains(.option) { label += "⌥" }
        if modifiers.contains(.shift), !keyImpliesShift { label += "⇧" }
        if modifiers.contains(.command) { label += "⌘" }
        return label + keyLabel
    }

    private var keyImpliesShift: Bool {
        guard case .character(let character) = key else { return false }
        return !character.isLetter
    }

    private var keyLabel: String {
        switch key {
        case .character(let character): String(character).uppercased()
        case .upArrow: "↑"
        case .downArrow: "↓"
        case .leftArrow: "←"
        case .rightArrow: "→"
        case .space: "Space"
        case .return: "↩"
        case .escape: "Esc"
        case .delete: "⌫"
        case .tab: "⇥"
        }
    }
}
