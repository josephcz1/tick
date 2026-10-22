import SwiftUI
import Foundation
import TickCore

// MARK: - A class as the Study view shows it

/// How the Study view names and colours a class: a page's name in its tag's colour, or
/// grey for time with no page.
///
/// A session's class is a tag, and a tag no page has any more is unfiled time, so it
/// keeps its readable name but not its colour, which the next new tag may wear.
struct StudyClass: Equatable {
    /// `World History`, `No class`, or a deleted page's tag made readable.
    var name: String

    /// The tag's colour slot (``Theme/tagColor(slot:)``), or `nil` for grey.
    var colorSlot: Int?

    /// The class of `tag` in `store`, where `pages` is ``TaskStore/takenPageTags``,
    /// worked out once by the caller for every class it shows.
    @MainActor
    static func of(_ tag: String?, pages: Set<String>, in store: TaskStore) -> StudyClass {
        guard let tag else { return StudyClass(name: "No class", colorSlot: nil) }
        guard pages.contains(tag) else { return StudyClass(name: Page.displayName(title: nil, tag: tag), colorSlot: nil) }
        return StudyClass(name: Page.displayName(title: store.page(tag)?.title, tag: tag), colorSlot: store.tagColors.slot(for: tag))
    }
}

// MARK: - Words

/// The Study view's words for days, weeks, times and sessions, in the store's calendar,
/// its timezone and its locale, so they agree with the day maths they label.
@MainActor
enum StudyText {
    /// A session as its row and its block's callout show it: its start time and its length,
    /// `2:10 PM · 45m`. A session that started on an earlier day than `day` says which,
    /// `Sun 11:30 PM · 1h`, so the part of it after midnight is not read as starting then.
    ///
    /// A session whose end is not after its start says so in place of a length,
    /// `2:10 PM · times conflict`, since it counts for no time.
    static func line(_ session: StudySession, in day: DateInterval, now: Date, calendar: Calendar) -> String {
        start(of: session, in: day, calendar: calendar) + " · "
            + (session.hasConflictingTimes ? conflict : StudyTime.text(session.length(now: now)))
    }

    /// What a session whose end is not after its start shows for its length.
    static let conflict = "times conflict"

    /// A time of day, `2:10 PM`, or `14:10` where the locale has no AM/PM.
    static func time(_ date: Date, calendar: Calendar) -> String {
        formatter("jmm", calendar).string(from: date)
    }

    /// The session's start, with its weekday when it started before `day`.
    static func start(of session: StudySession, in day: DateInterval, calendar: Calendar) -> String {
        let clock = time(session.startedAt, calendar: calendar)
        guard session.startedAt < day.start else { return clock }
        return formatter("EEE", calendar).string(from: session.startedAt) + " " + clock
    }

    /// `World History · Homework`.
    static func title(_ studyClass: StudyClass, _ kind: StudySession.Kind) -> String {
        studyClass.name + " · " + kind.title
    }

    /// What VoiceOver says for a session: `World History, Homework, 2:10 PM, 45 minutes`.
    static func spoken(_ session: StudySession, _ studyClass: StudyClass, in day: DateInterval, now: Date, calendar: Calendar) -> String {
        [studyClass.name, session.kind.title, start(of: session, in: day, calendar: calendar),
         session.hasConflictingTimes ? conflict : SpokenTime.length(session.length(now: now))].joined(separator: ", ")
    }

