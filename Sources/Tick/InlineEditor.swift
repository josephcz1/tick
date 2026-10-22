import Foundation
import SwiftUI

/// The one inline-edit session in the app: its draft text, and the things that can happen
/// to it.
///
/// Both slices needed a piece of this. The list owns the editor's appearance, because the
/// editor has to sit inside a task's or a subtask's row it already lays out;
/// ``AppController`` owns the draft and the focus transitions, because `Return` and `Esc`
/// are keyboard commands and the focus machine is authoritative over those. Handing the list this value is what
/// keeps those two facts from becoming two draft buffers and two commit paths - which is
/// exactly the shape of bug where a menu item commits a stale title.
///
/// The add row a task's `+` opens is an inline edit too, of a subtask not yet added: the
/// same draft, the same keys, the same commit when the window moves on.
@MainActor
struct InlineEditor {
    /// The live draft. There is exactly one, and it lives on ``AppController``.
    let text: Binding<String>

    /// The task whose add row is open, or `nil`. Read live, so a gesture that closes the
    /// row and then lays out the list sees it closed.
    let addRowTask: () -> UUID?

    /// Start editing a specific row. Used by a double-click; the keyboard's `Return`
    /// reaches the same code through ``AppAction/beginInlineEdit``.
    let begin: (UUID) -> Void

    /// Open the add row under a task: a click on its `+`.
    let beginAddingSubtask: (UUID) -> Void

    /// `Return`: re-run the parser over the draft and end the edit, or in the add row, add
    /// the subtask and open the next. Reschedule path five.
    let commit: () -> Void

    /// The window moving on - a click elsewhere, a drag: as ``commit`` for a row's title,
    /// and in the add row the draft is kept as a subtask and the row closes.
    let finish: () -> Void

    /// Throw the draft away and end the edit.
    let cancel: () -> Void
}

extension InlineEditor {
    /// The session as ``AppController`` runs it.
    init(controller: AppController) {
        self.init(
            text: Binding(get: { controller.inlineEditText }, set: { controller.inlineEditText = $0 }),
            addRowTask: { controller.subtaskDraft?.parentID },
            begin: { controller.beginInlineEdit(for: $0) },
            beginAddingSubtask: { controller.beginAddingSubtask(to: $0) },
            commit: { controller.perform(.commitInlineEdit) },
            finish: { controller.finishInlineEdit() },
            cancel: { controller.perform(.cancelInlineEdit) }
        )
    }
}
