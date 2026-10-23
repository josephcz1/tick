import AppKit
import SwiftUI
import TickCore

// MARK: - The Study view

/// The Study view, in place of the list, kept simple: the clock; the week's picture, a
/// line per day with a block for each session, under one total and its arrows; and the
/// sessions of one day. Everything else, the totals, the week as calendar columns, time
/// by class and every session of the week, is in Details, closed until asked for.
/// Joseph: "keep the page more simple".
///
/// Only the live times redraw with the study timer: the clock's digits once a second, and
/// once a minute (``AppController/studyClock``) the totals, the running block and the
/// running session's length.
struct StudyView: View {
    let controller: AppController

    var body: some View {
        let store = controller.store
        // Handed down so a new day redraws every section that names one.
        let today = store.sectionDate
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                StudyClockView(controller: controller)
                StudyWeekSection(controller: controller, today: today)
                StudyDaySection(controller: controller, today: today)
                StudyDetailsSection(controller: controller, today: today)
            }
            .padding(.bottom, Theme.studyBottomPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.listBackground)
        .accessibilityIdentifier("study-view")
    }
}

// MARK: - Redraw counting

/// Counts how often a view's body runs, for the tests that hold the Study view to
/// redrawing only its live times with the clock. Off in the app, where it is `nil` and a
/// note costs one check.
@MainActor
enum RedrawProbe {
    static var counts: [String: Int]?

    static func note(_ name: String) {
        counts?[name, default: 0] += 1
    }
}

// MARK: - The week

/// `THIS WEEK  Sep 21 – 27`, the week's one total and its arrows, then a line per day and
/// the classes' colours.
private struct StudyWeekSection: View {
    @Bindable var controller: AppController
    let today: Date

    var body: some View {
        let store = controller.store
        let shown = controller.shownStudyWeek
        let interval = StudyPeriod.week(containing: shown).interval(in: store.calendar) ?? DateInterval(start: shown, duration: 0)
        let words = StudyText.week(interval, now: store.now, calendar: store.calendar)
        VStack(alignment: .leading, spacing: 0) {
            StudySectionHeader(title: words.title, detail: words.dates) {
                StudyLiveFigure(controller: controller, probe: "study.week-total", size: Theme.studyHeaderFigureSize) { store in
                    store.studyWeek(containing: shown).total
                }
                StudyStepper(current: "This Week", isCurrent: !controller.canStepStudyWeekForward, unit: "week",
                             back: { controller.stepStudyWeek(by: -1) }, toCurrent: { controller.showThisStudyWeek() },
                             forward: { controller.stepStudyWeek(by: 1) })
            }
            .accessibilityIdentifier("study-week-header")
            StudyWeekLanes(controller: controller, pages: store.takenPageTags, today: today)
        }
    }
}

/// A duration that redraws with the study timer's minute, written legibly
/// (``StudyFigure``), and nothing at zero, as with every count.
struct StudyLiveFigure: View {
    let controller: AppController
    let probe: String
    var size: CGFloat = Theme.studyTimeFontSize
    var weight: Font.Weight = .regular
    var digits = AnyShapeStyle(.primary)
    var units = AnyShapeStyle(.secondary)
    let time: @MainActor (TaskStore) -> TimeInterval

    var body: some View {
        let _ = controller.studyClock
        let _ = RedrawProbe.note(probe)
        let total = time(controller.store)
        Group {
            if total > 0 {
                StudyFigure.duration(total, size: size, weight: weight, digits: digits, units: units)
            } else {
                Text("")
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(total > 0 ? SpokenTime.length(total) : "")
    }
}

/// The week as a line per day, Monday to Sunday: each day's strip from 6 AM to midnight,
/// with a rounded block in its class's colour for every session that starts that day, the
/// running one growing each minute; today's label bold. A session that starts before 6 AM
/// or runs past midnight is clipped at the strip's edge, its block fading there. No
/// figures: hovering a block says its class, times and length, and hovering a day's line
/// its total; a click on a block picks its session, and on a day's line lists that day.
///
/// The week is read once a pass; the pointer's place is the overlay's alone, so moving it
/// redraws the callout and the hovered block's shade, never the lines.
struct StudyWeekLanes: View {
    let controller: AppController
    let pages: Set<String>
    /// The day the window is on, so a new day moves today's line.
    let today: Date

    var body: some View {
        let _ = controller.studyClock
        let _ = RedrawProbe.note("study.lanes")
        let store = controller.store
        let week = store.studyWeek(containing: controller.shownStudyWeek)
        let blocks = week.placedBlocks
        let classes = Dictionary(blocks.map { ($0.session.pageTag ?? "", StudyClass.of($0.session.pageTag, pages: pages, in: store)) },
                                 uniquingKeysWith: { first, _ in first })
        let todayIndex = week.days.firstIndex { $0.holds(store.now) }
        let pickedDay = week.days.firstIndex { $0.holds(controller.shownStudyDay) }
        let selected = controller.selectedSessionID
        let rows = StudyLaneLayout.rows(of: week)
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { proxy in
                let layout = StudyLaneLayout(width: proxy.size.width, rows: rows)
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        for label in layout.ticks {
                            let text = Text(StudyText.hour(label, calendar: store.calendar))
                                .font(.system(size: Theme.studyAxisFontSize))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            let x = layout.x(hour: Double(label))
                            let anchor: UnitPoint = label == layout.hours.lowerBound ? .leading
                                : label == layout.hours.upperBound ? .trailing : .center
                            context.draw(text, at: CGPoint(x: x, y: StudyLaneLayout.axisHeight / 2), anchor: anchor)
                        }
                        for (index, day) in week.days.enumerated() {
                            let isToday = index == todayIndex
                            let label = Text(StudyText.column(day.interval.start, calendar: store.calendar))
                                .font(.system(size: Theme.studyColumnFontSize, weight: isToday ? .bold : .regular))
                                .foregroundStyle(isToday ? .primary : .secondary)
                            let lane = layout.lane(index)
                            context.draw(label, at: CGPoint(x: StudyLaneLayout.leadingInset, y: lane.midY), anchor: .leading)
                            let track = Path(roundedRect: lane, cornerRadius: Theme.studyLaneRadius, style: .continuous)
                            context.fill(track, with: .color(.primary.opacity(index == pickedDay ? Theme.studyLanePickedOpacity
                                                                                 : Theme.studyLaneTrackOpacity)))
                            for tick in layout.ticks where tick > layout.hours.lowerBound && tick < layout.hours.upperBound {
                                let x = layout.x(hour: Double(tick)).rounded() + 0.25
                                var line = Path()
                                line.move(to: CGPoint(x: x, y: lane.minY))
                                line.addLine(to: CGPoint(x: x, y: lane.maxY))
                                context.stroke(line, with: .color(.primary.opacity(Theme.studyGridLineOpacity)), lineWidth: 0.5)
                            }
                        }
                        for placed in blocks {
                            let frame = layout.frame(of: placed.block, day: placed.day)
                            let color = Theme.tagColor(slot: classes[placed.session.pageTag ?? ""]?.colorSlot)
                            StudyBlockShape.fill(frame, color: color, radius: Theme.studyLaneBlockRadius, axis: .horizontal,
                                                 fadesBefore: placed.block.startsEarlier, fadesAfter: placed.block.endsLater,
                                                 in: &context)
                            if placed.session.id == selected {
                                let ring = frame.insetBy(dx: -1.5, dy: -1.5)
                                context.stroke(Path(roundedRect: ring, cornerRadius: Theme.studyLaneBlockRadius + 1.5, style: .continuous),
                                               with: .color(.primary), lineWidth: Theme.studyPickedRingWidth)
                            }
                        }
                    }
                    StudyLaneOverlay(controller: controller, week: week, blocks: blocks, classes: classes, pages: pages, layout: layout)
                }
            }
            .frame(height: StudyLaneLayout(width: 0, rows: rows).height)
            .accessibilityIdentifier("study-lanes")
            StudyLaneLegend(classes: Self.legend(of: week, classes: classes))
        }
        .padding(.top, 2)
    }

    /// What is under `point`: a block, the topmost should two touch, else a day's line.
    static func spot(at point: CGPoint, in blocks: [StudyWeekBlock], layout: StudyLaneLayout) -> StudyLaneSpot? {
        if let placed = blocks.last(where: { layout.frame(of: $0.block, day: $0.day).insetBy(dx: -1, dy: -0.5).contains(point) }) {
            return .block(placed.id)
        }
        return (0..<7).first { layout.lane($0).insetBy(dx: 0, dy: -StudyLaneLayout.laneGap / 2).contains(point) }.map(StudyLaneSpot.day)
    }

    /// The week's classes for the legend, in the order their first block appears.
    static func legend(of week: StudyWeek, classes: [String: StudyClass]) -> [StudyClass] {
        var seen: Set<String> = []
        var result: [StudyClass] = []
        for block in week.blocks.sorted(by: { $0.session.startedAt < $1.session.startedAt }) {
            let key = block.session.pageTag ?? ""
            guard seen.insert(key).inserted, let studyClass = classes[key] else { continue }
            result.append(studyClass)
        }
        return result
    }
}

