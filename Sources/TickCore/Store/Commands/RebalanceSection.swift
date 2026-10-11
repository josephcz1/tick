import Foundation

/// Renumber a whole section at `index * gap`.
///
/// Only reached when ``SortKey/between(_:_:)`` returns `nil`, which the fractional
/// scheme is designed to make approximately never. It is always the first child of a
/// ``CompositeCommand``, so the renumbering and whatever needed the room undo together.
///
/// Renumbered rows keep their `updatedAt`: their position changed, nothing the user
/// wrote did, and ``previousKeys`` restores the old numbering exactly.
struct RebalanceSection: Command {
    /// Fresh keys, keyed by task id.
    let keys: [UUID: Double]

    /// The keys ``keys`` replaced.
    let previousKeys: [UUID: Double]

    var undoName: String { "Reorder" }

    @MainActor
    @discardableResult
    func apply(to store: TaskStore) -> [TaskChange] {
        assign(keys, in: store)
    }

    @MainActor
    @discardableResult
    func revert(in store: TaskStore) -> [TaskChange] {
        assign(previousKeys, in: store)
    }

    /// Write one key map, in a stable order so the resulting change list is deterministic.
    @MainActor
    private func assign(_ map: [UUID: Double], in store: TaskStore) -> [TaskChange] {
        var changes: [TaskChange] = []
        for id in map.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let key = map[id] else { continue }
            changes += store.changes(mutating: id, sync: .user([.sortKey])) { $0.sortKey = key }
        }
        return changes
    }
}
