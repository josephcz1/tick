import AppKit
import SwiftUI
import TickCore

// MARK: - The window onto the day

/// The session editor's track: a window onto the day of the session's start, six hours of
/// it around the session, with the session a block on it in its class's colour and the
/// other sessions it can reach in grey, so a time is set by where it falls. Joseph: "maybe try a
/// slide bar setting ... but of course also keep the way to accurately put in the right
/// times", then "a little bit more zoomed in ... doesn't have to be on the same scale", so
/// the fields under it still set each time to the minute, and the window is not the week's
/// lines' 6 AM to midnight but a few hours wide, an hour across about 75 points.
///
/// The window reaches anywhere from the day's midnight to 6 AM the next day, the
/// ``bounds``, and moves: a drag past its edge takes it along, a scroll moves it, and its
/// arrows move it half its width. It is wider for a session longer than five hours, so a
/// session always fits whole with time either side, and closes in again when the session no
/// longer needs the width. It is laid out by real time, so on the
/// days the clocks change an hour's label sits where that hour begins, and an hour they skip
/// has none.
struct SessionTrackSpan: Equatable {
    /// The midnight the session's start falls after, and the next: the start never reaches it.
    let day: Date
    let nextDay: Date
    /// How far the window reaches: the day's midnight to 6 AM the next day.
    let bounds: DateInterval
    /// What the window shows.
    let start: Date
    let end: Date

    /// How much of the day the window shows, unless a session wants more.
    static let shown: TimeInterval = 6 * 3_600
    /// The time a session is given either side of it when the window is fitted to it.
    static let margin: TimeInterval = 30 * 60
    /// Where a window's start lands when it is fitted: on the quarter hour.
    static let grain: TimeInterval = 15 * 60

    private init(day: Date, nextDay: Date, bounds: DateInterval, start: Date, end: Date) {
        self.day = day
        self.nextDay = nextDay
        self.bounds = bounds
        self.start = start
        self.end = end
    }

    /// The window around `draft` on its start's day, a running one up to `now`.
    static func around(_ draft: SessionDraft, now: Date, calendar: Calendar) -> SessionTrackSpan {
        let day = calendar.startOfDay(for: draft.start)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        let bounds = DateInterval(start: day, end: StudyWeek.date(hour: 30, from: day, calendar: calendar))
        let blank = SessionTrackSpan(day: day, nextDay: nextDay, bounds: bounds, start: day, end: day.addingTimeInterval(shown))
        let end = draft.end ?? max(now, draft.start)
        return blank.fitted(min(draft.start, end), max(draft.start, end))
    }

    var duration: TimeInterval { max(60, end.timeIntervalSince(start)) }

    /// The window centred on `from` to `to`, six hours wide or wider to hold them with
    /// ``margin`` either side, its start on the quarter hour, kept inside the ``bounds``.
    func fitted(_ from: Date, _ to: Date) -> SessionTrackSpan {
        let length = length(for: from, to)
        let middle = from.addingTimeInterval(to.timeIntervalSince(from) / 2)
        let offset = (middle.addingTimeInterval(-length / 2).timeIntervalSince(day) / Self.grain).rounded() * Self.grain
        return placed(at: day.addingTimeInterval(offset), length: length)
    }

    /// How wide a window `from` to `to` need: six hours, or to the next hour past them with
    /// ``margin`` either side, as far as the ``bounds`` reach.
    private func length(for from: Date, _ to: Date) -> TimeInterval {
        let wanted = to.timeIntervalSince(from) + 2 * Self.margin
        return min(bounds.duration, max(Self.shown, (wanted / 3_600).rounded(.up) * 3_600))
    }

    /// The window moved `seconds` later, or earlier when negative, kept inside the ``bounds``.
    func shifted(by seconds: TimeInterval) -> SessionTrackSpan {
        placed(at: start.addingTimeInterval(seconds), length: duration)
    }

    /// The window moved as little as it must to show `from` to `to`, with ``margin`` where
    /// it moves; fitted to them anew when it is not the width they need, too narrow to hold
    /// them with their margins, or wider than they need, as a long or mistyped session can
    /// leave it, so the track is as zoomed in as they let it be. A second's grace, as a
    /// scroll's fraction of a second can leave a window's length a hair off what it was.
    func showing(_ from: Date, _ to: Date) -> SessionTrackSpan {
        if abs(duration - length(for: from, to)) >= 1 { return fitted(from, to) }
        if from >= start, to <= end { return self }
        if from < start { return placed(at: from.addingTimeInterval(-Self.margin), length: duration) }
        return placed(at: to.addingTimeInterval(Self.margin - duration), length: duration)
    }