/// What the pointer does over the week's lines: the hovered block's lighter shade, the
/// callout, a click, the right-click menu and VoiceOver's days. It alone holds where the
/// pointer is, so a move redraws it and nothing under it.
private struct StudyLaneOverlay: View {
    let controller: AppController
    let week: StudyWeek
    let blocks: [StudyWeekBlock]
    let classes: [String: StudyClass]
    let pages: Set<String>
    let layout: StudyLaneLayout

    @State private var hovered: StudyLaneSpot?

    var body: some View {
        let _ = RedrawProbe.note("study.lane-hover")
        let store = controller.store
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                guard case .block(let id)? = hovered, let placed = blocks.first(where: { $0.id == id }) else { return }
                let frame = layout.frame(of: placed.block, day: placed.day)
                // The block a shade lighter: the list's background laid over it.
                context.fill(Path(roundedRect: frame, cornerRadius: Theme.studyLaneBlockRadius, style: .continuous),
                             with: .color(Theme.listBackground.opacity(1 - Theme.studyHoverDim)))
            }
            .allowsHitTesting(false)
            switch hovered {
            case .block(let id)?:
                if let placed = blocks.first(where: { $0.id == id }) {
                    StudyCalloutPlacement(anchor: layout.frame(of: placed.block, day: placed.day), area: layout.calloutArea) {
                        StudyCallout(
                            title: (classes[placed.session.pageTag ?? ""] ?? .of(nil, pages: pages, in: store)).name,
                            line: StudyText.range(placed.session.startedAt, placed.session.endedAt, calendar: store.calendar)
                                + "  ·  " + StudyTime.text(placed.block.length))
                    }
                    .allowsHitTesting(false)
                }
            case .day(let index)?:
                if week.days.indices.contains(index) {
                    StudyCalloutPlacement(anchor: layout.lane(index), area: layout.calloutArea) {
                        StudyCallout(title: StudyText.day(week.days[index].interval.start, now: store.now, calendar: store.calendar).title,
                                     line: week.days[index].total > 0 ? StudyTime.text(week.days[index].total) : "No study")
                    }
                    .allowsHitTesting(false)
                }
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hovered = StudyWeekLanes.spot(at: point, in: blocks, layout: layout)
            case .ended: hovered = nil
            }
        }
        .gesture(SpatialTapGesture().onEnded { value in
            switch StudyWeekLanes.spot(at: value.location, in: blocks, layout: layout) {
            case .block(let id)?:
                if let placed = blocks.first(where: { $0.id == id }) {
                    controller.selectStudySession(placed.session.id, on: week.days[placed.day].interval.start)
                }
            case .day(let index)?:
                controller.showStudyDay(week.days[index].interval.start)
            case nil:
                break
            }
        })
        .contextMenu {
            if case .block(let id)? = hovered, let placed = blocks.first(where: { $0.id == id }) {
                StudySessionMenu(controller: controller, session: placed.session.id, day: week.days[placed.day].interval.start)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityChildren {
            ForEach(Array(week.days.enumerated()), id: \.offset) { _, day in
                Rectangle()
                    .accessibilityLabel(StudyText.day(day.interval.start, now: store.now, calendar: store.calendar).title + ", "
                                        + (day.total > 0 ? SpokenTime.length(day.total) : "no study"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { controller.showStudyDay(day.interval.start) }
            }
        }
    }
}

/// A block as the lines and the columns draw it: solid in its class's colour, its end
/// fading out where the session runs on past the strip, before 6 AM or past midnight.
enum StudyBlockShape {
    enum Axis { case horizontal, vertical }

    /// How far a clipped end fades, at most.
    static let fadeLength: CGFloat = 12
    /// What is left of the colour at a clipped edge.
    static let fadeOpacity: Double = 0.2

    static func fill(_ frame: CGRect, color: Color, radius: CGFloat, axis: Axis, fadesBefore: Bool, fadesAfter: Bool,
                     in context: inout GraphicsContext) {
        guard frame.width > 0, frame.height > 0 else { return }
        let shape = Path(roundedRect: frame, cornerRadius: min(radius, min(frame.width, frame.height) / 2), style: .continuous)
        guard fadesBefore || fadesAfter else {
            context.fill(shape, with: .color(color))
            return
        }
        let length = axis == .horizontal ? frame.width : frame.height
        let fade = min(fadeLength, length / (fadesBefore && fadesAfter ? 2 : 1)) / length
        var stops: [Gradient.Stop] = []
        stops.append(.init(color: fadesBefore ? color.opacity(fadeOpacity) : color, location: 0))
        if fadesBefore { stops.append(.init(color: color, location: fade)) }
        if fadesAfter { stops.append(.init(color: color, location: 1 - fade)) }
        stops.append(.init(color: fadesAfter ? color.opacity(fadeOpacity) : color, location: 1))
        let (start, end) = axis == .horizontal
            ? (CGPoint(x: frame.minX, y: frame.midY), CGPoint(x: frame.maxX, y: frame.midY))
            : (CGPoint(x: frame.midX, y: frame.minY), CGPoint(x: frame.midX, y: frame.maxY))
        context.fill(shape, with: .linearGradient(Gradient(stops: stops), startPoint: start, endPoint: end))
    }
}

/// What the pointer is over in the week's lines.
enum StudyLaneSpot: Hashable {
    case block(String)
    case day(Int)
}

/// The week's classes under its lines, each its colour's swatch and its name, so a colour
/// can be read; no figures.
private struct StudyLaneLegend: View {
    let classes: [StudyClass]

    var body: some View {
        if !classes.isEmpty {
            StudyFlow(spacing: Theme.studyLegendSpacing, rowSpacing: 4) {
                ForEach(Array(classes.enumerated()), id: \.offset) { _, studyClass in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Theme.tagColor(slot: studyClass.colorSlot))
                            .frame(width: Theme.studyLegendSwatchWidth, height: Theme.studyLegendSwatchHeight)
                        Text(studyClass.name)
                            .font(.system(size: Theme.studyTimeFontSize))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .padding(.leading, StudyLaneLayout.leadingInset + StudyLaneLayout.labelWidth)
            .padding(.trailing, Theme.rowTrailingPadding)
            .padding(.top, 10)
            .accessibilityIdentifier("study-legend")
        }
    }
}

/// Views in rows, left to right, wrapping to a new row where the next does not fit.
struct StudyFlow: Layout {
    var spacing: CGFloat
    var rowSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(of: subviews, in: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + rowSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? (rows.map(\.width).max() ?? 0), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(of: subviews, in: bounds.width) {
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: bounds.minX + item.x, y: y + (row.height - item.size.height) / 2),
                                           proposal: ProposedViewSize(item.size))
            }
            y += row.height + rowSpacing
        }
    }

    private struct Row {
        var items: [(index: Int, x: CGFloat, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(of subviews: Subviews, in width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            if size.width > width { size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            let gap = row.items.isEmpty ? 0 : spacing
            if !row.items.isEmpty, row.width + gap + size.width > width {
                rows.append(row)
                row = Row()
            }
            let x = row.items.isEmpty ? 0 : row.width + spacing
            row.items.append((index, x, size))
            row.width = x + size.width
            row.height = max(row.height, size.height)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

/// Where the week's lines draw everything, for a width: the axis's hour labels on top,
/// then seven lines, each a day's label and its strip, and each block from its start to
/// its end along its day's strip.
///
/// A day whose sessions overlap stacks them in rows, each at least
/// ``rowMinHeight`` tall, so its line grows taller when the rows would not fit, rather
/// than any block thinning to a sliver.
struct StudyLaneLayout: Equatable {
    let width: CGFloat
    /// Each day's rows: the most of its blocks that overlap at once.
    let rows: [Int]

    init(width: CGFloat, rows: [Int] = Array(repeating: 1, count: 7)) {
        self.width = width
        self.rows = rows
    }

    /// The hours every strip spans: ``StudyWeek/hours``.
    var hours: ClosedRange<Int> { StudyWeek.hours }

    static let leadingInset: CGFloat = Theme.rowLeadingPadding
    static let labelWidth: CGFloat = Theme.studyLaneLabelWidth
    static let trailingInset: CGFloat = Theme.rowTrailingPadding
    static let axisHeight: CGFloat = Theme.studyLaneAxisHeight
    static let laneHeight: CGFloat = Theme.studyLaneHeight
    static let laneGap: CGFloat = Theme.studyLaneGap
    static let blockInsetY: CGFloat = Theme.studyLaneBlockInsetY
    static let blockMinWidth: CGFloat = 3
    /// A clipped block's least width, so its fading end can be seen.
    static let clippedMinWidth: CGFloat = 10
    static let rowMinHeight: CGFloat = Theme.studyLaneRowMinHeight
    static let rowGap: CGFloat = 1

    /// Each day's rows in `week`.
    static func rows(of week: StudyWeek) -> [Int] {
        week.days.map { day in day.blocks.map(\.rows).max() ?? 1 }
    }

    /// Day `index`'s line's height: ``laneHeight``, or taller for rows that would not fit.
    func laneHeight(_ index: Int) -> CGFloat {
        let count = CGFloat(max(1, rows.indices.contains(index) ? rows[index] : 1))
        return max(Self.laneHeight, Self.blockInsetY * 2 + count * Self.rowMinHeight + (count - 1) * Self.rowGap)
    }

    /// The lines' whole height: the axis, then seven lines.
    var height: CGFloat { Self.axisHeight + (0..<7).reduce(0) { $0 + laneHeight($1) } + 6 * Self.laneGap }

    var stripMinX: CGFloat { Self.leadingInset + Self.labelWidth }
    var stripWidth: CGFloat { max(0, width - stripMinX - Self.trailingInset) }

    /// Day `index`'s strip, Monday 0.
    func lane(_ index: Int) -> CGRect {
        let above = (0..<index).reduce(0) { $0 + laneHeight($1) }
        return CGRect(x: stripMinX, y: Self.axisHeight + above + CGFloat(index) * Self.laneGap,
                      width: stripWidth, height: laneHeight(index))
    }

    /// Where an hour from a day's midnight falls along a strip.
    func x(hour: Double) -> CGFloat {
        let span = Double(max(1, hours.upperBound - hours.lowerBound))
        return stripMinX + CGFloat((hour - Double(hours.lowerBound)) / span) * stripWidth
    }

    /// A block on day `index`'s strip from its start to its end, at least
    /// ``blockMinWidth`` wide, or ``clippedMinWidth`` when clipped, and never past the
    /// strip; stacked with the blocks of its day it overlaps (``StudyWeek/Block/row``).
    func frame(of block: StudyWeek.Block, day index: Int) -> CGRect {
        let lane = lane(index)
        let least = block.startsEarlier || block.endsLater ? Self.clippedMinWidth : Self.blockMinWidth
        var start = x(hour: block.startHour)
        var end = max(x(hour: block.endHour), start + least)
        if end > lane.maxX {
            end = lane.maxX
            start = min(start, end - least)
        }
        start = max(start, lane.minX)
        let rows = CGFloat(max(1, block.rows))
        let room = lane.height - Self.blockInsetY * 2
        let rowHeight = (room - (rows - 1) * Self.rowGap) / rows
        return CGRect(x: start, y: lane.minY + Self.blockInsetY + CGFloat(block.row) * (rowHeight + Self.rowGap),
                      width: end - start, height: rowHeight)
    }

    /// The hours that carry a label: every third, or every sixth where the strips are
    /// narrow, from 6 AM to midnight, both ends included.
    var ticks: [Int] {
        let span = max(1, hours.upperBound - hours.lowerBound)
        let room = stripWidth / CGFloat(span)
        let step = room * 3 >= Theme.studyLaneTickRoom ? 3 : 6
        return Array(stride(from: hours.lowerBound, through: hours.upperBound, by: step))
    }

    /// Where a callout may go: over the strips, never over the day labels.
    var calloutArea: CGRect {
        CGRect(x: stripMinX, y: 0, width: stripWidth, height: height)
    }
}

// MARK: - A day's sessions

/// The sessions of the day listed, newest first, under its name: today while the week
/// shown is this one, a day picked from its line, or the latest day of an earlier week
/// with study. Each row is its from and to, its class and its length.
struct StudyDaySection: View {
    let controller: AppController
    let today: Date

    var body: some View {
        let _ = RedrawProbe.note("study.day-list")
        let store = controller.store
        let day = controller.shownStudyDay
        let interval = StudyPeriod.day(containing: day).interval(in: store.calendar) ?? DateInterval(start: day, duration: 0)
        let words = StudyText.day(day, now: store.now, calendar: store.calendar)
        let sessions = StudyDaySection.sessions(on: interval, in: controller)
        let pages = store.takenPageTags
        VStack(alignment: .leading, spacing: 0) {
            StudySectionHeader(title: words.title, detail: words.date) { EmptyView() }
                .accessibilityIdentifier("study-day-header")
            if sessions.isEmpty {
                StudyQuietLine(text: store.calendar.isDate(day, inSameDayAs: store.now) ? "Nothing timed today" : "Nothing timed that day")
            } else {
                ForEach(sessions) { session in
                    StudySessionRow(
                        controller: controller, session: session, studyClass: .of(session.pageTag, pages: pages, in: store),
                        day: interval, isPicked: controller.selectedSessionID == session.id,
                        isTimedByNoMac: store.isTimedByNoMac(session))
                }
            }
            StudyAddTimeRow(controller: controller)
        }
    }

    /// The sessions that sit on `day`'s line of the week's picture, by their start, newest
    /// first: the day's own, including a late one that runs past midnight.
    @MainActor
    static func sessions(on day: DateInterval, in controller: AppController) -> [StudySession] {
        let store = controller.store
        let week = store.studyWeek(containing: day.start)
        guard let index = week.days.firstIndex(where: { $0.interval.start == day.start }) else { return [] }
        var seen: Set<UUID> = []
        let own = week.days[index].blocks.map(\.session).filter { session in
            week.dayIndex(of: session) == index && seen.insert(session.id).inserted
        }
        // Sessions whose times conflict draw no block, and are listed on the day they start.
        let conflicting = store.sessions.values.filter { $0.hasConflictingTimes && day.contains($0.startedAt) }
        return (own + conflicting).sorted { a, b in
            a.startedAt != b.startedAt ? a.startedAt > b.startedAt : a.id.uuidString < b.id.uuidString
        }
    }
}

/// One session: its from and to, `2:20 – 3:25 PM`, its class, and its length at the
/// trailing edge, legibly; one running here reads `9:00 – now` and counts each minute, in
/// the accent colour. A click picks it, a double-click opens its editor.
struct StudySessionRow: View {
    let controller: AppController
    let session: StudySession
    let studyClass: StudyClass
    let day: DateInterval
    let isPicked: Bool
    /// `true` for a session running with no Mac timing it (``TaskStore/isTimedByNoMac(_:)``),
    /// which is marked so it is found and given an end. A session whose times conflict
    /// (``StudySession/hasConflictingTimes``) is marked too, and says so for its length.
    var isTimedByNoMac = false

    var body: some View {
        let _ = session.isRunning ? controller.studyClock : ()
        let store = controller.store
        let isLive = session.isRunning && session.timedHere
        HStack(spacing: 0) {
            StudyFigure.text(StudyText.range(session.startedAt, session.isRunning ? nil : session.endedAt, calendar: store.calendar),
                             size: Theme.rowTitleSize,
                             digits: isLive ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary),
                             units: isLive ? AnyShapeStyle(Theme.accent.opacity(0.75)) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .frame(width: Theme.studyRangeColumnWidth, alignment: .leading)
                .padding(.leading, Theme.separatorInset)
            HStack(spacing: 6) {
                Circle()
                    .fill(Theme.tagColor(slot: studyClass.colorSlot))
                    .frame(width: Theme.studyDotSize - 1, height: Theme.studyDotSize - 1)
                Text(studyClass.name)
                    .font(.system(size: Theme.rowTitleSize))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: Theme.carryTrailingGap)
            if let warning = Self.warning(session, isTimedByNoMac: isTimedByNoMac) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: Theme.studyTimeFontSize))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 5)
                    .help(warning)
            }
            Group {
                if session.hasConflictingTimes {
                    Text(StudyText.conflict)
                        .font(.system(size: Theme.studyTimeFontSize))
                        .foregroundStyle(.secondary)
                } else {
                    StudyFigure.duration(session.length(now: store.now), size: Theme.rowTitleSize,
                                         digits: isLive ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary),
                                         units: isLive ? AnyShapeStyle(Theme.accent.opacity(0.75)) : AnyShapeStyle(.secondary))
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.trailing, Theme.rowTrailingPadding)
        .frame(height: Theme.studySessionRowHeight)
        // The task list's own selection, so a picked session sits in the same pill.
        .background(alignment: .center) { RowSelection(isSelected: isPicked, leadingInset: 0) }
        .contentShape(Rectangle())
        .onTapGesture { controller.selectStudySession(session.id, on: day.start) }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            controller.perform(.editStudySession, onSession: session.id, on: day.start)
        })
        .contextMenu { StudySessionMenu(controller: controller, session: session.id, day: day.start) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StudyText.spoken(session, studyClass, in: day, now: store.now, calendar: store.calendar)
                            + (isTimedByNoMac ? ", not running on any Mac" : ""))
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { controller.selectStudySession(session.id, on: day.start) }
        .accessibilityAction(named: "Edit Session…") { controller.perform(.editStudySession, onSession: session.id, on: day.start) }
        .accessibilityIdentifier("study-session")
    }

    /// What the row's quiet mark says, or `nil` for a row with no mark: a session running
    /// with no Mac timing it, or one whose end is not after its start.
    static func warning(_ session: StudySession, isTimedByNoMac: Bool) -> String? {
        if isTimedByNoMac { return "No Mac is timing this session. Edit it to give it an end." }
        if session.hasConflictingTimes { return "Its end is not after its start, so it counts for no time. Edit its times, or delete it." }
        return nil
    }
}

// MARK: - Details

/// Details, closed until opened: the totals, the week as calendar columns, time by class
/// for a week, a month or all time, and every session of the week by day. Joseph: "Only
/// when I expand expect to see more stats".
private struct StudyDetailsSection: View {
    @Bindable var controller: AppController
    let today: Date

    var body: some View {
        let store = controller.store
        VStack(alignment: .leading, spacing: 0) {
            StudySectionHeader(title: "Details", isOpen: controller.isStudyDetailsOpen,
                               toggle: { controller.toggleStudyDetails() }) { EmptyView() }
                .accessibilityIdentifier("study-details-header")
            if controller.isStudyDetailsOpen {
                StudySummaryLine(controller: controller, today: today)
                StudyWeekGraphic(controller: controller, pages: store.takenPageTags, colors: store.tagColors, today: today)
                    .padding(.top, 14)
                StudyBreakdownView(controller: controller, today: today)
                StudyWeekSessions(controller: controller, today: today)
            }
        }
    }
}

/// `Today 1h 50m   This week 9h 51m   This month 38h 12m   All time 94h`: each label
/// quiet before its figure, wrapping where the window is narrow.
private struct StudySummaryLine: View {
    let controller: AppController
    let today: Date

    var body: some View {
        let _ = controller.studyClock
        let _ = RedrawProbe.note("study.totals")
        let totals = controller.store.studyTotals()
        StudyFlow(spacing: Theme.studySummarySpacing, rowSpacing: 6) {
            figure("Today", totals.today)
            figure("This week", totals.week)
            figure("This month", totals.month)
            figure("All time", totals.allTime)
        }
        .padding(.leading, Theme.separatorInset)
        .padding(.trailing, Theme.rowTrailingPadding)
        .padding(.top, 4)
        .accessibilityIdentifier("study-totals")
    }

    private func figure(_ title: String, _ time: TimeInterval) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(.system(size: Theme.studyTimeFontSize))
                .foregroundStyle(.secondary)
            StudyFigure.duration(time, size: Theme.studySummaryFigureSize, weight: .medium)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(SpokenTime.length(time))")
    }
}

