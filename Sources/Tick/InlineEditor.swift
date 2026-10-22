import Foundation
import SwiftUI

/// The one inline-edit session in the app: its draft text, and the three things that can
/// happen to it.
///
/// Both slices needed a piece of this. The list owns the editor's appearance, because the
/// editor has to sit inside a task's or a subtask's row it already lays out;
/// ``AppController`` owns the draft and the focus transitions, because `Return` and `Esc`
/// are keyboard commands and the focus machine is authoritative over those. Handing the list this value is what
/// keeps those two facts from becoming two draft buffers and two commit paths - which is
/// exactly the shape of bug where a menu item commits a stale title.
@MainActor
struct InlineEditor {
    /// The live draft. There is exactly one, and it lives on ``AppController``.
    let text: Binding<String>

    /// Start editing a specific row. Used by a double-click; the keyboard's `Return`
    /// reaches the same code through ``AppAction/beginInlineEdit``.
    let begin: (UUID) -> Void

    /// Re-run the parser over the draft and end the edit. Reschedule path five.
    let commit: () -> Void

    /// Throw the draft away and end the edit.
    let cancel: () -> Void
}