    /// The day list's header: `Today`, `Yesterday` or the weekday, and the date beside it,
    /// `Thu 22 Oct`, with the year when it is not this one.
    static func day(_ date: Date, now: Date, calendar: Calendar) -> (title: String, date: String) {
        let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        let dateText = formatter(sameYear ? "EEEdMMM" : "EEEdMMMyyyy", calendar).string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return ("Today", dateText) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return ("Yesterday", dateText)
        }
        return (formatter("EEEE", calendar).string(from: date), dateText)
    }

    /// The week graphic's header: `This Week`, `Last Week` or `Week of 5 Oct`, and the
    /// days it spans beside it, `19 – 25 Oct`.
    static func week(_ interval: DateInterval, now: Date, calendar: Calendar) -> (title: String, dates: String) {
        let last = interval.end.addingTimeInterval(-1)
        let dates = rangeFormatter(calendar).string(from: interval.start, to: last)
        if interval.contains(now) { return ("This Week", dates) }
        if let lastWeek = calendar.date(byAdding: .day, value: -7, to: now), interval.contains(lastWeek) {
            return ("Last Week", dates)
        }
        let sameYear = calendar.isDate(interval.start, equalTo: now, toGranularity: .year)
        return ("Week of " + formatter(sameYear ? "dMMM" : "dMMMyyyy", calendar).string(from: interval.start), dates)
    }

    /// A column's label in the week graphic: the weekday and the day of the month,
    /// `Mon 19`.
    static func column(_ date: Date, calendar: Calendar) -> String {
        formatter("EEEd", calendar).string(from: date)
    }

    /// An hour on the week graphic's axis, `6 PM`, or `18` where the locale has no AM/PM.
    /// 24 is the next midnight.
    static func hour(_ hour: Int, calendar: Calendar) -> String {
        var components = DateComponents()
        components.hour = hour % 24
        let date = calendar.date(from: components) ?? Date(timeIntervalSinceReferenceDate: 0)
        return formatter("j", calendar).string(from: date)
    }

    /// What a timer says at zero: `45 min of Organic Chemistry homework done`, or with no
    /// class `1 hr 15 min of study done`.
    static func done(_ done: StudyCountdownDone, className: String?) -> String {
        let what = [className, done.kind.title.lowercased()].compactMap { $0 }.joined(separator: " ")
        return minutes(done.length) + " of " + what + " done"
    }

    /// A timer's length in words: `45 min`, `1 hr`, `1 hr 15 min`.
    nonisolated static func minutes(_ length: TimeInterval) -> String {
        let total = Int(min(max(0, length) / 60, 1e9).rounded(.down))
        let (hours, minutes) = (total / 60, total % 60)
        guard hours > 0 else { return "\(minutes) min" }
        return minutes == 0 ? "\(hours) hr" : "\(hours) hr \(minutes) min"
    }

    /// Formatters are built per calendar, as the list's are, and cached by template,
    /// timezone and locale.
    private static var formatters: [String: DateFormatter] = [:]
    private static var rangeFormatters: [String: DateIntervalFormatter] = [:]

    private static func formatter(_ template: String, _ calendar: Calendar) -> DateFormatter {
        let locale = calendar.locale ?? .autoupdatingCurrent
        let key = "\(template)|\(calendar.identifier)|\(calendar.timeZone.identifier)|\(locale.identifier)"
        if let cached = formatters[key] { return cached }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        formatters[key] = formatter
        return formatter
    }

    private static func rangeFormatter(_ calendar: Calendar) -> DateIntervalFormatter {
        let locale = calendar.locale ?? .autoupdatingCurrent
        let key = "\(calendar.identifier)|\(calendar.timeZone.identifier)|\(locale.identifier)"
        if let cached = rangeFormatters[key] { return cached }
        let formatter = DateIntervalFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateTemplate = "dMMM"
        rangeFormatters[key] = formatter
        return formatter
    }
}

// MARK: - The week graphic's geometry

/// Where the week graphic draws everything, for a width: seven columns, Monday first,
/// over an hour axis fitted to the week, and each block from its start to its end in its
/// day's column.
///
/// Pure geometry over ``StudyWeek``, so a test reads where a block lands without drawing.
struct StudyWeekLayout: Equatable {
    /// The hours the axis spans: ``StudyWeek/hours``.
    let hours: Range<Int>

    /// The whole graphic's width.
    let width: CGFloat

    /// The axis labels' gutter, then the seven columns to the trailing edge.
    static let leadingInset: CGFloat = Theme.rowLeadingPadding
    static let axisWidth: CGFloat = 38
    static let trailingInset: CGFloat = Theme.rowTrailingPadding

    /// The day labels' row above the columns.
    static let labelHeight: CGFloat = 20

    /// Room above the first hour line and below the last, so an hour's label centred on
    /// its line is never cut.
    static let gridInsetY: CGFloat = 7

    /// A block's inset from its column's edges, so neighbouring days never touch.
    static let blockInsetX: CGFloat = 2

    /// The room between blocks side by side in one day, so a picked block's ring never
    /// touches its neighbour.
    static let laneGap: CGFloat = 3
    static let blockRadius: CGFloat = 3

    /// The shortest a block is drawn, so a session of a few minutes, or one started this
    /// second, still shows.
    static let blockMinHeight: CGFloat = 3

    /// About 240 pt of hours whatever the week spans: 40 pt an hour for a short evening,
    /// down to 12 pt an hour for a whole day.
    static let gridTargetHeight: CGFloat = 240
    static let hourHeightRange: ClosedRange<CGFloat> = 12...40

    init(hours: Range<Int>, width: CGFloat) {
        self.hours = hours
        self.width = width
    }

    /// The height of one hour.
    var hourHeight: CGFloat {
        let fitted = Self.gridTargetHeight / CGFloat(max(1, hours.count))
        return min(max(fitted, Self.hourHeightRange.lowerBound), Self.hourHeightRange.upperBound)
    }

