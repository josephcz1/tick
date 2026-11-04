import AppKit
import SwiftUI
import TickCore

// MARK: - The strip

/// The session editor's track: the day of the session's start as a strip of its hours, with
/// the session a block on it in its class's colour and the day's other sessions in grey, so a
/// time is set by where it falls in the day. Joseph: "maybe try a slide bar setting ... but of
/// course also keep the way to accurately put in the right times", so the fields under it still
/// set each time to the minute.
///
/// The strip spans 6 AM to midnight, as the week's lines do, and further where the session
/// reaches past them, from the day's midnight up to 6 AM the next day; another of the day's
/// sessions past them is clipped at the strip's edge, so a late night before never squashes
/// the day. It is laid out by real time, so on the days the clocks change an hour's label sits
/// where that hour begins.
struct SessionTrackSpan: Equatable {
    /// The midnight the session's start falls after, and the next: the start never reaches it.
    let day: Date
    let nextDay: Date
    /// The hours from `day` the strip begins and ends at, labelled.
    let firstHour: Int
    let lastHour: Int
    let start: Date
    let end: Date

    /// The furthest the strip reaches, 6 AM the next day.
    static let latestHour = 30

    /// The strip for `draft` on its start's day, wide enough for it, a running one up to `now`.
    init(draft: SessionDraft, now: Date, calendar: Calendar) {
        let day = calendar.startOfDay(for: draft.start)
        let instants = [draft.start, draft.end ?? max(now, draft.start)]
        var first = StudyWeek.hours.lowerBound
        var last = StudyWeek.hours.upperBound
        for instant in instants {
            let hour = StudyWeek.hour(of: instant, from: day, calendar: calendar)
            first = min(first, Int(hour.rounded(.down)))
            last = max(last, Int(hour.rounded(.up)))
        }
        self.day = day
        nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        firstHour = max(0, first)
        lastHour = min(Self.latestHour, max(last, firstHour + 1))
        start = StudyWeek.date(hour: firstHour, from: day, calendar: calendar)
        end = StudyWeek.date(hour: lastHour, from: day, calendar: calendar)
    }

    var duration: TimeInterval { max(60, end.timeIntervalSince(start)) }

    /// Where `date` falls along a strip `width` wide.
    func x(of date: Date, width: CGFloat) -> CGFloat {
        CGFloat(date.timeIntervalSince(start) / duration) * width
    }

    /// The instant at `x` along a strip `width` wide, kept on the strip.
    func date(atX x: CGFloat, width: CGFloat) -> Date {
        start.addingTimeInterval(Double(min(max(x, 0), width) / max(width, 1)) * duration)
    }

    /// The hours that carry a label: every third, or every sixth where the strip is narrow,
    /// on the clock's own multiples, so 9 AM, 12 PM and 3 PM, whatever hour the strip begins.
    func ticks(width: CGFloat) -> [Int] {
        let room = width / CGFloat(max(1, lastHour - firstHour))
        let step = room * 3 >= Theme.studyLaneTickRoom ? 3 : 6
        return (firstHour...lastHour).filter { $0 % step == 0 }
    }
}

// MARK: - Dragging

/// What a press on the track takes hold of: an end of the session's block, the whole block,
/// or the strip outside it, where a sweep gives the session new times.
enum SessionTrackGrip: Equatable {
    case start
    case end
    case whole
    case sweep
}

/// One drag on the track, from the draft as it began: where the pointer is gives the
/// session's start and end.
///
/// Each time lands on the nearest of the strip's five minutes, or of its minutes while
/// Option is held, and the edges of the day's other sessions, so time added can meet the
/// session beside it at 10:47 as well as at 10:45; a session keeps five minutes at the
/// least, or one while Option is held, and nothing is dragged past now or off the strip.
/// The whole block keeps its length and moves in steps of five minutes, so a session at
/// 2:17 moves to 2:22, keeping the minute it has, unless its start or end comes nearer an
/// edge.
struct SessionTrackDrag: Equatable {
    let grip: SessionTrackGrip
    /// The strip as the drag began, kept until it ends, so it never rescales under the pointer.
    let span: SessionTrackSpan
    let width: CGFloat
    /// The draft's start and end as the drag began.
    let start: Date
    let end: Date?
    /// Where the pointer pressed.
    let anchor: Date

    /// How near, in points, a press must be to an end of the block to take hold of it.
    static let reach: CGFloat = 6

