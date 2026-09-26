import Foundation
import TickCore

/// The `Title  (Key)` shape every menu item that has a bare-key shortcut uses, so the
/// menu bar and the row menu teach the keys in the same words.
enum MenuTitle {
    static func with(_ title: String, key: String) -> String {
        "\(title)  (\(key))"
    }
}

extension DateShortcut {
    /// The key as a menu names it: `T`, `M`, `W`, `N`, `X`.
    var keyLabel: String { String(key).uppercased() }
}

/// One item in a row's right-click menu.
struct RowMenuItem: Hashable, Identifiable {
    let title: String

    /// The ordinary action the item runs, via ``AppController/perform(_:onRow:)``.
    let action: AppAction

    /// Only Delete.
    var isDestructive = false

    var id: AppAction { action }
}

/// The row menu, as the list sees it: what to offer for a row, and where a choice goes.
/// Like ``DatePopoverPresenter`` it carries ``AppController`` down to the rows without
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
    /// command, each naming its key so the menu teaches it. The view renders this and
    /// nothing else, so what the menu offers is tested here rather than in a window.
    func rowMenu(for task: Task) -> [[RowMenuItem]] {
        let dates = DateShortcut.allCases
            // Clearing the date of a Someday row would do nothing.
            .filter { $0 != .clear || task.dueAt != nil }
            .map { RowMenuItem(title: rowMenuTitle(for: $0), action: .schedule($0)) }

        return [
            [
                RowMenuItem(
                    title: MenuTitle.with(task.isCompleted ? "Reopen" : "Complete", key: "Space"),
                    action: .toggleComplete
                ),
                RowMenuItem(title: MenuTitle.with("Edit Title", key: "Return"), action: .beginInlineEdit),
            ],
            dates + [RowMenuItem(title: MenuTitle.with("Choose Date…", key: "D"), action: .openDatePopover)],
            [RowMenuItem(title: MenuTitle.with("Delete", key: "⌘⌫"), action: .deleteSelection, isDestructive: true)],
        ]
    }

    /// A preset with the day it resolves to, the way the date popover shows it:
    /// `Next Week · 28 Sep  (N)`. The day is left out where it would only repeat the
    /// title, as it does for Today and Tomorrow.
    private func rowMenuTitle(for shortcut: DateShortcut) -> String {
        guard let date = resolvedDate(for: shortcut) else {
            return MenuTitle.with(shortcut.title, key: shortcut.keyLabel)
        }
        let day = InputDateFormatting.day(date, now: store.now, calendar: store.calendar)
        let title = day == shortcut.title ? shortcut.title : "\(shortcut.title) · \(day)"
        return MenuTitle.with(title, key: shortcut.keyLabel)
    }
}
