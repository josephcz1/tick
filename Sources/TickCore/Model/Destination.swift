import Foundation

/// Which list the window shows: the sidebar's selection.
///
/// Remembered between launches (see ``SessionState``). Nothing about a task changes
/// with it; it only decides which rows are on screen.
public enum Destination: Hashable, Sendable {
    /// What needs the user today: tasks planned for today or carried from earlier,
    /// deadlines within ``Lens/deadlineLeadDays`` days or missed, and the Done section.
    case today

    /// Tomorrow onward, and Someday.
    case upcoming

    /// One page: every task carrying its tag. The tag, lowercased.
    case page(String)

    /// The form ``SessionState`` stores: `today`, `upcoming` or `page:<tag>`.
    public var rawValue: String {
        switch self {
        case .today: "today"
        case .upcoming: "upcoming"
        case .page(let tag): "page:\(tag)"
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "today": self = .today
        case "upcoming": self = .upcoming
        default:
            guard rawValue.hasPrefix("page:") else { return nil }
            let tag = String(rawValue.dropFirst("page:".count))
            guard Tags.isName(tag) else { return nil }
            self = .page(tag)
        }
    }

    /// The page's tag, when this is a page.
    public var pageTag: String? {
        if case .page(let tag) = self { return tag }
        return nil
    }
}

/// One header in the list and the rows under it.
///
/// Today and Upcoming group their rows under ``Section``s; a page is one group of its
/// own. Finished work keeps its own collapsed Done group at the bottom.
public enum ListGroup: Hashable, Sendable, Identifiable {
    case section(Section)
    case page(String)

    public var id: String {
        switch self {
        case .section(let section): "section-\(section.id)"
        case .page(let tag): "page-\(tag)"
        }
    }

    /// The header text, before the view uppercases it.
    public var title: String {
        switch self {
        case .section(let section): section.title
        case .page(let tag): Page.displayName(title: nil, tag: tag)
        }
    }

    /// The date section, when this group is one.
    public var section: Section? {
        if case .section(let section) = self { return section }
        return nil
    }

    /// The page's tag, when this group is a page.
    public var pageTag: String? {
        if case .page(let tag) = self { return tag }
        return nil
    }
}
