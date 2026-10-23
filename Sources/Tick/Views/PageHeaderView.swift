import AppKit
import SwiftUI
import TickCore

/// A page's header, above its list: the page's dot and its name, then the page's study
/// this week and its timer button. The sidebar counts what is open, and the list below
/// shows it.
///
/// It sits outside the list's scroll view, so rows stay 34 pt.
struct PageHeaderView: View {
    let controller: AppController
    let tag: String

    private var store: TaskStore { controller.store }

    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(Theme.tagColor(slot: store.tagColors.slot(for: tag)))
                .frame(width: Theme.pageHeaderDotSize, height: Theme.pageHeaderDotSize)
                // Centred on a row's checkbox.
                .padding(.leading, Theme.rowLeadingPadding + (Theme.checkboxDiameter - Theme.pageHeaderDotSize) / 2)
                .frame(width: Theme.separatorInset, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(Page.displayName(title: store.page(tag)?.title, tag: tag))
                    .font(.system(size: Theme.pageHeaderTitleSize, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("page-header-name")
                // The one part that redraws with the clock.
                PageStudyTime(controller: controller, tag: tag)
                    .padding(.leading, Theme.pageStudyNameGap)
                    .fixedSize()
                    .layoutPriority(1)
            }
            Spacer(minLength: Theme.rowTrailingPadding)
        }
        .padding(.top, Theme.pageHeaderTopPadding)
        .padding(.bottom, Theme.pageHeaderBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        // One surface with the list it heads.
        .background(Theme.listBackground)
    }
}

/// A page's study this week, `3h 20m this week`, and its timer button, live: they redraw
/// with the study timer's clock (``StudyTicker/beat``), which nothing else in the window
/// reads, so the clock never redraws the list or the rest of the header.
///
/// The week's total is the page's own sessions only, the other Mac's included, and shows
/// only once the page has study this week. The button starts a stopwatch on the page's
/// class; while the page's session runs here it shows the running clock and stops it.
struct PageStudyTime: View {
    let controller: AppController
    let tag: String

    private var store: TaskStore { controller.store }

    var body: some View {
        // Read so the time redraws with the clock.
        let _ = controller.studyTicker.beat
        let week = Self.week(of: tag, in: store)
        HStack(alignment: .firstTextBaseline, spacing: Theme.pageStudyButtonGap) {
            if let text = Self.weekText(week) {
                StudyFigure.text(text, size: Theme.pageStudyFontSize,
                                 digits: HierarchicalShapeStyle.secondary, units: HierarchicalShapeStyle.tertiary)
                    .accessibilityLabel(SpokenTime.length(week) + " studied this week")
                    .accessibilityIdentifier("page-study-week")
            }
            // What the button shows is read here, with the beat, and handed down, so the
            // running clock moves with it.
            let reading = Self.timerReading(for: tag, in: controller)
            PageTimerButton(
                controller: controller, tag: tag, role: reading.role,
                clock: reading.clock, countsDown: reading.countsDown)
        }
    }

    /// What `tag`'s timer button shows now: what a click does, and while the page's session
    /// runs the run's clock as the menu bar shows it, and whether that is a timer's time left.
    @MainActor
    static func timerReading(for tag: String, in controller: AppController)
        -> (role: AppController.PageTimerButton, clock: TimeInterval, countsDown: Bool) {
        let role = controller.pageTimerButton(for: tag)
        let running = role == .stop ? MenuBarLabel.running(in: controller.store) : nil
        return (role, running?.time ?? 0, running?.countsDown ?? false)
    }

    /// The time the page's own sessions spent in this week, Monday to Sunday, the running
    /// ones up to now.
    static func week(of tag: String, in store: TaskStore) -> TimeInterval {
        store.studyTime(ofPage: tag, in: .week(containing: store.now))
    }

    /// `3h 20m this week`, or `nil` for a week with no study, which shows nothing.
    static func weekText(_ week: TimeInterval) -> String? {
        week > 0 ? StudyTime.text(week) + " this week" : nil
    }
}

/// The page's timer button. See ``AppController/pageTimerButton(for:)``.
struct PageTimerButton: View {
    let controller: AppController
    let tag: String
    /// What a click does now.
    let role: AppController.PageTimerButton
    /// The run's clock while ``role`` is stop, as the menu bar shows it: a timer's time
    /// left, or the stopwatch's time.
    let clock: TimeInterval
    /// `true` while ``clock`` is a timer's time left.
    var countsDown = false

    @State private var isHovering = false

    private var store: TaskStore { controller.store }
    private var name: String { Page.displayName(title: store.page(tag)?.title, tag: tag) }

    var body: some View {
        Button {
            controller.pressPageTimer(tag)
        } label: {
            switch role {
            case .stop: running
            case .start: play
            }
        }
        .buttonStyle(.plain)
        // Never a key view, even with Full Keyboard Access: the list keeps every key.
        .focusable(false)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .help(help(role))
        .accessibilityLabel(accessibilityLabel(role))
        // The running clock is the button's value, so VoiceOver hears it on the button.
        .accessibilityValue(Self.accessibilityValue(role, clock: clock, countsDown: countsDown))
        .accessibilityIdentifier("page-timer-button")
    }

    /// What VoiceOver hears as the button's value: the running clock to the minute while
    /// the page's session runs, `27 minutes left` for a timer as the menu bar says it, and
    /// nothing otherwise.
    static func accessibilityValue(_ role: AppController.PageTimerButton, clock: TimeInterval, countsDown: Bool = false) -> String {
        guard role == .stop else { return "" }
        return SpokenTime.length(clock) + (countsDown ? " left" : "")
    }

    /// Play, in a circle that tints like a key cap when hovered.
    private var play: some View {
        Image(systemName: "play.fill")
            .font(.system(size: Theme.pageTimerGlyphSize, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: Theme.pageTimerHeight, height: Theme.pageTimerHeight)
            .background(Circle().fill(Color.primary.opacity(isHovering ? Theme.pageTimerHoverOpacity : 0)))
            .contentShape(Circle())
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.capCentre }
    }

    /// Stop and the running clock, in a capsule in the accent colour, centred on the line
    /// as the play button is, which puts the clock on the week's baseline.
    @ViewBuilder
    private var running: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.pageTimerGlyphGap) {
            Image(systemName: "stop.fill")
                .font(.system(size: Theme.pageTimerGlyphSize, weight: .bold))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.capCentre }
            Text(StudyTime.clock(clock))
                .font(.system(size: Theme.pageStudyFontSize, weight: .medium))
                .monospacedDigit()
        }
        .foregroundStyle(Theme.accent)
        .padding(.horizontal, Theme.pageTimerPaddingX)
        .frame(height: Theme.pageTimerHeight)
        .background(Capsule().fill(Theme.accent.opacity(isHovering ? Theme.pageTimerRunningHoverOpacity : Theme.pageTimerRunningOpacity)))
        .contentShape(Capsule())
        // Placed as the play button is, so the header never moves by a pixel between them.
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.capCentre }
    }

    /// Half the cap height of the week's figures: where a control with no text of its own
    /// centres, so it sits on the line as the running clock's capsule does.
    private static let capCentre = NSFont.systemFont(ofSize: Theme.pageStudyFontSize).capHeight / 2

    private func help(_ role: AppController.PageTimerButton) -> String {
        switch role {
        case .start: "Start timing \(name)"
        case .stop: "Stop timing \(name)"
        }
    }

    private func accessibilityLabel(_ role: AppController.PageTimerButton) -> String {
        switch role {
        case .start: "Start timing \(name)"
        case .stop: "Stop timing \(name)"
        }
    }
}