    /// The window moved as little as it must to show `date`, with no margin: where a drag
    /// past its edge takes it.
    func following(_ date: Date) -> SessionTrackSpan {
        if date < start { return shifted(by: date.timeIntervalSince(start)) }
        if date > end { return shifted(by: date.timeIntervalSince(end)) }
        return self
    }

    private func placed(at start: Date, length: TimeInterval) -> SessionTrackSpan {
        let latest = bounds.end.addingTimeInterval(-length)
        let start = max(bounds.start, min(start, latest))
        return SessionTrackSpan(day: day, nextDay: nextDay, bounds: bounds, start: start, end: start.addingTimeInterval(length))
    }

    /// How far an arrow moves the window: half its width.
    var arrowStep: TimeInterval { duration / 2 }

    /// How far a scroll moves the window on a strip `width` wide: by as much of its width as
    /// the scroll is of the strip's, along whichever way the scroll goes further, later as the
    /// scroll runs negative, as a timeline does. A wheel's lines count ``Theme/sessionTrackWheelStep``
    /// points each; a trackpad's deltas are points already.
    func scrollStep(deltaX: CGFloat, deltaY: CGFloat, isPrecise: Bool, width: CGFloat) -> TimeInterval {
        let delta = abs(deltaX) >= abs(deltaY) ? deltaX : deltaY
        let points = isPrecise ? delta : delta * Theme.sessionTrackWheelStep
        return -Double(points / max(width, 1)) * duration
    }

    /// `true` while the window can move earlier, or later.
    var reachesEarlier: Bool { start > bounds.start }
    var reachesLater: Bool { end < bounds.end }

    /// Where `date` falls along a window `width` wide: outside `0...width` past its edges.
    func x(of date: Date, width: CGFloat) -> CGFloat {
        CGFloat(date.timeIntervalSince(start) / duration) * width
    }

    /// The instant at `x` along a window `width` wide, past its edges too, kept inside the
    /// ``bounds``.
    func date(atX x: CGFloat, width: CGFloat) -> Date {
        let date = start.addingTimeInterval(Double(x / max(width, 1)) * duration)
        return max(bounds.start, min(date, bounds.end))
    }

    /// The latest a start may take with `latest` the latest time at all: it stays on its day.
    func lastStart(latest: Date) -> Date {
        min(nextDay.addingTimeInterval(-60), latest)
    }

