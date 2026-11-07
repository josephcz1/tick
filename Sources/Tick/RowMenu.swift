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

/// One item in a row's right-click menu: just its words, so the menu reads at a glance.
/// The keys and the days a date lands on live in the shortcut sheet and the date popover.
struct RowMenuItem: Hashable, Identifiable {
    let title: String

    /// The ordinary action the item runs, via ``AppController/perform(_:onRow:)``.
    let action: AppAction

    /// Only Delete, drawn in red (``DeleteMenuButton``).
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
    /// command, each by name alone. The view renders this and nothing else, so what the menu
    /// offers is tested here rather than in a window.
    func rowMenu(for task: Task) -> [[RowMenuItem]] {
        // A list shows only open rows, so a row's menu always ticks it off.
        let complete = RowMenuItem(title: "Complete", action: .toggleComplete)
        let editTitle = RowMenuItem(title: "Edit Title", action: .beginInlineEdit)
        let delete = RowMenuItem(title: "Delete", action: .deleteSelection, isDestructive: true)
        // A subtask has no date and no notes of its own, so its menu is what it does have.
        if store.isSubtask(task) { return [[complete, editTitle], [delete]] }

        let dates = DateShortcut.allCases
            // No Date takes away the day and the deadline, so a row with neither has none.
            .filter { $0 != .clear || !task.isUndated }
            .map { RowMenuItem(title: $0.title, action: .schedule($0)) }

        return [
            [
                complete,
                editTitle,
                RowMenuItem(title: "Notes…", action: .openNotes),
            ],
            dates
                // The date popover's field sets a deadline (`by friday`); this takes one away
                // and leaves the day, which No Date would not.
                + (task.deadlineAt == nil ? [] : [RowMenuItem(title: "Clear Deadline", action: .clearDeadline)])
                + [RowMenuItem(title: "Choose Date…", action: .openDatePopover)],
            [delete],
        ]
    }
}

/// A menu's Delete, in red so it stands apart from the plain items above it. AppKit draws
/// a menu item in the colour its title carries, and a destructive role alone leaves it
/// black, so the colour goes on the text.
struct DeleteMenuButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Text(title).foregroundStyle(.red)
        }
    }
}
