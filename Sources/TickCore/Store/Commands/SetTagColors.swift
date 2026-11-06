import Foundation

/// The user's choice of a tag's colour, from a page's Color menu: the tag and any tag it
/// swapped colours with, before and after.
///
/// Colours are not rows, so nothing here is a ``TaskChange``: the store remembers them
/// beside the session and, with sync on, sends them as a new choice, undo included, so
/// the other Mac shows the colours this one does.
public struct SetTagColors: Command {
    public let before: [String: Int]
    public let after: [String: Int]
    public let undoName = "Change Color"

    public init(before: [String: Int], after: [String: Int]) {
        self.before = before
        self.after = after
    }

    @MainActor
    @discardableResult
    public func apply(to store: TaskStore) -> [TaskChange] {
        store.wearTagColors(after)
        return []
    }

    @MainActor
    @discardableResult
    public func revert(in store: TaskStore) -> [TaskChange] {
        store.wearTagColors(before)
        return []
    }
}
