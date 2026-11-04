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
        // The Study view has no capture bar; a search opened over it shows its field.
        controller.perform(.beginFilter)
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertFalse(controller.handle(delete), "the search field's own Cmd-Delete")
        XCTAssertNotNil(store.sessions[session.id])

        controller.perform(.clearFilter)
        XCTAssertEqual(store.focus, .browsing)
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
    /// day, as a click would, then run the Study menu's own action; a capture draft kept for
    /// the lists is kept, and a length being typed on the card moves on.
    func testTheRightClickMenuPicksItsSessionThenEditsOrDeletesIt() throws {
        let store = fixture()
        let controller = studyView(store)
        let tuesday = try XCTUnwrap(store.sessions.values.first { $0.startedAt == AppFixtures.date(2026, 9, 22, 15, 30) })
        controller.captureText = "half typed"
        controller.beginStudyLength()
        controller.studyLengthDraft = "5"
        controller.perform(.editStudySession, onSession: tuesday.id, on: tuesday.startedAt)
        XCTAssertFalse(controller.isEditingStudyLength, "the length field moved on")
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
        draft.setStartTime(AppFixtures.date(2026, 9, 24, 13, 50), calendar: calendar)
        draft.setEndTime(AppFixtures.date(2026, 9, 24, 15, 0), calendar: calendar)
        controller.sessionDraft = draft
        XCTAssertEqual(SessionEditorSheet.note(draft, calendar: calendar), "1h 10m")
        controller.saveSessionDraft()
        XCTAssertNil(controller.sessionDraft, "Save closes the editor")
        let saved = try XCTUnwrap(store.sessions[session.id])
        XCTAssertEqual(saved.pageTag, "calc")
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
        let draft = SessionDraft(target: .newTime, pageTag: nil, start: start, end: end, running: nil)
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

    /// On the night the clocks go back, 1 November 2026 in Los Angeles, 1 AM to 2 AM
    /// happens twice, and the end is the first time it names that is not before the start:
    /// a session inside the second 1 AM hour ends that night, never the next day.
    func testOnTheNightTheClocksGoBackTheEndIsTheRepeatedHourAfterTheStart() {
        func utc(_ hour: Int, _ minute: Int) -> Date {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC") ?? .current
            return utc.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: hour, minute: minute)) ?? .distantPast
        }
        // 1:10 AM PDT is 08:10 UTC; 1:10 AM PST, an hour later, is 09:10 UTC.
        let firstPass = utc(8, 10)
        let secondPass = utc(9, 10)
        XCTAssertEqual(calendar.component(.hour, from: secondPass), 1, "the repeated hour")
        let twentyPast = AppFixtures.date(2026, 11, 1, 1, 20)
        let fortyPast = AppFixtures.date(2026, 11, 1, 1, 40)

        let inTheSecondPass = SessionDraft.end(at: fortyPast, after: secondPass, calendar: calendar)
        XCTAssertEqual(inTheSecondPass, utc(9, 40), "1:10 to 1:40 AM PST, half an hour that night")
        let draft = SessionDraft(target: .newTime, pageTag: nil, start: secondPass, end: inTheSecondPass, running: nil)
        XCTAssertEqual(SessionEditorSheet.note(draft, calendar: calendar), "30m", "not the next day")

        XCTAssertEqual(SessionDraft.end(at: fortyPast, after: firstPass, calendar: calendar), utc(8, 40), "within the first pass")
        let fromTheFirstPass = SessionDraft.end(at: twentyPast, after: utc(8, 50), calendar: calendar)
        XCTAssertEqual(fromTheFirstPass, utc(9, 20), "1:50 AM PDT to 1:20 AM PST is half an hour, the same night")
        let fromLateThatNight = SessionDraft.end(at: twentyPast, after: utc(9, 50), calendar: calendar)
        XCTAssertEqual(fromLateThatNight.timeIntervalSince(utc(9, 50)), 23 * 3_600 + 30 * 60, "past both passes: the next day")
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
        controller.showStudyDay(AppFixtures.date(2026, 9, 22))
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
                                  .stepStudyWeek(delta: -1), .show(.today), .showShortcutSheet] {
            XCTAssertFalse(controller.canPerform(action), "\(action)")
        }
        XCTAssertFalse(controller.handle(KeyChord(.delete, .command)))
        XCTAssertNotNil(store.sessions[session.id])
        controller.sessionDraft?.pageTag = "calc"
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
        XCTAssertEqual(SessionEditorSheet.note(draft, calendar: calendar), "Stop ends it.")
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

    /// The Mac's clock set while the running session's editor is open moves its start, as
    /// the timer follows the clock; saving a new class keeps the moved start, since the
    /// start in the editor was left as it opened.
    func testTheRunningSessionsEditorKeepsAStartTheClockFollowMoved() throws {
        let store = fixture()
        let controller = studyView(store)
        let running = try XCTUnwrap(store.runningSession)
        controller.perform(.editStudySession, onSession: running.id, on: running.startedAt)
        XCTAssertNotNil(controller.sessionDraft)

        let clock = try XCTUnwrap(store.clock as? FixedClock)
        store.clock = clock.advanced(by: 60).settingTime(by: -3_600)
        store.followClockSetting()
        let moved = running.startedAt.addingTimeInterval(-3_600)
        XCTAssertEqual(store.runningSession?.startedAt, moved)
        controller.sessionDraft?.pageTag = "spanish"
        XCTAssertNil(controller.sessionDraftRefusal)
        controller.saveSessionDraft()
        let saved = try XCTUnwrap(store.runningSession)
        XCTAssertEqual(saved.pageTag, "spanish")
        XCTAssertEqual(saved.startedAt, moved, "the start the clock follow moved, not the one the editor opened on")
    }

    // MARK: - A session whose times conflict

    /// A session whose end is not after its start, as an older build's merge could leave,
    /// is listed with a quiet mark and `times conflict` for its length, and its editor says
    /// so; setting its end fixes it, and Delete Session deletes it.
    func testASessionWhoseTimesConflictIsMarkedAndItsEditorFixesIt() throws {
        let store = fixture()
        let controller = studyView(store)
        let start = AppFixtures.date(2026, 9, 24, 10, 40)
        let conflicted = StudySession(pageTag: "chem", startedAt: start,
                                      endedAt: AppFixtures.date(2026, 9, 24, 10, 20), createdAt: start, updatedAt: start)
        store.upsertSession(conflicted)
        let listed = try XCTUnwrap(store.studySessions(on: start).first { $0.id == conflicted.id }, "listed on its day")
        let day = try XCTUnwrap(StudyPeriod.day(containing: start).interval(in: calendar))
        XCTAssertEqual(StudyText.range(listed.startedAt, listed.endedAt, calendar: calendar), "10:40 – 10:20\u{202F}AM",
                       "its row says its times as they are")
        XCTAssertEqual(StudyText.conflict, "times conflict", "and this for its length")
        XCTAssertTrue(StudyText.spoken(listed, .of("chem", pages: store.takenPageTags, in: store), in: day, now: store.now,
                                       calendar: calendar).hasSuffix(", times conflict"))
        XCTAssertNotNil(StudySessionRow.warning(listed, isTimedByNoMac: false), "marked")
        XCTAssertNil(StudySessionRow.warning(try afternoon(store), isTimedByNoMac: false), "a session that is fine is not")

        controller.perform(.editStudySession, onSession: conflicted.id, on: start)
        let draft = try XCTUnwrap(controller.sessionDraft)
        XCTAssertNil(controller.sessionDraftRefusal, "its class can change as it is")
        XCTAssertEqual(SessionEditorSheet.note(draft, calendar: calendar),
                       "The times conflict: the end is not after the start. Set its end, or delete it.")
        controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 24, 11, 25), calendar: calendar)
        XCTAssertEqual(controller.sessionDraft?.end, AppFixtures.date(2026, 9, 24, 11, 25))
        XCTAssertNil(controller.sessionDraftRefusal)
        controller.saveSessionDraft()
        XCTAssertEqual(store.sessions[conflicted.id]?.endedAt, AppFixtures.date(2026, 9, 24, 11, 25))
        XCTAssertFalse(store.sessions[conflicted.id]?.hasConflictingTimes ?? true)
        XCTAssertEqual(controller.selectedSessionID, conflicted.id)

        store.undo()
        XCTAssertTrue(store.sessions[conflicted.id]?.hasConflictingTimes ?? false)
        controller.perform(.editStudySession, onSession: conflicted.id, on: start)
        controller.deleteSessionInDraft()
        XCTAssertNil(store.sessions[conflicted.id], "deleted from its editor")
        XCTAssertFalse(store.studySessions(on: start).contains { $0.id == conflicted.id })
    }

    // MARK: - The editor's keyboard and VoiceOver

    /// The editor, mounted in a window of its own as the sheet is, with its draft open.
    private func mountEditor(_ controller: AppController) async -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: SessionEditorSheet(controller: controller))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: Theme.sessionEditorWidth, height: 480),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        await settle(host)
        return (window, host)
    }

    private func settle(_ view: NSView) async {
        for _ in 0..<8 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
        }
    }

    private func key(_ characters: String, code: UInt16, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// The editor opens with the keyboard in its Start field, the time a correction most
    /// often moves; Return there still saves, and Esc still cancels.
    func testTheEditorOpensOnItsStartFieldAndReturnAndEscStillWork() async throws {
        for (name, keyCode, characters) in [("Return", UInt16(36), "\r"), ("Esc", UInt16(53), "\u{1b}")] {
            let store = fixture()
            let controller = studyView(store)
            let session = try afternoon(store)
            controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
            let (window, host) = await mountEditor(controller)
            defer { window.close() }
            let field = try XCTUnwrap(typingField(in: window), "\(name): a time field holds the keyboard")
            XCTAssertEqual(field.stringValue, StudyText.time(session.startedAt, calendar: calendar), "\(name): the Start field")
            controller.sessionDraft?.pageTag = "calc"

            await settle(host)
            window.sendEvent(try key(characters, code: keyCode, in: window))
            await settle(host)
            XCTAssertNil(controller.sessionDraft, "\(name) closed the editor")
            XCTAssertEqual(store.sessions[session.id]?.pageTag, name == "Return" ? "calc" : session.pageTag,
                           name == "Return" ? "Return saved" : "Esc changed nothing")
        }
    }

    /// The text field holding the keyboard in `window`: the field whose field editor is its
    /// first responder.
    private func typingField(in window: NSWindow) -> NSTextField? {
        (window.firstResponder as? NSTextView)?.delegate as? NSTextField
    }

    /// A time is typed as it is said, `4p` or `1630`: `Up` and `Down` move the field a
    /// minute, `Tab` goes on to End, and `Return` keeps what is typed and saves; `Esc` drops
    /// what is typed before it closes anything, and a time it cannot read beeps and stays.
    func testATimeIsTypedAsItIsSaidAndTabAndReturnKeepIt() async throws {
        let store = fixture()
        let controller = studyView(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountEditor(controller)
        defer { window.close() }
        func press(_ characters: String, _ code: UInt16, shift: Bool = false) async throws {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
            await settle(host)
        }
        func type(_ text: String) async throws {
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            await settle(host)
        }

        try await press(String(UnicodeScalar(NSUpArrowFunctionKey)!), 126)
        XCTAssertEqual(controller.sessionDraft?.start, AppFixtures.date(2026, 9, 24, 14, 21), "Up: a minute later")
        try await press(String(UnicodeScalar(NSDownArrowFunctionKey)!), 125, shift: true)
        XCTAssertEqual(controller.sessionDraft?.start, AppFixtures.date(2026, 9, 24, 14, 6), "Shift-Down: a quarter of an hour earlier")
        XCTAssertEqual(typingField(in: window)?.stringValue, StudyText.time(AppFixtures.date(2026, 9, 24, 14, 6), calendar: calendar))

        try await type("2pm")
        try await press("\u{1b}", 53)
        XCTAssertNotNil(controller.sessionDraft, "Esc dropped what was typed, and the editor stays")
        XCTAssertEqual(controller.sessionDraft?.start, AppFixtures.date(2026, 9, 24, 14, 6))

        try await type("2")
        try await press("\t", 48)
        XCTAssertEqual(controller.sessionDraft?.start, AppFixtures.date(2026, 9, 24, 14, 0), "2 over 2:06 PM is 2 PM, kept at Tab")
        XCTAssertEqual(typingField(in: window)?.stringValue, StudyText.time(session.endedAt!, calendar: calendar), "End holds the keyboard")

        try await type("25:00")
        try await press("\r", 36)
        XCTAssertNotNil(controller.sessionDraft, "no time by that name: nothing saved")
        XCTAssertEqual(typingField(in: window)?.stringValue, "25:00", "it stays to be put right")
        try await type("4p")
        try await press("\r", 36)
        XCTAssertNil(controller.sessionDraft, "Return kept 4p and saved")
        XCTAssertEqual(store.sessions[session.id]?.startedAt, AppFixtures.date(2026, 9, 24, 14, 0))
        XCTAssertEqual(store.sessions[session.id]?.endedAt, AppFixtures.date(2026, 9, 24, 16, 0))
    }

    /// The editor with its accessibility elements built, as VoiceOver has them, which is how
    /// a test finds where its buttons are.
    private func mountForPressing(_ controller: AppController) async -> (NSWindow, NSView) {
        NSApplication.shared.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        addTeardownBlock { @MainActor in
            NSApplication.shared.setValue(false, forKey: "accessibilityEnhancedUserInterface")
        }
        return await mountEditor(controller)
    }

    private func elements(under root: AnyObject) -> [AnyObject] {
        var found: [AnyObject] = []
        var stack: [AnyObject] = [root]
        while let element = stack.popLast() {
            found.append(element)
            stack.append(contentsOf: (element.accessibilityChildren?() ?? nil)?.map { $0 as AnyObject } ?? [])
        }
        return found
    }

    private func element(_ identifier: String, under host: NSView) throws -> AnyObject {
        try XCTUnwrap(elements(under: host).first { $0.accessibilityIdentifier?() == identifier }, identifier)
    }

    /// Clicks `element` as the pointer does: a press and a release at its middle, which leave
    /// the field editor where it is, as a click on a button does with Full Keyboard Access off.
    private func click(_ element: AnyObject, in window: NSWindow, host: NSView) async throws {
        let frame = try XCTUnwrap(element.accessibilityFrame?())
        let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        // An AppKit button's press tracks the pointer until the release, so the release waits
        // in the queue; a SwiftUI one's leaves it there, to be delivered as the app would.
        window.postEvent(try event(.leftMouseUp), atStart: false)
        window.sendEvent(try event(.leftMouseDown))
        if let release = window.nextEvent(matching: .leftMouseUp, until: .now, inMode: .default, dequeue: true) {
            window.sendEvent(release)
        }
        await settle(host)
    }

    private func type(_ text: String, in window: NSWindow, host: NSView) async throws {
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        await settle(host)
    }

    /// A click on Save keeps a time typed and not yet kept, which no end of editing does as
    /// the field holds the keyboard through the click; a time it cannot read beeps and saves
    /// nothing.
    func testClickingSaveKeepsWhatIsTyped() async throws {
        let store = fixture()
        let controller = studyView(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountForPressing(controller)
        defer { window.close() }

        try await type("25:00", in: window, host: host)
        try await click(try element("session-editor-save", under: host), in: window, host: host)
        XCTAssertNotNil(controller.sessionDraft, "no time by that name: nothing saved")
        XCTAssertEqual(typingField(in: window)?.stringValue, "25:00", "it stays to be put right")
        XCTAssertEqual(store.sessions[session.id], session)

        try await type("2p", in: window, host: host)
        XCTAssertEqual(controller.sessionDraft?.start, session.startedAt, "not kept yet")
        try await click(try element("session-editor-save", under: host), in: window, host: host)
        XCTAssertNil(controller.sessionDraft, "Save kept 2p and saved")
        XCTAssertEqual(store.sessions[session.id]?.startedAt, AppFixtures.date(2026, 9, 24, 14, 0))
        XCTAssertEqual(store.sessions[session.id]?.endedAt, session.endedAt)
    }

    /// While the draft cannot be saved Save waits, unless a time is being typed that may put
    /// that right; a typed time the store refuses stays open saying why.
    func testSaveWaitsUnlessATimeIsBeingTyped() async throws {
        let store = fixture()
        let controller = studyView(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountForPressing(controller)
        defer { window.close() }
        controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 24, 21, 10), calendar: calendar)
        await settle(host)
        XCTAssertNotNil(controller.sessionDraftRefusal)
        try await click(try element("session-editor-save", under: host), in: window, host: host)
        XCTAssertNotNil(controller.sessionDraft, "Save waits")

        try await type("9:30p", in: window, host: host)
        XCTAssertEqual(try element("session-editor-save", under: host).isAccessibilityEnabled?(), true, "typing may change that")
        try await click(try element("session-editor-save", under: host), in: window, host: host)
        XCTAssertEqual(controller.sessionDraft?.start, AppFixtures.date(2026, 9, 24, 21, 30), "kept")
        XCTAssertNotNil(controller.sessionDraftRefusal, "and still refused, saying why")
        XCTAssertEqual(store.sessions[session.id], session)
        XCTAssertEqual(try element("session-editor-save", under: host).isAccessibilityEnabled?(), false)

        try await type("2p", in: window, host: host)
        controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 24, 15, 0), calendar: calendar)
        try await click(try element("session-editor-save", under: host), in: window, host: host)
        XCTAssertNil(controller.sessionDraft)
        XCTAssertEqual(store.sessions[session.id]?.startedAt, AppFixtures.date(2026, 9, 24, 14, 0))
    }

    /// A time it cannot read stops whatever asked for it to be kept, and stays: `Tab` keeps
    /// the keyboard, `Up`, `Down` and the steps move nothing, and giving up the keyboard
    /// leaves it showing; Save refuses until it is put right, and a field left empty goes
    /// back to its time.
    func testATimeItCannotReadStaysAndNothingMovesPastIt() async throws {
        let store = fixture()
        let controller = studyView(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountForPressing(controller)
        defer { window.close() }
        func press(_ characters: String, _ code: UInt16, shift: Bool = false) async throws {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
            await settle(host)
        }
        func assertItStays(_ name: String) {
            XCTAssertEqual(typingField(in: window)?.stringValue, "25:00", name)
            XCTAssertEqual(controller.sessionDraft?.typed[.start], "25:00", name)
            XCTAssertEqual(controller.sessionDraft?.start, session.startedAt, name)
        }

        try await type("25:00", in: window, host: host)
        try await press("\t", 48)
        assertItStays("Tab")
        try await press(String(UnicodeScalar(NSUpArrowFunctionKey)!), 126)
        assertItStays("Up")
        try await press(String(UnicodeScalar(NSDownArrowFunctionKey)!), 125)
        assertItStays("Down")
        try await press(String(UnicodeScalar(NSUpArrowFunctionKey)!), 126, shift: true)
        assertItStays("Shift-Up")
        try await press(String(UnicodeScalar(NSDownArrowFunctionKey)!), 125, shift: true)
        assertItStays("Shift-Down")
        let startControl = try element("session-editor-start", under: host)
        for label in ["5 minutes earlier", "5 minutes later"] {
            let step = try XCTUnwrap(elements(under: startControl).first { $0.accessibilityLabel?() == label }, label)
            try await click(step, in: window, host: host)
            assertItStays(label)
        }

        let field = try XCTUnwrap(typingField(in: window))
        window.makeFirstResponder(nil)
        await settle(host)
        XCTAssertEqual(field.stringValue, "25:00", "the field gave up the keyboard, and the text stays")
        XCTAssertEqual(controller.sessionDraft?.start, session.startedAt)
        controller.saveSessionDraft()
        XCTAssertNotNil(controller.sessionDraft, "nothing saved")

        window.makeFirstResponder(field)
        await settle(host)
        try await type("", in: window, host: host)
        try await press("\t", 48)
        XCTAssertEqual(field.stringValue, StudyText.time(session.startedAt, calendar: calendar), "empty, back to its time")
        XCTAssertEqual(typingField(in: window)?.stringValue, StudyText.time(session.endedAt!, calendar: calendar), "End holds the keyboard")
        XCTAssertEqual(controller.sessionDraft?.typed, [:])
    }

    /// The day's arrow keeps a time being typed before it moves the day, and leaves the day
    /// alone when it cannot read it.
    func testTheDayKeepsWhatIsTypedBeforeItMoves() async throws {
        let store = fixture()
        let controller = studyView(store)
        let session = try afternoon(store)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountForPressing(controller)
        defer { window.close() }
        func dayBefore() throws -> AnyObject {
            try XCTUnwrap(elements(under: host).first { $0.accessibilityLabel?() == "The day before" }, "the day's arrow")
        }

        try await type("25:00", in: window, host: host)
        try await click(try dayBefore(), in: window, host: host)
        XCTAssertEqual(controller.sessionDraft?.start, session.startedAt, "the day stays")
        XCTAssertEqual(typingField(in: window)?.stringValue, "25:00")

        try await type("2p", in: window, host: host)
        try await click(try dayBefore(), in: window, host: host)
        XCTAssertEqual(controller.sessionDraft?.start, AppFixtures.date(2026, 9, 23, 14, 0), "kept, then the day before")
        XCTAssertEqual(controller.sessionDraft?.typed, [:])
    }

    /// A drag sets a time over whatever was typed for it, and leaves the other's alone.
    func testATimeSetByTheTrackTakesThePlaceOfWhatWasTyped() throws {
        let store = fixture()
        var draft = SessionDraft.editing(try afternoon(store), in: store)
        draft.typed = [.start: "2p", .end: "25:00"]
        draft.setTimes(start: draft.start, end: AppFixtures.date(2026, 9, 24, 16, 0))
        XCTAssertEqual(draft.typed, [.start: "2p"])
        draft.setTimes(start: AppFixtures.date(2026, 9, 24, 13, 0), end: draft.end)
        XCTAssertEqual(draft.typed, [:])
    }

    /// The words a time field reads: an hour from 1 to 12 with no AM or PM is the one nearer
    /// the time it replaces.
    func testTheTimeFieldsReadATimeAsItIsSaid() {
        let afternoon = AppFixtures.date(2026, 9, 24, 14, 20)
        let night = AppFixtures.date(2026, 9, 24, 23, 40)
        let cases: [(String, Date, (Int, Int)?)] = [
            ("2:30", afternoon, (14, 30)), ("230", afternoon, (14, 30)), ("2.30", afternoon, (14, 30)),
            ("14:30", night, (14, 30)), ("1430", night, (14, 30)), ("9", afternoon, (9, 0)), ("8", afternoon, (20, 0)),
            ("2:30am", afternoon, (2, 30)), ("2:30 P", night, (14, 30)), ("12a", afternoon, (0, 0)), ("12pm", night, (12, 0)),
            ("1", night, (1, 0)), ("0:15", afternoon, (0, 15)), ("noon", night, (12, 0)), ("Midnight", afternoon, (0, 0)),
            ("", afternoon, nil), ("25:00", afternoon, nil), ("2:3", afternoon, nil), ("13pm", afternoon, nil),
            ("2:60", afternoon, nil), ("soon", afternoon, nil), ("12345", afternoon, nil),
        ]
        for (text, near, expected) in cases {
            let read = SessionTimeText.clock(text, near: near, calendar: calendar)
            XCTAssertEqual(read.map { [$0.hour, $0.minute] }, expected.map { [$0.0, $0.1] }, "\(text) near \(near)")
        }
    }

    /// VoiceOver hears why the editor cannot save the moment that changes, and nothing
    /// while it can.
    func testVoiceOverHearsWhyItCannotSaveWhenThatChanges() async throws {
        let store = fixture()
        let controller = studyView(store)
        var heard: [String] = []
        controller.announce = { heard.append($0) }
        let session = try afternoon(store)
        let running = try XCTUnwrap(store.runningSession)
        controller.perform(.editStudySession, onSession: session.id, on: session.startedAt)
        let (window, host) = await mountEditor(controller)
        defer { window.close() }
        XCTAssertEqual(heard, [], "nothing while it can save")

        controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 24, 21, 10), calendar: calendar)
        await settle(host)
        let overlap = "Overlaps the session the timer is running, since \(StudyText.time(running.startedAt, calendar: calendar))."
        XCTAssertEqual(heard, [overlap])
        controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 24, 21, 20), calendar: calendar)
        await settle(host)
        XCTAssertEqual(heard, [overlap], "the same reason is not said again")
        controller.sessionDraft?.setEndTime(session.startedAt.addingTimeInterval(10), calendar: calendar)
        await settle(host)
        XCTAssertEqual(heard, [overlap, "Too short to keep: a session lasts 30 seconds or more."])
        controller.sessionDraft?.setEndTime(AppFixtures.date(2026, 9, 24, 16, 0), calendar: calendar)
        await settle(host)
        XCTAssertEqual(heard.count, 2, "nothing once it can save again")
    }

    // MARK: - A session no Mac is timing

    /// A session running with no Mac timing it is marked in the day list's words and its
    /// editor says so, offering Set End, which lands where this Mac's timer took over, so
    /// the two never overlap; saving it ends the session for good.
    func testASessionNoMacIsTimingIsSaidSoAndItsEditorEndsIt() throws {
        let store = fixture()
        let controller = studyView(store)
        let start = AppFixtures.date(2026, 9, 24, 19, 0)
        let orphan = StudySession(pageTag: "calc", startedAt: start, createdAt: start, updatedAt: start)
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
