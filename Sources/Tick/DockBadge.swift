import AppKit
import Observation
import TickCore

/// The Dock icon badge: how many open tasks are left in Today.
///
/// The count is ``TaskStore/openTodayCount``, a pure rule in `TickCore`. This type only
/// watches it and writes the label. It observes that one property with
/// `withObservationTracking`, which tracks exactly what the count reads (the tasks and
/// the section context), so a capture-field keystroke or a `Cmd-F` filter never walks the
/// task array.
@MainActor
final class DockBadge {
    /// Counts at or above this show as ``overflowLabel`` rather than growing the badge.
    static let overflowThreshold = 1000
    static let overflowLabel = "999+"

    private let store: TaskStore
    private let apply: @MainActor (String?) -> Void

    /// The label last written. Starts `nil`, matching a fresh Dock tile.
    private(set) var label: String?

    /// - Parameter apply: Writes the label. Defaults to the real Dock tile; tests record.
    init(
        store: TaskStore,
        apply: @escaping @MainActor (String?) -> Void = { NSApp.dockTile.badgeLabel = $0 }
    ) {
        self.store = store
        self.apply = apply
    }

    /// The badge text for a count: none at zero, the number itself, capped at `999+`.
    static func label(for count: Int) -> String? {
        guard count > 0 else { return nil }
        guard count < overflowThreshold else { return overflowLabel }
        return String(count)
    }

    /// Show the current count and keep following it for the life of the object.
    func start() {
        refresh()
    }

    /// Read the count under observation, then write it.
    ///
    /// `onChange` fires once, before the change lands, so the re-read hops to the next
    /// main-actor turn; a burst of changes in one turn costs one recount.
    private func refresh() {
        let count = withObservationTracking {
            store.openTodayCount
        } onChange: { [weak self] in
            _Concurrency.Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        show(count: count)
    }

    /// Write the label for `count`, doing nothing when it would not change.
    func show(count: Int) {
        let next = Self.label(for: count)
        guard next != label else { return }
        label = next
        apply(next)
    }
}
