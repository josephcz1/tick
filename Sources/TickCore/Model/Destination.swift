import Foundation

/// Which list the window shows: the sidebar's selection.
///
/// Written to ``SessionState`` as it changes, though Tick always opens on the Inbox.
/// Nothing about a task changes with it; it only decides which rows are on screen.
public enum Destination: Hashable, Sendable {
    /// Every open task, by day: Today, the days of the week ahead, the months after them,
    /// and No date. What Tick opens on.
    case inbox

    /// What needs the user today: tasks planned for today or carried from earlier, and
    /// deadlines due today or missed.
    case today

    /// The Study view: study time, not tasks. It lists no task, so a key that acts on a
    /// row finds none, while the capture field and a search work as anywhere.
    case study

    /// One page: every task carrying its tag. The tag, lowercased.
    case page(String)

    /// The form ``SessionState`` stores: `today`, `inbox`, `study` or `page:<tag>`.
    public var rawValue: String {
        switch self {
        case .today: "today"
        case .inbox: "inbox"
        case .study: "study"
        case .page(let tag): "page:\(tag)"
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "today": self = .today
        case "inbox": self = .inbox
        // The list of what lay ahead, which an earlier build remembered by either name,
        // is the Inbox's now.
        case "scheduled", "upcoming": self = .inbox
        case "study": self = .study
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
/// Today is one group. The Inbox has Today's, then a group per day for a week, one per
/// month after that, and No date. A page is one group of its own. No group holds a
/// ticked-off task.
public enum ListGroup: Hashable, Sendable, Identifiable {
    /// Today's rows, in the Today view and at the top of the Inbox: `.section(.today)`.
    case section(Section)
    /// The Inbox's tasks with no day and no deadline.
    case noDate
    /// One day of the Inbox's week ahead, by its start.
    case day(Date)
    /// One month of the Inbox after its week, by the start of its first day.
    case month(Date)
    case page(String)

    public var id: String {
        switch self {
        case .section(let section): "section-\(section.id)"
        case .noDate: "no-date"
        case .day(let start): "day-\(start.timeIntervalSince1970)"
        case .month(let start): "month-\(start.timeIntervalSince1970)"
        case .page(let tag): "page-\(tag)"
        }
    }

    /// The header text for the groups that need no calendar to name, before the view
    /// uppercases it. A day's and a month's are the view's to format.
    public var title: String {
        switch self {
        case .section(let section): section.title
        case .noDate: "No date"
        case .day, .month: ""
        case .page(let tag): Page.displayName(title: nil, tag: tag)
        }
    }

    /// Rows past which the group collapses to its header, or `nil` for never: Later's
    /// rule, kept by each month of the Inbox.
    public var collapseThreshold: Int? {
        switch self {
        case .month: 15
        case .section(let section): section.collapseThreshold
        case .noDate, .day, .page: nil
        }
    }

    /// `true` when the group can fold to its header with `rowCount` rows: a month past
    /// ``collapseThreshold``. Such a group starts folded.
    public func isCollapsible(rowCount: Int) -> Bool {
        guard let threshold = collapseThreshold else { return false }
        return rowCount > threshold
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
