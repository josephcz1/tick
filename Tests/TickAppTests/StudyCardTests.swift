import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The Study view's quick start card: `Return` starts the remembered setup, `Space` is its
/// own button, the setup cannot change while a run goes on, the digits count a stopwatch's
/// total and a timer's time left and hold still on a break, and a timer at zero plays its
/// sound and posts its notification, asked for once.
///
/// Every clock is injected and every beat is run by hand; nothing waits for real time, and
/// no real notification is ever posted.
@MainActor
final class StudyCardTests: XCTestCase {
    /// The store holds its undo manager weakly; the test keeps it.
    private let undo: UndoManager = {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }()

    private func makeStore(clock: any TickClock = AppFixtures.clock) -> TaskStore {
        let store = TaskStore(clock: clock)
        store.undoManager = undo
        store.lastSeenAt = AppFixtures.now
        for (tag, title) in [("chem", "Chem"), ("history", "World History")] {
            XCTAssertNotNil(store.createPage(tag: tag, title: title))
        }
        undo.removeAllActions()
        return store
    }

    private func makeController(_ store: TaskStore, scheduler: TickScheduler = TickScheduler(),
                                notifier: RecordingNotifier = RecordingNotifier(),
                                sound: RecordingSound = RecordingSound()) -> AppController {
        AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: scheduler, activity: RecordingActivity(), notifications: NotificationCenter()),
            studyNotifier: notifier, studySound: sound)
    }

    /// A controller showing the Study view, the list holding the keyboard.
    private func onTheCard(_ store: TaskStore, scheduler: TickScheduler = TickScheduler(),
                           notifier: RecordingNotifier = RecordingNotifier(),
                           sound: RecordingSound = RecordingSound()) -> AppController {
        let controller = makeController(store, scheduler: scheduler, notifier: notifier, sound: sound)
        controller.perform(.show(.study))
        XCTAssertEqual(store.focus, .browsing)
        return controller
    }

    private func advance(_ store: TaskStore, by interval: TimeInterval) {
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = clock.advanced(by: interval)
    }

    private func minutes(_ count: Double) -> TimeInterval { count * 60 }

    // MARK: - Return starts the remembered setup

    /// The card shows what was chosen last, and `Return` starts it at once: its class, its
    /// kind and its timer's length. Elsewhere `Return` with no row selected goes through, and
    /// while a run goes on it starts nothing more.
    func testReturnOnTheCardStartsTheRememberedSetup() throws {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "chem", kind: .homework, mode: .timer, length: minutes(45))
        let controller = makeController(store)
        controller.perform(.show(.today))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertFalse(controller.handle(KeyChord(.return)), "Today has no card: the key goes through")
        XCTAssertEqual(store.studyTimer, .idle)

        controller.perform(.show(.study))
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .ready, digits: "0:45:00"))
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        guard case .running(let session) = store.studyTimer else { return XCTFail("running") }
        XCTAssertEqual(session.pageTag, "chem")
        XCTAssertEqual(session.kind, .homework)
        XCTAssertEqual(store.currentStudyRun?.countdown, minutes(45))
        XCTAssertEqual(undo.undoActionName, "Start Timer")
        XCTAssertFalse(controller.handle(KeyChord(.return)), "running: nothing more to start")
        XCTAssertEqual(store.sessions.count, 1)
    }

    /// A class whose page has gone is let go: the card shows No class picked, and starts it.
    func testARememberedClassWithNoPageStartsWithNoClass() throws {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "econ", kind: .study)
        let controller = onTheCard(store)
        XCTAssertNil(controller.studyCardSetup.pageTag)
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        XCTAssertNil(store.runningSession?.pageTag)
    }

    /// `Space` is the card's own button: Start, then Pause, then Resume. Elsewhere, with no
    /// row selected, it goes through.
    func testSpaceStartsPausesAndResumes() throws {
        let store = makeStore()
        let controller = onTheCard(store)
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        guard case .running(let first) = store.studyTimer else { return XCTFail("started") }
        advance(store, by: minutes(10))
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        guard case .onBreak = store.studyTimer else { return XCTFail("paused") }
        advance(store, by: minutes(3))
        XCTAssertTrue(controller.handle(KeyChord(.space)))
        guard case .running(let second) = store.studyTimer else { return XCTFail("resumed") }
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(undo.undoActionName, "Resume Timer")

        controller.perform(.show(.inbox))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertFalse(controller.handle(KeyChord(.space)), "the Inbox has no card")
        XCTAssertEqual(store.runningSession, second)
    }

    // MARK: - Choosing, and nothing changing while a run goes on

    /// Each choice is one click and is remembered at once; a length picks the timer.
    func testEachChoiceIsOneClickAndRemembered() {
        let store = makeStore()
        let controller = onTheCard(store)
        controller.pickStudyClass("history")
        controller.pickStudyKind(.homework)
        controller.pickStudyLength(minutes(25))
        XCTAssertEqual(store.studySetup, StudySetup(pageTag: "history", kind: .homework, mode: .timer, length: minutes(25)))
        XCTAssertEqual(controller.studyCardFace.digits, "0:25:00")
        controller.pickStudyMode(.stopwatch)
        XCTAssertEqual(controller.studyCardFace.digits, "0:00:00")
        XCTAssertEqual(store.studySetup.length, minutes(25), "the length waits for the timer")
        controller.pickStudyClass("not a page")
        XCTAssertEqual(store.studySetup.pageTag, "history")
        controller.pickStudyClass(nil)
        XCTAssertNil(store.studySetup.pageTag)
    }

    /// While a run goes on, running or on its break, no choice changes the setup or the run,
    /// and the length field takes no typing; once it stops, they do again.
    func testTheSetupCannotChangeWhileARunGoesOn() throws {
        let store = makeStore()
        let setup = StudySetup(pageTag: "chem", kind: .homework, mode: .timer, length: minutes(45))
        store.studySetup = setup
        let controller = onTheCard(store)
        controller.perform(.startStudy)
        let run = store.currentStudyRun
        func tryEverything() {
            controller.pickStudyClass("history")
            controller.pickStudyKind(.study)
            controller.pickStudyMode(.stopwatch)
            controller.pickStudyLength(minutes(120))
            controller.beginStudyLength()
        }
        tryEverything()
        XCTAssertEqual(store.studySetup, setup)
        XCTAssertEqual(store.currentStudyRun, run)
        XCTAssertFalse(controller.isEditingStudyLength)
        XCTAssertFalse(controller.studyCardFace.takesChoices)
        XCTAssertEqual(controller.studyRunLine?.studyClass.name, "Chem")
        XCTAssertEqual(controller.studyRunLine?.words, "Homework · 45m timer")

        advance(store, by: minutes(5))
        controller.perform(.toggleStudy)
        tryEverything()
        XCTAssertEqual(store.studySetup, setup, "nor on its break")
        XCTAssertEqual(controller.studyRunLine?.words, "Homework · 45m timer")

        controller.perform(.stopTimer)
        controller.pickStudyClass("history")
        XCTAssertEqual(store.studySetup.pageTag, "history")
    }

    // MARK: - The length field

    /// The field reads `50`, `50m`, `1h 15m` and `1:15`, and `Return` in it starts that
    /// timer; a length it cannot read keeps it open and says what it reads; `Esc` keeps the
    /// length there was. While it holds the keyboard no letter acts on the window.
    func testTheLengthFieldReadsALengthAndReturnStartsIt() throws {
        let store = makeStore()
        let controller = onTheCard(store)
        controller.beginStudyLength()
        XCTAssertTrue(controller.isEditingStudyLength)
        XCTAssertEqual(store.focus, .capturing, "letters are the field's")
        XCTAssertFalse(controller.handle(.letter("m")), "not a date key here")
        controller.studyLengthDraft = "abc"
        controller.commitStudyLength(andStart: true)
        XCTAssertTrue(controller.isStudyLengthRefused)
        XCTAssertTrue(controller.isEditingStudyLength, "still open")
        XCTAssertEqual(store.studyTimer, .idle)
        controller.studyLengthDraft = "1:15"
        controller.studyLengthDraftChanged()
        XCTAssertFalse(controller.isStudyLengthRefused)
        controller.cancelStudyLength()
        XCTAssertEqual(store.studySetup.length, StudySetup.defaultLength, "Esc keeps the length there was")
        XCTAssertEqual(store.focus, .browsing)

        for (typed, length) in [("50", 50.0), ("50m", 50), ("1h 15m", 75), ("1:15", 75)] {
            controller.beginStudyLength()
            controller.studyLengthDraft = typed
            controller.commitStudyLength(andStart: true)
            XCTAssertFalse(controller.isEditingStudyLength, typed)
            XCTAssertEqual(store.studySetup.mode, .timer, typed)
            XCTAssertEqual(store.currentStudyRun?.countdown, minutes(length), typed)
            XCTAssertEqual(store.focus, .browsing, typed)
            controller.perform(.stopTimer)
        }
        XCTAssertEqual(controller.studyCardFace.digits, "1:15:00")
    }

    /// A click on Start while a length is still being typed starts that length.
    func testStartWhileTypingALengthStartsThatLength() {
        let store = makeStore()
        let controller = onTheCard(store)
        controller.beginStudyLength()
        controller.studyLengthDraft = "35"
        controller.pressStudyStart()
        XCTAssertEqual(store.currentStudyRun?.countdown, minutes(35))
    }

    // MARK: - The digits

    /// The stopwatch's digits show the run's total, counting across its breaks, and hold
    /// still on a break.
    func testTheStopwatchDigitsShowTheRunsTotalAndHoldStillOnABreak() {
        let store = makeStore()
        let controller = onTheCard(store)
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .ready, digits: "0:00:00"))
        controller.perform(.startStudy)
        advance(store, by: minutes(12) + 34.6)
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .running, digits: "0:12:34"))
        controller.perform(.toggleStudy)
        for _ in 0..<4 {
            advance(store, by: minutes(7))
            XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .onBreak, digits: "0:12:34"), "held")
        }
        controller.perform(.toggleStudy)
        advance(store, by: minutes(50))
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .running, digits: "1:02:34"), "the run's total")
    }

    /// A timer's digits count down the time worked, hold on a break, and read `Done` at
    /// `0:00:00` from zero until the next start.
    func testATimersDigitsCountDownOnlyTimeWorkedThenSayDone() {
        let store = makeStore()
        store.studySetup = StudySetup(mode: .timer, length: minutes(25))
        let controller = onTheCard(store)
        controller.perform(.startStudy)
        advance(store, by: 0.4)
        XCTAssertEqual(controller.studyCardFace.digits, "0:25:00", "a second shows until it has gone")
        advance(store, by: minutes(10) - 0.4)
        XCTAssertEqual(controller.studyCardFace.digits, "0:15:00")
        controller.perform(.toggleStudy)
        advance(store, by: minutes(30))
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .onBreak, digits: "0:15:00"))
        controller.perform(.toggleStudy)
        advance(store, by: minutes(20))
        controller.studyTicker.tick()
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .done, digits: "0:00:00"))
        XCTAssertTrue(controller.studyCardFace.takesChoices, "ready for the next")
        XCTAssertEqual(store.studyTime(in: .allTime), minutes(25))
        controller.perform(.startStudy)
        XCTAssertEqual(controller.studyCardPhase, .running)
    }

    // MARK: - Zero: the sound and the notification

    /// The first timer started asks to post notifications, once in the launch, and a
    /// stopwatch never asks; at zero, reached by the beat, the session ends at zero, the
    /// sound plays and the notification names the length, the class and the kind.
    func testTheNotificationIsAskedForOnceAndNamesTheLengthClassAndKind() async throws {
        let clock = SteppingClock(now: AppFixtures.now, calendar: AppFixtures.calendar)
        let store = makeStore(clock: clock)
        let scheduler = TickScheduler()
        let notifier = RecordingNotifier()
        let sound = RecordingSound()
        let controller = onTheCard(store, scheduler: scheduler, notifier: notifier, sound: sound)
        controller.studyTicker.start()

        controller.perform(.startStudy)
        XCTAssertEqual(notifier.asks, 0, "a stopwatch never asks")
        controller.perform(.stopTimer)

        store.studySetup = StudySetup(pageTag: "chem", kind: .homework, mode: .timer, length: minutes(45))
        controller.perform(.startStudy)
        XCTAssertEqual(notifier.asks, 1, "asked the first time a timer starts")
        let session = try XCTUnwrap(store.runningSession)
        await turn()

        // The beat runs as the scheduler asks, until zero has passed.
        var beats = 0
        while store.studyTimer != .idle, beats < 3_000 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            beats += 1
        }
        XCTAssertEqual(beats, 2_700, "a beat for each second of the countdown")
        XCTAssertEqual(store.sessions[session.id]?.endedAt, session.startedAt + minutes(45), "ended at zero")
        XCTAssertEqual(sound.plays, 1)
        XCTAssertEqual(notifier.posted, ["45 min of Chem homework done"])
        XCTAssertFalse(scheduler.hasPending, "nothing beats once it is done")

        // No undo or redo brings the finished run back to ring again.
        for _ in 0..<3 {
            store.undo()
            store.redo()
            controller.studyTicker.tick()
        }
        XCTAssertEqual(store.sessions[session.id]?.endedAt, session.startedAt + minutes(45))
        XCTAssertEqual(sound.plays, 1, "the sound at most once a run")
        XCTAssertEqual(notifier.posted.count, 1)

        controller.perform(.startStudy)
        XCTAssertEqual(notifier.asks, 1, "asked once")
        XCTAssertEqual(sound.plays, 1)
    }

    /// The notification's words: minutes, hours, and no class.
    func testTheNotificationsWords() {
        func done(_ length: Double, _ kind: StudySession.Kind) -> StudyCountdownDone {
            StudyCountdownDone(length: minutes(length), pageTag: nil, kind: kind, at: AppFixtures.now)
        }
        XCTAssertEqual(StudyText.done(done(45, .homework), className: "Chem"), "45 min of Chem homework done")
        XCTAssertEqual(StudyText.done(done(60, .study), className: "World History"), "1 hr of World History study done")
        XCTAssertEqual(StudyText.done(done(75, .study), className: nil), "1 hr 15 min of study done")
        XCTAssertEqual(StudyText.done(done(120, .homework), className: nil), "2 hr of homework done")
    }

    /// A zero that passed while Tick was not running is told at launch, once the app's
    /// sound and notification are wired, as they are before the saved sessions load.
    func testAZeroThatPassedWhileTickWasAwayIsToldAtLaunch() async throws {
        let remembered = RememberedSession()
        let database = try TaskDatabase.inMemory()
        let before = TaskStore(clock: AppFixtures.clock, database: database, writeQueue: WriteQueue(database: database),
                               session: remembered)
        try await before.load()
        before.startStudy(StudySetup(pageTag: nil, kind: .study, mode: .timer, length: minutes(25)))
        try await before.flush()

        let store = TaskStore(clock: AppFixtures.clock.advanced(by: 3_600), database: database,
                              writeQueue: WriteQueue(database: database), session: remembered)
        let notifier = RecordingNotifier()
        let sound = RecordingSound()
        let controller = makeController(store, notifier: notifier, sound: sound)
        try await store.load()
        XCTAssertEqual(notifier.posted, ["25 min of study done"])
        XCTAssertEqual(sound.plays, 1)
        XCTAssertEqual(controller.studyCardPhase, .done)
    }

    // MARK: - Only the digits redraw with the clock

    /// While a run goes on, a minute of beats redraws the card's digits once a beat and the
    /// rest of the card never; on a break the digits hold and only the break's own clock
    /// beats.
    func testOnlyTheCardsDigitsRedrawWithTheClock() async throws {
        let clock = SteppingClock(now: AppFixtures.now, calendar: AppFixtures.calendar)
        let store = makeStore(clock: clock)
        let scheduler = TickScheduler()
        let controller = onTheCard(store, scheduler: scheduler)
        controller.studyTicker.start()
        controller.perform(.startStudy)
        let host = CountingHostingView(rootView: RootContent(controller: controller).frame(width: 420, height: 800))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 800), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.close()
            RedrawProbe.counts = nil
        }
        await settle(host)
        func beat(_ count: Int) async throws {
            for _ in 0..<count {
                let delay = try XCTUnwrap(scheduler.delays.last)
                clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
                scheduler.runPending()
                await settle(host)
            }
        }
        RedrawProbe.counts = [:]
        try await beat(30)
        var counts = RedrawProbe.counts ?? [:]
        XCTAssertGreaterThanOrEqual(counts["study.card-dial"] ?? 0, 30, "the digits redrew with every beat: \(counts)")
        XCTAssertEqual(counts["study.card"] ?? 0, 0, "the rest of the card never: \(counts)")

        controller.perform(.toggleStudy)
        await settle(host)
        RedrawProbe.counts = [:]
        try await beat(10)
        counts = RedrawProbe.counts ?? [:]
        XCTAssertEqual(counts["study.card-dial"] ?? 0, 0, "held on a break: \(counts)")
        XCTAssertGreaterThanOrEqual(counts["study.card-break"] ?? 0, 10, "the break's clock beats: \(counts)")
        XCTAssertEqual(counts["study.card"] ?? 0, 0, "\(counts)")
    }

    // MARK: - The Study view without its capture bar

    /// The window's capture bar is gone on the Study view, the footer stays, and the bar
    /// comes back on every list.
    func testTheStudyViewHasNoCaptureBar() async throws {
        let store = makeStore()
        store.studySetup = StudySetup(mode: .timer)
        let controller = onTheCard(store)
        let host = NSHostingView(rootView: RootContent(controller: controller).frame(width: 420, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        await settle(host)
        func fields() -> Int { textFields(in: host).filter { $0.placeholderString == "What needs doing?" || $0.placeholderString == "Add to Inbox…" }.count }
        XCTAssertEqual(fields(), 0, "no capture field on the Study view")
        XCTAssertEqual(textFields(in: host).compactMap(\.placeholderString), ["Other"], "the card's length field alone")
        controller.perform(.show(.inbox))
        await settle(host)
        XCTAssertEqual(fields(), 1, "the bar is back on a list")
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { subview -> [NSTextField] in
            let mine = (subview as? NSTextField).map { [$0] } ?? []
            return mine + textFields(in: subview)
        }
    }

    /// One turn of the main queue, for the ticker to hear the timer change.
    private func turn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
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
}

/// A ``StudyNotifier`` that records, and posts nothing.
@MainActor
final class RecordingNotifier: StudyNotifier {
    private(set) var asks = 0
    private(set) var posted: [String] = []

    func askPermission() { asks += 1 }
    func post(_ message: String) { posted.append(message) }
}

/// A ``StudySound`` that records, and plays nothing.
@MainActor
final class RecordingSound: StudySound {
    private(set) var plays = 0

    func play() { plays += 1 }
}