    /// The draft's start and end with the pointer at `x`. `edges` are the starts and ends of
    /// the day's other sessions, and `latest` the latest time an end may take, now to the
    /// minute.
    func times(atX x: CGFloat, precise: Bool, edges: [Date], latest: Date) -> (start: Date, end: Date?) {
        let pointer = span.date(atX: x, width: width)
        let step: TimeInterval = precise ? 60 : 300
        let least = step
        let ceiling = min(span.end, latest)
        // A start stays on its day, so the Day field and the strip never change under a drag.
        let lastStart = min(span.nextDay.addingTimeInterval(-60), ceiling)
        switch grip {
        case .start:
            let bound = end.map { min($0.addingTimeInterval(-least), lastStart) } ?? lastStart
            return (Self.clamp(snapped(pointer, step: step, edges: edges), span.start, bound), end)
        case .end:
            let earliest = start.addingTimeInterval(least)
            return (start, Self.clamp(snapped(pointer, step: step, edges: edges), earliest, ceiling))
        case .whole:
            guard let end else { return (start, nil) }
            let length = end.timeIntervalSince(start)
            let moved = pointer.timeIntervalSince(anchor)
            let wanted = start.addingTimeInterval(moved)
            // The start in steps of `step` from where it was, or meeting an edge with either end.
            let candidates = [start.addingTimeInterval((moved / step).rounded() * step)]
                + edges + edges.map { $0.addingTimeInterval(-length) }
            let nearest = candidates.min { abs($0.timeIntervalSince(wanted)) < abs($1.timeIntervalSince(wanted)) } ?? wanted
            let newStart = Self.clamp(nearest, span.start, min(ceiling.addingTimeInterval(-length), lastStart))
            return (newStart, newStart.addingTimeInterval(length))
        case .sweep:
            let from = snapped(anchor, step: step, edges: edges)
            let to = snapped(pointer, step: step, edges: edges)
            var low = Self.clamp(min(from, to), span.start, lastStart)
            var high = Self.clamp(max(from, to), span.start, ceiling)
            if high.timeIntervalSince(low) < least {
                if to >= from { high = min(low.addingTimeInterval(least), ceiling) }
                low = min(low, high.addingTimeInterval(-least))
            }
            return (low, high)
        }
    }

    /// The nearest to `date` of the strip's `step`s from its midnight and `edges`.
    private func snapped(_ date: Date, step: TimeInterval, edges: [Date]) -> Date {
        let offset = date.timeIntervalSince(span.day)
        let onTheGrid = span.day.addingTimeInterval((offset / step).rounded() * step)
        return ([onTheGrid] + edges).min { abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date)) } ?? onTheGrid
    }

    /// `date` no earlier than `low` and no later than `high`, `low` winning should they cross.
    static func clamp(_ date: Date, _ low: Date, _ high: Date) -> Date {
        max(low, min(date, high))
    }

    /// What a press at `x` takes hold of on a strip `width` wide: an end within ``reach`` of
    /// it, the nearer should both be, else the block, else the strip around it.
    ///
    /// A running session's start alone moves, as only the timer ends it, and a session whose
    /// times conflict has no block, so a sweep gives it times that fit.
    static func grip(atX x: CGFloat, draft: SessionDraft, span: SessionTrackSpan, width: CGFloat, now: Date) -> SessionTrackGrip? {
        let minX = span.x(of: draft.start, width: width)
        guard let end = draft.end else {
            return abs(x - minX) <= reach ? .start : nil
        }
        guard end > draft.start else { return .sweep }
        let maxX = span.x(of: end, width: width)
        let toStart = abs(x - minX)
        let toEnd = abs(x - maxX)
        if min(toStart, toEnd) <= reach {
            // Inside a narrow block the half the press falls in says which end it means.
            if toStart == toEnd || (x > minX && x < maxX && maxX - minX < reach * 2) { return x < (minX + maxX) / 2 ? .start : .end }
            return toStart < toEnd ? .start : .end
        }
        return x > minX && x < maxX ? .whole : .sweep
    }
}

// MARK: - The view

/// The track as the editor shows it: an axis of hours, then the strip with the day's other
/// sessions in grey, a line at now, and the session's block, a grip at either end; while a
/// drag runs, the time it sets shows over the axis. VoiceOver hears the start and the end
/// as two adjustable values, each a step of five minutes.
struct SessionTrack: View {
    let controller: AppController

    @State private var drag: SessionTrackDrag?
    @State private var hovered: SessionTrackGrip?
    /// The cursor pushed for the grip under the pointer, popped as it leaves.
    @State private var shownCursor: NSCursor?

