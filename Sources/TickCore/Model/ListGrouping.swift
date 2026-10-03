import Foundation

/// How the one list is laid out: by when things are due, or by `#tag`.
///
/// Remembered between launches (see ``SessionState``). Nothing about a task changes with
/// it; it only decides which headers the rows sit under.
public enum ListGrouping: String, CaseIterable, Hashable, Sendable {
    /// Today, Tomorrow, Next 7 Days, Later, Someday, Done. The default.
    case day

    /// One group per tag, then untagged tasks, then Done.
    case tag

    /// The switch's label.
    public var title: String {
        switch self {
        case .day: "Day"
        case .tag: "Tag"
        }
    }
}

/// One header in the list and the rows under it.
///
/// In ``ListGrouping/day`` every group is a ``Section``. In ``ListGrouping/tag`` the
/// groups are tags, then ``untagged``, then ``Section/done``: finished work keeps its own
/// collapsed group at the bottom whichever way the list is laid out.
public enum ListGroup: Hashable, Sendable, Identifiable {
    case section(Section)
    case tag(String)
    case untagged

    public var id: String {
        switch self {
        case .section(let section): "section-\(section.id)"
        case .tag(let name): "tag-\(name)"
        case .untagged: "untagged"
        }
    }

    /// The header text, before the view uppercases it.
    public var title: String {
        switch self {
        case .section(let section): section.title
        case .tag(let name): "#\(name)"
        case .untagged: "No Tag"
        }
    }

    /// The date section, when this group is one.
    public var section: Section? {
        if case .section(let section) = self { return section }
        return nil
    }

    /// The tag, when this group is one.
    public var tag: String? {
        if case .tag(let name) = self { return name }
        return nil
    }
}

/// A tag the tag bar offers, with how many open tasks carry it.
public struct TagCount: Hashable, Sendable, Identifiable {
    public let tag: String

    /// Open tasks carrying the tag, outside Done. Ticked-off rows still on screen today
    /// do not count, so the number is what is left to do.
    public let openCount: Int

    public var id: String { tag }

    public init(tag: String, openCount: Int) {
        self.tag = tag
        self.openCount = openCount
    }
}