    /// The hours inside the window that carry a label, with their instants: every hour, or
    /// every second or third where an hour has too little room, on the clock's own
    /// multiples; not an hour the clocks skip, which would land on the next one's instant.
    func ticks(width: CGFloat, calendar: Calendar) -> [(hour: Int, at: Date)] {
        let room = width / CGFloat(duration / 3_600)
        let step = room >= Theme.studyLaneTickRoom ? 1 : room * 2 >= Theme.studyLaneTickRoom ? 2 : 3
        let first = Int(StudyWeek.hour(of: start, from: day, calendar: calendar).rounded(.up))
        let last = Int(StudyWeek.hour(of: end, from: day, calendar: calendar).rounded(.down))
        guard first <= last else { return [] }
        return (first...last).filter { $0 % step == 0 }.compactMap { hour in
            let at = StudyWeek.date(hour: hour, from: day, calendar: calendar)
            return calendar.component(.hour, from: at) == hour % 24 ? (hour, at) : nil
        }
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

/// One drag on the track, from the draft and the window as it began: where the pointer is
/// gives the session's start and end, and the window it shows.
///
/// Each time lands on the nearest of the five minutes, or of the minutes while Option is
/// held, and the edges of the other sessions on the strip, so time added can meet the session
/// beside it at 10:47 as well as at 10:45; a session keeps five minutes at the least, or
/// one while Option is held, and nothing is dragged past now or off the day. A sweep against
/// now moves its start back to keep the least; where the least and now still cannot both hold,
/// now wins, and the store's rules judge the shorter session. The whole block keeps its
/// length and moves in steps of five minutes, so a session at 2:17 moves to 2:22, keeping the
/// minute it has, unless its start or end comes nearer an edge.
///
/// The pointer is read against the window as the drag began, so the times never jump as the
/// window moves; past the window's edge it takes the window along, as far as the time it
/// moves, and back as the pointer comes back.
///
/// An end stays as far from the pointer as the press was, as its grip is drawn inside the
/// block's edge, and the time it had is a place to land as well, so a press that wobbles, or
/// a drag that comes back, leaves a time at 3:27 at 3:27. A press is no drag at all until the
/// pointer has moved ``threshold``.
struct SessionTrackDrag: Equatable {
    let grip: SessionTrackGrip
    /// The window as the drag began.
    let span: SessionTrackSpan
    let width: CGFloat
    /// The draft's start and end as the drag began.
    let start: Date
    let end: Date?
    /// Where the pointer pressed.
    let anchor: Date

    /// How near, in points, a press must be to an end of the block to take hold of it.
    static let reach: CGFloat = 8
    /// How far, in points, the pointer must move from a press for it to become a drag, so a
    /// sloppy click sets nothing. Once it has, the pointer may come back as near as it likes,
    /// and Option can set a time a minute from where it was.
    static let threshold: CGFloat = 3

    /// The draft's start and end with the pointer at `x`. `edges` are the starts and ends of
    /// the other sessions on the strip, and `latest` the latest time an end may take, now to
    /// the minute.
    func times(atX x: CGFloat, precise: Bool, edges: [Date], latest: Date) -> (start: Date, end: Date?) {
        let pointer = span.date(atX: x, width: width)
        let step: TimeInterval = precise ? 60 : 300
        let least = step
        let ceiling = min(span.bounds.end, latest)
        // A start stays on its day, so the day never changes under a drag.
        let lastStart = span.lastStart(latest: latest)
        let earliest = span.bounds.start
        switch grip {
        case .start:
            return (Self.limitedStart(snapped(held(start, atX: x), step: step, edges: edges + [start]), day: earliest,
                                      lastStart: lastStart, end: end, least: least), end)
        case .end:
            guard let end else { return (start, nil) }
            return (start, Self.limitedEnd(snapped(held(end, atX: x), step: step, edges: edges + [end]), start: start,
                                           least: least, ceiling: ceiling))
        case .whole:
            guard let end else { return (start, nil) }
            let length = end.timeIntervalSince(start)
            let moved = pointer.timeIntervalSince(anchor)
            let wanted = start.addingTimeInterval(moved)
            // The start in steps of `step` from where it was, or meeting an edge with either end.
            let candidates = [start.addingTimeInterval((moved / step).rounded() * step)]
                + edges + edges.map { $0.addingTimeInterval(-length) }
            let nearest = candidates.min { abs($0.timeIntervalSince(wanted)) < abs($1.timeIntervalSince(wanted)) } ?? wanted
            let newStart = Self.clamp(nearest, earliest, min(ceiling.addingTimeInterval(-length), lastStart))
            // A block too long to fit before now gives way, as an end does.
            return (newStart, min(newStart.addingTimeInterval(length), latest))
        case .sweep:
            let from = snapped(anchor, step: step, edges: edges)
            let to = snapped(pointer, step: step, edges: edges)
            var low = Self.clamp(min(from, to), earliest, lastStart)
            var high = Self.clamp(max(from, to), earliest, ceiling)
            if high.timeIntervalSince(low) < least {
                // Swept back, the start gives the time; swept on, the end does as far as now, then
                // the start. Only at the day's midnight is the session left shorter.
                if to < from { low = max(earliest, high.addingTimeInterval(-least)) }
                high = min(max(high, low.addingTimeInterval(least)), ceiling)
                low = max(earliest, min(low, high.addingTimeInterval(-least)))
            }
            return (low, high)
        }
    }

    /// The window the drag shows with the pointer at `x`, having set `times`: the window as
    /// it began, moved as little as it must to show the time the drag moves. A drag that has
    /// set no time moves nothing, so a wobble in a press leaves a window moved off the session.
    func window(atX x: CGFloat, times: (start: Date, end: Date?)) -> SessionTrackSpan {
        guard times.start != start || times.end != end else { return span }
        switch grip {
        case .start: return span.following(times.start)
        case .end: return span.following(times.end ?? times.start)
        case .whole: return span.following(times.start).following(times.end ?? times.start)
        case .sweep:
            let pointer = span.date(atX: x, width: width)
            return span.following(pointer >= anchor ? times.end ?? times.start : times.start)
        }
    }

    /// Where the pointer at `x` holds `date`, the time the press took hold of: as far from it
    /// as the press was, kept inside the ``SessionTrackSpan/bounds``.
    private func held(_ date: Date, atX x: CGFloat) -> Date {
        span.date(atX: x + span.x(of: date, width: width) - span.x(of: anchor, width: width), width: width)
    }

    /// The nearest to `date` of the `step`s from its day's midnight and `edges`.
    private func snapped(_ date: Date, step: TimeInterval, edges: [Date]) -> Date {
        let onTheGrid = Self.onTheGrid(date, from: span.day, step: step)
        return ([onTheGrid] + edges).min { abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date)) } ?? onTheGrid
    }