/// Every session of the week shown, by day, newest day first, each day's header with its
/// total, but for the day listed above, so no session shows twice; the rows are the day
/// list's, so editing works here too.
struct StudyWeekSessions: View {
    let controller: AppController
    let today: Date

    /// The days Details lists, newest first, by index into `week`'s days: those with a
    /// session, but for the one holding `listed`, which the day list above shows.
    static func days(of week: StudyWeek, listed: Date) -> [Int] {
        week.days.indices.reversed().filter { index in
            let day = week.days[index]
            return !day.holds(listed) && !day.blocks.isEmpty
        }
    }

    var body: some View {
        let _ = RedrawProbe.note("study.week-sessions")
        let store = controller.store
        let week = store.studyWeek(containing: controller.shownStudyWeek)
        let pages = store.takenPageTags
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Self.days(of: week, listed: controller.shownStudyDay), id: \.self) { index in
                let day = week.days[index]
                let sessions = StudyDaySection.sessions(on: day.interval, in: controller)
                if !sessions.isEmpty {
                    let words = StudyText.day(day.interval.start, now: store.now, calendar: store.calendar)
                    StudySectionHeader(title: words.title, detail: words.date) {
                        // Only a day with a session running counts on with the clock.
                        if day.blocks.contains(where: { $0.session.isRunning }) {
                            StudyLiveFigure(controller: controller, probe: "study.day-total",
                                            digits: AnyShapeStyle(.secondary), units: AnyShapeStyle(.tertiary)) { store in
                                store.studyWeek(containing: day.interval.start).days[index].total
                            }
                        } else {
                            StudyFigure.duration(day.total, size: Theme.studyTimeFontSize,
                                                 digits: HierarchicalShapeStyle.secondary, units: HierarchicalShapeStyle.tertiary)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(SpokenTime.length(day.total))
                        }
                    }
                    ForEach(sessions) { session in
                        StudySessionRow(
                            controller: controller, session: session, studyClass: .of(session.pageTag, pages: pages, in: store),
                            day: day.interval, isPicked: controller.selectedSessionID == session.id,
                            isTimedByNoMac: store.isTimedByNoMac(session))
                    }
                }
            }
        }
        .accessibilityIdentifier("study-week-sessions")
    }
}

