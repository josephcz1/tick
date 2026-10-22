import AppKit
import SwiftUI
import TickCore

// MARK: - The Study view

/// The Study view, in place of the list: the totals for today, this week, this month and
/// all time; time by class and Homework against Study for the period picked; the week
/// graphic, closed until opened; and a day's sessions, newest first.
///
/// Only the live times redraw with the study timer: the running session's clock once a
/// second, and once a minute (``AppController/studyClock``) the totals, the classes and the
/// bar, the headers' totals and the running block. The day list, the graphic's grid and
/// every ended block redraw only when what they show changes.
struct StudyView: View {
    let controller: AppController

    var body: some View {
        let store = controller.store
        // Handed down so a new day redraws every section that names one.
        let today = store.sectionDate
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                StudyTotalsView(controller: controller, today: today)
                StudyBreakdownView(controller: controller, today: today)
                StudyWeekSection(controller: controller, today: today)
                StudyDaySection(controller: controller, today: today)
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

/// A time that redraws with the study timer, and nothing around it does: once a minute,
/// or once a second for a running clock.
struct LiveStudyText: View {
    let controller: AppController
    /// What ``RedrawProbe`` counts it as.
    let probe: String
    /// `true` for a running clock, which counts seconds.
    var everySecond = false
    let text: @MainActor (TaskStore) -> String

    var body: some View {
        let _ = observeTheClock()
        let _ = RedrawProbe.note(probe)
        Text(text(controller.store))
    }

    private func observeTheClock() {
        if everySecond { _ = controller.studyTicker.beat } else { controller.studyClock }
    }
}

// MARK: - The totals

/// Today, this week, this month and all time, side by side, live.
private struct StudyTotalsView: View {
    let controller: AppController
    let today: Date

    var body: some View {
        let _ = controller.studyClock
        let _ = RedrawProbe.note("study.totals")
        let totals = controller.store.studyTotals()
        HStack(alignment: .top, spacing: Theme.studyTotalsSpacing) {
            figure("Today", totals.today)
            figure("This Week", totals.week)
            figure("This Month", totals.month)
            figure("All Time", totals.allTime)
        }
        .padding(.leading, Theme.separatorInset)
        .padding(.trailing, Theme.rowTrailingPadding)
        .padding(.top, Theme.studyTotalsTopPadding)
        .accessibilityIdentifier("study-totals")
    }

    private func figure(_ title: String, _ time: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: Theme.studyTotalsCaptionGap) {
            Text(title.uppercased())
                .font(.system(size: Theme.studyTotalsCaptionSize, weight: .bold))
                .tracking(Theme.studyTotalsCaptionSize * 0.1)
                .foregroundStyle(.secondary)
            Text(StudyTime.text(time))
                .font(.system(size: Theme.studyTotalsFigureSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(SpokenTime.length(time))")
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

/// A header's total, quiet and live: nothing at zero, as with every count.
private func headerTotal(_ controller: AppController, probe: String, _ time: @escaping @MainActor (TaskStore) -> TimeInterval) -> some View {
    LiveStudyText(controller: controller, probe: probe) { store in
        let total = time(store)
        return total > 0 ? StudyTime.text(total) : ""
    }
    .font(.system(size: Theme.sectionHeaderFontSize))
    .monospacedDigit()
    .foregroundStyle(.tertiary)
    .lineLimit(1)
}

/// `‹ Today ›`: an earlier day or week, back to the current one, and a later one up to
/// it. Never past the current one, which has nothing after it yet.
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

// MARK: - Time by class, and Homework against Study

/// The period picker over time by class, largest first, and Homework against Study, all
/// for the period picked.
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

/// The classes and the bar, live.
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
            VStack(alignment: .leading, spacing: 0) {
                ForEach(classes, id: \.pageTag) { time in
                    StudyClassRow(studyClass: .of(time.pageTag, pages: pages, in: store), time: time.time)
                }
                StudyKindBar(kinds: store.studyTimeByKind(in: period))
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

/// A class's dot, centred where a row's checkbox is, its name where a title starts, and
/// its time at the trailing edge.
private struct StudyClassRow: View {
    let studyClass: StudyClass
    let time: TimeInterval

    var body: some View {
        HStack(spacing: 0) {
            StudyDot(slot: studyClass.colorSlot)
            Text(studyClass.name)
                .font(.system(size: Theme.rowTitleSize))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Theme.carryTrailingGap)
            Text(StudyTime.text(time))
                .font(.system(size: Theme.studyTimeFontSize))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.trailing, Theme.rowTrailingPadding)
        .frame(height: Theme.studyClassRowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(studyClass.name), \(SpokenTime.length(time))")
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

/// Homework against Study: one bar split in two, Homework hatched and Study solid, both
/// in grey, over a legend with both times.
struct StudyKindBar: View {
    let kinds: KindTime

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.studyKindLegendGap) {
            GeometryReader { proxy in
                let widths = Self.widths(kinds, in: proxy.size.width)
                HStack(spacing: widths.homework > 0 && widths.study > 0 ? Theme.studyKindBarGap : 0) {
                    if widths.homework > 0 { StudyHatched(color: .primary).frame(width: widths.homework) }
                    if widths.study > 0 { Rectangle().fill(Color.primary.opacity(Theme.studyKindSolidOpacity)) }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.studyKindBarRadius, style: .continuous))
            }
            .frame(height: Theme.studyKindBarHeight)
            HStack(spacing: 0) {
                legend(.homework)
                Spacer(minLength: Theme.carryTrailingGap)
                legend(.study)
            }
        }
        .padding(.leading, Theme.separatorInset)
        .padding(.trailing, Theme.rowTrailingPadding)
        .padding(.top, Theme.studyKindBarTopPadding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Homework \(SpokenTime.length(kinds.homework)), Study \(SpokenTime.length(kinds.study))")
        .accessibilityIdentifier("study-kinds")
    }

    private func legend(_ kind: StudySession.Kind) -> some View {
        HStack(spacing: 5) {
            Group {
                switch kind {
                case .homework: StudyHatched(color: .primary)
                case .study: Rectangle().fill(Color.primary.opacity(Theme.studyKindSolidOpacity))
                }
            }
            .frame(width: Theme.studyKindSwatchSize, height: Theme.studyKindSwatchSize)
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            Text(kind.title)
                .foregroundStyle(.secondary)
            Text(StudyTime.text(kinds[kind]))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .font(.system(size: Theme.studyTimeFontSize))
        .lineLimit(1)
    }

    /// Each part's width in a bar `width` wide with the gap between them: in proportion
    /// to its time, at least 2 pt while it has any, so a sliver of Homework still shows.
    static func widths(_ kinds: KindTime, in width: CGFloat) -> (homework: CGFloat, study: CGFloat) {
        let total = kinds.homework + kinds.study
        guard total > 0, width > 0 else { return (0, 0) }
        guard kinds.homework > 0 else { return (0, width) }
        guard kinds.study > 0 else { return (width, 0) }
        let room = max(0, width - Theme.studyKindBarGap)
        let homework = min(max(room * kinds.homework / total, 2), room - 2)
        return (homework, room - homework)
    }
}

/// Homework's mark: diagonal hatching in `color` over a faint fill of it.
struct StudyHatched: View {
    let color: Color
    var fillOpacity: Double = Theme.studyKindHatchFillOpacity
    var lineOpacity: Double = Theme.studyKindSolidOpacity

    var body: some View {
        ZStack {
            Rectangle().fill(color.opacity(fillOpacity))
            StudyHatching().stroke(color.opacity(lineOpacity), lineWidth: Theme.studyHatchWidth)
        }
        .clipped()
    }
}

/// Lines at 45 degrees, rising to the right, ``Theme/studyHatchSpacing`` apart, across the
/// whole rect, measured from its origin so neighbouring pieces line up.
struct StudyHatching: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        StudyHatching.add(to: &path, in: rect)
        return path
    }

    static func add(to path: inout Path, in rect: CGRect) {
        let spacing = Theme.studyHatchSpacing
        var x = (rect.minX - rect.height) - (rect.minX - rect.height).truncatingRemainder(dividingBy: spacing) - spacing
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += spacing
        }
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

// MARK: - The week graphic

/// `This Week`, folded until opened and remembered so: the week's total, arrows to earlier
/// weeks and back, and the graphic.
private struct StudyWeekSection: View {
    @Bindable var controller: AppController
    let today: Date

    var body: some View {
        let store = controller.store
        let shown = controller.shownStudyWeek
        let interval = StudyPeriod.week(containing: shown).interval(in: store.calendar) ?? DateInterval(start: shown, duration: 0)
        let words = StudyText.week(interval, now: store.now, calendar: store.calendar)
        VStack(alignment: .leading, spacing: 0) {
            StudySectionHeader(title: words.title, detail: words.dates, isOpen: controller.isStudyWeekOpen,
                               toggle: { controller.toggleStudyWeek() }) {
                headerTotal(controller, probe: "study.week-total") { $0.studyTime(in: .week(containing: shown)) }
                if controller.isStudyWeekOpen {
                    StudyStepper(current: "This Week", isCurrent: !controller.canStepStudyWeekForward, unit: "week",
                                 back: { controller.stepStudyWeek(by: -1) }, toCurrent: { controller.showThisStudyWeek() },
                                 forward: { controller.stepStudyWeek(by: 1) })
                }
            }
            .accessibilityIdentifier("study-week-header")
            if controller.isStudyWeekOpen {
                StudyWeekGraphic(controller: controller, pages: store.takenPageTags, colors: store.tagColors, today: today)
            }
        }
    }
}

/// The week, Monday to Sunday, as seven columns over the hours: each session a block in
/// its class's colour, Homework hatched, the running one growing with the clock.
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
        if let hours = week.hours {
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
                            today: week.days.firstIndex { $0.interval.contains(store.now) },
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
                                title: StudyText.title(classes[block.session.pageTag ?? ""] ?? .of(nil, pages: pages, in: store), block.session.kind),
                                line: StudyText.line(block.session, in: week.days[block.day].interval, now: store.now, calendar: store.calendar))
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
            .frame(height: StudyWeekLayout(hours: hours, width: 0).height)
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

/// The hovered block's callout: its class and kind, and its start time and length.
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

    /// One block: Study solid in its colour, Homework hatched over a faint fill of it with
    /// an edge; a hovered one a shade lighter, a picked one ringed in the text colour.
    static func draw(_ drawn: Drawn, layout: StudyWeekLayout, in context: inout GraphicsContext) {
        let frame = layout.frame(of: drawn.block.block, day: drawn.block.day)
        guard frame.width > 0, frame.height > 0 else { return }
        let color = Theme.tagColor(slot: drawn.slot)
        let shape = Path(roundedRect: frame, cornerRadius: min(StudyWeekLayout.blockRadius, frame.height / 2), style: .continuous)
        var block = context
        if drawn.isHovered { block.opacity = Theme.studyHoverDim }
        switch drawn.block.session.kind {
        case .study:
            block.fill(shape, with: .color(color))
        case .homework:
            block.fill(shape, with: .color(color.opacity(Theme.studyHomeworkFillOpacity)))
            var hatching = Path()
            StudyHatching.add(to: &hatching, in: frame)
            var clipped = block
            clipped.clip(to: shape)
            clipped.stroke(hatching, with: .color(color), lineWidth: Theme.studyHatchWidth)
            block.stroke(shape.strokedPath(StrokeStyle(lineWidth: Theme.studyHomeworkEdgeWidth)).intersection(shape),
                         with: .color(color))
        }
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

// MARK: - A day's sessions

/// The sessions of the day picked, newest first, under a header naming the day with its
/// total and arrows to step through the days.
private struct StudyDaySection: View {
    let controller: AppController
    let today: Date

    var body: some View {
        let _ = RedrawProbe.note("study.day-list")
        let store = controller.store
        let day = controller.shownStudyDay
        let interval = StudyPeriod.day(containing: day).interval(in: store.calendar) ?? DateInterval(start: day, duration: 0)
        let words = StudyText.day(day, now: store.now, calendar: store.calendar)
        let sessions = store.studySessions(on: day)
        let pages = store.takenPageTags
        VStack(alignment: .leading, spacing: 0) {
            StudySectionHeader(title: words.title, detail: words.date) {
                headerTotal(controller, probe: "study.day-total") { $0.studyTime(in: .day(containing: day)) }
                StudyStepper(current: "Today", isCurrent: !controller.canStepStudyDayForward, unit: "day",
                             back: { controller.stepStudyDay(by: -1) }, toCurrent: { controller.showStudyToday() },
                             forward: { controller.stepStudyDay(by: 1) })
            }
            .accessibilityIdentifier("study-day-header")
            if sessions.isEmpty {
                StudyQuietLine(text: controller.canStepStudyDayForward ? "Nothing timed that day" : "Nothing timed today")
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
}

/// One session: its class's dot, its class and kind, and its start time and length,
/// `2:10 PM · 45m`. While this Mac times it, its length is the running clock in the
/// accent colour, the timer's mark, and redraws with the beat alone, while the row
/// itself redraws once a minute, so what VoiceOver hears of its length keeps up.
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
        Button {
            controller.selectStudySession(session.id, on: day.start)
        } label: {
            HStack(spacing: 0) {
                StudyDot(slot: studyClass.colorSlot)
                Text(studyClass.name)
                    .font(.system(size: Theme.rowTitleSize))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(" · " + session.kind.title)
                    .font(.system(size: Theme.rowTitleSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: Theme.carryTrailingGap)
                if let warning = Self.warning(session, isTimedByNoMac: isTimedByNoMac) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: Theme.studyTimeFontSize))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 5)
                        .help(warning)
                }
                Group {
                    if session.isRunning && session.timedHere {
                        HStack(spacing: 0) {
                            Text(StudyText.start(of: session, in: day, calendar: store.calendar) + " · ")
                                .foregroundStyle(.secondary)
                            LiveStudyText(controller: controller, probe: "study.running-row", everySecond: true) { store in
                                StudyTime.clock(session.length(now: store.now))
                            }
                            .foregroundStyle(Theme.accent)
                        }
                    } else {
                        Text(StudyText.line(session, in: day, now: store.now, calendar: store.calendar))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: Theme.studyTimeFontSize))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
            }
            .padding(.trailing, Theme.rowTrailingPadding)
            .frame(height: Theme.studySessionRowHeight)
            .background(
                RoundedRectangle(cornerRadius: Theme.selectionRadius, style: .continuous)
                    .fill(Theme.accent.opacity(isPicked ? Theme.selectionOpacity : 0))
                    .padding(.horizontal, Theme.selectionInsetX)
                    .padding(.vertical, Theme.selectionInsetY)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .contextMenu { StudySessionMenu(controller: controller, session: session.id, day: day.start) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StudyText.spoken(session, studyClass, in: day, now: store.now, calendar: store.calendar)
                            + (isTimedByNoMac ? ", not running on any Mac" : ""))
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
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

// MARK: - Fixing the record

/// A session's right-click menu, in the day list and the week graphic: Edit Session… and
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
