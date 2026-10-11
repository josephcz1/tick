import Foundation

/// Fractional ordering: `sortKey` is a `Double`, not an integer position, so a drag
/// rewrites exactly one row.
public enum SortKey {
    /// The spacing between freshly numbered rows.
    public static let gap: Double = 1024

    /// The smallest interval that can still be bisected. Below this, rebalance.
    public static let minimumGap: Double = 1e-4

    /// A key that orders strictly between `a` and `b`.
    ///
    /// ```
    /// between(nil, b)   = b - gap        // dropped at the top
    /// between(a, nil)   = a + gap        // dropped at the bottom
    /// between(nil, nil) = 0              // first task in an empty list
    /// between(a, b)     = (b - a) > minimumGap ? a + (b - a)/2 : nil
    /// ```
    ///
    /// - Returns: `nil` when the neighbours are too close to bisect, which is the
    ///   caller's signal to ``rebalanced(count:)`` the section and retry.
    ///
    /// - Parameter jitter: Where in the room the key lands, from -0.5 to 0.5; `0` is the
    ///   middle the rules above describe. Each Mac uses its own (``jitter(for:)``) once sync
    ///   is on, so two Macs inserting at one spot at once pick different keys.
    public static func between(_ a: Double?, _ b: Double?, jitter: Double = 0) -> Double? {
        let offset = min(max(jitter, -0.5), 0.5)
        switch (a, b) {
        case (nil, nil):
            return offset * gap / 4
        case (nil, .some(let upper)):
            return upper - gap + offset * gap / 4
        case (.some(let lower), nil):
            return lower + gap + offset * gap / 4
        case (.some(let lower), .some(let upper)):
            guard (upper - lower) > minimumGap else { return nil }
            return lower + (upper - lower) * (0.5 + offset / 2)
        }
    }

    /// A device's own jitter: a fixed fraction from -0.5 to 0.5 read from its id, the same
    /// on every launch and different for two devices.
    public static func jitter(for device: SyncDeviceID) -> Double {
        // FNV-1a, so the value never depends on Swift's per-launch hash seed.
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in device.rawValue.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        return Double(hash % 1_000_000) / 1_000_000 - 0.5
    }

    /// Fresh keys for a whole section, `index * gap`.
    ///
    /// Expected to run approximately never.
    public static func rebalanced(count: Int) -> [Double] {
        guard count > 0 else { return [] }
        return (0..<count).map { Double($0) * gap }
    }

    /// The key for a newly added task, placing it chronologically among `peers`.
    ///
    /// `peers` must be the open tasks already in the destination section, sorted by `sortKey`.
    /// After this initial placement any manual drag is authoritative forever: nothing
    /// ever re-sorts a section chronologically again.
    ///
    /// Ordering among peers is by due date, with all-day tasks above timed ones on the
    /// same day, then by `createdAt`.
    ///
    /// - Returns: `nil` when a rebalance is required first.
    public static func chronologicalInsertion(of task: Task, among peers: [Task]) -> Double? {
        key(forInserting: chronologicalIndex(of: task, among: peers), into: peers)
    }

    /// The key that moves `taskID` to `index` within `section`, where `section` is the
    /// destination's current open rows sorted by `sortKey` and *excluding* the moved task.
    ///
    /// - Returns: `nil` when a rebalance is required first.
    public static func key(forInserting index: Int, into section: [Task], jitter: Double = 0) -> Double? {
        let position = min(max(index, 0), section.count)
        let lower = position > 0 ? section[position - 1].sortKey : nil
        let upper = position < section.count ? section[position].sortKey : nil
        return between(lower, upper, jitter: jitter)
    }

    // MARK: - Chronological placement

    /// The index at which `task` belongs chronologically among `peers`, where `peers`
    /// is the destination section's open rows sorted by `sortKey`.
    ///
    /// The first peer that already sorts after `task` wins; a section the user has
    /// dragged into a non-chronological order is never re-sorted, only inserted into.
    static func chronologicalIndex(of task: Task, among peers: [Task]) -> Int {
        peers.firstIndex { precedes(task, $0) } ?? peers.count
    }

    /// Strict chronological ordering of two tasks.
    ///
    /// Dated tasks come before Someday ones. All-day tasks sort above timed ones on the
    /// same day, which falls out of comparing `dueAt` because an all-day task's `dueAt`
    /// is the start of its day; the explicit `dueHasTime` step only breaks a midnight
    /// tie. `createdAt` then `id` make the order total, so placement is deterministic.
    static func precedes(_ lhs: Task, _ rhs: Task) -> Bool {
        switch (lhs.dueAt, rhs.dueAt) {
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case (.some(let left), .some(let right)) where left != right:
            return left < right
        default:
            break
        }
        if lhs.dueHasTime != rhs.dueHasTime { return !lhs.dueHasTime }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