// MARK: - Time by class

/// The period picker over time by class, largest first, for the period picked.
private struct StudyBreakdownView: View {
    @Bindable var controller: AppController
    let today: Date

    var body: some View {
        let store = controller.store
        let pages = store.takenPageTags
        VStack(alignment: .leading, spacing: 0) {
            StudySectionHeader(title: "Classes") {
                Picker("Period", selection: $controller.studyRange) {
                    ForEach(AppController.StudyRange.allCases, id: \.self) { range in
                        Text(range.title).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .focusable(false)
                .accessibilityIdentifier("study-period")
            }
            StudyClassTimes(controller: controller, pages: pages, colors: store.tagColors, today: today)
        }
    }
}

/// The classes, live: each its dot, its name, a bar in its colour as long as its share of
/// the largest, and its time.
struct StudyClassTimes: View {
    let controller: AppController
    let pages: Set<String>
    let colors: TagColors
    /// The day the window is on, so a new day or week redraws the periods.
    let today: Date

    var body: some View {
        let _ = controller.studyClock
        let _ = RedrawProbe.note("study.classes")
        let store = controller.store
        let range = controller.studyRange
        let period = range.period(at: store.now)
        let classes = store.studyTimeByClass(in: period)
        if classes.isEmpty {
            StudyQuietLine(text: Self.emptyText(range))
        } else {
            let largest = classes.map(\.time).max() ?? 1
            VStack(alignment: .leading, spacing: 0) {
                ForEach(classes, id: \.pageTag) { time in
                    StudyClassRow(studyClass: .of(time.pageTag, pages: pages, in: store), time: time.time,
                                  share: largest > 0 ? time.time / largest : 0)
                }
            }
        }
    }

    /// What a period with no study says.
    static func emptyText(_ range: AppController.StudyRange) -> String {
        switch range {
        case .week: "No study this week"
        case .month: "No study this month"
        case .allTime: "No study yet"
        }
    }
}

/// A class's dot, centred where a row's checkbox is, its name where a title starts, its
/// bar, and its time at the trailing edge.
private struct StudyClassRow: View {
    let studyClass: StudyClass
    let time: TimeInterval
    /// Its time as a share of the largest class's, 0 to 1.
    let share: Double

    var body: some View {
        HStack(spacing: 0) {
            StudyDot(slot: studyClass.colorSlot)
            Text(studyClass.name)
                .font(.system(size: Theme.rowTitleSize))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Theme.carryTrailingGap)
            Capsule()
                .fill(Theme.tagColor(slot: studyClass.colorSlot).opacity(0.85))
                .frame(width: max(3, Theme.studyClassBarWidth * share), height: Theme.studyClassBarHeight)
                .frame(width: Theme.studyClassBarWidth, alignment: .leading)
                .background(Capsule().fill(Color.primary.opacity(Theme.studyLaneTrackOpacity)).frame(height: Theme.studyClassBarHeight))
            StudyFigure.duration(time, size: Theme.rowTitleSize)
                .lineLimit(1)
                .frame(width: Theme.studyDurationColumnWidth, alignment: .trailing)
        }
        .padding(.trailing, Theme.rowTrailingPadding)
        .frame(height: Theme.studyClassRowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(studyClass.name), \(SpokenTime.length(time))")
    }
}

// MARK: - Headers

/// A header drawn as the list's section headers are: 11 pt bold uppercase in secondary,
/// a detail in tertiary beside it, a chevron in the gutter when it folds, and its own
/// controls at the trailing edge.
private struct StudySectionHeader<Trailing: View>: View {
    let title: String
    var detail: String?
    /// `true` or `false` when the header folds what is under it, `nil` when it does not.
    var isOpen: Bool?
    var toggle: () -> Void = {}
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 0) {
            heading
            Spacer(minLength: Theme.carryTrailingGap)
            trailing()
        }
        .padding(.leading, Theme.rowLeadingPadding)
        .padding(.trailing, Theme.rowTrailingPadding)
        .frame(height: Theme.sectionHeaderContentHeight)
        .padding(.top, Theme.sectionHeaderTopPadding)
        .padding(.bottom, Theme.sectionHeaderBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { if isOpen != nil { toggle() } }
        .accessibilityElement(children: .contain)
    }

    /// The chevron, the title and the detail: for VoiceOver one element, which opens and
    /// closes what the header folds as a click on it does.
    @ViewBuilder
    private var heading: some View {
        let words = HStack(spacing: 0) {
            Group {
                if let isOpen {
                    Image(systemName: "chevron.right")
                        .font(.system(size: Theme.sectionHeaderChevronSize, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .animation(Theme.selectionAnimation, value: isOpen)
                }
            }
            .frame(width: Theme.sectionHeaderGutter, alignment: .leading)
            Text(title.uppercased())
                .font(.system(size: Theme.sectionHeaderFontSize, weight: .bold))
                .tracking(Theme.sectionHeaderTracking)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            if let detail {
                Text(detail)
                    .font(.system(size: Theme.sectionHeaderFontSize))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.leading, Theme.carryTrailingGap)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, detail].compactMap { $0 }.joined(separator: ", "))
        if let isOpen {
            words
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { toggle() }
        } else {
            words
        }
    }
}

/// `‹ This Week ›`: an earlier week, back to this one, and a later one up to it. Never
/// past this week, which has nothing after it yet.
private struct StudyStepper: View {
    /// `Today` or `This Week`.
    let current: String
    let isCurrent: Bool
    let unit: String
    let back: () -> Void
    let toCurrent: () -> Void
    let forward: () -> Void

    var body: some View {
        HStack(spacing: 1) {
            StudyStepperButton(symbol: "chevron.left", help: "Earlier \(unit)", isEnabled: true, action: back)
            StudyStepperButton(title: current, help: "Back to \(current.lowercased())", isEnabled: !isCurrent, action: toCurrent)
            StudyStepperButton(symbol: "chevron.right", help: "Later \(unit)", isEnabled: !isCurrent, action: forward)
        }
        .padding(.leading, Theme.carryTrailingGap)
    }
}

private struct StudyStepperButton: View {
    var symbol: String?
    var title: String?
    let help: String
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovering = false

    init(symbol: String, help: String, isEnabled: Bool, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.isEnabled = isEnabled
        self.action = action
    }

    init(title: String, help: String, isEnabled: Bool, action: @escaping () -> Void) {
        self.title = title
        self.help = help
        self.isEnabled = isEnabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: Theme.studyStepperGlyphSize, weight: .bold))
                        .frame(width: Theme.studyStepperSize)
                } else if let title {
                    Text(title)
                        .font(.system(size: Theme.sectionHeaderFontSize, weight: .medium))
                        .padding(.horizontal, 5)
                }
            }
            .frame(height: Theme.studyStepperSize)
            .foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            .background(
                RoundedRectangle(cornerRadius: Theme.studyStepperRadius, style: .continuous)
                    .fill(Color.primary.opacity(isHovering && isEnabled ? Theme.keyCapFillOpacity : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .disabled(!isEnabled)
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(title ?? help)
    }
}

/// A class's dot in its tag's colour, or grey, in the checkbox's column.
private struct StudyDot: View {
    let slot: Int?

    var body: some View {
        Circle()
            .fill(Theme.tagColor(slot: slot))
            .frame(width: Theme.studyDotSize, height: Theme.studyDotSize)
            .padding(.leading, Theme.rowLeadingPadding + (Theme.checkboxDiameter - Theme.studyDotSize) / 2)
            .frame(width: Theme.separatorInset, alignment: .leading)
    }
}

/// One quiet line where a list has nothing to show.
private struct StudyQuietLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: Theme.rowTitleSize))
            .foregroundStyle(.tertiary)
            .padding(.leading, Theme.separatorInset)
            .frame(height: Theme.studySessionRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - The week as calendar columns

/// The week, Monday to Sunday, as seven calendar columns over the hours, in Details: each
/// session a block in its class's colour, the running one growing with the clock, over the
/// hours the week's lines span, 6 AM to midnight unless a session falls outside them.
/// Joseph, asked for it in Details: "yes I want that".
///
/// The grid and the ended blocks are one drawing that redraws only when they change;
/// this view re-reads the week once a minute of this Mac's running session
/// (``AppController/studyClock``), so the running block grows each minute and the axis
/// stretches with it.
struct StudyWeekGraphic: View {
    let controller: AppController
    let pages: Set<String>
    let colors: TagColors
    /// The day the window is on, so a new day moves today's column and the week's name.
    let today: Date

    @State private var hovered: String?

    var body: some View {
        let _ = controller.studyClock
        let store = controller.store
        let week = store.studyWeek(containing: controller.shownStudyWeek)
        if !week.blocks.isEmpty {
            let hours = StudyWeek.hours.lowerBound..<StudyWeek.hours.upperBound
            let blocks = week.placedBlocks
            let classes = Dictionary(blocks.map { ($0.session.pageTag ?? "", StudyClass.of($0.session.pageTag, pages: pages, in: store)) },
                                     uniquingKeysWith: { first, _ in first })
            GeometryReader { proxy in
                let layout = StudyWeekLayout(hours: hours, width: proxy.size.width)
                let picked = blocks.filter { $0.session.id == controller.selectedSessionID }.map(\.id)
                ZStack(alignment: .topLeading) {
                    StudyWeekGrid(
                        input: StudyWeekGrid.Input(
                            layout: layout,
                            columns: week.days.map { StudyText.column($0.interval.start, calendar: store.calendar) },
                            hourLabels: layout.labelledHours.map { StudyWeekGrid.HourLabel(hour: $0, text: StudyText.hour($0, calendar: store.calendar)) },
                            today: week.days.firstIndex { $0.holds(store.now) },
                            blocks: blocks.filter { !$0.session.isRunning }.map { block in
                                StudyWeekGrid.Drawn(block: block, slot: classes[block.session.pageTag ?? ""]?.colorSlot,
                                                    isPicked: picked.contains(block.id), isHovered: hovered == block.id)
                            }))
                    .equatable()
                    // The running block, drawn apart so only it redraws with the beat.
                    Canvas { context, _ in
                        for block in blocks where block.session.isRunning {
                            StudyWeekGrid.draw(
                                StudyWeekGrid.Drawn(block: block, slot: classes[block.session.pageTag ?? ""]?.colorSlot,
                                                    isPicked: picked.contains(block.id), isHovered: hovered == block.id),
                                layout: layout, in: &context)
                        }
                    }
                    if let hovered, let block = blocks.first(where: { $0.id == hovered }) {
                        StudyCalloutPlacement(anchor: layout.frame(of: block.block, day: block.day), area: layout.calloutArea) {
                            StudyCallout(
                                title: (classes[block.session.pageTag ?? ""] ?? .of(nil, pages: pages, in: store)).name,
                                line: StudyText.range(block.session.startedAt, block.session.endedAt, calendar: store.calendar)
                                    + "  ·  " + StudyTime.text(block.block.length))
                        }
                        .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): hovered = Self.block(at: point, in: blocks, layout: layout)?.id
                    case .ended: hovered = nil
                    }
                }
                .gesture(SpatialTapGesture().onEnded { value in
                    guard let block = Self.block(at: value.location, in: blocks, layout: layout) else { return }
                    controller.selectStudySession(block.session.id, on: week.days[block.day].interval.start)
                })
                // The pointer is over a block before it can right-click it, so the block
                // hovered is the one the menu is for; elsewhere there is no menu.
                .contextMenu {
                    if let hovered, let block = blocks.first(where: { $0.id == hovered }) {
                        StudySessionMenu(controller: controller, session: block.session.id, day: week.days[block.day].interval.start)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityChildren {
                    ForEach(blocks) { block in
                        Rectangle()
                            .accessibilityLabel(StudyText.spoken(block.session, classes[block.session.pageTag ?? ""] ?? .of(nil, pages: pages, in: store),
                                                                 in: week.days[block.day].interval, now: store.now, calendar: store.calendar))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction {
                                controller.selectStudySession(block.session.id, on: week.days[block.day].interval.start)
                            }
                    }
                }
            }
            .frame(height: StudyWeekLayout(hours: StudyWeek.hours.lowerBound..<StudyWeek.hours.upperBound, width: 0).height)
            .accessibilityIdentifier("study-week-graphic")
        } else {
            StudyQuietLine(text: controller.canStepStudyWeekForward ? "No study that week" : "No study this week yet")
        }
    }

    /// The block under `point`: the one drawn there, the topmost should a short block's
    /// least height reach over the next, else one a hair above or below, so a click or a
    /// hover just outside a short block still finds it. Blocks that share an hour sit in
    /// lanes side by side, so each has a place only it is drawn at.
    static func block(at point: CGPoint, in blocks: [StudyWeekBlock], layout: StudyWeekLayout) -> StudyWeekBlock? {
        blocks.last { layout.frame(of: $0.block, day: $0.day).contains(point) }
            ?? blocks.last { layout.frame(of: $0.block, day: $0.day).insetBy(dx: 0, dy: -2).contains(point) }
    }
}

/// The hovered block's callout: its class, and its start time and length.
private struct StudyCallout: View {
    let title: String
    let line: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: Theme.studyTimeFontSize, weight: .semibold))
            Text(line)
                .font(.system(size: Theme.studyTimeFontSize - 1))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, Theme.studyCalloutPaddingX)
        .padding(.vertical, Theme.studyCalloutPaddingY)
        .background(
            RoundedRectangle(cornerRadius: Theme.studyCalloutRadius, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.studyCalloutRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(Theme.keyCapBorderOpacity), lineWidth: 0.5)
        )
        .accessibilityIdentifier("study-callout")
    }
}

