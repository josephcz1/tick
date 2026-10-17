import Foundation

/// What a page holds of its own, beyond the tasks its tag files into it.
///
/// A page is its tag: `school` is the page every task titled `… #school` lives in. The
/// tasks stay in their titles, so a page needs no membership of its own; this record
/// exists once the page has something else - a display name, notes, a goal, a timeframe,
/// the ideas kind - or was made with New Page. A tag with no record still shows as a page.
///
/// Mirrors the `page` table one-for-one.
public struct Page: Identifiable, Hashable, Sendable {
    /// How a page shows its undated items.
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        /// A checklist, like every other list in Tick.
        case list
        /// Bullets without checkboxes, for things not yet tasks.
        case ideas
    }

    /// `page.tag` - the tag, lowercased and without `#`. Never changes once the page
    /// exists: renaming changes ``title`` only.
    public var tag: String

    /// `page.title` - the name the user gave the page, or `nil` to show one made from the
    /// tag. See ``displayName``.
    public var title: String?

    /// `page.notes` - plain text, `nil` when empty.
    public var notes: String?

    /// `page.kind`.
    public var kind: Kind

    /// `page.goal_target` - how many of the page's tasks the goal asks to be ticked off,
    /// or `nil` for no goal.
    public var goalTarget: Int?

    /// `page.goal_start` and `page.goal_end` - the period the goal counts completions in.
    public var goalStart: Date?
    public var goalEnd: Date?

    /// `page.timeframe_label` and `page.timeframe_end` - a rough "when", such as
    /// `next summer`, and the day it ends. A label: it moves nothing.
    public var timeframeLabel: String?
    public var timeframeEnd: Date?

    /// `page.created_at`.
    public var createdAt: Date

    /// `page.updated_at`. Never synced, as for tasks.
    public var updatedAt: Date

    public var id: String { tag }

    public init(
        tag: String,
        title: String? = nil,
        notes: String? = nil,
        kind: Kind = .list,
        goalTarget: Int? = nil,
        goalStart: Date? = nil,
        goalEnd: Date? = nil,
        timeframeLabel: String? = nil,
        timeframeEnd: Date? = nil,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.tag = tag
        self.title = title
        self.notes = notes
        self.kind = kind
        self.goalTarget = goalTarget
        self.goalStart = goalStart
        self.goalEnd = goalEnd
        self.timeframeLabel = timeframeLabel
        self.timeframeEnd = timeframeEnd
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// The name the sidebar and the page header show: ``title`` when set, otherwise
    /// the tag with `-` and `_` shown as spaces and its first letter capitalised, so
    /// `japan-trip` shows as "Japan trip".
    public var displayName: String { Self.displayName(title: title, tag: tag) }

    /// See ``displayName``; for a tag with no page record, pass `title: nil`.
    public static func displayName(title: String?, tag: String) -> String {
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return title }
        let spaced = tag.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }
}

extension Tags {
    /// `true` when `name` is a tag as ``names(in:)`` reports it: a letter, then letters,
    /// digits, `-` and `_`, lowercased, without `#`.
    public static func isName(_ name: String) -> Bool {
        name == name.lowercased() && query("#" + name) == name
    }
}
