import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The session editor's track: the day's hours as a strip, the session's block whose ends
/// and middle drag, a sweep giving new times, the snapping, and the limits, now and the strip.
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
        SessionTrackSpan(draft: draft, now: store.now, calendar: calendar)
    }

    /// The times a drag on `draft`'s track sets, pressing at `from` and let go at `to`.
    private func dragged(_ draft: SessionDraft, in store: TaskStore, from: Date, to: Date,
                         precise: Bool = false) throws -> (start: Date, end: Date?) {
        let span = span(draft, store)
        let press = span.x(of: from, width: width)
        let grip = try XCTUnwrap(SessionTrackDrag.grip(atX: press, draft: draft, span: span, width: width, now: store.now))
        let drag = SessionTrackDrag(grip: grip, span: span, width: width, start: draft.start, end: draft.end,
                                    anchor: span.date(atX: press, width: width))
        return drag.times(atX: span.x(of: to, width: width), precise: precise,
                          edges: SessionTrack.edges(of: SessionTrack.others(of: draft, in: store), now: store.now),
                          latest: SessionDraft.minute(of: store.now, calendar: calendar))
    }

    // MARK: - The strip

    /// The strip spans 6 AM to midnight, as the week's lines do, and reaches further for a
    /// session past either; the day's other sessions are the ones beside it, never itself.
    func testTheStripSpansTheDayAndReachesASessionPastIt() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let day = span(draft, store)
        XCTAssertEqual([day.firstHour, day.lastHour], [6, 24])
        XCTAssertEqual(day.start, at(6, 0))
        XCTAssertEqual(day.end, at(0, 0, day: 25))
        XCTAssertEqual(day.ticks(width: width), [6, 9, 12, 15, 18, 21, 24])
        XCTAssertEqual(SessionTrack.others(of: draft, in: store).map(\.startedAt).sorted(), [at(10, 0), at(21, 0)],
                       "Spanish and the running session, not the session itself")

        // Tuesday's History, 11:30 PM to 12:40 AM, reaches 1 AM.
        let late = try XCTUnwrap(store.sessions.values.first { $0.startedAt == at(23, 30, day: 22) })
        XCTAssertEqual(span(.editing(late, in: store), store).lastHour, 25)

        // Wednesday has the end of Tuesday's, to 12:40 AM, which is clipped, not reached.
        var early = SessionDraft.adding(on: at(12, 0, day: 23), in: store)
        XCTAssertEqual([span(early, store).firstHour, span(early, store).lastHour], [6, 24])
        early.setTimes(start: at(4, 50, day: 23), end: at(5, 30, day: 23))
        XCTAssertEqual(span(early, store).firstHour, 4)
    }

    /// A press near an end takes that end, in the block takes the whole block, and outside
    /// it sweeps; a running session's start alone moves, and a session whose times conflict
    /// is swept.
    func testAPressTakesHoldOfAnEndTheBlockOrTheStrip() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        let day = span(draft, store)
        func grip(_ date: Date, _ draft: SessionDraft) -> SessionTrackGrip? {
            SessionTrackDrag.grip(atX: day.x(of: date, width: width), draft: draft, span: day, width: width, now: store.now)
        }
        XCTAssertEqual(grip(at(14, 20), draft), .start)
        XCTAssertEqual(grip(at(15, 25), draft), .end)
        XCTAssertEqual(grip(at(14, 52), draft), .whole)
        XCTAssertEqual(grip(at(18, 0), draft), .sweep)

        let running = SessionDraft.editing(try XCTUnwrap(store.runningSession), in: store)
        XCTAssertEqual(grip(at(21, 0), running), .start)
        XCTAssertNil(grip(at(21, 25), running), "only the timer ends it")
        XCTAssertNil(grip(at(16, 0), running))

        var conflict = draft
        conflict.setTimes(start: at(15, 0), end: at(14, 0))
        XCTAssertEqual(grip(at(14, 30), conflict), .sweep, "no block to hold, so a sweep gives it times")
    }

    // MARK: - Dragging

    /// An end lands on five minutes, or on the minute with Option, never past the other
    /// end less five minutes, and never past now.
    func testDraggingAnEndSnapsToFiveMinutesAndKeepsItsLimits() throws {
        let store = fixture()
        let draft = SessionDraft.editing(try afternoon(store), in: store)
        XCTAssertEqual(try dragged(draft, in: store, from: at(15, 25), to: at(15, 58)).end, at(16, 0))
        XCTAssertEqual(try dragged(draft, in: store, from: at(15, 25), to: at(15, 58), precise: true).end, at(15, 58))
        XCTAssertEqual(try dragged(draft, in: store, from: at(15, 25), to: at(13, 0)).end, at(14, 25), "five minutes at the least")
        XCTAssertEqual(try dragged(draft, in: store, from: at(15, 25), to: at(23, 30)).end, at(21, 40), "never past now")
        XCTAssertEqual(try dragged(draft, in: store, from: at(14, 20), to: at(13, 3)).start, at(13, 5))
        XCTAssertEqual(try dragged(draft, in: store, from: at(14, 20), to: at(17, 0)).start, at(15, 20), "never past the end")
        XCTAssertEqual(try dragged(draft, in: store, from: at(14, 20), to: at(3, 0)).start, at(6, 0), "never off the strip")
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
    /// and stops at now and at the strip's start.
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
        XCTAssertEqual(early.start, at(6, 0))
        XCTAssertEqual(early.end, at(7, 5))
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

    /// VoiceOver steps the start or the end by five minutes, within the same limits.
    func testVoiceOverStepsEachTimeByFiveMinutes() throws {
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

    /// A real drag on the track, in a window, moves the session's end in the editor, and
    /// Save keeps it, as one undo step.
    func testDraggingTheBlocksEndInTheWindowMovesItAndSaveKeepsIt() async throws {
        let store = fixture()
        let controller = controller(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        _ = NSApplication.shared
        let height = Theme.sessionTrackAxisHeight + Theme.sessionTrackHeight
        let host = NSHostingView(rootView: SessionTrack(controller: controller).frame(width: width, height: height))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(host)

        let day = span(try XCTUnwrap(controller.sessionDraft), store)
        let y = height - Theme.sessionTrackAxisHeight - Theme.sessionTrackHeight / 2
        func event(_ type: NSEvent.EventType, at date: Date) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: day.x(of: date, width: width), y: y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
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