/// The graphic's still part, one drawing: the day labels, today's column, the hour lines
/// and their labels, and every ended block. It redraws only when one of them changes,
/// never with the clock.
struct StudyWeekGrid: View, Equatable {
    struct HourLabel: Equatable {
        var hour: Int
        var text: String
    }

    /// One block as drawn: where, in what colour, and whether picked or hovered.
    struct Drawn: Equatable {
        var block: StudyWeekBlock
        var slot: Int?
        var isPicked: Bool
        var isHovered: Bool
    }

    struct Input: Equatable {
        var layout: StudyWeekLayout
        var columns: [String]
        var hourLabels: [HourLabel]
        var today: Int?
        var blocks: [Drawn]
    }

    let input: Input

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let _ = RedrawProbe.note("study.week-grid")
        let input = input
        let scale = displayScale
        Canvas { context, size in
            let layout = input.layout
            if let today = input.today {
                let column = layout.column(today).union(layout.label(today)).insetBy(dx: 1, dy: 0)
                context.fill(Path(roundedRect: column, cornerRadius: Theme.studyTodayColumnRadius, style: .continuous),
                             with: .color(.primary.opacity(Theme.studyTodayColumnOpacity)))
            }
            // Hairlines on whole device pixels, so they stay crisp.
            let hairline = 1 / max(1, scale)
            for hour in layout.hours.lowerBound...layout.hours.upperBound {
                let y = (layout.y(hour: Double(hour)) * scale).rounded(.down) / scale + hairline / 2
                var line = Path()
                line.move(to: CGPoint(x: layout.columnsMinX, y: y))
                line.addLine(to: CGPoint(x: size.width - StudyWeekLayout.trailingInset, y: y))
                context.stroke(line, with: .color(.primary.opacity(Theme.studyGridLineOpacity)), lineWidth: hairline)
            }
            for label in input.hourLabels {
                let text = Text(label.text)
                    .font(.system(size: Theme.studyAxisFontSize))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                context.draw(text, at: CGPoint(x: layout.columnsMinX - 6, y: layout.y(hour: Double(label.hour))), anchor: .trailing)
            }
            for (index, column) in input.columns.enumerated() {
                let isToday = index == input.today
                let text = Text(column)
                    .font(.system(size: Theme.studyColumnFontSize, weight: isToday ? .bold : .medium))
                    .foregroundStyle(isToday ? .primary : .secondary)
                let frame = layout.label(index)
                context.draw(text, at: CGPoint(x: frame.midX, y: frame.midY), anchor: .center)
            }
            for drawn in input.blocks {
                Self.draw(drawn, layout: layout, in: &context)
            }
        }
        .allowsHitTesting(false)
    }

    /// One block, solid in its class's colour, its end fading where it is clipped; a
    /// hovered one a shade lighter, a picked one ringed in the text colour.
    static func draw(_ drawn: Drawn, layout: StudyWeekLayout, in context: inout GraphicsContext) {
        let frame = layout.frame(of: drawn.block.block, day: drawn.block.day)
        guard frame.width > 0, frame.height > 0 else { return }
        var block = context
        if drawn.isHovered { block.opacity = Theme.studyHoverDim }
        StudyBlockShape.fill(frame, color: Theme.tagColor(slot: drawn.slot), radius: StudyWeekLayout.blockRadius, axis: .vertical,
                             fadesBefore: drawn.block.block.startsEarlier, fadesAfter: drawn.block.block.endsLater, in: &block)
        if drawn.isPicked {
            let ring = frame.insetBy(dx: -Theme.studyPickedRingWidth, dy: -Theme.studyPickedRingWidth)
            context.stroke(Path(roundedRect: ring, cornerRadius: StudyWeekLayout.blockRadius + Theme.studyPickedRingWidth, style: .continuous),
                           with: .color(.primary), lineWidth: Theme.studyPickedRingWidth)
        }
    }

    nonisolated static func == (lhs: StudyWeekGrid, rhs: StudyWeekGrid) -> Bool {
        lhs.input == rhs.input
    }
}

