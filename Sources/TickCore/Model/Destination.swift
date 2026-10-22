import Foundation

/// Which list the window shows: the sidebar's selection.
///
/// Remembered between launches (see ``SessionState``). Nothing about a task changes
/// with it; it only decides which rows are on screen.
public enum Destination: Hashable, Sendable {
    /// What needs the user today: tasks planned for today or carried from earlier,
    /// deadlines within ``Lens/deadlineLeadDays`` days or missed, and the Done section.
    case today

    /// Every open task with no day, no deadline and no tag, by hand, with what was ticked
    /// off below it.
    case inbox

    /// Every task with a day after today, or with no day and a deadline after today: by day
    /// for a week, then by month.
    case scheduled

    /// The Study view: study time, not tasks. It lists no task, so a key that acts on a
    /// row finds none, while the capture field and a search work as anywhere.
    case study

    /// One page: every task carrying its tag. The tag, lowercased.
    case page(String)

    /// The form ``SessionState`` stores: `today`, `inbox`, `scheduled`, `study` or
    /// `page:<tag>`.
    public var rawValue: String {
        switch self {
        case .today: "today"
        case .inbox: "inbox"
        case .scheduled: "scheduled"
        case .study: "study"
        case .page(let tag): "page:\(tag)"
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "today": self = .today
        case "inbox": self = .inbox
        // A preview build of this branch called Scheduled `upcoming` and may have
        // remembered it.
        case "scheduled", "upcoming": self = .scheduled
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
/// Today is one group with Done below it, and so is the Inbox. Scheduled has a group per
/// day for a week, then one per month. A page is one group of its own, with Done below it.
public enum ListGroup: Hashable, Sendable, Identifiable {
    case section(Section)
    /// The Inbox's own rows.
    case inbox
    /// One day of Scheduled, by its start.
    case day(Date)
    /// One month of Scheduled, by the start of its first day.
    case month(Date)
    case page(String)

    public var id: String {
        switch self {
        case .section(let section): "section-\(section.id)"
        case .inbox: "inbox"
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
        case .inbox: "Inbox"
        case .day, .month: ""
        case .page(let tag): Page.displayName(title: nil, tag: tag)
        }
    }

    /// Rows past which the group collapses to its header, or `nil` for never: Later's
    /// rule, kept by each month of Scheduled.
    public var collapseThreshold: Int? {
        switch self {
        case .month: 15
        case .section(let section): section.collapseThreshold
        case .inbox, .day, .page: nil
        }
    }

    /// `true` for Done, which starts collapsed.
    public var isCollapsedByDefault: Bool { self == .section(.done) }

    /// `true` when the group can fold to its header with `rowCount` rows: Done always, a
    /// month past ``collapseThreshold``. Such a group starts folded.
    public func isCollapsible(rowCount: Int) -> Bool {
        if isCollapsedByDefault { return true }
        guard let threshold = collapseThreshold else { return false }
        return rowCount > threshold
    }

    /// `true` when a row can be dropped under this header. Done is not a drop target.
    public var acceptsDrop: Bool { self != .section(.done) }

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
