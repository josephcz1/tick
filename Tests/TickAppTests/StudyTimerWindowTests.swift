import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The study timer in the window: `Shift-Cmd-T` and the Study menu, and a page header's
/// week total and timer button.
///
/// Every clock is injected and every tick is run by hand; nothing waits for real time.
@MainActor
final class StudyTimerWindowTests: XCTestCase {
    /// The store holds its undo manager weakly; the test keeps it.
    private let undo: UndoManager = {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }()

    private func makeStore(clock: any TickClock = AppFixtures.clock, tasks: [TickTask] = []) -> TaskStore {
        let store = TaskStore(clock: clock, tasks: tasks)
        store.undoManager = undo
        store.lastSeenAt = AppFixtures.now
        for (tag, title) in [("history", "World History"), ("math", nil)] {
            XCTAssertNotNil(store.createPage(tag: tag, title: title))
        }
        undo.removeAllActions()
        return store
    }

    private func makeController(_ store: TaskStore, scheduler: TickScheduler = TickScheduler()) -> AppController {
        AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: scheduler, activity: RecordingActivity(), notifications: NotificationCenter()))
    }

    private func advance(_ store: TaskStore, by interval: TimeInterval) {
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = clock.advanced(by: interval)
    }

    private static let toggle = KeyChord.letter("t", [.command, .shift])

    // MARK: - The shortcut shows the card, then pauses and resumes

    /// Idle, `Shift-Cmd-T` shows the Study view with its card ready and starts nothing, even
    /// from the capture field, and `Return` then starts the remembered setup. Running, from
    /// the capture field and an inline edit alike, it pauses; on a break it resumes with the
    /// same class and kind; what the window was in the middle of is left as it was.
    func testTheShortcutShowsTheCardThenPausesAndResumesFromAnyFocus() throws {
        let task = AppFixtures.task("read chapter 5 #history", sortKey: 1000)
        let store = makeStore(tasks: [task])
        store.studySetup = StudySetup(pageTag: "history", kind: .study, mode: .timer, length: 45 * 60)
        let controller = makeController(store)
        controller.perform(.show(.page("math")))
        controller.perform(.focusCapture)
        controller.captureText = "half typed"

        // Idle: the card, ready, with the list holding the keyboard so Return reaches it.
        XCTAssertTrue(controller.handle(Self.toggle))
        XCTAssertEqual(store.studyTimer, .idle, "nothing starts")
        XCTAssertEqual(store.destination, .study)
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .ready, digits: "0:45:00"))
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        guard case .running(let first) = store.studyTimer else { return XCTFail("running") }
        XCTAssertEqual(first.pageTag, "history")
        XCTAssertEqual(first.kind, .study)
        XCTAssertEqual(undo.undoActionName, "Start Timer")
        XCTAssertEqual(controller.captureText, "half typed", "the draft waits for the lists")
        advance(store, by: 600)

        // A page's capture field, with the draft: pause, keeping the draft and the caret.
        controller.perform(.show(.page("history")))
        controller.perform(.focusCapture)
        XCTAssertTrue(controller.handle(Self.toggle))
        XCTAssertEqual(store.studyTimer, .onBreak(StudyBreak(pageTag: "history", kind: .study, since: store.now)))
        XCTAssertEqual(undo.undoActionName, "Pause Timer")
        XCTAssertEqual(controller.captureText, "half typed")
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertEqual(store.destination, .page("history"), "only the idle shortcut shows the card")
        advance(store, by: 60)

        // An inline edit: resume, a new session with the same class and kind, the edit open.
        controller.perform(.clearCaptureAndBrowse)
        store.selectedTaskID = task.id
        controller.perform(.beginInlineEdit)
        controller.inlineEditText = "read chapter 6 #history"
        XCTAssertTrue(controller.handle(Self.toggle))
        guard case .running(let resumed) = store.studyTimer else { return XCTFail("running again") }
        XCTAssertNotEqual(resumed.id, first.id, "a new session")
        XCTAssertEqual(resumed.pageTag, "history")
        XCTAssertEqual(resumed.kind, .study)
        XCTAssertEqual(undo.undoActionName, "Resume Timer")
        XCTAssertEqual(store.focus, .editing(taskID: task.id))
        XCTAssertEqual(controller.inlineEditText, "read chapter 6 #history")
        XCTAssertEqual(store.task(id: task.id)?.title, "read chapter 5 #history", "the edit is not committed")

        // The sidebar's name field, half typed: stop, keeping the name.
        controller.perform(.newPage)
        controller.pageNameDraft = "Chemi"
        controller.perform(.stopTimer)
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(controller.pageNaming, .new)
        XCTAssertEqual(controller.pageNameDraft, "Chemi")
    }

    /// Idle, the shortcut shows the card from every list, the capital the key types with
    /// Shift held doing the same, and starts nothing.
    func testIdleTheShortcutShowsTheCardFromEveryList() throws {
        for destination in [Destination.today, .inbox, .scheduled, .page("history"), .study] {
            let store = makeStore()
            let controller = makeController(store)
            controller.perform(.show(destination))
            XCTAssertTrue(controller.handle(KeyChord.letter("T", [.command, .shift])), "\(destination)")
            XCTAssertEqual(store.studyTimer, .idle, "\(destination)")
            XCTAssertEqual(store.destination, .study, "\(destination)")
            XCTAssertEqual(store.focus, .browsing, "\(destination)")
            XCTAssertTrue(store.sessions.isEmpty, "\(destination)")
        }
    }

    /// `Shift-Cmd-T` means the timer in every focus, and nothing else does: `Cmd-T`,
    /// `Option-Shift-Cmd-T` and `Control-Shift-Cmd-T` are not it.
    func testShiftCommandTIsTheTimerInEveryFocusAndNothingNearItIs() {
        for mode in [FocusMode.capturing, .browsing, .editing(taskID: UUID())] {
            XCTAssertEqual(KeyRouter.action(for: Self.toggle, in: mode, hasSelection: true), .toggleTimer, "\(mode)")
            XCTAssertEqual(KeyRouter.action(for: .letter("T", [.command, .shift]), in: mode, hasSelection: false), .toggleTimer)
            XCTAssertNil(KeyRouter.action(for: .letter("t", .command), in: mode, hasSelection: true), "\(mode)")
            XCTAssertNil(KeyRouter.action(for: .letter("t", [.command, .shift, .option]), in: mode, hasSelection: true))
            XCTAssertNil(KeyRouter.action(for: .letter("t", [.command, .shift, .control]), in: mode, hasSelection: true))
        }
    }

    // MARK: - The Study menu

    /// Study ▸ Start Timer…, Pause Timer or Resume Timer is named for what `Shift-Cmd-T`
    /// does now; Start (Return) is enabled only on the card while nothing runs; and Stop
    /// Timer only while there is something to stop.
    func testTheStudyMenuOffersWhatTheTimerAllows() {
        let store = makeStore()
        let controller = makeController(store)
        controller.perform(.show(.page("math")))
        XCTAssertEqual(controller.timerToggleTitle, "Start Timer…")
        XCTAssertTrue(controller.canPerform(.toggleTimer))
        XCTAssertFalse(controller.canPerform(.stopTimer), "nothing to stop")
        XCTAssertFalse(controller.canPerform(.startStudy), "no card on a page")

        controller.perform(.toggleTimer)
        XCTAssertEqual(store.destination, .study)
        XCTAssertTrue(controller.canPerform(.startStudy))
        controller.perform(.startStudy)
        XCTAssertFalse(controller.canPerform(.startStudy), "it runs")
        XCTAssertEqual(controller.timerToggleTitle, "Pause Timer")
        XCTAssertTrue(controller.canPerform(.stopTimer))
        advance(store, by: 600)
        controller.perform(.toggleTimer)
        XCTAssertEqual(controller.timerToggleTitle, "Resume Timer")
        XCTAssertTrue(controller.canPerform(.stopTimer), "a break can be stopped")

        controller.perform(.stopTimer)
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(undo.undoActionName, "Stop Timer")
        XCTAssertFalse(controller.canPerform(.stopTimer))
        XCTAssertEqual(store.sessions.count, 1)
    }

    /// While saved tasks load, behind the shortcut sheet, or under a row's popover, the
    /// timer's commands wait, as every command does, and the key is not swallowed.
    func testTheTimerWaitsWhereEveryCommandWaits() {
        let task = AppFixtures.task("read chapter 5 #history", sortKey: 1000)
        let store = makeStore(tasks: [task])
        let controller = makeController(store)
        controller.isPersistenceReady = false
        XCTAssertFalse(controller.handle(Self.toggle), "not swallowed while loading")
        XCTAssertFalse(controller.canPerform(.toggleTimer))
        controller.isPersistenceReady = true

        controller.perform(.showShortcutSheet)
        XCTAssertFalse(controller.canPerform(.toggleTimer), "the sheet is open")
        controller.perform(.hideShortcutSheet)

        controller.perform(.clearCaptureAndBrowse)
        store.selectedTaskID = task.id
        controller.perform(.openDatePopover)
        XCTAssertNotNil(controller.datePopoverTask)
        XCTAssertFalse(controller.canPerform(.toggleTimer), "the popover holds the keyboard")
        controller.dismissDatePopover()
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertTrue(controller.handle(Self.toggle))
        XCTAssertEqual(store.destination, .study, "the card shows once the popover has gone")
    }

    // MARK: - The play button starts on that page

    /// A page header's button starts a stopwatch on that page with the last kind started,
    /// or the other with Option held, even while another class runs, which it ends as one
    /// undo step; on the page's own session it pauses, and on the page's own break it
    /// resumes with the break's kind, or with Option held starts the other kind.
    func testThePlayButtonStartsOnThatPage() throws {
        let store = makeStore()
        let controller = makeController(store)
        controller.perform(.show(.page("math")))
        XCTAssertEqual(controller.pageTimerButton(for: "history"), .start)

        // The card was last set to a timer; the button still starts a stopwatch.
        store.studySetup = StudySetup(kind: .study, mode: .timer, length: 45 * 60)
        controller.pressPageTimer("history", option: false)
        guard case .running(let history) = store.studyTimer else { return XCTFail("running") }
        XCTAssertNil(store.currentStudyRun?.countdown, "a stopwatch")
        XCTAssertEqual(store.studySetup.length, 45 * 60, "the timer's length kept for the card")
        XCTAssertEqual(history.pageTag, "history", "the button's page, not the page on screen")
        XCTAssertEqual(history.kind, .study)
        XCTAssertEqual(controller.pageTimerButton(for: "history"), .pause)
        XCTAssertEqual(controller.pageTimerButton(for: "math"), .start)
        advance(store, by: 600)

        // Math's button while History runs: History ends, Math starts, one undo step.
        controller.pressPageTimer("math", option: true)
        guard case .running(let math) = store.studyTimer else { return XCTFail("math running") }
        XCTAssertEqual(math.pageTag, "math")
        XCTAssertEqual(math.kind, .homework, "Option-click is the kind the last start was not")
        XCTAssertEqual(controller.pageTimerKind(for: "history", option: false), .homework, "now the last kind")
        XCTAssertEqual(store.sessions[history.id]?.endedAt, store.now)
        XCTAssertEqual(undo.undoActionName, "Start Timer")
        advance(store, by: 600)

        controller.pressPageTimer("math", option: false)
        XCTAssertEqual(store.studyTimer, .onBreak(StudyBreak(pageTag: "math", kind: .homework, since: store.now)))
        XCTAssertEqual(controller.pageTimerButton(for: "math"), .resume)
        XCTAssertEqual(controller.pageTimerButton(for: "history"), .start)
        advance(store, by: 60)

        controller.pressPageTimer("math", option: false)
        guard case .running(let resumed) = store.studyTimer else { return XCTFail("resumed") }
        XCTAssertEqual(resumed.kind, .homework, "Resume keeps the break's kind")
        XCTAssertEqual(undo.undoActionName, "Resume Timer")
        advance(store, by: 600)
        controller.pressPageTimer("math", option: false)
        controller.pressPageTimer("math", option: true)
        XCTAssertEqual(store.runningSession?.kind, .study, "Option-click on a Homework break starts Study")
        XCTAssertEqual(undo.undoActionName, "Start Timer")
    }

    /// Nothing happens from the button while Tick cannot take input.
    func testThePlayButtonWaitsWhileTickCannotTakeInput() {
        let store = makeStore()
        let controller = makeController(store)
        controller.isPersistenceReady = false
        controller.pressPageTimer("history", option: false)
        XCTAssertEqual(store.studyTimer, .idle)
    }

    // MARK: - A page's week total counts only its sessions

    /// The header's total is the page's own sessions inside this week, Monday to Sunday:
    /// the part of one from last week that ran past midnight into Monday, the other Mac's
    /// running one up to now, and none of another page's, unfiled time, or last week's.
    func testAPagesWeekTotalCountsOnlyItsSessions() {
        let store = makeStore()
        XCTAssertNotNil(store.createPage(tag: "history-2", title: nil))
        func session(_ tag: String?, _ start: Date, minutes: Double?, here: Bool = true) {
            store.upsertSession(StudySession(
                pageTag: tag, kind: .study, startedAt: start, endedAt: minutes.map { start + $0 * 60 },
                createdAt: start, updatedAt: start, timedHere: here))
        }
        XCTAssertNil(PageStudyTime.weekText(PageStudyTime.week(of: "history", in: store)), "no study, no total")

        session("history", AppFixtures.date(2026, 9, 21, 9), minutes: 60)          // Monday: 1h
        session("history", AppFixtures.date(2026, 9, 20, 23, 30), minutes: 60)    // Sunday night: 30m on Monday
        session("history", AppFixtures.date(2026, 9, 14, 9), minutes: 300)        // last week
        session("history", AppFixtures.now - 20 * 60, minutes: nil, here: false)  // the other Mac's, running
        session("math", AppFixtures.date(2026, 9, 21, 12), minutes: 120)
        session(nil, AppFixtures.date(2026, 9, 21, 15), minutes: 60)
        session("history-2", AppFixtures.date(2026, 9, 21, 18), minutes: 45)
        XCTAssertEqual(PageStudyTime.week(of: "history", in: store), (60 + 30 + 20) * 60)
        XCTAssertEqual(PageStudyTime.weekText(PageStudyTime.week(of: "history", in: store)), "1h 50m this week")
        XCTAssertEqual(PageStudyTime.weekText(PageStudyTime.week(of: "math", in: store)), "2h this week")
        XCTAssertEqual(PageStudyTime.weekText(PageStudyTime.week(of: "history-2", in: store)), "45m this week")

        // The running session counts live.
        advance(store, by: 10 * 60)
        XCTAssertEqual(PageStudyTime.weekText(PageStudyTime.week(of: "history", in: store)), "2h this week")
        // Next Monday, a new week.
        store.clock = FixedClock(now: AppFixtures.date(2026, 9, 28, 9), calendar: AppFixtures.calendar)
        XCTAssertEqual(PageStudyTime.week(of: "math", in: store), 0)
    }

    // MARK: - A break shows, and VoiceOver reaches what a click does

    /// On the page's own break the button is ringed, so a break reads apart from idle, and
    /// the header keeps its height to the pixel.
    func testABreakIsRingedAndTheHeaderKeepsItsSize() async throws {
        let store = makeStore()
        let controller = makeController(store)
        controller.perform(.show(.page("history")))
        let host = NSHostingView(rootView: PageHeaderView(controller: controller, tag: "history").frame(width: 420))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 60), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func pixels() async throws -> (height: CGFloat, png: Data) {
            await settle(host)
            window.setContentSize(host.fittingSize)
            await settle(host)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return (host.fittingSize.height, try XCTUnwrap(bitmap.representation(using: .png, properties: [:])))
        }
        let idle = try await pixels()
        store.startTimer(page: "history", kind: .study)
        advance(store, by: 600)
        store.pauseTimer()
        // Ten minutes this week now show, on the break and idle again alike.
        let onBreak = try await pixels()
        store.stopTimer()
        let idleAgain = try await pixels()
        XCTAssertEqual(controller.pageTimerButton(for: "history"), .start)
        XCTAssertEqual(idle.height, onBreak.height, "the same height on a break")
        XCTAssertEqual(idleAgain.height, onBreak.height)
        XCTAssertNotEqual(idleAgain.png, onBreak.png, "a break looks unlike idle")
        // A second break, after no more study this week, looks as the first.
        store.startTimer(page: "history", kind: .homework)
        store.pauseTimer()
        let again = try await pixels()
        XCTAssertEqual(controller.pageTimerButton(for: "history"), .resume)
        XCTAssertEqual(again.png, onBreak.png, "and the same on every break")
    }

    /// VoiceOver hears the running clock on the button itself, to the minute, and can start
    /// Homework, which a sighted user does with Option-click.
    func testVoiceOverHearsTheClockOnTheButtonAndCanStartHomework() {
        XCTAssertEqual(PageTimerButton.accessibilityValue(.pause, clock: 42 * 60 + 5), "42 minutes")
        XCTAssertEqual(PageTimerButton.accessibilityValue(.pause, clock: 27 * 60 + 39, countsDown: true), "27 minutes left",
                       "a timer's time left, as the menu bar says it")
        XCTAssertEqual(PageTimerButton.accessibilityValue(.start, clock: 0), "")
        // The header hands its button what it reads: a timer on the page, 17:21 in.
        do {
            let store = makeStore()
            let controller = makeController(store)
            controller.startStudy(StudySetup(pageTag: "history", kind: .study, mode: .timer, length: 45 * 60))
            advance(store, by: 17 * 60 + 21)
            let reading = PageStudyTime.timerReading(for: "history", in: controller)
            XCTAssertEqual(PageTimerButton.accessibilityValue(reading.role, clock: reading.clock, countsDown: reading.countsDown),
                           "27 minutes left", "the header's capsule says the time left, as the menu bar does")
        }
        XCTAssertEqual(PageTimerButton.accessibilityValue(.resume, clock: 0), "")
        XCTAssertEqual(PageTimerButton.optionAction(.homework), "Start Homework")
        XCTAssertEqual(PageTimerButton.optionAction(.study), "Start Study")
        // The action runs the Option-click path, which starts the other kind than the last,
        // Study before anything was started, on the page.
        let store = makeStore()
        let controller = makeController(store)
        XCTAssertEqual(controller.pageTimerKind(for: "history", option: true), .homework)
        controller.pressPageTimer("history", option: true)
        XCTAssertEqual(store.runningSession?.kind, .homework)
        XCTAssertEqual(store.runningSession?.pageTag, "history")
    }

    // MARK: - The live time redraws only itself

    /// While the page's session runs, its header's time redraws once a second, and the list
    /// never does.
    ///
    /// Two windows show the same page from the same store: one keeps to a ticker that beats
    /// once a second, the other to one that never beats. Every beat redraws the first,
    /// where the clock is shown, and never the second, so a beat writes nothing the list
    /// (or anything but the live time) reads. The end of the test proves the second window
    /// would have seen a change it reads.
    func testTheLiveTimeRedrawsItselfAndNeverTheList() async throws {
        let clock = SteppingClock(now: AppFixtures.now, calendar: AppFixtures.calendar)
        let rows = (0..<6).map { AppFixtures.task("chapter \($0) #history", sortKey: Double($0) * 1000) }
        let store = makeStore(clock: clock, tasks: rows)
        let scheduler = TickScheduler()
        let ticking = makeController(store, scheduler: scheduler)
        let still = makeController(store)
        ticking.perform(.show(.page("history")))
        ticking.studyTicker.start()
        store.startTimer(page: "history", kind: .study)

        func mount(_ controller: AppController) -> (CountingHostingView<some View>, NSWindow) {
            let host = CountingHostingView(rootView: RootContent(controller: controller).frame(width: 420, height: 640))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            return (host, window)
        }
        let (live, liveWindow) = mount(ticking)
        let (list, listWindow) = mount(still)
        defer {
            liveWindow.close()
            listWindow.close()
        }
        await settle(live)
        await settle(list)
        let (liveLayouts, listLayouts) = (live.layouts, list.layouts)

        for _ in 0..<60 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            await settle(live)
            await settle(list)
        }
        XCTAssertGreaterThanOrEqual(live.layouts - liveLayouts, 60, "the live time redrew with every beat")
        XCTAssertEqual(list.layouts, listLayouts, "nothing else redrew for the clock")

        store.selectedTaskID = rows[2].id
        await settle(list)
        XCTAssertGreaterThan(list.layouts, listLayouts, "a change the list reads redraws it")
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

    // MARK: - Window tabbing

    /// Tick turns window tabbing off before its window opens, so AppKit never puts View ▸
    /// Show Tab Bar, which would take `Shift-Cmd-T`, in its menus.
    func testWindowTabbingIsOffSoShiftCommandTIsTheTimers() {
        let before = NSWindow.allowsAutomaticWindowTabbing
        defer { NSWindow.allowsAutomaticWindowTabbing = before }
        NSWindow.allowsAutomaticWindowTabbing = true
        TickAppDelegate().applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        XCTAssertFalse(NSWindow.allowsAutomaticWindowTabbing)
    }
}