// MARK: - Fixing the record

/// A session's right-click menu, on its row and on its block: Edit Session… and
/// Delete Session, each picking the session first, as a click would, then running the
/// Study menu's own action.
struct StudySessionMenu: View {
    let controller: AppController
    let session: UUID
    /// The day the session was right-clicked in, which the day list then shows.
    let day: Date

    var body: some View {
        Button {
            controller.perform(.editStudySession, onSession: session, on: day)
        } label: {
            Label("Edit Session…", systemImage: "pencil")
        }
        Divider()
        Button(role: .destructive) {
            controller.perform(.deleteStudySession, onSession: session, on: day)
        } label: {
            Label("Delete Session", systemImage: "trash")
        }
        .keyboardShortcut(KeyChord(.delete, .command).menuShortcut)
    }
}

/// `Add Time…`, under the day's sessions: time studied without the timer, on the day
/// listed. Quiet, as the sidebar's New Page is: a plus in the dots' column and its words
/// where a class's name starts, both secondary, primary while hovered.
private struct StudyAddTimeRow: View {
    let controller: AppController

    @State private var isHovering = false

    var body: some View {
        Button {
            controller.perform(.addStudyTime)
        } label: {
            HStack(spacing: 0) {
                Image(systemName: "plus")
                    .font(.system(size: Theme.studyAddTimeGlyphSize, weight: .medium))
                    .frame(width: Theme.checkboxDiameter)
                    .padding(.leading, Theme.rowLeadingPadding)
                    .frame(width: Theme.separatorInset, alignment: .leading)
                Text("Add Time…")
                    .font(.system(size: Theme.rowTitleSize))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .frame(height: Theme.studySessionRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .accessibilityIdentifier("study-add-time")
    }
}
