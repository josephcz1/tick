import Foundation
import SwiftUI

/// A popover that belongs to one row - the date popover or the notes box - as the list
/// sees it.
///
/// The popover is attached to the part of the row it is about, rather than to the list's
/// bounds: the date popover to the date cell, which the spec makes "a real control at a
/// fixed position on every row", and the notes box to the title. A popover that points
/// somewhere else is a popover about nothing in particular. Anchoring it needs the row,
/// and building it needs ``AppController``, so this value carries the second down to the
/// first.
///
/// There is only ever one open of each kind, because ``targetID`` is one optional id.
@MainActor
struct RowPopoverPresenter {
    /// The row the popover is open on, or `nil` when it is closed.
    let targetID: UUID?

    /// Open it on a row: `D` or a click on the date cell for dates, `Cmd-I` or a click on
    /// the note icon for notes.
    let open: (UUID) -> Void

    /// Close it on that row, when it is still open there. The date popover applies
    /// nothing; the notes box saves what was typed.
    ///
    /// SwiftUI reports a dismissal through a binding it built while the popover was open on
    /// that row, and can do so after the popover has moved to another row, once the old
    /// one has finished closing. Naming the row keeps that late report from closing the
    /// popover just opened on the next.
    let close: (UUID) -> Void

    /// The popover's body. Built lazily, so nothing is constructed while it is closed.
    let content: () -> AnyView

    /// Whether the popover is open on this particular row. Dismissing from inside
    /// SwiftUI - a click outside, `Esc` - comes back through the setter.
    func isPresented(for taskID: UUID) -> Binding<Bool> {
        Binding(
            get: { targetID == taskID },
            set: { presented in
                guard !presented else { return }
                close(taskID)
            }
        )
    }
}
