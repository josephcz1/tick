import Foundation
import SwiftUI

/// The date popover, as the list sees it.
///
/// The popover is attached to the date cell of the row it is about, rather than to the
/// list's bounds: the spec makes the date cell "a real control at a fixed position on
/// every row", and a popover that points somewhere else is a popover about nothing in
/// particular. Anchoring it needs the row, and building it needs ``AppController``, so
/// this value carries the second down to the first.
///
/// There is only ever one open, because ``targetID`` is one optional id.
@MainActor
struct DatePopoverPresenter {
    /// The row the popover is open on, or `nil` when it is closed.
    let targetID: UUID?

    /// Open it on a row. `D`, or a click on the date cell.
    let open: (UUID) -> Void

    /// Close it without choosing anything.
    let close: () -> Void

    /// The popover's body. Built lazily, so nothing is constructed while it is closed.
    let content: () -> AnyView

    /// Whether the popover is open on this particular row. Dismissing from inside
    /// SwiftUI - a click outside, `Esc` - comes back through the setter.
    func isPresented(for taskID: UUID) -> Binding<Bool> {
        Binding(
            get: { targetID == taskID },
            set: { presented in
                guard !presented, targetID == taskID else { return }
                close()
            }
        )
    }
}
