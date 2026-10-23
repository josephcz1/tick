import Foundation

/// The five buckets a task's day sorts it into, and the `section` group Today is drawn as.
///
/// Section membership is a pure function of a task's date and the current clock
/// (see ``Sectioning``) and is never stored. There is deliberately no Overdue
/// section: anything from an earlier day is carried into ``today``.
public enum Section: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// Due today, plus everything carried forward from any earlier day.
    /// Always shown even when empty.
    case today

    /// Due tomorrow.
    case tomorrow

    /// After tomorrow, through seven days from today.
    /// A rolling window, NOT the calendar week.
    case next7

    /// Any date beyond seven days out. Collapses to a single header past 15 rows.
    case later

    /// `dueAt == nil`: no day to do it. Rows still show a clickable dim dash in the date
    /// column.
    case undated

    public var id: String { rawValue }

    /// Display order, top to bottom.
    public static let displayOrder: [Section] = [.today, .tomorrow, .next7, .later, .undated]

    /// The header text, before the resolved date and count are appended.
    /// Rendered uppercase by the view; this is the plain form.
    public var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .next7: "Next 7 Days"
        case .later: "Later"
        case .undated: "No Date"
        }
    }

    /// `true` for the one section that is shown even when it holds no rows.
    public var isAlwaysVisible: Bool { self == .today }

    /// Row count past which the section collapses to a single header.
    /// `nil` means the section never collapses on size.
    public var collapseThreshold: Int? { self == .later ? 15 : nil }
}
