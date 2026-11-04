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

    /// A window a long or mistyped session widened closes in again as soon as the times no
    /// longer need the width, on six hours or the session with its margins to the next hour;
    /// while they still need all of it, it moves only as it must.
    func testTheWindowZoomsBackInWhenTheSessionNoLongerNeedsItsWidth() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let opened = span(draft, store)

        // `9` over 2:20 PM reads as 9 AM, then is put right.
        var typed = draft
        typed.setTimes(start: at(9, 0), end: at(15, 25))
        let typo = SessionTrack.window(for: typed, placed: .init(span: opened, start: draft.start, end: draft.end),
                                       now: store.now, calendar: calendar)
        XCTAssertEqual(typo.duration, 8 * 3_600, "wide enough for the mistake")
        let refit = SessionTrack.window(for: draft, placed: .init(span: typo, start: typed.start, end: typed.end),
                                        now: store.now, calendar: calendar)
        XCTAssertEqual([refit.start, refit.end], [opened.start, opened.end], "six hours around the session again")

        // `midnight` leaves it wider still, and a session still long needs some of the width.
        let midnight = opened.showing(at(0, 0), at(15, 25))
        XCTAssertEqual(midnight.duration, 17 * 3_600)
        let long = midnight.showing(at(8, 0), at(15, 0))
        XCTAssertEqual([long.start, long.end], [at(7, 30), at(15, 30)], "eight hours for seven")

        // Needing all of its width, it stays where it was put, even scrolled off centre.
        let panned = long.shifted(by: -30 * 60)
        XCTAssertEqual(panned.showing(at(8, 5), at(15, 0)), panned, "seven hours less five minutes still wants eight")
        XCTAssertEqual(panned.showing(at(8, 0), at(14, 0)).duration, 7 * 3_600, "six hours wants seven")

        // A window at the width it needs is never refitted, wherever a scroll left it, though
        // a scroll's fraction of a second can leave its length a hair over six hours.
        for step in 1...200 {
            let scrolled = opened.shifted(by: Double(step) * 37.31)
            XCTAssertEqual(scrolled.showing(scrolled.start.addingTimeInterval(600), scrolled.start.addingTimeInterval(1_200)), scrolled)
        }
    }

    /// An arrow moves the window half its width, whatever its width, and stops at the bounds.
    func testAnArrowMovesTheWindowHalfItsWidth() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let window = span(draft, store)
        XCTAssertEqual(window.arrowStep, 3 * 3_600)
        let later = window.shifted(by: window.arrowStep)
        XCTAssertEqual([later.start, later.end], [at(15, 0), at(21, 0)])
        XCTAssertEqual(later.shifted(by: -later.arrowStep), window, "and back")

        var long = draft
        long.setTimes(start: at(8, 0), end: at(15, 0))
        XCTAssertEqual(span(long, store).arrowStep, 4 * 3_600, "half of eight hours")

        let first = window.shifted(by: -86_400)
        XCTAssertEqual([first.start, first.end], [at(0, 0), at(6, 0)])
        XCTAssertFalse(first.reachesEarlier, "the earlier arrow is off at the day's midnight")
        XCTAssertTrue(first.reachesLater)
        let last = window.shifted(by: 86_400)
        XCTAssertEqual([last.start, last.end], [at(0, 0, day: 25), at(6, 0, day: 25)])
        XCTAssertTrue(last.reachesEarlier)
        XCTAssertFalse(last.reachesLater, "the later arrow is off at 6 AM the next day")
    }

    /// A scroll moves the window by as much of its width as the scroll is of the strip's,
    /// along whichever way it goes further; a wheel's lines count as a few points each.
    func testAScrollMovesTheWindowInProportion() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let window = span(draft, store)
        func step(_ x: CGFloat, _ y: CGFloat, precise: Bool = true, on window: SessionTrackSpan) -> TimeInterval {
            window.scrollStep(deltaX: x, deltaY: y, isPrecise: precise, width: width)
        }
        XCTAssertEqual(step(-60, 0, on: window), 3_600, accuracy: 0.001, "a sixth of the strip is a sixth of six hours, later")
        XCTAssertEqual(step(60, 0, on: window), -3_600, accuracy: 0.001, "and the other way, earlier")
        XCTAssertEqual(step(0, -30, on: window), 1_800, accuracy: 0.001, "up and down moves it too")
        XCTAssertEqual(step(-60, 20, on: window), 3_600, accuracy: 0.001, "the way it goes further")
        XCTAssertEqual(step(10, -60, on: window), 3_600, accuracy: 0.001)
        XCTAssertEqual(step(0, 0, on: window), 0, "no scroll, no move")
        XCTAssertEqual(step(-1, 0, precise: false, on: window), Double(Theme.sessionTrackWheelStep) * 60, accuracy: 0.001,
                       "a wheel's line counts as points, a point being a minute here")

        var long = draft
        long.setTimes(start: at(8, 0), end: at(15, 0))
        XCTAssertEqual(step(-60, 0, on: span(long, store)), 80 * 60, accuracy: 0.001, "a sixth of eight hours")

        let moved = window.shifted(by: step(-60, 0, on: window))
        XCTAssertEqual([moved.start, moved.end], [at(13, 0), at(19, 0)])
        XCTAssertEqual(window.shifted(by: step(-3_600 * 10, 0, on: window)).end, at(6, 0, day: 25), "kept inside the bounds")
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

    /// A sweep from `from` to `to` on `shown`, which sets those times only if the track does
    /// show `shown`.
    private func sweep(from: Date, to: Date, on shown: SessionTrackSpan, in window: NSWindow, _ host: NSView) async throws {
        window.sendEvent(try event(.leftMouseDown, at: from, on: shown, in: window))
        window.sendEvent(try event(.leftMouseDragged, at: to, on: shown, in: window))
        await settle(host)
        window.sendEvent(try event(.leftMouseUp, at: to, on: shown, in: window))
        await settle(host)
    }

    /// A click on the arrow at the end of the axis, as a person makes it.
    private func clickArrow(later: Bool, in window: NSWindow, _ host: NSView) async throws {
        let inset = Theme.studyStepperSize / 2
        let point = NSPoint(x: later ? width - inset : inset, y: Theme.sessionTrackHeight + Theme.sessionTrackAxisHeight / 2)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
            await settle(host)
        }
    }

    /// The real arrows, clicked: each moves the window half its width, and the one that has
    /// nowhere to go does nothing. A sweep tells where the window is, setting the times it
    /// is pressed at only on the window the test believes is shown.
    func testTheArrowsInTheWindowMoveItAndStopAtTheBounds() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        controller.sessionDraft?.setTimes(start: at(1, 0), end: at(1, 30))
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let opened = span(try XCTUnwrap(controller.sessionDraft), store)
        XCTAssertEqual([opened.start, opened.end], [at(0, 0), at(6, 0)])

        try await clickArrow(later: false, in: window, host)
        try await sweep(from: at(4, 0), to: at(5, 0), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(4, 0), "the earlier arrow is off at the day's midnight")
        XCTAssertEqual(controller.sessionDraft?.end, at(5, 0))

        try await clickArrow(later: true, in: window, host)
        let later = opened.shifted(by: opened.arrowStep)
        try await sweep(from: at(7, 0), to: at(8, 0), on: later, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(7, 0), "the later arrow moved it three hours")
        XCTAssertEqual(controller.sessionDraft?.end, at(8, 0))

        try await clickArrow(later: false, in: window, host)
        try await sweep(from: at(2, 0), to: at(3, 0), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(2, 0), "and the earlier one brought it back")
        XCTAssertEqual(controller.sessionDraft?.end, at(3, 0))

        // At the far end, six hours into the next day, the later arrow is off.
        controller.sessionDraft?.setDay(at(12, 0, day: 23), calendar: calendar)
        controller.sessionDraft?.setTimes(start: at(23, 0, day: 23), end: at(1, 0, day: 24))
        await settle(host)
        try await clickArrow(later: true, in: window, host)
        let last = span(try XCTUnwrap(controller.sessionDraft), store).shifted(by: 3 * 3_600)
        XCTAssertEqual([last.start, last.end], [at(0, 0, day: 24), at(6, 0, day: 24)])
        XCTAssertFalse(last.reachesLater)
        try await clickArrow(later: true, in: window, host)
        window.sendEvent(try event(.leftMouseDown, at: at(1, 0, day: 24), on: last, in: window))
        window.sendEvent(try event(.leftMouseDragged, at: at(2, 0, day: 24), on: last, in: window))
        await settle(host)
        window.sendEvent(try event(.leftMouseUp, at: at(2, 0, day: 24), on: last, in: window))
        await settle(host)
        XCTAssertEqual(controller.sessionDraft?.end, at(2, 0, day: 24), "where the first click left it")
    }

    /// A typo that widens the window, once put right, leaves it six hours wide again, so a
    /// sweep across a sixth of the strip is an hour.
    func testAWindowATypoWidenedComesBackAsTheTimeIsPutRight() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let opened = span(try XCTUnwrap(controller.sessionDraft), store)

        controller.sessionDraft?.setTimes(start: at(9, 0), end: at(15, 25))
        await settle(host)
        controller.sessionDraft?.setTimes(start: at(14, 20), end: at(15, 25))
        await settle(host)
        try await sweep(from: at(16, 0), to: at(17, 0), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(16, 0))
        XCTAssertEqual(controller.sessionDraft?.end, at(17, 0), "an hour across a sixth of the strip")
    }

    /// A drag that shortens a long session keeps the window under the pointer as it runs, and
    /// closes it in as it ends.
    func testADragThatShortensALongSessionClosesTheWindowInAsItEnds() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        controller.sessionDraft?.setTimes(start: at(8, 0), end: at(15, 0))
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let wide = span(try XCTUnwrap(controller.sessionDraft), store)
        XCTAssertEqual(wide.duration, 8 * 3_600)

        window.sendEvent(try event(.leftMouseDown, at: at(15, 0), on: wide, in: window))
        window.sendEvent(try event(.leftMouseDragged, at: at(9, 0), on: wide, in: window))
        await settle(host)
        XCTAssertEqual(controller.sessionDraft?.end, at(9, 0), "read against the window as the drag began")
        window.sendEvent(try event(.leftMouseUp, at: at(9, 0), on: wide, in: window))
        await settle(host)

        let fitted = wide.fitted(at(8, 0), at(9, 0))
        XCTAssertEqual([fitted.start, fitted.end], [at(5, 30), at(11, 30)])
        try await sweep(from: at(6, 0), to: at(7, 0), on: fitted, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(6, 0), "six hours around the session")
        XCTAssertEqual(controller.sessionDraft?.end, at(7, 0))
    }

    /// A drag that leaves a session too long for the window, with its margins, widens the
    /// window as it ends, so the session fits whole; mid-drag the window only follows the
    /// pointer.
    func testADragThatLengthensASessionPastTheWindowWidensItAsItEnds() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let opened = span(try XCTUnwrap(controller.sessionDraft), store)
        XCTAssertEqual([opened.start, opened.end], [at(12, 0), at(18, 0)])

        // Past the strip's right edge, read against the window as the drag began.
        window.sendEvent(try event(.leftMouseDown, at: at(15, 25), on: opened, in: window))
        window.sendEvent(try event(.leftMouseDragged, at: at(21, 35), on: opened, in: window))
        await settle(host)
        XCTAssertEqual(controller.sessionDraft?.end, at(21, 35))
        window.sendEvent(try event(.leftMouseUp, at: at(21, 35), on: opened, in: window))
        await settle(host)

        // Seven hours and a quarter wants nine, around the session.
        let fitted = opened.fitted(at(14, 20), at(21, 35))
        XCTAssertEqual([fitted.start, fitted.end], [at(13, 30), at(22, 30)])
        try await sweep(from: at(13, 35), to: at(13, 55), on: fitted, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(13, 35), "the window fits the session whole")
        XCTAssertEqual(controller.sessionDraft?.end, at(13, 55))
    }

    /// A session five hours and a half long fits inside six, but not with its margins, so
    /// the window widens though the session is in view; shorter, it stays as it is.
    func testASessionThatFitsWithoutItsMarginsStillWidensTheWindow() throws {
        let store = fixture()
        let opened = span(.editing(try afternoon(store), in: store), store)
        let widened = opened.showing(at(12, 15), at(17, 45))
        XCTAssertEqual([widened.start, widened.end], [at(11, 30), at(18, 30)], "seven hours for five and a half")
        XCTAssertEqual(opened.showing(at(12, 30), at(17, 30)), opened, "five hours fits six with its margins")
    }

    /// A drag on an end that leaves the session partly out of view, the window having been
    /// moved off its start, brings it back as the drag ends.
    func testADragLeavingASessionPartlyOutOfViewShowsItWhole() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let opened = span(try XCTUnwrap(controller.sessionDraft), store)

        try await clickArrow(later: true, in: window, host)
        let later = opened.shifted(by: opened.arrowStep)
        XCTAssertEqual([later.start, later.end], [at(15, 0), at(21, 0)], "the session's start is off to the left")
        try await sweep(from: at(15, 25), to: at(16, 0), on: later, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(14, 20))
        XCTAssertEqual(controller.sessionDraft?.end, at(16, 0))

        let shown = later.showing(at(14, 20), at(16, 0))
        XCTAssertEqual([shown.start, shown.end], [at(13, 50), at(19, 50)], "half an hour before the start, and no further")
        try await sweep(from: at(18, 0), to: at(19, 0), on: shown, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(18, 0))
        XCTAssertEqual(controller.sessionDraft?.end, at(19, 0))
    }

    /// A press on the block that wobbles a little, setting no time, leaves a window moved off
    /// the session where it is, while it runs and as it ends.
    func testAWobbleOnTheBlockLeavesAPannedWindowWhereItIs() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let opened = span(try XCTUnwrap(controller.sessionDraft), store)

        try await clickArrow(later: true, in: window, host)
        let later = opened.shifted(by: opened.arrowStep)
        XCTAssertEqual([later.start, later.end], [at(15, 0), at(21, 0)], "the session's start is off to the left")
        let press = later.x(of: at(15, 10), width: width)
        let wobble = SessionTrackDrag(grip: .whole, span: later, width: width, start: at(14, 20), end: at(15, 25),
                                      anchor: at(15, 10))
        let unchanged = wobble.times(atX: press + 2, precise: false, edges: [], latest: store.now)
        XCTAssertEqual(unchanged.start, at(14, 20))
        XCTAssertEqual(wobble.window(atX: press + 2, times: unchanged), later, "while it runs")

        try await sweep(from: at(15, 10), to: at(15, 12), on: later, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(14, 20), "the block stays, less than a step from where it was")
        XCTAssertEqual(controller.sessionDraft?.end, at(15, 25))

        try await sweep(from: at(17, 0), to: at(18, 0), on: later, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(17, 0), "as it ends")
        XCTAssertEqual(controller.sessionDraft?.end, at(18, 0))
    }

    /// A drag on a running session's empty strip takes hold of nothing and leaves a window
    /// moved off the session where it is; a drag on its start that comes back to where it
    /// was does too.
    func testADragThatSetsNoTimeLeavesARunningSessionsPannedWindowWhereItIs() async throws {
        let store = fixture()
        let controller = controller(store)
        let running = try XCTUnwrap(store.sessions.values.first { $0.startedAt == at(21, 0) })
        controller.perform(.editStudySession, onSession: running.id, on: running.startedAt)
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let opened = span(try XCTUnwrap(controller.sessionDraft), store)
        XCTAssertNil(controller.sessionDraft?.end)

        try await clickArrow(later: false, in: window, host)
        let earlier = opened.shifted(by: -opened.arrowStep)
        XCTAssertLessThan(earlier.end, store.now, "now is off to the right")

        try await sweep(from: at(17, 0), to: at(18, 0), on: earlier, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(21, 0), "the strip takes hold of nothing")

        window.sendEvent(try event(.leftMouseDown, at: at(21, 0), on: earlier, in: window))
        window.sendEvent(try event(.leftMouseDragged, at: at(20, 0), on: earlier, in: window))
        await settle(host)
        XCTAssertEqual(controller.sessionDraft?.start, at(20, 0), "the window is where it was")
        window.sendEvent(try event(.leftMouseDragged, at: at(21, 0), on: earlier, in: window))
        await settle(host)
        window.sendEvent(try event(.leftMouseUp, at: at(21, 0), on: earlier, in: window))
        await settle(host)
        XCTAssertEqual(controller.sessionDraft?.start, at(21, 0))

        try await sweep(from: at(21, 0), to: at(20, 30), on: earlier, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(20, 30), "and still, the drag having set no time")
    }

    /// A sloppy click on a grip's bar, which is drawn inside the block's edge and a few minutes
    /// from the time it holds, leaves that time as it is, an exact one too, and a window moved
    /// off the session; so does one on the empty strip, which is no sweep.
    func testAWobbleOnAGripLeavesItsTimeAlone() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let opened = span(try XCTUnwrap(controller.sessionDraft), store)
        XCTAssertEqual(opened.x(of: at(15, 25), width: width) - opened.x(of: at(15, 24), width: width), 1, accuracy: 0.001,
                       "a point is a minute here")

        try await sweep(from: at(15, 20), to: at(15, 21), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.end, at(15, 25), "the end's bar")
        try await sweep(from: at(14, 25), to: at(14, 26), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(14, 20), "the start's bar")
        try await sweep(from: at(17, 0), to: at(17, 2), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(14, 20), "the empty strip")
        XCTAssertEqual(controller.sessionDraft?.end, at(15, 25))

        controller.sessionDraft?.setTimes(start: at(14, 20), end: at(15, 27))
        await settle(host)
        try await sweep(from: at(15, 27), to: at(15, 28), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.end, at(15, 27), "an exact time, a point off")
        try await sweep(from: at(15, 27), to: at(15, 29), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.end, at(15, 27), "two points off")

        try await clickArrow(later: false, in: window, host)
        let earlier = opened.shifted(by: -opened.arrowStep)
        XCTAssertEqual([earlier.start, earlier.end], [at(9, 0), at(15, 0)], "the session's end is off to the right")
        try await sweep(from: at(14, 25), to: at(14, 26), on: earlier, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(14, 20), "the start's bar, on a window moved off the session")
        try await sweep(from: at(10, 0), to: at(11, 0), on: earlier, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(10, 0), "and the window stayed")
        XCTAssertEqual(controller.sessionDraft?.end, at(11, 0))
    }

    /// A drag from a grip's bar moves the time as far as the pointer moves, not to the pointer.
    func testAGripKeepsItsDistanceFromThePointer() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountTrack(controller)
        defer { window.close() }
        let opened = span(try XCTUnwrap(controller.sessionDraft), store)

        try await sweep(from: at(15, 20), to: at(15, 50), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.end, at(15, 55), "the end, thirty minutes on from where it was")
        XCTAssertEqual(controller.sessionDraft?.start, at(14, 20))
        controller.sessionDraft?.setTimes(start: at(14, 20), end: at(15, 25))
        await settle(host)
        try await sweep(from: at(14, 25), to: at(13, 25), on: opened, in: window, host)
        XCTAssertEqual(controller.sessionDraft?.start, at(13, 20), "the start, an hour back from where it was")
        XCTAssertEqual(controller.sessionDraft?.end, at(15, 25))
    }

    /// Back at the press, a time is exactly what it was, though it is off the five minutes;
    /// with Option a grip's bar moves its time by the minute; and a press beside a time still
    /// reaches the day's limits.
    func testAGripComesBackToItsTimeAndReachesItsLimits() throws {
        let store = fixture()
        var draft = SessionDraft.editing(try afternoon(store), in: store)
        draft.setTimes(start: at(14, 20), end: at(15, 27))
        let window = span(draft, store)
        let latest = SessionDraft.minute(of: store.now, calendar: calendar)
        let bar = SessionTrackDrag(grip: .end, span: window, width: width, start: draft.start, end: draft.end, anchor: at(15, 22))
        func x(_ date: Date, on span: SessionTrackSpan) -> CGFloat { span.x(of: date, width: width) }

        XCTAssertEqual(bar.times(atX: x(at(16, 0), on: window), precise: false, edges: [], latest: latest).end, at(16, 5))
        let back = bar.times(atX: x(at(15, 22), on: window), precise: false, edges: [], latest: latest)
        XCTAssertEqual(back.end, at(15, 27))
        XCTAssertEqual(bar.window(atX: x(at(15, 22), on: window), times: back), window)
        XCTAssertEqual(bar.times(atX: x(at(15, 23), on: window), precise: true, edges: [], latest: latest).end, at(15, 28))
        XCTAssertEqual(bar.times(atX: x(at(23, 0), on: window), precise: false, edges: [], latest: latest).end, latest, "never past now")

        var early = draft
        early.setTimes(start: at(0, 5), end: at(1, 0))
        let morning = span(early, store)
        XCTAssertEqual(morning.start, at(0, 0))
        let beside = SessionTrackDrag(grip: .start, span: morning, width: width, start: early.start, end: early.end, anchor: at(0, 0))
        XCTAssertEqual(beside.times(atX: -40, precise: false, edges: [], latest: latest).start, at(0, 0), "as far as the day's midnight")
    }

    /// The strip with `draft` on it, off screen, in light, on a white ground.
    private func renderedStrip(_ controller: AppController, _ draft: SessionDraft) async throws -> RenderedStrip {
        let wide: CGFloat = 480
        controller.sessionDraft = draft
        _ = NSApplication.shared
        let height = Theme.sessionTrackAxisHeight + Theme.sessionTrackHeight
        let host = NSHostingView(rootView: SessionTrack(controller: controller).frame(width: wide, height: height)
            .background(Color.white).environment(\.colorScheme, .light))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: wide, height: height),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return RenderedStrip(bitmap: bitmap, scale: CGFloat(bitmap.pixelsWide) / host.bounds.width, width: wide,
                             span: span(draft, controller.store))
    }

    private struct RenderedStrip {
        let bitmap: NSBitmapImageRep
        let scale: CGFloat
        let width: CGFloat
        let span: SessionTrackSpan

        /// How much the strip varies across three points either side of `date`, `y` points
        /// from the strip's top: nothing, unless something runs there.
        func variation(at date: Date, y: CGFloat) throws -> CGFloat {
            let x = span.x(of: date, width: width).rounded()
            let row = Int((Theme.sessionTrackAxisHeight + y) * scale)
            var low: CGFloat = 1
            var high: CGFloat = 0
            for column in max(0, Int((x - 3) * scale))...Int((x + 3) * scale) {
                let color = try XCTUnwrap(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB))
                low = min(low, color.brightnessComponent)
                high = max(high, color.brightnessComponent)
            }
            return high - low
        }
    }

    /// A row of the strip inside a block's height and another session's.
    private var top: CGFloat { Theme.sessionTrackBlockInset + 4 }
    /// The strip's middle, which a half hour's short line reaches.
    private var middle: CGFloat { Theme.sessionTrackHeight / 2 }
    private let visible: CGFloat = 0.01
    private let none: CGFloat = 0.004

    /// The hour's and half hour's lines run under the empty strip and stop at a block, the
    /// translucent grey of a session with no class and of the other sessions too, where a
    /// half hour's line beside a grip could read as a second grip.
    func testTheLinesDoNotShowThroughABlock() async throws {
        let store = fixture()
        let strip = try await renderedStrip(controller(store), SessionDraft(target: .newTime, pageTag: nil, start: at(11, 5), end: at(14, 10), running: nil))
        XCTAssertEqual([strip.span.start, strip.span.end], [at(9, 45), at(15, 45)])

        XCTAssertGreaterThan(try strip.variation(at: at(11, 0), y: top), visible, "an hour's line on the empty strip")
        XCTAssertLessThan(try strip.variation(at: at(12, 0), y: top), none, "an hour's line under a block with no class")
        XCTAssertLessThan(try strip.variation(at: at(11, 30), y: middle), none, "a half hour's line under a block with no class")
        XCTAssertLessThan(try strip.variation(at: at(15, 0), y: top), none, "an hour's line under another session")
        XCTAssertLessThan(try strip.variation(at: at(14, 30), y: middle), none, "a half hour's line under another session")
    }

    /// The half hour before the window's first whole hour has its line, as the others do.
    func testTheHalfHourBeforeTheFirstHourHasALine() async throws {
        let store = fixture()
        let strip = try await renderedStrip(controller(store), SessionDraft(target: .newTime, pageTag: nil, start: at(12, 0), end: at(12, 30), running: nil))
        XCTAssertEqual([strip.span.start, strip.span.end], [at(9, 15), at(15, 15)])
        XCTAssertGreaterThan(try strip.variation(at: at(9, 30), y: middle), visible, "before the first hour")
        XCTAssertGreaterThan(try strip.variation(at: at(11, 30), y: middle), visible, "and after an hour, as ever")
    }

    /// A translucent block hides another session it lies over: no edge shows through it.
    func testAnotherSessionDoesNotShowThroughABlock() async throws {
        let store = fixture()
        let strip = try await renderedStrip(controller(store), SessionDraft(target: .newTime, pageTag: nil, start: at(10, 30), end: at(13, 0), running: nil))
        XCTAssertLessThan(try strip.variation(at: at(10, 45), y: top), none, "Spanish ends under the block")
        XCTAssertGreaterThan(try strip.variation(at: at(10, 0), y: top), visible, "and its start, off the block, shows")
    }

    /// A translucent block past now hides the hatching it lies over, and now's line.
    func testTheHatchingDoesNotShowThroughABlock() async throws {
        let store = fixture()
        let strip = try await renderedStrip(controller(store), SessionDraft(target: .newTime, pageTag: nil, start: at(20, 0), end: at(23, 0), running: nil))
        XCTAssertEqual([strip.span.start, strip.span.end], [at(18, 30), at(0, 30, day: 25)])
        XCTAssertLessThan(try strip.variation(at: at(22, 30), y: top), none, "no hatching under the block")
        XCTAssertLessThan(try strip.variation(at: at(21, 40), y: top), none, "nor now's line")
        XCTAssertGreaterThan(try strip.variation(at: at(23, 45), y: top), visible, "past the block, the hatching")
        XCTAssertLessThan(try strip.variation(at: at(18, 30), y: middle), none, "a window starting on a half hour has no line on its edge")
    }

    /// A running block ends at now, so now's line stays over its fading end.
    func testNowsLineStaysAtTheEndOfARunningBlock() async throws {
        let store = fixture()
        let session = try XCTUnwrap(store.sessions.values.first { $0.isRunning })
        let strip = try await renderedStrip(controller(store), .editing(session, in: store))
        XCTAssertGreaterThan(try strip.variation(at: at(21, 40), y: top), visible)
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
