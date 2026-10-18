import Foundation
import SwiftUI
import TickCore

/// The `Title  (Key)` shape the menu bar uses for items with a bare-key shortcut, which
/// it names in the title rather than binding so the letters stay free for text fields.
enum MenuTitle {
    static func with(_ title: String, key: String) -> String {
        "\(title)  (\(key))"
    }
}

extension DateShortcut {
    /// The key as a menu names it: `T`, `M`, `W`, `N`, `X`.
    var keyLabel: String { String(key).uppercased() }
}

/// One item in a row's right-click menu, laid out the native way: icon, title, an
/// optional quiet detail, and the key in the menu's own right-aligned shortcut column.
struct RowMenuItem: Hashable, Identifiable {
    let title: String

    /// The ordinary action the item runs, via ``AppController/perform(_:onRow:)``.
    let action: AppAction

    /// An SF Symbol name for the leading icon.
    let symbol: String

    /// The same key the list answers to, so the menu teaches it. `nil` for none, and for
    /// Space and Return, which an open menu keeps for activating the highlighted item.
    var key: KeyChord?

    /// Secondary text: the day a date preset resolves to, such as `Sat`.
    var detail: String?

    /// Only Delete.
    var isDestructive = false

    var id: AppAction { action }
}

/// The row menu, as the list sees it: what to offer for a row, and where a choice goes.
/// Like ``RowPopoverPresenter`` it carries ``AppController`` down to the rows without
/// the list holding the controller.
@MainActor
struct RowMenuPresenter {
    let items: (Task) -> [[RowMenuItem]]
    let perform: (AppAction, UUID) -> Void
}

extension AppController {
    /// The row menu wired to this controller.
    var rowMenuPresenter: RowMenuPresenter {
        RowMenuPresenter(
            items: { self.rowMenu(for: $0) },
            perform: { self.perform($0, onRow: $1) }
        )
    }

    /// A row's right-click menu, as groups separated by dividers.
    ///
    /// This is the whole mouse path for a user who never learns a key: every common row
    /// command, naming its key where it has one so the menu teaches it. The view renders this and
    /// nothing else, so what the menu offers is tested here rather than in a window.
    func rowMenu(for task: Task) -> [[RowMenuItem]] {
        let dates = DateShortcut.allCases
            // Clearing the date of a Someday row would do nothing.
            .filter { $0 != .clear || task.dueAt != nil }
            .map { shortcut in
                RowMenuItem(
                    title: shortcut.title,
                    action: .schedule(shortcut),
                    symbol: shortcut.menuSymbol,
                    key: .letter(shortcut.key),
                    detail: rowMenuDetail(for: shortcut)
                )
            }

        // An idea moves on by becoming a task, not by being ticked off.
        let first = store.isIdea(task)
            ? RowMenuItem(title: "Make it a Task", action: .makeItATask, symbol: "checkmark.circle")
            : RowMenuItem(
                title: task.isCompleted ? "Reopen" : "Complete",
                action: .toggleComplete,
                symbol: task.isCompleted ? "circle" : "checkmark.circle"
            )
        return [
            [
                first,
                RowMenuItem(title: "Edit Title", action: .beginInlineEdit, symbol: "pencil"),
                RowMenuItem(
                    title: "Notes…",
                    action: .openNotes,
                    symbol: Theme.notesSymbol,
                    key: .letter("i", .command)
                ),
                RowMenuItem(title: "Turn into Page", action: .turnIntoPage, symbol: "doc.text"),
            ],
            dates + [
                RowMenuItem(title: "Choose Date…", action: .openDatePopover, symbol: "calendar", key: .letter("d")),
            ],
            [RowMenuItem(title: "Set Deadline…", action: .setDeadline, symbol: "flag")]
                + (task.deadlineAt == nil ? [] : [RowMenuItem(title: "Clear Deadline", action: .clearDeadline, symbol: "flag.slash")]),
            [
                RowMenuItem(
                    title: "Delete",
                    action: .deleteSelection,
                    symbol: "trash",
                    key: KeyChord(.delete, .command),
                    isDestructive: true
                ),
            ],
        ]
    }

    /// The day a preset resolves to, the way the date popover names it (`Sat`, `28 Sep`),
    /// or `nil` where it would only repeat the title, as for Today and Tomorrow.
    private func rowMenuDetail(for shortcut: DateShortcut) -> String? {
        guard let date = resolvedDate(for: shortcut) else { return nil }
        let day = InputDateFormatting.day(date, now: store.now, calendar: store.calendar)
        return day == shortcut.title ? nil : day
    }
}

extension DateShortcut {
    /// The leading icon for this preset in the row menu.
    var menuSymbol: String {
        switch self {
        case .today: "star"
        case .tomorrow: "sunrise"
        case .thisWeekend: "sofa"
        case .nextWeek: "arrow.right.circle"
        case .clear: "tray"
        }
    }
}

// MARK: - Menu shortcut column

extension KeyChord {
    /// This chord as a SwiftUI shortcut, so a menu draws it in its own right-aligned
    /// shortcut column instead of the title spelling it out.
    ///
    /// Only used inside the row's context menu, where AppKit honours it just while the
    /// menu is open: a bare `T` there never competes with typing in a text field.
    var menuShortcut: KeyboardShortcut {
        let equivalent: KeyEquivalent = switch key {
        case .character(let character): KeyEquivalent(character)
        case .upArrow: .upArrow
        case .downArrow: .downArrow
        case .leftArrow: .leftArrow
        case .rightArrow: .rightArrow
        case .space: .space
        case .return: .return
        case .escape: .escape
        case .delete: .delete
        case .tab: .tab
        }
        var flags: EventModifiers = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return KeyboardShortcut(equivalent, modifiers: flags)
    }
}