    /// The whole graphic's height: the labels, then the hours with their margins.
    var height: CGFloat {
        Self.labelHeight + Self.gridInsetY * 2 + CGFloat(hours.count) * hourHeight
    }

    /// Where the columns start, after the axis.
    var columnsMinX: CGFloat { Self.leadingInset + Self.axisWidth }

    /// One day's width.
    var columnWidth: CGFloat { max(0, (width - columnsMinX - Self.trailingInset) / 7) }

    /// Day `index`'s column, Monday 0, over the hours alone.
    func column(_ index: Int) -> CGRect {
        CGRect(x: columnsMinX + CGFloat(index) * columnWidth, y: y(hour: Double(hours.lowerBound)),
               width: columnWidth, height: CGFloat(hours.count) * hourHeight)
    }

    /// Day `index`'s label, above its column.
    func label(_ index: Int) -> CGRect {
        CGRect(x: columnsMinX + CGFloat(index) * columnWidth, y: 0, width: columnWidth, height: Self.labelHeight)
    }

    /// The line of an hour of the day, 0 at midnight, 24 at the next.
    func y(hour: Double) -> CGFloat {
        Self.labelHeight + Self.gridInsetY + CGFloat(hour - Double(hours.lowerBound)) * hourHeight
    }

    /// A block in day `index`'s column, from its start to its end, at least
    /// ``blockMinHeight`` tall and never past the axis; in its lane when it overlaps
    /// another block of its day (``StudyWeek/Block/lane``), the lanes splitting the
    /// column evenly, and across the whole column when it overlaps none.
    func frame(of block: StudyWeek.Block, day index: Int) -> CGRect {
        let top = y(hour: block.startHour)
        let bottom = max(y(hour: block.endHour), top + Self.blockMinHeight)
        let column = column(index)
        let clampedTop = min(top, column.maxY - Self.blockMinHeight)
        let lanes = CGFloat(max(1, block.lanes))
        let room = max(0, column.width - Self.blockInsetX * 2 - Self.laneGap * (lanes - 1))
        let laneWidth = room / lanes
        return CGRect(x: column.minX + Self.blockInsetX + CGFloat(block.lane) * (laneWidth + Self.laneGap), y: clampedTop,
                      width: laneWidth, height: min(bottom, column.maxY) - clampedTop)
    }

    /// Where a hovered block's callout may go: over the columns and never over the hour
    /// labels in the axis's gutter.
    var calloutArea: CGRect {
        CGRect(x: columnsMinX, y: 0, width: max(0, width - columnsMinX), height: height)
    }

    /// The hours that carry a label: every one while there is room, else every second or
    /// third, always from a whole multiple so they read evenly.
    var labelledHours: [Int] {
        let step = hourHeight >= 18 ? 1 : hourHeight >= 11 ? 2 : 3
        return Array(hours.lowerBound...hours.upperBound).filter { $0 % step == 0 }
    }
}

/// One block as the week graphic draws it: which day's column, and the block.
struct StudyWeekBlock: Equatable, Identifiable {
    var day: Int
    var block: StudyWeek.Block

    var id: String { "\(block.session.id.uuidString)-\(day)" }
    var session: StudySession { block.session }
}

extension StudyWeek {
    /// Every block with its day's column, Monday 0.
    var placedBlocks: [StudyWeekBlock] {
        days.enumerated().flatMap { index, day in day.blocks.map { StudyWeekBlock(day: index, block: $0) } }
    }
}

// MARK: - Placing a callout

/// Places one view, a hovered block's callout, centred above an anchor and inside an
/// area: below the anchor when there is no room above, and slid along to stay whole, so
/// over the first day's column it reaches away from the hour axis rather than over its
/// labels.
struct StudyCalloutPlacement: Layout {
    var anchor: CGRect
    /// Where the callout may go, in the bounds' coordinates: ``StudyWeekLayout/calloutArea``.
    var area: CGRect
    static let gap: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let callout = subviews.first else { return }
        let size = callout.sizeThatFits(.unspecified)
        let origin = Self.origin(of: size, anchor: anchor, in: area)
        callout.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: ProposedViewSize(size))
    }

    /// Where a callout of `size` goes for `anchor` inside `bounds`.
    static func origin(of size: CGSize, anchor: CGRect, in bounds: CGRect) -> CGPoint {
        let x = min(max(anchor.midX - size.width / 2, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
        let above = anchor.minY - gap - size.height
        let y = above >= bounds.minY ? above : min(anchor.maxY + gap, max(bounds.minY, bounds.maxY - size.height))
        return CGPoint(x: x, y: y)
    }
}
