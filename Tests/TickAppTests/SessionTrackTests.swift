import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The session editor's track: a window of six hours onto the day around the session, the
/// session's block whose ends and middle drag, a sweep giving new times, the snapping, the
/// limits, now and the day, and the window moving with a drag, a scroll and the fields.
///
/// "Now" is Thursday 24 September 2026, 9:40 PM, with History running since 9 PM; that day
/// also has Spanish 10:00 to 10:45 AM and History 2:20 to 3:25 PM (``StudyFixtures``).
@MainActor
final class SessionTrackTests: XCTestCase {
    private var undo: UndoManager?
    private var calendar: Calendar { AppFixtures.calendar }
    private let width: CGFloat = 360

    private func fixture() -> TaskStore {
        let (store, undo) = StudyFixtures.store(running: true)
        self.undo = undo
        return store
    }

    private func controller(_ store: TaskStore) -> AppController {
        let controller = AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: TickScheduler(), activity: RecordingActivity(), notifications: NotificationCenter()))
        controller.perform(.show(.study))
        return controller
    }

    private func afternoon(_ store: TaskStore) throws -> StudySession {
        try XCTUnwrap(store.sessions.values.first { $0.startedAt == AppFixtures.date(2026, 9, 24, 14, 20) })
    }

    private func at(_ hour: Int, _ minute: Int, day: Int = 24) -> Date {
        AppFixtures.date(2026, 9, day, hour, minute)
    }

    private func span(_ draft: SessionDraft, _ store: TaskStore) -> SessionTrackSpan {
        .around(draft, now: store.now, calendar: calendar)
    }

    private func drag(_ draft: SessionDraft, in store: TaskStore, from: Date) throws -> SessionTrackDrag {
        let span = span(draft, store)
        let press = span.x(of: from, width: width)
        let grip = try XCTUnwrap(SessionTrackDrag.grip(atX: press, draft: draft, span: span, width: width))
        return SessionTrackDrag(grip: grip, span: span, width: width, start: draft.start, end: draft.end,
                                anchor: span.date(atX: press, width: width))
    }

    /// The times a drag on `draft`'s track sets, pressing at `from` and let go at `to`.
    private func dragged(_ draft: SessionDraft, in store: TaskStore, from: Date, to: Date,
                         precise: Bool = false) throws -> (start: Date, end: Date?) {
        let drag = try drag(draft, in: store, from: from)
        return drag.times(atX: drag.span.x(of: to, width: width), precise: precise,
                          edges: SessionTrack.edges(of: SessionTrack.others(of: draft, in: store), now: store.now),
                          latest: SessionDraft.minute(of: store.now, calendar: calendar))
    }

    // MARK: - The window

    /// The window is six hours of the day centred on the session, its start on the quarter
    /// hour; wider for a long session, so it fits with half an hour either side; and kept
    /// between the day's midnight and 6 AM the next day.
    func testTheWindowIsSixHoursAroundTheSession() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let window = span(draft, store)
        XCTAssertEqual([window.start, window.end], [at(12, 0), at(18, 0)], "2:20 to 3:25, in the middle")
        XCTAssertEqual(window.ticks(width: 460, calendar: calendar).map(\.hour), Array(12...18), "every hour, where an hour has room")
        XCTAssertEqual(window.ticks(width: 160, calendar: calendar).map(\.hour), [12, 14, 16, 18])
        XCTAssertEqual(SessionTrack.others(of: draft, in: store).map(\.startedAt).sorted(), [at(10, 0), at(21, 0)],
                       "Spanish and the running session, not the session itself")

        // Tuesday's History, 11:30 PM to 12:40 AM, sits across midnight.
        let late = try XCTUnwrap(store.sessions.values.first { $0.startedAt == at(23, 30, day: 22) })
        XCTAssertEqual([span(.editing(late, in: store), store).start, span(.editing(late, in: store), store).end],
                       [at(21, 0, day: 22), at(3, 0, day: 23)])

        var long = draft
        long.setTimes(start: at(8, 0), end: at(15, 0))
        XCTAssertEqual([span(long, store).start, span(long, store).end], [at(7, 30), at(15, 30)], "eight hours for seven")
        var early = draft
        early.setTimes(start: at(1, 0), end: at(1, 30))
        XCTAssertEqual([span(early, store).start, span(early, store).end], [at(0, 0), at(6, 0)], "never before midnight")
        XCTAssertFalse(span(early, store).reachesEarlier)
        XCTAssertTrue(span(early, store).reachesLater)
        XCTAssertEqual(window.shifted(by: 86_400).end, at(6, 0, day: 25), "never past 6 AM the next day")
    }

    /// The window keeps where it was put while the session's times stay; when they change,
    /// as a field moves them, it moves as little as it must to show them, with half an hour
    /// to spare; on another day it starts again around the session.
    func testTheWindowStaysPutUntilTheSessionMovesOutOfIt() throws {
        let store = fixture()
        var draft = SessionDraft.editing(try afternoon(store), in: store)
        let panned = span(draft, store).shifted(by: -3 * 3_600)
        let placed = SessionTrack.Placed(span: panned, start: draft.start, end: draft.end)
        XCTAssertEqual(SessionTrack.window(for: draft, placed: placed, now: store.now, calendar: calendar), panned,
                       "scrolled away from the session, it stays")
        draft.setTimes(start: at(14, 20), end: at(16, 0))
        let shown = SessionTrack.window(for: draft, placed: placed, now: store.now, calendar: calendar)
        XCTAssertEqual([shown.start, shown.end], [at(10, 30), at(16, 30)], "moved to show the new end")
        draft.setDay(at(12, 0, day: 23), calendar: calendar)
        let wednesday = SessionTrack.window(for: draft, placed: placed, now: store.now, calendar: calendar)
        XCTAssertEqual(wednesday.day, at(0, 0, day: 23))
    }

    /// A running session's window stays put as now moves on, with nothing for it to follow.
    func testARunningSessionsWindowStaysPutAsNowMovesOn() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try XCTUnwrap(store.runningSession), in: store)
        let first = span(draft, store)
        let placed = SessionTrack.Placed(span: first, start: draft.start, end: draft.end)
        let later = store.now.addingTimeInterval(45 * 60)
        XCTAssertEqual(SessionTrack.window(for: draft, placed: placed, now: later, calendar: calendar), first)
    }

    /// On the night the clocks go forward, 8 March 2026 in Los Angeles, the hour they skip has
    /// no label or line, rather than sharing the next hour's instant.
    func testAnHourTheClocksSkipHasNoTick() {
        let draft = SessionDraft(target: .newTime, pageTag: nil, start: AppFixtures.date(2026, 3, 8, 1, 0),
                                 end: AppFixtures.date(2026, 3, 8, 1, 30), running: nil)
        let store = fixture()
        let ticks = span(draft, store).ticks(width: 460, calendar: calendar)
        XCTAssertEqual(ticks.map(\.hour), [0, 1, 3, 4, 5, 6, 7])
        XCTAssertEqual(Set(ticks.map(\.at)).count, ticks.count, "no two at one instant")
        XCTAssertEqual(span(draft, store).ticks(width: 160, calendar: calendar).map(\.hour), [0, 4, 6])
    }

    /// The other sessions are every one the track can reach, the next morning's too, though
    /// not past 6 AM, not this one, and not one whose times conflict; a time lands on their
    /// edges there as on the day's.
    func testTheOthersAreEverySessionTheTrackCanReach() throws {
        let store = fixture()
        for (start, end) in [(at(0, 47, day: 24), at(1, 15, day: 24)), (at(6, 30, day: 24), at(7, 0, day: 24)), (at(2, 0, day: 24), at(1, 0, day: 24))] {
            store.upsertSession(StudySession(pageTag: "calc", startedAt: start, endedAt: end, createdAt: start, updatedAt: start, timedHere: false))
        }
        let session = StudySession(pageTag: "calc", startedAt: at(23, 0, day: 23), endedAt: at(23, 30, day: 23),
                                   createdAt: at(23, 0, day: 23), updatedAt: at(23, 30, day: 23), timedHere: false)
        store.upsertSession(session)
        let draft = SessionDraft.editing(session, in: store)
        let others = SessionTrack.others(of: draft, in: store)
        XCTAssertTrue(others.contains { $0.startedAt == at(0, 47, day: 24) }, "the next morning")
        XCTAssertFalse(others.contains { $0.startedAt == at(6, 30, day: 24) }, "past where the track reaches")
        XCTAssertFalse(others.contains { $0.hasConflictingTimes })
        XCTAssertFalse(others.contains { $0.id == session.id })
        XCTAssertEqual(try dragged(draft, in: store, from: at(23, 30, day: 23), to: at(0, 48, day: 24)).end, at(0, 47, day: 24),
                       "the next morning's edge, a minute off")
    }

    /// A press near an end takes that end, in the block takes the whole block, and outside
    /// it sweeps; a running session's start alone moves, and a session whose times conflict
    /// is swept.
    func testAPressTakesHoldOfAnEndTheBlockOrTheStrip() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let window = span(draft, store)
        func grip(_ date: Date, _ draft: SessionDraft, in window: SessionTrackSpan) -> SessionTrackGrip? {
            SessionTrackDrag.grip(atX: window.x(of: date, width: width), draft: draft, span: window, width: width)
        }
        XCTAssertEqual(grip(at(14, 20), draft, in: window), .start)
        XCTAssertEqual(grip(at(15, 25), draft, in: window), .end)
        XCTAssertEqual(grip(at(14, 52), draft, in: window), .whole)
        XCTAssertEqual(grip(at(17, 0), draft, in: window), .sweep)

        let running = SessionDraft.editing(try XCTUnwrap(store.runningSession), in: store)
        let runningWindow = span(running, store)
        XCTAssertEqual(grip(at(21, 0), running, in: runningWindow), .start)
        XCTAssertNil(grip(at(21, 25), running, in: runningWindow), "only the timer ends it")
        XCTAssertNil(grip(at(19, 0), running, in: runningWindow))

        var conflict = draft
        conflict.setTimes(start: at(15, 0), end: at(14, 0))
        XCTAssertEqual(grip(at(14, 30), conflict, in: window), .sweep, "no block to hold, so a sweep gives it times")
    }

    // MARK: - Dragging

    /// An end lands on five minutes, or on the minute with Option, never past the other
    /// end less five minutes, never past now, and never off the day.
    func testDraggingAnEndSnapsToFiveMinutesAndKeepsItsLimits() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        XCTAssertEqual(try dragged(draft, in: store, from: at(15, 25), to: at(15, 58)).end, at(16, 0))
        XCTAssertEqual(try dragged(draft, in: store, from: at(15, 25), to: at(15, 58), precise: true).end, at(15, 58))
        XCTAssertEqual(try dragged(draft, in: store, from: at(15, 25), to: at(13, 0)).end, at(14, 25), "five minutes at the least")
        XCTAssertEqual(try dragged(draft, in: store, from: at(15, 25), to: at(23, 30)).end, at(21, 40), "never past now")
        XCTAssertEqual(try dragged(draft, in: store, from: at(14, 20), to: at(13, 3)).start, at(13, 5))
        XCTAssertEqual(try dragged(draft, in: store, from: at(14, 20), to: at(17, 0)).start, at(15, 20), "never past the end")
        XCTAssertEqual(try dragged(draft, in: store, from: at(14, 20), to: at(8, 0)).start, at(8, 0), "past the window's edge")
        XCTAssertEqual(try dragged(draft, in: store, from: at(14, 20), to: at(22, 0, day: 23)).start, at(0, 0), "never off the day")
    }

    /// Where five minutes and now cannot both hold, now wins, whatever moves the time: the
    /// end stops at now's minute, and the store's rules judge the shorter session.
    func testNowWinsOverTheLeastLength() throws {
        let store = fixture()
        var draft = SessionDraft.editing(try afternoon(store), in: store)
        draft.setTimes(start: at(21, 38), end: at(21, 39))
        let window = span(draft, store)
        let latest = SessionDraft.minute(of: store.now, calendar: calendar)
        func drag(_ grip: SessionTrackGrip, _ draft: SessionDraft, from: Date) -> SessionTrackDrag {
            SessionTrackDrag(grip: grip, span: window, width: width, start: draft.start, end: draft.end, anchor: from)
        }
        func x(_ date: Date) -> CGFloat { window.x(of: date, width: width) }

        let end = drag(.end, draft, from: at(21, 39)).times(atX: x(at(23, 0)), precise: false, edges: [], latest: latest)
        XCTAssertEqual([end.start, end.end], [at(21, 38), at(21, 40)], "two minutes, not five past now")

        var long = draft
        long.setTimes(start: at(1, 0), end: at(23, 40))
        let whole = drag(.whole, long, from: at(12, 0)).times(atX: x(at(12, 30)), precise: false, edges: [], latest: latest)
        XCTAssertEqual([whole.start, whole.end], [at(0, 0), at(21, 40)], "a block too long to fit before now gives way")

        var close = draft
        close.setTimes(start: at(21, 39).addingTimeInterval(45), end: at(21, 40))
        let stepped = SessionTrack.nudged(close, .end, by: 300, in: store)
        XCTAssertEqual(stepped.end, at(21, 40), "a step stops at now")
        XCTAssertEqual(close.proposal(in: store).flatMap { store.refusal(forEditing: $0) }, .tooShort, "and the store says why")
    }

    /// A sweep up against now, either way, ends at now and moves its start earlier to keep
    /// the least length, even pressed past now; only where the day's midnight stops the start
    /// too does now win, leaving the session shorter.
    func testASweepAgainstNowMovesItsStartBack() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let window = span(draft, store)
        let latest = SessionDraft.minute(of: store.now, calendar: calendar)
        func swept(from: Date, to: Date, precise: Bool = false, latest: Date) -> [Date?] {
            let drag = SessionTrackDrag(grip: .sweep, span: window, width: width, start: draft.start, end: draft.end, anchor: from)
            let times = drag.times(atX: window.x(of: to, width: width), precise: precise, edges: [], latest: latest)
            return [times.start, times.end]
        }
        XCTAssertEqual(swept(from: at(21, 38), to: at(23, 0), latest: latest), [at(21, 35), at(21, 40)], "swept on")
        XCTAssertEqual(swept(from: at(22, 30), to: at(23, 0), latest: latest), [at(21, 35), at(21, 40)], "pressed past now")
        XCTAssertEqual(swept(from: at(23, 0), to: at(22, 30), latest: latest), [at(21, 35), at(21, 40)], "swept back")
        XCTAssertEqual(swept(from: at(21, 38), to: at(23, 0), precise: true, latest: latest), [at(21, 38), at(21, 40)],
                       "two minutes is enough with Option")
        XCTAssertEqual(swept(from: at(22, 30), to: at(23, 0), precise: true, latest: latest), [at(21, 39), at(21, 40)])
        XCTAssertEqual(swept(from: at(0, 0), to: at(1, 0), latest: at(0, 2)), [at(0, 0), at(0, 2)], "no earlier to go, so now wins")
    }

    /// A sweep back keeps the start on its day, even meeting an edge just past midnight.
    func testASweepBackNeverLeavesTheDay() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let window = span(draft, store)
        let drag = SessionTrackDrag(grip: .sweep, span: window, width: width, start: draft.start, end: draft.end, anchor: at(0, 2))
        let swept = drag.times(atX: window.x(of: at(0, 0), width: width), precise: false, edges: [at(0, 2)],
                               latest: SessionDraft.minute(of: store.now, calendar: calendar))
        XCTAssertEqual([swept.start, swept.end], [at(0, 0), at(0, 5)])
    }

    /// Past the window's edge a drag takes the window along, as far as the time it moves,
    /// and brings it back as the pointer comes back; the times are read against the window
    /// as the drag began, so they never jump.
    func testADragPastTheEdgeTakesTheWindowAlong() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let drag = try drag(draft, in: store, from: at(15, 25))
        func window(at date: Date) -> SessionTrackSpan {
            let x = drag.span.x(of: date, width: width)
            let times = drag.times(atX: x, precise: false, edges: [], latest: SessionDraft.minute(of: store.now, calendar: calendar))
            return drag.window(atX: x, times: times)
        }
        XCTAssertEqual(window(at: at(17, 0)), drag.span, "inside the window, it stays")
        XCTAssertEqual([window(at: at(19, 30)).start, window(at: at(19, 30)).end], [at(13, 30), at(19, 30)])
        XCTAssertEqual(window(at: at(16, 0)), drag.span, "back inside, back where it was")

        let start = try self.drag(draft, in: store, from: at(14, 20))
        let x = start.span.x(of: at(9, 0), width: width)
        let times = start.times(atX: x, precise: false, edges: [], latest: store.now)
        XCTAssertEqual(start.window(atX: x, times: times).start, at(9, 0))
    }

    /// A time lands on the edge of another of the day's sessions when that is nearer than
    /// five minutes, so time added can meet the session beside it.
    func testATimeLandsOnTheEdgeOfAnotherSession() throws {
        let store = fixture()
        store.upsertSession(StudySession(pageTag: "calc", startedAt: at(12, 0), endedAt: at(12, 47),
                                         createdAt: at(12, 0), updatedAt: at(12, 47), timedHere: false))
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        XCTAssertEqual(try dragged(draft, in: store, from: at(14, 20), to: at(12, 48)).start, at(12, 47), "the edge, a minute off")
        XCTAssertEqual(try dragged(draft, in: store, from: at(14, 20), to: at(12, 52)).start, at(12, 50), "five minutes, nearer")
        XCTAssertEqual(try dragged(draft, in: store, from: at(15, 25), to: at(21, 2)).end, at(21, 0),
                       "meets the running session's start")
    }

    /// The whole block moves in steps of five minutes, keeping its length and its minute,
    /// and stops at now and at the day's midnight.
    func testMovingTheBlockKeepsItsLengthAndStopsAtNow() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let moved = try dragged(draft, in: store, from: at(14, 50), to: at(15, 52))
        XCTAssertEqual(moved.start, at(15, 20))
        XCTAssertEqual(moved.end, at(16, 25))
        let late = try dragged(draft, in: store, from: at(14, 50), to: at(23, 50))
        XCTAssertEqual(late.end, at(21, 40), "stops at now")
        XCTAssertEqual(late.start, at(20, 35))
        let early = try dragged(draft, in: store, from: at(14, 50), to: at(1, 0))
        XCTAssertEqual(early.start, at(0, 30))
        XCTAssertEqual(early.end, at(1, 35))
        let earliest = try dragged(draft, in: store, from: at(14, 50), to: at(20, 0, day: 23))
        XCTAssertEqual(earliest.start, at(0, 0), "stops at midnight")
    }

    /// A sweep across the strip gives the session the times swept, either way, at least five
    /// minutes long, and gives a session whose times conflict times that fit.
    func testASweepGivesTheSessionTheTimesSwept() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let forward = try dragged(draft, in: store, from: at(16, 2), to: at(17, 28))
        XCTAssertEqual([forward.start, forward.end], [at(16, 0), at(17, 30)])
        let backward = try dragged(draft, in: store, from: at(17, 28), to: at(16, 2))
        XCTAssertEqual([backward.start, backward.end], [at(16, 0), at(17, 30)])
        let tiny = try dragged(draft, in: store, from: at(16, 0), to: at(16, 1))
        XCTAssertEqual([tiny.start, tiny.end], [at(16, 0), at(16, 5)])

        var conflict = draft
        conflict.setTimes(start: at(15, 0), end: at(14, 0))
        let fixed = try dragged(conflict, in: store, from: at(13, 0), to: at(14, 0))
        XCTAssertEqual([fixed.start, fixed.end], [at(13, 0), at(14, 0)])
    }

    /// The running session's start moves, never past now, and it keeps no end.
    func testTheRunningSessionsStartAloneMoves() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try XCTUnwrap(store.runningSession), in: store)
        let earlier = try dragged(draft, in: store, from: at(21, 0), to: at(20, 44))
        XCTAssertEqual(earlier.start, at(20, 45))
        XCTAssertNil(earlier.end)
        XCTAssertEqual(try dragged(draft, in: store, from: at(21, 0), to: at(23, 0)).start, at(21, 40), "never past now")
    }

    /// A step is not held to where the track reaches: an end past 6 AM the next day moves
    /// five minutes from where it is, either way, while a start still stays on its day.
    func testAStepIsNotHeldToWhereTheTrackReaches() throws {
        let store = fixture()
        let session = StudySession(pageTag: "calc", startedAt: at(22, 0, day: 22), endedAt: at(8, 30, day: 23),
                                   createdAt: at(22, 0, day: 22), updatedAt: at(8, 30, day: 23), timedHere: false)
        store.upsertSession(session)
        let draft = SessionDraft.editing(session, in: store)
        XCTAssertEqual(SessionTrack.nudged(draft, .end, by: 300, in: store).end, at(8, 35, day: 23))
        XCTAssertEqual(SessionTrack.nudged(draft, .end, by: -300, in: store).end, at(8, 25, day: 23))
        var late = draft
        late.setTimes(start: at(23, 58, day: 22), end: at(8, 30, day: 23))
        XCTAssertEqual(SessionTrack.nudged(late, .start, by: 300, in: store).start, at(23, 59, day: 22), "the start stays on its day")
        var early = draft
        early.setTimes(start: at(0, 2, day: 22), end: at(8, 30, day: 23))
        XCTAssertEqual(SessionTrack.nudged(early, .start, by: -300, in: store).start, at(0, 0, day: 22))
    }

    /// VoiceOver, and the time fields' steps, move the start or the end to the minute, within
    /// the same limits.
    func testASteppedTimeKeepsTheTracksLimits() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        XCTAssertEqual(SessionTrack.nudged(draft, .start, by: -300, in: store).start, at(14, 15))
        XCTAssertEqual(SessionTrack.nudged(draft, .end, by: 300, in: store).end, at(15, 30))
        var short = draft
        short.setTimes(start: at(14, 20), end: at(14, 25))
        XCTAssertEqual(SessionTrack.nudged(short, .end, by: -300, in: store).end, at(14, 21), "a minute at the least")
        var recent = draft
        recent.setTimes(start: at(21, 20), end: at(21, 38))
        XCTAssertEqual(SessionTrack.nudged(recent, .end, by: 300, in: store).end, at(21, 40), "never past now")
    }

    // MARK: - In the window

    private func mountTrack(_ controller: AppController) async -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let height = Theme.sessionTrackAxisHeight + Theme.sessionTrackHeight
        let host = NSHostingView(rootView: SessionTrack(controller: controller).frame(width: width, height: height))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        await settle(host)
        return (window, host)
    }

    /// A pointer event on the strip, at `date` on `shown`: its middle, from the window's
    /// bottom, as the strip sits under the axis.
    private func event(_ type: NSEvent.EventType, at date: Date, on shown: SessionTrackSpan, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: shown.x(of: date, width: width), y: Theme.sessionTrackHeight / 2),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }

    /// The window opens around the session and is placed once: times moved inside it leave
    /// it where it is, before any drag or scroll has placed it, so a press lands where it
    /// looks; moved out of it, it moves only as far as it must; on a new day it centres once
    /// on that day, and is placed there in turn.
    func testTheWindowIsPlacedAsItOpensAndMovesOnlyAsItMust() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let opened = span(try XCTUnwrap(controller.sessionDraft), store)
        XCTAssertEqual([opened.start, opened.end], [at(12, 0), at(18, 0)])

        /// Drags the start from `date` to `to` on `shown`, as the window is believed to show it.
        func dragStart(from date: Date, to: Date, on shown: SessionTrackSpan) async throws {
            window.sendEvent(try event(.leftMouseDown, at: date, on: shown, in: window))
            window.sendEvent(try event(.leftMouseDragged, at: to, on: shown, in: window))
            await settle(host)
            window.sendEvent(try event(.leftMouseUp, at: to, on: shown, in: window))
            await settle(host)
        }

        // Centred anew on 2:20 to 3:55, the window would start a quarter of an hour later,
        // and the press would land inside the block.
        controller.sessionDraft?.setTimes(start: at(14, 20), end: at(15, 55))
        await settle(host)
        XCTAssertEqual(span(try XCTUnwrap(controller.sessionDraft), store).start, at(12, 15))
        try await dragStart(from: at(14, 20), to: at(13, 0), on: opened)
        XCTAssertEqual(controller.sessionDraft?.start, at(13, 0), "the press took the start, where it still shows")

        controller.sessionDraft?.setTimes(start: at(14, 0), end: at(18, 30))
        await settle(host)
        let moved = opened.showing(at(14, 0), at(18, 30))
        XCTAssertEqual([moved.start, moved.end], [at(13, 0), at(19, 0)], "half an hour to spare, and no further")
        try await dragStart(from: at(14, 0), to: at(13, 30), on: moved)
        XCTAssertEqual(controller.sessionDraft?.start, at(13, 30), "the start, on the window as it moved")

        controller.sessionDraft?.setDay(at(12, 0, day: 23), calendar: calendar)
        await settle(host)
        let wednesday = span(try XCTUnwrap(controller.sessionDraft), store)
        XCTAssertEqual(wednesday.day, at(0, 0, day: 23))
        controller.sessionDraft?.setTimes(start: at(14, 0, day: 23), end: at(16, 0, day: 23))
        await settle(host)
        try await dragStart(from: at(14, 0, day: 23), to: at(13, 30, day: 23), on: wednesday)
        XCTAssertEqual(controller.sessionDraft?.start, at(13, 30, day: 23), "placed on the new day, not centred again")
    }

    /// A real drag on the track, in a window, moves the session's end in the editor, and
    /// Save keeps it, as one undo step.
    func testDraggingTheBlocksEndInTheWindowMovesItAndSaveKeepsIt() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountTrack(controller)
        defer { window.close() }

        let shown = span(try XCTUnwrap(controller.sessionDraft), store)
        func event(_ type: NSEvent.EventType, at date: Date) throws -> NSEvent {
            try self.event(type, at: date, on: shown, in: window)
        }
        window.sendEvent(try event(.leftMouseDown, at: at(15, 25)))
        for minute in stride(from: 30, through: 58, by: 7) {
            window.sendEvent(try event(.leftMouseDragged, at: at(15, minute)))
            await settle(host)
        }
        window.sendEvent(try event(.leftMouseDragged, at: at(16, 4)))
        window.sendEvent(try event(.leftMouseUp, at: at(16, 4)))
        await settle(host)

        XCTAssertEqual(controller.sessionDraft?.start, session.startedAt, "the start stays")
        XCTAssertEqual(controller.sessionDraft?.end, at(16, 5), "the end, dragged to the nearest five minutes")
        controller.saveSessionDraft()
        XCTAssertEqual(store.sessions[session.id]?.endedAt, at(16, 5))
        XCTAssertEqual(undo?.undoActionName, "Edit Session")
        undo?.undo()
        XCTAssertEqual(store.sessions[session.id]?.endedAt, session.endedAt)
    }

    private func settle(_ view: NSView) async {
        for _ in 0..<6 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
        }
    }
}
