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
    public static func between(_ a: Double?, _ b: Double?) -> Double? {
        fatalError("unimplemented")
    }

    /// Fresh keys for a whole section, `index * gap`.
    ///
    /// Expected to run approximately never.
    public static func rebalanced(count: Int) -> [Double] {
        fatalError("unimplemented")
    }

    /// The key for a newly added task, placing it chronologically among `peers`.
    ///
    /// `peers` must be the tasks already in the destination section, sorted by `sortKey`.
    /// After this initial placement any manual drag is authoritative forever: nothing
    /// ever re-sorts a section chronologically again.
    ///
    /// Ordering among peers is by due date, with all-day tasks above timed ones on the
    /// same day, then by `createdAt`.
    ///
    /// - Returns: `nil` when a rebalance is required first.
    public static func chronologicalInsertion(of task: Task, among peers: [Task]) -> Double? {
        fatalError("unimplemented")
    }

    /// The key that moves `taskID` to `index` within `section`, where `section` is the
    /// destination's current rows sorted by `sortKey` and *excluding* the moved task.
    ///
    /// - Returns: `nil` when a rebalance is required first.
    public static func key(forInserting index: Int, into section: [Task]) -> Double? {
        fatalError("unimplemented")
    }
}