    var body: some View {
        let _ = controller.studyClock
        let store = controller.store
        if let draft = controller.sessionDraft {
            let others = Self.others(of: draft, in: store)
            let live = SessionTrackSpan(draft: draft, now: store.now, calendar: store.calendar)
            let color = Theme.tagColor(slot: StudyClass.of(draft.pageTag, pages: store.takenPageTags, in: store).colorSlot)
            GeometryReader { proxy in
                let width = proxy.size.width
                let span = drag?.span ?? live
                Canvas { context, _ in
                    draw(draft, others: others, span: span, width: width, color: color, store: store, in: &context)
                }
                .overlay(alignment: .topLeading) { dragLabel(draft, span: span, width: width, store: store) }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        hover(drag == nil ? SessionTrackDrag.grip(atX: point.x, draft: draft, span: span, width: width, now: store.now) : hovered)
                    case .ended:
                        if drag == nil { hover(nil) }
                    }
                }
                .gesture(dragGesture(span: span, width: width, others: others, store: store))
            }
            .frame(height: Theme.sessionTrackAxisHeight + Theme.sessionTrackHeight)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Session times")
            .accessibilityChildren { accessibilityTimes(draft, store: store) }
            .accessibilityIdentifier("session-editor-track")
            .onDisappear { hover(nil) }
        }
    }

    /// The day's other sessions: every one with time on the start's day but this one.
    static func others(of draft: SessionDraft, in store: TaskStore) -> [StudySession] {
        let own: UUID? = if case .session(let id) = draft.target { id } else { nil }
        return store.studySessions(on: draft.start).filter { $0.id != own && !$0.hasConflictingTimes }
    }

    /// The starts and ends of `others` a time is drawn onto, a running one's at now.
    static func edges(of others: [StudySession], now: Date) -> [Date] {
        others.flatMap { [$0.startedAt, $0.end(now: now)] }
    }

    // MARK: Drawing

    private func draw(_ draft: SessionDraft, others: [StudySession], span: SessionTrackSpan, width: CGFloat, color: Color,
                      store: TaskStore, in context: inout GraphicsContext) {
        let calendar = store.calendar
        let now = store.now
        // While a drag runs, its time takes the axis where it shows, and the labels beside it give way.
        let clearance: (x: CGFloat, reach: CGFloat)? = drag.map { drag in
            let (_, at) = Self.dragged(draft, grip: drag.grip, calendar: calendar)
            return (span.x(of: at, width: width), drag.grip == .start || drag.grip == .end ? 40 : 64)
        }
        for hour in span.ticks(width: width) {
            let x = span.x(of: StudyWeek.date(hour: hour, from: span.day, calendar: calendar), width: width)
            let text = Text(StudyText.hour(hour, calendar: calendar))
                .font(.system(size: Theme.studyAxisFontSize))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            let anchor: UnitPoint = x < 12 ? .leading : x > width - 12 ? .trailing : .center
            if let clearance, abs(x - clearance.x) < clearance.reach { continue }
            context.draw(text, at: CGPoint(x: x, y: Theme.sessionTrackAxisHeight / 2), anchor: anchor)
        }
        let strip = CGRect(x: 0, y: Theme.sessionTrackAxisHeight, width: width, height: Theme.sessionTrackHeight)
        let track = Path(roundedRect: strip, cornerRadius: Theme.sessionTrackRadius, style: .continuous)
        context.fill(track, with: .color(.primary.opacity(Theme.sessionTrackOpacity)))
        // Time after now cannot be recorded: the strip past it is left plain, hatched.
        let nowX = span.x(of: now, width: width)
        if nowX < width {
            var hatch = Path()
            var x = max(0, nowX) - strip.height
            while x < width {
                hatch.move(to: CGPoint(x: x, y: strip.maxY))
                hatch.addLine(to: CGPoint(x: x + strip.height, y: strip.minY))
                x += Theme.sessionTrackHatchGap
            }
            var future = context
            future.clip(to: track)
            future.clip(to: Path(CGRect(x: max(0, nowX), y: strip.minY, width: width - max(0, nowX), height: strip.height)))
            future.fill(Path(strip), with: .color(Theme.listBackground.opacity(0.6)))
            future.stroke(hatch, with: .color(.primary.opacity(Theme.sessionTrackHatchOpacity)), lineWidth: 1)
        }
        for hour in span.ticks(width: width) where hour > span.firstHour && hour < span.lastHour {
            let x = span.x(of: StudyWeek.date(hour: hour, from: span.day, calendar: calendar), width: width).rounded() + 0.25
            var line = Path()
            line.move(to: CGPoint(x: x, y: strip.minY))
            line.addLine(to: CGPoint(x: x, y: strip.maxY))
            context.stroke(line, with: .color(.primary.opacity(Theme.studyGridLineOpacity)), lineWidth: 0.5)
        }
        let blockY = strip.minY + Theme.sessionTrackBlockInset
        let blockHeight = strip.height - Theme.sessionTrackBlockInset * 2
        for other in others {
            let minX = max(0, span.x(of: other.startedAt, width: width))
            let maxX = min(width, span.x(of: other.end(now: now), width: width))
            guard maxX > minX else { continue }
            let frame = CGRect(x: minX, y: blockY + 2, width: max(2, maxX - minX), height: blockHeight - 4)
            context.fill(Path(roundedRect: frame, cornerRadius: Theme.studyLaneBlockRadius, style: .continuous),
                         with: .color(.primary.opacity(Theme.sessionTrackOtherOpacity)))
        }
        if nowX > 0, nowX < width {
            let x = nowX.rounded() + 0.5
            var line = Path()
            line.move(to: CGPoint(x: x, y: strip.minY - 2))
            line.addLine(to: CGPoint(x: x, y: strip.maxY + 2))
            context.stroke(line, with: .color(Theme.accent), lineWidth: 1)
        }
        let end = draft.end ?? max(now, draft.start)
        guard end > draft.start || draft.end == nil else { return }
        let minX = span.x(of: draft.start, width: width)
        let maxX = max(span.x(of: end, width: width), minX + 2)
        let frame = CGRect(x: minX, y: blockY, width: maxX - minX, height: blockHeight)
        StudyBlockShape.fill(frame, color: color, radius: Theme.sessionTrackBlockRadius, axis: .horizontal,
                             fadesBefore: false, fadesAfter: draft.end == nil, in: &context)
        if hovered == .whole || drag?.grip == .whole || drag?.grip == .sweep {
            context.stroke(Path(roundedRect: frame.insetBy(dx: -1.5, dy: -1.5), cornerRadius: Theme.sessionTrackBlockRadius + 1.5,
                                style: .continuous), with: .color(.primary), lineWidth: Theme.studyPickedRingWidth)
        }
        // A grip at either end the track moves: a bar of the window's colour inside the
        // block's edge, so it stands out of a dark tag colour in light mode and a pale one in dark.
        var grips: [(SessionTrackGrip, CGFloat)] = [(.start, frame.minX + Theme.sessionTrackGripInset)]
        if draft.end != nil { grips.append((.end, frame.maxX - Theme.sessionTrackGripInset)) }
        guard frame.width >= Theme.sessionTrackGripInset * 2 * CGFloat(grips.count) + Theme.sessionTrackGripWidth else { return }
        for (grip, x) in grips {
            let held = hovered == grip || drag?.grip == grip
            let bar = CGRect(x: x - Theme.sessionTrackGripWidth / 2, y: frame.midY - Theme.sessionTrackGripHeight / 2,
                             width: Theme.sessionTrackGripWidth, height: Theme.sessionTrackGripHeight)
            context.fill(Path(roundedRect: bar, cornerRadius: Theme.sessionTrackGripWidth / 2),
                         with: .color(Theme.listBackground.opacity(held ? 1 : 0.8)))
        }
    }

    /// While a drag runs, the time it moves over the axis, at the end it moves, or the
    /// session's from and to when it moves whole.
    @ViewBuilder
    private func dragLabel(_ draft: SessionDraft, span: SessionTrackSpan, width: CGFloat, store: TaskStore) -> some View {
        if let drag {
            let (text, at) = Self.dragged(draft, grip: drag.grip, calendar: store.calendar)
            let x = span.x(of: at, width: width)
            Text(text)
                .font(.system(size: Theme.studyAxisFontSize, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .frame(height: Theme.sessionTrackAxisHeight)
                .alignmentGuide(.leading) { label in -min(max(x - label.width / 2, 0), max(0, width - label.width)) }
                .frame(width: width, alignment: .leading)
                .clipped()
                .allowsHitTesting(false)
        }
    }

    /// What a drag by `grip` shows over the axis, and where: the time of the end it moves,
    /// or the session's from and to, over its middle, when it moves whole or is swept.
    static func dragged(_ draft: SessionDraft, grip: SessionTrackGrip, calendar: Calendar) -> (text: String, at: Date) {
        let end = draft.end ?? draft.start
        switch grip {
        case .start: return (StudyText.time(draft.start, calendar: calendar), draft.start)
        case .end: return (StudyText.time(end, calendar: calendar), end)
        case .whole, .sweep:
            return (StudyText.range(draft.start, draft.end, calendar: calendar),
                    draft.start.addingTimeInterval(end.timeIntervalSince(draft.start) / 2))
        }
    }

    // MARK: The pointer

    private func dragGesture(span: SessionTrackSpan, width: CGFloat, others: [StudySession], store: TaskStore) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .local)
            .onChanged { value in
                guard let draft = controller.sessionDraft else { return }
                if drag == nil {
                    guard let grip = SessionTrackDrag.grip(atX: value.startLocation.x, draft: draft, span: span, width: width, now: store.now)
                    else { return }
                    drag = SessionTrackDrag(grip: grip, span: span, width: width, start: draft.start, end: draft.end,
                                            anchor: span.date(atX: value.startLocation.x, width: width))
                    hover(grip)
                }
                guard let drag else { return }
                let precise = NSEvent.modifierFlags.contains(.option)
                let times = drag.times(atX: value.location.x, precise: precise, edges: Self.edges(of: others, now: store.now),
                                       latest: SessionDraft.minute(of: store.now, calendar: store.calendar))
                controller.sessionDraft?.setTimes(start: times.start, end: times.end)
            }
            .onEnded { value in
                drag = nil
                // Let go off the track, the pointer is over nothing of it, and no hover follows to say so.
                let height = Theme.sessionTrackAxisHeight + Theme.sessionTrackHeight
                guard let draft = controller.sessionDraft, (0...width).contains(value.location.x),
                      (0...height).contains(value.location.y) else { return hover(nil) }
                hover(SessionTrackDrag.grip(atX: value.location.x, draft: draft, span: span, width: width, now: store.now))
            }
    }

    /// The pointer over a grip, the cursor saying what a drag there does: a resize at an
    /// end, an open hand over the block and a closed one while it moves.
    private func hover(_ grip: SessionTrackGrip?) {
        hovered = grip
        let cursor: NSCursor? = switch grip {
        case .start?, .end?: .resizeLeftRight
        case .whole?: drag == nil ? .openHand : .closedHand
        case .sweep?, nil: nil
        }
        guard cursor != shownCursor else { return }
        if shownCursor != nil { NSCursor.pop() }
        shownCursor = cursor
        cursor?.push()
    }

    // MARK: VoiceOver

    @ViewBuilder
    private func accessibilityTimes(_ draft: SessionDraft, store: TaskStore) -> some View {
        let calendar = store.calendar
        Rectangle()
            .accessibilityLabel("Start")
            .accessibilityValue(StudyText.time(draft.start, calendar: calendar))
            .accessibilityAdjustableAction { direction in nudge(.start, direction, store: store) }
        if let end = draft.end {
            Rectangle()
                .accessibilityLabel("End")
                .accessibilityValue(StudyText.time(end, calendar: calendar))
                .accessibilityAdjustableAction { direction in nudge(.end, direction, store: store) }
        }
    }

    private func nudge(_ grip: SessionTrackGrip, _ direction: AccessibilityAdjustmentDirection, store: TaskStore) {
        guard let draft = controller.sessionDraft else { return }
        let step: TimeInterval = direction == .increment ? 300 : direction == .decrement ? -300 : 0
        let times = Self.nudged(draft, grip, by: step, in: store)
        controller.sessionDraft?.setTimes(start: times.start, end: times.end)
    }

    /// `draft`'s start or end moved `step` later, or earlier when negative, kept as a drag
    /// keeps it: VoiceOver's adjustment of each.
    static func nudged(_ draft: SessionDraft, _ grip: SessionTrackGrip, by step: TimeInterval,
                       in store: TaskStore) -> (start: Date, end: Date?) {
        let span = SessionTrackSpan(draft: draft, now: store.now, calendar: store.calendar)
        let width: CGFloat = 1_000
        let at = (grip == .start ? draft.start : draft.end ?? draft.start).addingTimeInterval(step)
        let drag = SessionTrackDrag(grip: grip, span: span, width: width, start: draft.start, end: draft.end, anchor: at)
        return drag.times(atX: span.x(of: at, width: width), precise: true, edges: [],
                          latest: SessionDraft.minute(of: store.now, calendar: store.calendar))
    }
}
