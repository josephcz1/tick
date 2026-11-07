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

    /// Starts from remembered or resolved slots, dropping any outside the palette.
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

    /// The slots to show, from the slots both Macs have chosen and the tags live now.
    ///
    /// Each Mac chooses a colour for a new tag on its own, so two Macs can give two new
    /// tags the same slot at once. While a free slot remains, of two live tags sharing a
    /// slot the one chosen later moves to the least used slot, lowest first on a tie. The
    /// rule reads only its inputs, so both Macs show the same colours once they hold the
    /// same choices and the same tasks, and nothing has to be written back.
    public static func resolving(_ chosen: [String: Stamped<Int>], live: Set<String>) -> [String: Int] {
        var slots = chosen.mapValues(\.value).filter { (0..<slotCount).contains($0.value) }
        var usage = Array(repeating: 0, count: slotCount)
        for tag in live {
            if let slot = slots[tag] { usage[slot] += 1 }
        }
        // Oldest choice first, so the tag that keeps a contested slot is the one that had it.
        let order = live.filter { chosen[$0] != nil }.sorted { lhs, rhs in
            guard let left = chosen[lhs], let right = chosen[rhs] else { return lhs < rhs }
            return left.stamp != right.stamp ? left.stamp < right.stamp : lhs < rhs
        }
        var taken: Set<Int> = []
        for tag in order {
            guard let slot = slots[tag] else { continue }
            guard taken.contains(slot) else {
                taken.insert(slot)
                continue
            }
            guard usage.contains(0) else { continue }
            let free = usage.indices.min { usage[$0] < usage[$1] } ?? slot
            usage[slot] -= 1
            usage[free] += 1
            slots[tag] = free
            taken.insert(free)
        }
        return slots
    }

    /// The slots that change when the user gives `tag` the colour `slot`: `tag` takes it,
    /// and every other tag wearing it takes the colour `tag` had, so a choice swaps two
    /// colours rather than making two tags share one. A tag on no task swaps too: were it
    /// to come back still wearing `slot`, sync would move the later choice, the user's.
    /// Empty when `tag` already wears `slot`, has no colour yet, or `slot` is outside the
    /// palette.
    ///
    /// With sync on, `chosen` is each tag's stored choice (``SyncReplica/tagColors``). A tag
    /// whose choice is either of the two colours, though sync shows it another, is chosen
    /// anew at the colour it shows: its older choice would otherwise win that colour back.
    public func picking(_ slot: Int, for tag: String, chosen: [String: Int] = [:]) -> [String: Int] {
        guard (0..<Self.slotCount).contains(slot), let old = slots[tag], old != slot else { return [:] }
        var changed = [tag: slot]
        for (other, worn) in slots where worn == slot && other != tag {
            changed[other] = old
        }
        for (other, choice) in chosen where choice == slot || choice == old {
            guard changed[other] == nil, let worn = slots[other], worn != choice else { continue }
            changed[other] = worn
        }
        return changed
    }

    /// Wears `changed` over the slots there are, dropping any outside the palette.
    public mutating func wear(_ changed: [String: Int]) {
        for (tag, slot) in changed where (0..<Self.slotCount).contains(slot) {
            slots[tag] = slot
        }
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
