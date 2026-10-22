import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// Fixing the record in the window: the picked session's `Delete`, its right-click menu,
/// the session editor (Edit Session… and Add Time…) with its fields, its refusals and
/// Save, and a session no Mac is timing.
///
/// "Now" is Thursday 24 September 2026, 9:40 PM, with History running as Study since
/// 9 PM (``StudyFixtures``). Every clock is injected.
@MainActor
final class SessionEditorTests: XCTestCase {
    private var undo: UndoManager?

    private func fixture(running: Bool = true) -> TaskStore {
        let (store, undo) = StudyFixtures.store(running: running)
        self.undo = undo
        return store
    }

    private func makeController(_ store: TaskStore, activity: RecordingActivity = RecordingActivity()) -> AppController {
        AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: TickScheduler(), activity: activity, notifications: NotificationCenter()))
    }

    /// The Study view on screen with the list holding the keyboard.
    private func studyView(_ store: TaskStore, activity: RecordingActivity = RecordingActivity()) -> AppController {
        let controller = makeController(store, activity: activity)
        controller.perform(.show(.study))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertEqual(store.focus, .browsing)
        return controller
    }

    private var calendar: Calendar { AppFixtures.calendar }

    /// Thursday's History session at 2:20 PM, 65 minutes.
    private func afternoon(_ store: TaskStore) throws -> StudySession {
        try XCTUnwrap(store.sessions.values.first { $0.startedAt == AppFixtures.date(2026, 9, 24, 14, 20) })
    }

    private func settle() async {
        for _ in 0..<4 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    // MARK: - Delete

    /// `Cmd-Delete` deletes the picked session, as it deletes a task, one undo step, only
    /// while the Study view shows it and the list has the keyboard; elsewhere the key goes
    /// through untouched, and a bare `Delete` destroys nothing.
    func testDeleteDeletesThePickedSessionOnlyInTheStudyView() throws {
        let store = fixture()
        let controller = studyView(store)
        let session = try afternoon(store)
        let delete = KeyChord(.delete, .command)
        XCTAssertFalse(controller.handle(delete), "nothing picked")
        controller.selectStudySession(session.id, on: session.startedAt)
        XCTAssertFalse(controller.handle(KeyChord(.delete)), "a bare Delete destroys nothing")
        controller.perform(.focusCapture)
        XCTAssertFalse(controller.handle(delete), "the capture field's own Cmd-Delete")
        XCTAssertNotNil(store.sessions[session.id])

        controller.perform(.clearCaptureAndBrowse)
        XCTAssertTrue(controller.handle(delete))
        XCTAssertNil(store.sessions[session.id])
        XCTAssertNil(controller.selectedSessionID, "let go with its session")
        XCTAssertEqual(store.undoManager?.undoActionName, "Delete Session")
        XCTAssertFalse(controller.handle(delete), "a second Cmd-Delete deletes nothing more")
        store.undo()
        XCTAssertEqual(store.sessions[session.id], session)

        controller.selectStudySession(session.id, on: session.startedAt)
        controller.perform(.show(.today))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertFalse(controller.handle(delete), "Today has no session to delete")
        XCTAssertNotNil(store.sessions[session.id])
    }

    /// Deleting the running session stops the timer, and the activity that keeps it on
    /// time goes with it; undo brings it back running and the activity with it.
    func testDeletingTheRunningSessionStopsTheTimerAndLetsTheActivityGo() async throws {
        let store = fixture()
        let activity = RecordingActivity()
        let controller = studyView(store, activity: activity)
        controller.studyTicker.start()
        await settle()
        XCTAssertTrue(activity.isHeld)
        let running = try XCTUnwrap(store.runningSession)
        controller.perform(.deleteStudySession, onSession: running.id, on: running.startedAt)
        await settle()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertNil(store.sessions[running.id])
        XCTAssertFalse(activity.isHeld)
        store.undo()
        await settle()
        XCTAssertEqual(store.studyTimer, .running(running))
        XCTAssertTrue(activity.isHeld)
    }

    // MARK: - The right-click menu

    /// A session's right-click Edit Session… and Delete Session pick it first, showing its
    /// day, as a click would, then run the Study menu's own action; a capture draft is kept.
    func testTheRightClickMenuPicksItsSessionThenEditsOrDeletesIt() throws {
        let store = fixture()
        let controller = studyView(store)
        let tuesday = try XCTUnwrap(store.sessions.values.first { $0.startedAt == AppFixtures.date(2026, 9, 22, 15, 30) })
        controller.perform(.focusCapture)
        controller.captureText = "half typed"
        controller.perform(.editStudySession, onSession: tuesday.id, on: tuesday.startedAt)
        XCTAssertEqual(controller.selectedSessionID, tuesday.id)
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 22), "its day shown")
        XCTAssertEqual(controller.sessionDraft?.target, .session(tuesday.id))
        XCTAssertEqual(controller.captureText, "half typed")
        controller.cancelSessionDraft()
        XCTAssertNil(controller.sessionDraft)
        XCTAssertEqual(store.sessions[tuesday.id], tuesday, "Cancel changes nothing")

        controller.perform(.deleteStudySession, onSession: tuesday.id, on: tuesday.startedAt)
        XCTAssertNil(store.sessions[tuesday.id])
        XCTAssertEqual(store.undoManager?.undoActionName, "Delete Session")
    }

    // MARK: - The editor

    /// Save writes every field the editor changed as one undo step, and the session stays
    /// picked, its day shown.
    func testTheEditorSavesItsFieldsAsOneUndoStepAndKeepsTheSessionPicked() throws {
        let store = fixture()
        let controller = studyView(store)
        let session = try afternoon(store)
        controller.selectStudySession(session.id, on: session.startedAt)
        controller.perform(.editStudySession)
        var draft = try XCTUnwrap(controller.sessionDraft)
        XCTAssertEqual(draft.start, session.startedAt)
        XCTAssertEqual(draft.end, session.endedAt)
        XCTAssertNil(draft.running)
        XCTAssertNil(controller.sessionDraftRefusal)

        draft.pageTag = "calc"
        draft.kind = .homework
        draft.setStartTime(AppFixtures.date(2026, 9, 24, 13, 50), calendar: calendar)
        draft.setEndTime(AppFixtures.date(2026, 9, 24, 15, 0), calendar: calendar)
        controller.sessionDraft = draft
        XCTAssertEqual(SessionEditorSheet.note(draft, calendar: calendar), "1h 10m")
        controller.saveSessionDraft()
        XCTAssertNil(controller.sessionDraft, "Save closes the editor")
        let saved = try XCTUnwrap(store.sessions[session.id])
        XCTAssertEqual(saved.pageTag, "calc")
        XCTAssertEqual(saved.kind, .homework)
        XCTAssertEqual(saved.startedAt, AppFixtures.date(2026, 9, 24, 13, 50))
        XCTAssertEqual(saved.endedAt, AppFixtures.date(2026, 9, 24, 15, 0))
        XCTAssertEqual(controller.selectedSessionID, session.id)
        XCTAssertEqual(store.undoManager?.undoActionName, "Edit Session")
        store.undo()
        XCTAssertEqual(store.sessions[session.id], session, "one undo puts it all back")

        // Moved to another day, the list follows it there.
        controller.perform(.editStudySession)
        draft = try XCTUnwrap(controller.sessionDraft)
        draft.setDay(AppFixtures.date(2026, 9, 21), calendar: calendar)
        XCTAssertEqual(draft.start, AppFixtures.date(2026, 9, 21, 14, 20))
        XCTAssertEqual(draft.end, AppFixtures.date(2026, 9, 21, 15, 25), "the end keeps its time after the new start")
        controller.sessionDraft = draft
        controller.saveSessionDraft()
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 21))
        XCTAssertEqual(controller.selectedSessionID, session.id)
    }

    /// An edit that would overlap the running session is refused before Save, with a line
    /// saying so, and Save does nothing; fixing the field lets it through.
    func testTheEditorRefusesAnOverlapWithItsMessageAndSaveWaits() throws {
        let store = fixture()
        let controller = studyView(store)
        let session = try afternoon(store)
        let running = try XCTUnwrap(store.runningSession)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 24, 21, 10), calendar: calendar)
        XCTAssertEqual(controller.sessionDraftRefusal, .overlaps(running))
        XCTAssertEqual(controller.sessionDraftRefusal?.message(in: store),
                       "Overlaps the session the timer is running, since \(StudyText.time(running.startedAt, calendar: calendar)).")
        XCTAssertTrue(controller.sessionDraftRefusal?.message(in: store).contains("9:00") ?? false)
        controller.saveSessionDraft()
        XCTAssertNotNil(controller.sessionDraft, "still open, saying why")
        XCTAssertEqual(store.sessions[session.id], session)
        XCTAssertFalse(store.canUndo)

        controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 24, 21, 0), calendar: calendar)
        XCTAssertNil(controller.sessionDraftRefusal, "up to the running session's start is fine")
        controller.saveSessionDraft()
        XCTAssertNil(controller.sessionDraft)
        XCTAssertEqual(store.sessions[session.id]?.endedAt, running.startedAt)
    }

    /// The end is a time of day: before the start's, it is the next day's, as a session
    /// past midnight is said; on the day the clocks go forward it lands on the clock.
    func testTheEndLandsOnTheNextDayWhenItsTimeComesBeforeTheStart() {
        let start = AppFixtures.date(2026, 9, 23, 23, 30)
        let end = SessionDraft.end(at: AppFixtures.date(2026, 9, 1, 0, 40), after: start, calendar: calendar)
        XCTAssertEqual(end, AppFixtures.date(2026, 9, 24, 0, 40))
        let draft = SessionDraft(target: .newTime, pageTag: nil, kind: .study, start: start, end: end, running: nil)
        XCTAssertEqual(SessionEditorSheet.note(draft, calendar: calendar), "1h 10m · ends the next day")
        XCTAssertEqual(SessionDraft.end(at: AppFixtures.date(2026, 9, 1, 23, 45), after: start, calendar: calendar),
                       AppFixtures.date(2026, 9, 23, 23, 45), "later the same evening")
        XCTAssertEqual(SessionDraft.end(at: start, after: start, calendar: calendar), start, "the same time is no length")

        // 8 March 2026: 2 AM is 3 AM in Los Angeles.
        let early = AppFixtures.date(2026, 3, 8, 1, 30)
        let forward = SessionDraft.end(at: AppFixtures.date(2026, 3, 1, 3, 10), after: early, calendar: calendar)
        XCTAssertEqual(forward.timeIntervalSince(early), 40 * 60, "an hour the clock skipped is no study")
        XCTAssertEqual(calendar.component(.hour, from: forward), 3)
    }

    /// Add Time opens on the hour before now on the day listed, or before the running
    /// session's start, so it overlaps nothing; Add records it as one undo step and picks it.
    func testAddTimeOpensOnTheHourBeforeTheRunningSessionAndAddsAsOneUndoStep() throws {
        let store = fixture()
        let controller = studyView(store)
        XCTAssertTrue(controller.canPerform(.addStudyTime))
        controller.perform(.addStudyTime)
        let draft = try XCTUnwrap(controller.sessionDraft)
        XCTAssertTrue(draft.isAddingTime)
        XCTAssertEqual(draft.start, AppFixtures.date(2026, 9, 24, 20, 0))
        XCTAssertEqual(draft.end, AppFixtures.date(2026, 9, 24, 21, 0), "up to the running session's start")
        XCTAssertNil(controller.sessionDraftRefusal)
        controller.sessionDraft?.pageTag = "chem"
        controller.saveSessionDraft()
        XCTAssertNil(controller.sessionDraft)
        let added = try XCTUnwrap(store.sessions.values.first { $0.startedAt == AppFixtures.date(2026, 9, 24, 20, 0) })
        XCTAssertEqual(added.pageTag, "chem")
        XCTAssertEqual(controller.selectedSessionID, added.id)
        XCTAssertEqual(store.undoManager?.undoActionName, "Add Time")

        // On an earlier day, the same hour of that day's clock.
        controller.stepStudyDay(by: -2)
        controller.perform(.addStudyTime)
        XCTAssertEqual(controller.sessionDraft?.start, AppFixtures.date(2026, 9, 22, 20, 0))
        controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 22, 20, 0).addingTimeInterval(20), calendar: calendar)
        XCTAssertEqual(controller.sessionDraftRefusal, .tooShort)
        XCTAssertEqual(controller.sessionDraftRefusal?.message(in: store), "Too short to keep: a session lasts 30 seconds or more.")
        controller.cancelSessionDraft()

        // From another list it opens on today.
        controller.perform(.show(.today))
        controller.perform(.addStudyTime)
        XCTAssertEqual(controller.sessionDraft?.end, AppFixtures.date(2026, 9, 24, 21, 0))
    }

    /// While the editor is open it holds the keyboard: no command runs, from a key or a
    /// menu, and changes from the other Mac wait, as under a row's popover.
    func testWhileTheEditorIsOpenNoCommandRunsAndTheOtherMacWaits() throws {
        let store = fixture()
        let controller = studyView(store)
        let session = try afternoon(store)
        controller.selectStudySession(session.id, on: session.startedAt)
        XCTAssertFalse(store.holdsRemoteChanges)
        controller.perform(.editStudySession)
        XCTAssertTrue(store.holdsRemoteChanges)
        for action: AppAction in [.deleteStudySession, .editStudySession, .addStudyTime, .undo, .toggleTimer,
                                  .stepStudyDay(delta: -1), .show(.today), .showShortcutSheet] {
            XCTAssertFalse(controller.canPerform(action), "\(action)")
        }
        XCTAssertFalse(controller.handle(KeyChord(.delete, .command)))
        XCTAssertNotNil(store.sessions[session.id])
        controller.sessionDraft?.kind = .homework
        XCTAssertTrue(store.holdsRemoteChanges, "still held while the fields change")
        controller.cancelSessionDraft()
        XCTAssertFalse(store.holdsRemoteChanges)
        XCTAssertTrue(controller.canPerform(.deleteStudySession))
    }

    /// The running session's editor shows its end as running, which only the timer ends;
    /// a Stop from the menu bar while it is open is kept when the class is saved.
    func testTheRunningSessionsEditorLeavesItsEndToTheTimer() throws {
        let store = fixture()
        let controller = studyView(store)
        let running = try XCTUnwrap(store.runningSession)
        controller.perform(.editStudySession, onSession: running.id, on: running.startedAt)
        let draft = try XCTUnwrap(controller.sessionDraft)
        XCTAssertEqual(draft.running, .here)
        XCTAssertNil(draft.end)
        XCTAssertEqual(SessionEditorSheet.runningWords(draft.running), "Running")
        XCTAssertEqual(SessionEditorSheet.note(draft, calendar: calendar), "Pause or Stop ends it.")
        controller.sessionDraft?.setStartTime(AppFixtures.date(2026, 9, 24, 20, 45), calendar: calendar)
        XCTAssertNil(controller.sessionDraftRefusal)

        store.clock = FixedClock(now: StudyFixtures.now.addingTimeInterval(60), calendar: calendar)
        store.stopTimer()
        controller.sessionDraft?.pageTag = "spanish"
        controller.saveSessionDraft()
        let saved = try XCTUnwrap(store.sessions[running.id])
        XCTAssertEqual(saved.endedAt, StudyFixtures.now.addingTimeInterval(60), "Stop's end kept")
        XCTAssertEqual(saved.pageTag, "spanish")
        XCTAssertEqual(saved.startedAt, AppFixtures.date(2026, 9, 24, 20, 45))
    }

    // MARK: - A session no Mac is timing

    /// A session running with no Mac timing it is marked in the day list's words and its
    /// editor says so, offering Set End, which lands where this Mac's timer took over, so
    /// the two never overlap; saving it ends the session for good.
    func testASessionNoMacIsTimingIsSaidSoAndItsEditorEndsIt() throws {
        let store = fixture()
        let controller = studyView(store)
        let start = AppFixtures.date(2026, 9, 24, 19, 0)
        let orphan = StudySession(pageTag: "calc", kind: .study, startedAt: start, createdAt: start, updatedAt: start)
        store.upsertSession(orphan)
        XCTAssertTrue(store.isTimedByNoMac(orphan))
        controller.perform(.editStudySession, onSession: orphan.id, on: start)
        let draft = try XCTUnwrap(controller.sessionDraft)
        XCTAssertEqual(draft.running, .elsewhere(timedByNoMac: true))
        XCTAssertNil(draft.end)
        XCTAssertEqual(SessionEditorSheet.runningWords(draft.running), "Not running on any Mac")
        XCTAssertEqual(SessionEditorSheet.note(draft, calendar: calendar),
                       "No timer will end it, so it counts on until you set its end.")
        XCTAssertNil(controller.sessionDraftRefusal, "its class can be changed while it runs")

        controller.sessionDraft?.giveAnEnd(in: store)
        XCTAssertEqual(controller.sessionDraft?.end, AppFixtures.date(2026, 9, 24, 21, 0), "where the timer's session starts")
        XCTAssertNil(controller.sessionDraftRefusal)
        controller.saveSessionDraft()
        XCTAssertEqual(store.sessions[orphan.id]?.endedAt, AppFixtures.date(2026, 9, 24, 21, 0))
        XCTAssertFalse(store.isTimedByNoMac(try XCTUnwrap(store.sessions[orphan.id])))
        XCTAssertEqual(store.runningSession?.pageTag, "history", "the timer's own session runs on")
    }
}
