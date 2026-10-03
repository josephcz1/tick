import Foundation

/// Which colour each `#tag` wears, as a slot in a small fixed palette the app draws.
///
/// A tag is given a slot the first time it appears and keeps it for good, so `#pset`
/// never changes colour under the user. A new tag takes the slot fewest *live* tags
/// (tags on some task right now) are using, lowest slot first on a tie, so no two live
/// tags share a colour until there are more of them than ``slotCount``.
///
/// Slots of tags that have left every task are kept, so a tag that comes back (an undo,
/// or the same word typed again) comes back in its old colour. They do not count as
/// used, so their colour is free for the next new tag.
public struct TagColors: Equatable, Sendable {
    /// How many colours the palette has. The app's palette must have exactly this many.
    public static let slotCount = 7

    /// Every tag ever given a colour, by lowercased name.
    public private(set) var slots: [String: Int]

    /// Starts from remembered slots, dropping any outside the palette.
    public init(slots: [String: Int] = [:]) {
        self.slots = slots.filter { (0..<Self.slotCount).contains($0.value) }
    }

    /// The slot `tag` wears, or `nil` when it has never been given one.
    public func slot(for tag: String) -> Int? {
        slots[tag]
    }

    /// `true` when every one of `tags` already has a slot.
    public func hasSlots(for tags: [String]) -> Bool {
        tags.allSatisfy { slots[$0] != nil }
    }

    /// Gives each of `tags` that has no slot yet the least used one, in order.
    ///
    /// - Parameters:
    ///   - tags: The tags to colour, in the order they should claim slots.
    ///   - live: Every tag on some task right now. Only these count as using a slot.
    /// - Returns: `true` when any slot was handed out.
    @discardableResult
    public mutating func assign(_ tags: [String], live: Set<String>) -> Bool {
        var usage = Array(repeating: 0, count: Self.slotCount)
        for tag in live {
            if let slot = slots[tag] { usage[slot] += 1 }
        }
        var changed = false
        for tag in tags where slots[tag] == nil {
            // `min(by:)` keeps the first of equal elements, so a tie goes to the lowest slot.
            let slot = usage.indices.min { usage[$0] < usage[$1] } ?? 0
            slots[tag] = slot
            usage[slot] += 1
            changed = true
        }
        return changed
    }
}