    /// The nearest to `date` of the `step`s from `day`'s midnight.
    static func onTheGrid(_ date: Date, from day: Date, step: TimeInterval) -> Date {
        day.addingTimeInterval((date.timeIntervalSince(day) / step).rounded() * step)
    }

    /// A start at `date`, no later than `lastStart` and `least` before `end`, though never
    /// off its day, which begins at `day`.
    static func limitedStart(_ date: Date, day: Date, lastStart: Date, end: Date?, least: TimeInterval) -> Date {
        clamp(date, day, end.map { min($0.addingTimeInterval(-least), lastStart) } ?? lastStart)
    }

    /// An end at `date`, `least` after `start`, though never past `ceiling`: where the two
    /// cannot both hold the session is shorter, and the store's rules judge it.
    static func limitedEnd(_ date: Date, start: Date, least: TimeInterval, ceiling: Date) -> Date {
        min(max(date, start.addingTimeInterval(least)), ceiling)
    }

    /// `date` no earlier than `low` and no later than `high`, `low` winning should they cross.
    static func clamp(_ date: Date, _ low: Date, _ high: Date) -> Date {
        max(low, min(date, high))
    }

    /// What a press at `x` takes hold of on a window `width` wide: an end within ``reach`` of
    /// it, the nearer should both be, else the block, else the strip around it.
    ///
    /// A running session's start alone moves, as only the timer ends it, and a session whose
    /// times conflict has no block, so a sweep gives it times that fit.
    static func grip(atX x: CGFloat, draft: SessionDraft, span: SessionTrackSpan, width: CGFloat) -> SessionTrackGrip? {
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

/// The track as the editor shows it: an axis of hours between two arrows that move the
/// window, then the strip with the other sessions it can reach in grey, a line at now, the strip
/// past now hatched, and the session's block, its class and length on it where they fit,
/// a grip inside either end; while a drag runs, the time it sets shows over the axis.
/// VoiceOver hears the start and the end as two adjustable values, each a step of five
/// minutes.
struct SessionTrack: View {
    let controller: AppController

    /// The window, placed around the session as the track appears and on each new day, and
    /// the draft's times it was last set for: kept while they stay, moved as little as it
    /// must to show the session when they change, as when a field moves it out of view, and
    /// fitted to the session anew when they need another width.
    struct Placed: Equatable {
        var span: SessionTrackSpan
        var start: Date
        var end: Date?
    }

    @State private var placed: Placed?
    @State private var drag: SessionTrackDrag?
    /// The window a drag shows, which follows the pointer past the edges.
    @State private var dragWindow: SessionTrackSpan?
    @State private var hovered: SessionTrackGrip?
    /// The cursor pushed for the grip under the pointer, popped as it leaves.
    @State private var shownCursor: NSCursor?
    @State private var isPointerInside = false
    @State private var width: CGFloat = 0
    @State private var scrollMonitor: ScrollMonitor?

    var body: some View {
        let _ = controller.studyClock
        let store = controller.store
        if let draft = controller.sessionDraft {
            let others = Self.others(of: draft, in: store)
            let span = dragWindow ?? Self.window(for: draft, placed: placed, now: store.now, calendar: store.calendar)
            let studyClass = StudyClass.of(draft.pageTag, pages: store.takenPageTags, in: store)
            VStack(spacing: 0) {
                axis(span, draft: draft, store: store)
                GeometryReader { proxy in
                    let width = proxy.size.width
                    Canvas { context, _ in
                        draw(draft, others: others, span: span, width: width, studyClass: studyClass, store: store, in: &context)
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            isPointerInside = true
                            hover(drag == nil ? SessionTrackDrag.grip(atX: point.x, draft: draft, span: span, width: width) : hovered)
                        case .ended:
                            isPointerInside = false
                            if drag == nil { hover(nil) }
                        }
                    }
                    .gesture(dragGesture(span: span, width: width, others: others, store: store))
                    .onAppear { self.width = width }
                    .onChange(of: width) { _, next in self.width = next }
                }
                .frame(height: Theme.sessionTrackHeight)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Session times")
            .accessibilityChildren { accessibilityTimes(draft, store: store) }
            .accessibilityIdentifier("session-editor-track")
            .onAppear {
                place()
                watchScrolling()
            }
            .onChange(of: [draft.start, draft.end]) { place() }
            .onDisappear {
                hover(nil)
                scrollMonitor = nil
            }
        }
    }

    /// The window shown for `draft`: where it was placed, moved to show the session when its
    /// times have changed since, or around the session on a day it was not placed on.
    static func window(for draft: SessionDraft, placed: Placed?, now: Date, calendar: Calendar) -> SessionTrackSpan {
        guard let placed, placed.span.day == calendar.startOfDay(for: draft.start) else {
            return .around(draft, now: now, calendar: calendar)
        }
        guard placed.start != draft.start || placed.end != draft.end else { return placed.span }
        let end = draft.end ?? max(now, draft.start)
        return placed.span.showing(min(draft.start, end), max(draft.start, end))
    }

    /// Record the window now shown for the draft, so it moves only from where it is. A drag
    /// records its own as it ends.
    private func place() {
        guard drag == nil, let draft = controller.sessionDraft else { return }
        let store = controller.store
        placed = Placed(span: Self.window(for: draft, placed: placed, now: store.now, calendar: store.calendar),
                        start: draft.start, end: draft.end)
    }

    /// The other sessions the track can reach: every one but this one with time between the
    /// start's day's midnight and 6 AM the next day, so the next morning's too.
    static func others(of draft: SessionDraft, in store: TaskStore) -> [StudySession] {
        let own: UUID? = if case .session(let id) = draft.target { id } else { nil }
        let bounds = SessionTrackSpan.around(draft, now: store.now, calendar: store.calendar).bounds
        return store.sessions.values
            .filter { $0.id != own && !$0.hasConflictingTimes && $0.isIn(bounds, now: store.now) }
            .sorted { ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString) }
    }

    /// The starts and ends of `others` a time is drawn onto, a running one's at now.
    static func edges(of others: [StudySession], now: Date) -> [Date] {
        others.flatMap { [$0.startedAt, $0.end(now: now)] }
    }

    // MARK: The axis

    /// The hours over the strip, with an arrow over either end of it that moves the window
    /// half its width; a label gives way to an arrow, and to a drag's time.
    private func axis(_ span: SessionTrackSpan, draft: SessionDraft, store: TaskStore) -> some View {
        ZStack {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        let calendar = store.calendar
                        let clearance = drag.map { drag in
                            (x: span.x(of: Self.dragged(draft, grip: drag.grip, calendar: calendar).at, width: width),
                             reach: drag.grip == .start || drag.grip == .end ? CGFloat(40) : 64)
                        }
                        for tick in span.ticks(width: width, calendar: calendar) {
                            let x = span.x(of: tick.at, width: width)
                            let room = Theme.studyStepperSize + 14
                            guard x > room, x < width - room else { continue }
                            if let clearance, abs(x - clearance.x) < clearance.reach { continue }
                            let text = Text(StudyText.hour(tick.hour, calendar: calendar))
                                .font(.system(size: Theme.studyAxisFontSize))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            context.draw(text, at: CGPoint(x: x, y: Theme.sessionTrackAxisHeight / 2), anchor: .center)
                        }
                    }
                    if let drag {
                        let (text, at) = Self.dragged(draft, grip: drag.grip, calendar: store.calendar)
                        let x = span.x(of: at, width: width)
                        Text(text)
                            .font(.system(size: Theme.studyAxisFontSize, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                            .frame(height: Theme.sessionTrackAxisHeight)
                            .alignmentGuide(.leading) { label in -min(max(x - label.width / 2, 0), max(0, width - label.width)) }
                            .allowsHitTesting(false)
                    }
                }
            }
            HStack(spacing: 0) {
                StudyStepperButton(symbol: "chevron.left", help: "Earlier in the day", isEnabled: span.reachesEarlier) {
                    pan(by: -span.arrowStep)
                }
                Spacer(minLength: 0)
                StudyStepperButton(symbol: "chevron.right", help: "Later in the day", isEnabled: span.reachesLater) {
                    pan(by: span.arrowStep)
                }
            }
            // A drag moves the window itself, and its time takes the axis to the very ends.
            .opacity(drag == nil ? 1 : 0)
        }
        .frame(height: Theme.sessionTrackAxisHeight)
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

    // MARK: The strip

    private func draw(_ draft: SessionDraft, others: [StudySession], span: SessionTrackSpan, width: CGFloat,
                      studyClass: StudyClass, store: TaskStore, in context: inout GraphicsContext) {
        let calendar = store.calendar
        let now = store.now
        let strip = CGRect(x: 0, y: 0, width: width, height: Theme.sessionTrackHeight)
        let track = Path(roundedRect: strip, cornerRadius: Theme.sessionTrackRadius, style: .continuous)
        context.fill(track, with: .color(.primary.opacity(Theme.sessionTrackOpacity)))
        var inside = context
        inside.clip(to: track)
        // Time after now cannot be recorded: the strip past it is hatched.
        let nowX = span.x(of: now, width: width)
        if nowX < width {
            let from = max(0, nowX)
            var hatch = Path()
            var x = from - strip.height
            while x < width {
                hatch.move(to: CGPoint(x: x, y: strip.maxY))
                hatch.addLine(to: CGPoint(x: x + strip.height, y: strip.minY))
                x += Theme.sessionTrackHatchGap
            }
            var future = inside
            future.clip(to: Path(CGRect(x: from, y: strip.minY, width: width - from, height: strip.height)))
            future.fill(Path(strip), with: .color(Theme.listBackground.opacity(0.6)))
            future.stroke(hatch, with: .color(.primary.opacity(Theme.sessionTrackHatchOpacity)), lineWidth: 1)
        }
        let blockY = strip.minY + Theme.sessionTrackBlockInset
        let blockHeight = strip.height - Theme.sessionTrackBlockInset * 2
        let otherFrames: [CGRect] = others.compactMap { other in
            let minX = span.x(of: other.startedAt, width: width)
            let maxX = span.x(of: other.end(now: now), width: width)
            guard maxX > 0, minX < width else { return nil }
            return CGRect(x: minX, y: blockY + 3, width: max(2, maxX - minX), height: blockHeight - 6)
        }
        let end = draft.end ?? max(now, draft.start)
        let frame: CGRect? = end > draft.start || draft.end == nil ? {
            let minX = span.x(of: draft.start, width: width)
            let maxX = max(span.x(of: end, width: width), minX + 2)
            return CGRect(x: minX, y: blockY, width: maxX - minX, height: blockHeight)
        }() : nil
        // An hour's line, and a fainter one at each half hour where there is room for it, the
        // half hour before the first hour too, where the window starts ahead of it, though not
        // on the strip's very edge. The strip clips what falls past its end.
        let ticks = span.ticks(width: width, calendar: calendar)
        let lineColor = GraphicsContext.Shading.color(.primary.opacity(Theme.studyGridLineOpacity))
        for tick in ticks {
            let x = span.x(of: tick.at, width: width).rounded() + 0.25
            inside.stroke(Self.line(at: x, in: strip), with: lineColor, lineWidth: 0.5)
        }
        if width / CGFloat(span.duration / 3_600) >= Theme.sessionTrackHalfHourRoom {
            let halves = ticks.prefix(1).map { $0.at.addingTimeInterval(-1_800) } + ticks.map { $0.at.addingTimeInterval(1_800) }
            for half in halves where half > span.start {
                let x = span.x(of: half, width: width).rounded() + 0.25
                inside.stroke(Self.line(at: x, in: strip.insetBy(dx: 0, dy: strip.height / 3)), with: lineColor, lineWidth: 0.5)
            }
        }
        // A block lies on a ground that looks as the empty strip does and hides whatever it
        // falls over, as its colour may be translucent: no line, which beside a grip would read
        // as a second grip, no hatching, and no other session.
        let lay = { (shape: Path) in
            inside.fill(shape, with: .color(Theme.sessionTrackGround))
            inside.fill(shape, with: .color(.primary.opacity(Theme.sessionTrackOpacity)))
        }
        for frame in otherFrames {
            let shape = Path(roundedRect: frame, cornerRadius: Theme.sessionTrackBlockRadius - 1, style: .continuous)
            lay(shape)
            inside.fill(shape, with: .color(.primary.opacity(Theme.sessionTrackOtherOpacity)))
        }
        // Now's line goes under the block, unless the block ends at it, as a running one does.
        let strokeNow = {
            guard nowX > 0, nowX < width else { return }
            inside.stroke(Self.line(at: nowX.rounded() + 0.5, in: strip), with: .color(Theme.accent), lineWidth: 1)
        }
        if draft.end != nil { strokeNow() }
        if let frame {
            let radius = min(Theme.sessionTrackBlockRadius, min(frame.width, frame.height) / 2)
            lay(Path(roundedRect: frame, cornerRadius: radius, style: .continuous))
        }
        if draft.end == nil { strokeNow() }
        guard let frame else { return }
        let color = Theme.tagColor(slot: studyClass.colorSlot)
        StudyBlockShape.fill(frame, color: color, radius: Theme.sessionTrackBlockRadius, axis: .horizontal,
                             fadesBefore: false, fadesAfter: draft.end == nil, in: &inside)
        if hovered == .whole || drag?.grip == .whole || drag?.grip == .sweep {
            context.stroke(Path(roundedRect: frame.insetBy(dx: -1.5, dy: -1.5), cornerRadius: Theme.sessionTrackBlockRadius + 1.5,
                                style: .continuous), with: .color(.primary), lineWidth: Theme.studyPickedRingWidth)
        }
        // On the block, its class and length where both fit, else its length, else nothing:
        // in the window's colour, which stands out of a dark tag colour in light mode and a
        // pale one in dark, as the grips do.
        let ink = Theme.listBackground
        let visible = frame.intersection(strip).insetBy(dx: Theme.sessionTrackGripInset * 2 + Theme.sessionTrackGripWidth, dy: 0)
        let length = StudyTime.text(end.timeIntervalSince(draft.start))
        for words in [studyClass.name + "  ·  " + length, length] where visible.width > 0 {
            let text = inside.resolve(Text(words).font(.system(size: Theme.sessionTrackLabelSize, weight: .semibold))
                .monospacedDigit().foregroundStyle(ink))
            guard text.measure(in: CGSize(width: .infinity, height: blockHeight)).width <= visible.width else { continue }
            inside.draw(text, at: CGPoint(x: visible.midX, y: frame.midY), anchor: .center)
            break
        }
        // A grip at either end the track moves: a bar of the window's colour inside the block's edge.
        var grips: [(SessionTrackGrip, CGFloat)] = [(.start, frame.minX + Theme.sessionTrackGripInset)]
        if draft.end != nil { grips.append((.end, frame.maxX - Theme.sessionTrackGripInset)) }
        guard frame.width >= Theme.sessionTrackGripInset * 2 * CGFloat(grips.count) + Theme.sessionTrackGripWidth else { return }
        for (grip, x) in grips {
            let held = hovered == grip || drag?.grip == grip
            let bar = CGRect(x: x - Theme.sessionTrackGripWidth / 2, y: frame.midY - Theme.sessionTrackGripHeight / 2,
                             width: Theme.sessionTrackGripWidth, height: Theme.sessionTrackGripHeight)
            inside.fill(Path(roundedRect: bar, cornerRadius: Theme.sessionTrackGripWidth / 2),
                        with: .color(ink.opacity(held ? 1 : 0.8)))
        }
    }

    private static func line(at x: CGFloat, in rect: CGRect) -> Path {
        var line = Path()
        line.move(to: CGPoint(x: x, y: rect.minY))
        line.addLine(to: CGPoint(x: x, y: rect.maxY))
        return line
    }

    // MARK: The pointer

    private func dragGesture(span: SessionTrackSpan, width: CGFloat, others: [StudySession], store: TaskStore) -> some Gesture {
        DragGesture(minimumDistance: SessionTrackDrag.threshold, coordinateSpace: .local)
            .onChanged { value in
                guard let draft = controller.sessionDraft else { return }
                if drag == nil {
                    guard let grip = SessionTrackDrag.grip(atX: value.startLocation.x, draft: draft, span: span, width: width)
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
                dragWindow = drag.window(atX: value.location.x, times: times)
            }
            .onEnded { value in
                // The window held still under the pointer; let go, it takes the width what is
                // left needs and shows it whole, as when a field moves the times. A drag that
                // took hold of nothing, or set no time, leaves it where it was put.
                if let drag, let draft = controller.sessionDraft, draft.start != drag.start || draft.end != drag.end {
                    let end = draft.end ?? max(store.now, draft.start)
                    placed = Placed(span: (dragWindow ?? span).showing(min(draft.start, end), max(draft.start, end)),
                                    start: draft.start, end: draft.end)
                }
                drag = nil
                dragWindow = nil
                // Let go off the strip, the pointer is over nothing of it, and no hover follows to say so.
                guard let draft = controller.sessionDraft, (0...width).contains(value.location.x),
                      (0...Theme.sessionTrackHeight).contains(value.location.y) else { return hover(nil) }
                hover(SessionTrackDrag.grip(atX: value.location.x, draft: draft, span: placed?.span ?? span, width: width))
            }
    }

    /// The window moved `seconds` later, or earlier when negative: its arrows, and a scroll.
    private func pan(by seconds: TimeInterval) {
        guard drag == nil, let draft = controller.sessionDraft else { return }
        let store = controller.store
        let span = Self.window(for: draft, placed: placed, now: store.now, calendar: store.calendar)
        placed = Placed(span: span.shifted(by: seconds), start: draft.start, end: draft.end)
    }

    /// A scroll over the strip, sideways or up and down, moves the window, as a timeline
    /// scrolls; elsewhere in the editor a scroll is left alone.
    private func watchScrolling() {
        scrollMonitor = ScrollMonitor { event in
            guard isPointerInside, drag == nil, width > 0, let draft = controller.sessionDraft else { return false }
            let store = controller.store
            let span = Self.window(for: draft, placed: placed, now: store.now, calendar: store.calendar)
            pan(by: span.scrollStep(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                                    isPrecise: event.hasPreciseScrollingDeltas, width: width))
            return true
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

    /// `draft`'s start or end moved `step` later, or earlier when negative, to the minute:
    /// VoiceOver's adjustment of each, and the time fields' steps. They keep a session a
    /// minute long, never pass now, and keep the start on its day, as a drag does, but are not
    /// held to where the track reaches, so an end typed past 6 AM the next day steps from
    /// where it is.
    static func nudged(_ draft: SessionDraft, _ grip: SessionTrackGrip, by step: TimeInterval,
                       in store: TaskStore) -> (start: Date, end: Date?) {
        let span = SessionTrackSpan.around(draft, now: store.now, calendar: store.calendar)
        let latest = SessionDraft.minute(of: store.now, calendar: store.calendar)
        func stepped(_ date: Date) -> Date {
            SessionTrackDrag.onTheGrid(date.addingTimeInterval(step), from: span.day, step: 60)
        }
        switch grip {
        case .start:
            return (SessionTrackDrag.limitedStart(stepped(draft.start), day: span.day, lastStart: span.lastStart(latest: latest),
                                                  end: draft.end, least: 60), draft.end)
        case .end:
            guard let end = draft.end else { return (draft.start, nil) }
            return (draft.start, SessionTrackDrag.limitedEnd(stepped(end), start: draft.start, least: 60, ceiling: latest))
        case .whole, .sweep:
            return (draft.start, draft.end)
        }
    }
}

/// A local monitor of scroll events, removed when it goes: `handle` returns `true` to take
/// an event.
final class ScrollMonitor {
    private var token: Any?

    @MainActor
    init(handle: @escaping @MainActor (NSEvent) -> Bool) {
        token = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated { handle(event) } ? nil : event
        }
    }

    deinit {
        if let token { NSEvent.removeMonitor(token) }
    }
}
