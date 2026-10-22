import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The study timer in the menu bar: its label idle, running and on a break; a menu that
/// offers exactly the actions the timer's state allows, each through the timer's intents
/// with no window open; and a label that ticks once a second without redrawing the window.
///
/// No item is ever put in the real menu bar: the timer draws on a plain button. Every
/// clock is injected and every tick is run by hand; nothing waits for real time to pass.
@MainActor
final class MenuBarTimerTests: XCTestCase {
    /// The store holds its undo manager weakly; the test keeps it.
    private let undo: UndoManager = {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }()

    private func makeStore(clock: any TickClock = AppFixtures.clock, pages: [String] = ["history", "math"]) -> TaskStore {
        let store = TaskStore(clock: clock)
        store.undoManager = undo
        store.lastSeenAt = AppFixtures.now
        for tag in pages {
            XCTAssertNotNil(store.createPage(tag: tag, title: nil))
        }
        undo.removeAllActions()
        return store
    }

    private func makeTimer(
        _ store: TaskStore, flavor: AppFlavor = .standard, scheduler: TickScheduler = TickScheduler(),
        activity: RecordingActivity = RecordingActivity(), notifications: NotificationCenter = NotificationCenter(),
        button: NSButton = NSButton(), notifier: RecordingNotifier = RecordingNotifier(), sound: RecordingSound = RecordingSound()
    ) -> (MenuBarTimer, AppController) {
        // A menu item's action is sent through the application, which must exist.
        _ = NSApplication.shared
        let ticker = StudyTicker(store: store, scheduler: scheduler, activity: activity, notifications: notifications)
        let controller = AppController(store: store, studyTicker: ticker, studyNotifier: notifier, studySound: sound)
        let timer = MenuBarTimer(controller: controller, flavor: flavor, button: button)
        timer.start()
        return (timer, controller)
    }

    private func advance(_ store: TaskStore, by interval: TimeInterval) {
        guard let clock = store.clock as? FixedClock else { return XCTFail("a fixed clock") }
        store.clock = clock.advanced(by: interval)
    }

    /// Let observation's re-read, which hops to the next turn of the main actor, run.
    private func settle() async {
        for _ in 0..<4 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    // MARK: - The menu offers exactly the actions the state allows

    private enum State: CaseIterable {
        case idle, running, onBreak
    }

    private func put(_ store: TaskStore, in state: State) {
        switch state {
        case .idle:
            break
        case .running:
            store.startTimer(page: "history", kind: .study)
            advance(store, by: 600)
        case .onBreak:
            store.startTimer(page: "math", kind: .homework)
            advance(store, by: 600)
            store.pauseTimer()
            advance(store, by: 120)
        }
        undo.removeAllActions()
    }

    /// Every action the menu could ever hold, for the pages there are.
    private func candidates(_ store: TaskStore) -> [MenuBarAction] {
        let classes = store.sidebarPages().map { Optional($0.tag) } + [nil]
        return [.pause, .resume, .stop, .startSetup] + classes.flatMap { page in
            StudySession.Kind.allCases.map { MenuBarAction.start(page: page, kind: $0) }
        }
    }

    /// The oracle, independent of the menu: an action is allowed when its intent, run on
    /// the store, does something, which it records as an undo step. Undone at once, so the
    /// next candidate starts from the same state. `Open Study…` changes no timer and is
    /// always offered.
    private func allowed(_ store: TaskStore) -> Set<MenuBarAction> {
        var allowed: Set<MenuBarAction> = [.openStudy]
        for action in candidates(store) {
            let before = store.studyTimer
            let setup = store.studySetup
            switch action {
            case .pause: store.pauseTimer()
            case .resume: store.resumeTimer()
            case .stop: store.stopTimer()
            case .start(let page, let kind): store.startTimer(page: page, kind: kind)
            // The card's setup starts only while nothing runs, as `Return` on the card.
            case .startSetup: if store.studyTimer == .idle { store.startStudy(store.studySetup) }
            case .openStudy: break
            }
            store.studySetup = setup
            guard undo.canUndo else { continue }
            allowed.insert(action)
            undo.undo()
            undo.removeAllActions()
            XCTAssertEqual(store.studyTimer, before, "undo puts the state back for the next candidate")
        }
        return allowed
    }

    func testTheMenuOffersExactlyTheActionsTheStateAllows() {
        for state in State.allCases {
            let store = makeStore()
            put(store, in: state)
            let (timer, _) = makeTimer(store)
            let offered = MenuBarMenu.offered(timer.entries)
            XCTAssertEqual(offered, allowed(store), "\(state)")
            XCTAssertEqual(offered.contains(.pause), state == .running, "Pause only while running")
            XCTAssertEqual(offered.contains(.resume), state == .onBreak, "Resume only on a break")
            XCTAssertEqual(offered.contains(.stop), state != .idle, "Stop while running or on a break")
            XCTAssertEqual(offered.contains(.startSetup), state == .idle, "the remembered setup only while idle")
            XCTAssertTrue(offered.contains(.openStudy), "Open Study… always")
            XCTAssertEqual(offered.subtracting([.pause, .resume, .stop, .startSetup, .openStudy]).count, 3 * 2,
                           "every class, as both kinds, always")
        }
    }

    /// While Tick cannot take input, as while its saved sessions load, nothing in the menu
    /// acts, and a choice made anyway changes nothing.
    func testNothingInTheMenuActsWhileTickCannotTakeInput() throws {
        let store = makeStore()
        put(store, in: .running)
        let (timer, controller) = makeTimer(store)
        controller.isPersistenceReady = false
        XCTAssertEqual(MenuBarMenu.offered(timer.entries), [])
        timer.rebuildMenu()
        XCTAssertFalse(enabledItems(in: timer.menu).contains { $0.representedObject != nil }, "every choice is disabled")
        let before = store.studyTimer
        timer.perform(.stop)
        XCTAssertEqual(store.studyTimer, before)
    }

    private func enabledItems(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in
            (item.isEnabled ? [item] : []) + (item.submenu.map(enabledItems(in:)) ?? [])
        }
    }

    /// Every choice runs the timer's intent through the real menu items, with no window
    /// open at all: the test process has none.
    func testEveryChoiceRunsItsIntentWithTheWindowClosed() throws {
        let store = makeStore()
        let (timer, _) = makeTimer(store)

        func choose(_ path: String...) throws {
            timer.rebuildMenu()
            var menu: NSMenu = timer.menu
            for (step, title) in path.enumerated() {
                let index = menu.indexOfItem(withTitle: title)
                XCTAssertGreaterThanOrEqual(index, 0, "\(title) in \(menu.items.map(\.title))")
                guard index >= 0 else { return }
                if step == path.count - 1 {
                    XCTAssertTrue(menu.items[index].isEnabled, title)
                    menu.performActionForItem(at: index)
                } else {
                    menu = try XCTUnwrap(menu.items[index].submenu)
                }
            }
        }

        try choose("Start Study", "History")
        guard case .running(let history) = store.studyTimer else { return XCTFail("running") }
        XCTAssertEqual(history.pageTag, "history")
        XCTAssertEqual(history.kind, .study)
        XCTAssertEqual(undo.undoActionName, "Start Timer", "one undo step, as from the window")
        advance(store, by: 600)

        try choose("Pause")
        XCTAssertEqual(store.studyTimer, .onBreak(StudyBreak(pageTag: "history", kind: .study, since: store.now)))
        advance(store, by: 60)
        try choose("Resume")
        guard case .running(let resumed) = store.studyTimer else { return XCTFail("running again") }
        XCTAssertEqual(resumed.pageTag, "history")
        advance(store, by: 600)
        try choose("Stop")
        XCTAssertEqual(store.studyTimer, .idle)
        XCTAssertEqual(store.sessions.count, 2)

        try choose("Start Homework", "No class")
        guard case .running(let unfiled) = store.studyTimer else { return XCTFail("running with no class") }
        XCTAssertNil(unfiled.pageTag)
        XCTAssertEqual(unfiled.kind, .homework)
    }

    // MARK: - The quick start card from the menu bar

    /// Idle, the menu's first item names the card's remembered setup and starts it, through
    /// the one path every start takes, which asks to post notifications the first time a
    /// timer starts; a class whose page has gone is named and started as No class; at
    /// `Done` the item is back for the next.
    func testTheIdleMenusFirstItemStartsTheRememberedSetupAndNamesIt() throws {
        let store = makeStore()
        store.renamePage("math", to: "Chem")
        let notifier = RecordingNotifier()
        let (timer, _) = makeTimer(store, notifier: notifier)
        store.studySetup = StudySetup(pageTag: "math", kind: .homework, mode: .timer, length: 45 * 60)
        XCTAssertEqual(timer.entries.first, .action("Start Chem Homework · 45 min", .startSetup, enabled: true))

        timer.rebuildMenu()
        XCTAssertEqual(timer.menu.items.first?.title, "Start Chem Homework · 45 min")
        timer.menu.performActionForItem(at: 0)
        guard case .running(let session) = store.studyTimer else { return XCTFail("started from the menu") }
        XCTAssertEqual(session.pageTag, "math")
        XCTAssertEqual(session.kind, .homework)
        XCTAssertEqual(store.currentStudyRun?.countdown, 45 * 60)
        XCTAssertEqual(notifier.asks, 1, "asked as the card asks")
        XCTAssertFalse(MenuBarMenu.offered(timer.entries).contains(.startSetup), "running: Pause and Stop instead")

        advance(store, by: 46 * 60)
        timer.tick()
        XCTAssertEqual(store.sessions[session.id]?.endedAt, session.startedAt + 45 * 60)
        XCTAssertEqual(timer.entries.first, .action("Start Chem Homework · 45 min", .startSetup, enabled: true), "Done: ready again")
        timer.perform(.startSetup)
        XCTAssertEqual(notifier.asks, 1, "asked once a launch")
        store.stopTimer()

        store.studySetup = StudySetup(pageTag: "history", kind: .study, mode: .stopwatch, length: 45 * 60)
        XCTAssertEqual(timer.entries.first, .action("Start History Study · Stopwatch", .startSetup, enabled: true))
        store.studySetup = StudySetup(pageTag: "gone", kind: .homework, mode: .timer, length: 75 * 60)
        XCTAssertEqual(timer.entries.first, .action("Start Homework · 1 hr 15 min", .startSetup, enabled: true))
        timer.perform(.startSetup)
        XCTAssertNil(store.runningSession?.pageTag)
    }

    /// The label counts a timer down, its time left whole seconds rounded up, and a
    /// stopwatch up, the run's total across its breaks, as the card does; a page's running
    /// capsule shows the same time.
    func testTheClockShowsTheTimeLeftForATimerAndTheRunTotalForAStopwatch() {
        let store = makeStore()
        let (timer, controller) = makeTimer(store)
        controller.startStopwatch(page: "history", kind: .study)
        advance(store, by: 10 * 60 + 5)
        store.pauseTimer()
        advance(store, by: 3 * 60)
        timer.tick()
        XCTAssertEqual(timer.label?.text, "Break 3:00")
        store.resumeTimer()
        advance(store, by: 2 * 60)
        timer.tick()
        XCTAssertEqual(timer.label?.text, "12:05", "the stopwatch's run total")
        XCTAssertEqual(MenuBarLabel.running(in: store)?.time, 12 * 60 + 5, "as a page's capsule shows it")
        store.stopTimer()

        store.studySetup = StudySetup(pageTag: "math", kind: .homework, mode: .timer, length: 45 * 60)
        controller.startStudySetup()
        advance(store, by: 0.4)
        timer.tick()
        XCTAssertEqual(timer.label?.text, "45:00", "a second shows until it has gone")
        advance(store, by: 17 * 60 + 21 - 0.4)
        timer.tick()
        XCTAssertEqual(timer.label?.text, "27:39", "the time left")
        XCTAssertEqual(timer.label?.countsDown, true)
        XCTAssertEqual(timer.button.accessibilityLabel(), "Tick study timer, timing, 27 minutes left")
        store.pauseTimer()
        advance(store, by: 5 * 60)
        store.resumeTimer()
        advance(store, by: 60)
        timer.tick()
        XCTAssertEqual(timer.label?.text, "26:39", "a break uses none of it")
    }

    /// A timer reaching zero with the window closed, the menu bar's beat alone running,
    /// ends its session at zero, plays the sound and posts the notification once, and the
    /// label goes back to idle.
    func testATimerReachingZeroWithTheWindowClosedEndsItsSessionAtZero() async throws {
        let clock = SteppingClock(now: AppFixtures.now, calendar: AppFixtures.calendar)
        let store = makeStore(clock: clock)
        let scheduler = TickScheduler()
        let sound = RecordingSound()
        let notifier = RecordingNotifier()
        let (timer, _) = makeTimer(store, scheduler: scheduler, notifier: notifier, sound: sound)
        store.studySetup = StudySetup(pageTag: nil, kind: .study, mode: .timer, length: 25 * 60)
        timer.perform(.startSetup)
        let session = try XCTUnwrap(store.runningSession)
        await settle()
        var beats = 0
        while store.studyTimer != .idle, beats < 2_000 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            beats += 1
        }
        XCTAssertEqual(beats, 1_500, "a beat for each second of the countdown")
        XCTAssertEqual(store.sessions[session.id]?.endedAt, session.startedAt + 25 * 60)
        XCTAssertEqual(timer.label?.state, .idle)
        XCTAssertEqual(sound.plays, 1)
        XCTAssertEqual(notifier.posted, ["25 min of study done"])
    }

    /// A stopwatch run of 20 minutes, stopped, then a timer started from the menu's first
    /// item and run to zero: `Cmd-Z` keeps both runs' sessions and the timer's `Done`, and
    /// undoes the task edit made before them.
    func testCmdZAfterAMenuTimersZeroKeepsTheRunBeforeIt() throws {
        let store = makeStore()
        let (timer, controller) = makeTimer(store)
        let task = store.add(title: "read chapter 5")
        controller.startStopwatch(page: "history", kind: .study)
        let first = try XCTUnwrap(store.runningSession)
        advance(store, by: 20 * 60)
        timer.perform(.stop)
        store.studySetup = StudySetup(pageTag: "math", kind: .homework, mode: .timer, length: 25 * 60)
        timer.perform(.startSetup)
        let second = try XCTUnwrap(store.runningSession)
        advance(store, by: 30 * 60)
        timer.tick()
        let recorded = store.sessions
        XCTAssertEqual(recorded[first.id]?.length(now: store.now), 20 * 60)
        XCTAssertEqual(recorded[second.id]?.length(now: store.now), 25 * 60)

        store.undo()
        XCTAssertNil(store.task(id: task.id), "Cmd-Z undoes the task edit before the runs")
        XCTAssertEqual(store.sessions, recorded)
        XCTAssertEqual(controller.studyCardPhase, .done)
        XCTAssertFalse(undo.canUndo)
    }

    /// `Open Study…` is always offered and shows the Study view with its card ready; the
    /// app hands in its own, which also brings the window back.
    func testOpenStudyShowsTheCard() {
        let store = makeStore()
        let (timer, controller) = makeTimer(store)
        controller.perform(.show(.inbox))
        timer.perform(.openStudy)
        XCTAssertEqual(store.destination, .study)
        XCTAssertEqual(store.focus, .browsing, "Return reaches the card")
        var opened = 0
        let own = MenuBarTimer(controller: controller, flavor: .standard, button: NSButton(), openStudy: { opened += 1 })
        own.perform(.openStudy)
        XCTAssertEqual(opened, 1)
    }

    /// The app's own `Open Study…`, its environment's window closed: it asks the scene to
    /// open the window again, as a Dock click and Quick Capture do, and shows the Study view.
    /// What proves the window then shows is SwiftUI's `openWindow`, which only a running app
    /// has; a counter stands in for it, and the environment's windows are none, whatever
    /// windows other tests leave open in the process.
    func testOpenStudyWithTheWindowClosedAsksTheSceneToOpenItOnTheStudyView() async throws {
        let environment = AppEnvironment(openDatabase: { try TaskDatabase.inMemory() }, session: nil)
        await environment.load()
        var reopened = 0
        environment.openMainWindow = { reopened += 1 }
        environment.controller.perform(.show(.inbox))
        environment.openStudy(among: [])
        XCTAssertEqual(reopened, 1, "the closed window is opened again")
        XCTAssertEqual(environment.store.destination, .study)
        XCTAssertEqual(environment.store.focus, .browsing, "Return reaches the card")
    }

    // MARK: - What the menu says

    func testTheMenuNamesTheRunningClassAndKind() {
        let store = makeStore()
        store.renamePage("history", to: "World History")
        let (timer, _) = makeTimer(store)
        XCTAssertEqual(Array(timer.entries.prefix(3)), [
            .action("Start Study · Stopwatch", .startSetup, enabled: true),
            .separator,
            .submenu("Start Study", classes(store, .study)),
        ], "idle: the remembered setup, then Start")
        XCTAssertEqual(timer.entries.last, .action("Open Study…", .openStudy, enabled: true))

        store.startTimer(page: "history", kind: .study)
        XCTAssertEqual(Array(timer.entries.prefix(4)), [
            .status("World History · Study"),
            .action("Pause", .pause, enabled: true),
            .action("Stop", .stop, enabled: true),
            .separator,
        ])
        advance(store, by: 600)
        store.pauseTimer()
        XCTAssertEqual(Array(timer.entries.prefix(3)), [
            .status("World History · Study"),
            .action("Resume", .resume, enabled: true),
            .action("Stop", .stop, enabled: true),
        ])
        store.startTimer(page: nil, kind: .homework)
        XCTAssertEqual(timer.entries.first, .status("No class · Homework"))
    }

    private func classes(_ store: TaskStore, _ kind: StudySession.Kind) -> [MenuBarMenu.Entry] {
        store.sidebarPages().map { .action($0.displayName, .start(page: $0.tag, kind: kind), enabled: true) }
            + [.separator, .action("No class", .start(page: nil, kind: kind), enabled: true)]
    }

    /// Start lists the pages timed most recently first, then all the others, then No class.
    func testStartListsRecentClassesFirstThenTheOthersThenNoClass() {
        let store = makeStore(pages: ["art", "chem", "history", "math"])
        store.startTimer(page: "math", kind: .study)
        advance(store, by: 600)
        store.startTimer(page: "chem", kind: .homework)
        advance(store, by: 600)
        store.stopTimer()
        let (timer, _) = makeTimer(store)
        let submenus = timer.entries.compactMap { entry -> (String, [MenuBarMenu.Entry])? in
            guard case .submenu(let title, let entries) = entry else { return nil }
            return (title, entries)
        }
        XCTAssertEqual(submenus.map(\.0), ["Start Study", "Start Homework"])
        XCTAssertEqual(submenus.first?.1.map(\.title), ["Chem", "Math", "-", "Art", "History", "-", "No class"])
    }

    /// The preview's item and menu say `Tick Preview`, so the two are never taken for one
    /// another; Tick's own say `Tick`.
    func testThePreviewsItemAndMenuSayTickPreview() {
        let store = makeStore()
        let (preview, _) = makeTimer(store, flavor: .preview)
        XCTAssertEqual(preview.entries.first, .header("Tick Preview"))
        XCTAssertEqual(preview.button.toolTip, "Tick Preview study timer")
        XCTAssertEqual(preview.button.image?.accessibilityDescription, "Tick Preview study timer")
        XCTAssertTrue(preview.button.accessibilityLabel()?.hasPrefix("Tick Preview study timer") ?? false)

        let (tick, _) = makeTimer(makeStore())
        XCTAssertFalse(tick.entries.contains { if case .header = $0 { true } else { false } })
        XCTAssertEqual(tick.button.toolTip, "Tick study timer")
    }

    // MARK: - The label

    func testTheLabelIsAQuietClockWhileIdleTheTimeWhileRunningAndTheBreakOnABreak() {
        let store = makeStore()
        let scheduler = TickScheduler()
        let (timer, _) = makeTimer(store, scheduler: scheduler)
        XCTAssertEqual(timer.label, MenuBarLabel(.idle, now: store.now))
        XCTAssertEqual(timer.button.title, "")
        XCTAssertEqual(timer.button.image?.isTemplate, true, "the menu bar draws it in its own quiet colour")
        XCTAssertFalse(scheduler.hasPending, "nothing ticks while idle")

        store.startTimer(page: "history", kind: .study)
        timer.tick()
        XCTAssertEqual(timer.button.title, "0:00")
        XCTAssertTrue(timer.button.image === MenuBarLabel.dot, "the accent dot leads the time")
        XCTAssertEqual(timer.button.image?.isTemplate, false, "the dot keeps the accent colour")
        XCTAssertEqual(timer.button.font, MenuBarLabel.font)
        XCTAssertTrue(hasMonospacedDigits(MenuBarLabel.font), "digits never jiggle")

        advance(store, by: 42)
        timer.tick()
        XCTAssertEqual(timer.button.title, "0:42")
        advance(store, by: 3_900)
        timer.tick()
        XCTAssertEqual(timer.button.title, "1:05:42")

        store.pauseTimer()
        advance(store, by: 310)
        timer.tick()
        XCTAssertEqual(timer.button.title, "Break 5:10")
        XCTAssertNil(timer.button.image)

        store.stopTimer()
        timer.tick()
        XCTAssertEqual(timer.button.title, "")
        XCTAssertNotNil(timer.button.image)
    }

    /// Every digit of the label's font is as wide as every other.
    private func hasMonospacedDigits(_ font: NSFont) -> Bool {
        let widths = Set("0123456789".map { NSAttributedString(string: String($0), attributes: [.font: font]).size().width })
        return widths.count == 1
    }

    /// The next tick lands just past the next whole second, so the clock never skips one.
    func testTheNextTickLandsJustPastTheNextSecond() throws {
        let start = AppFixtures.now
        let session = StudySession(kind: .study, startedAt: start, createdAt: start, updatedAt: start, timedHere: true)
        XCTAssertNil(StudyTicker.untilNextBeat(of: .idle, now: start))
        XCTAssertEqual(try XCTUnwrap(StudyTicker.untilNextBeat(of: .running(session), now: start)), 1.01, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(StudyTicker.untilNextBeat(of: .running(session), now: start + 41.75)), 0.26, accuracy: 1e-6)
        let onBreak = StudyBreak(pageTag: nil, kind: .study, since: start)
        XCTAssertEqual(try XCTUnwrap(StudyTicker.untilNextBeat(of: .onBreak(onBreak), now: start + 0.5)), 0.51, accuracy: 1e-6)
    }

    /// The slice's rule: over a simulated minute the label changes once a second, and the
    /// window, mounted beside it, redraws only when the sidebar's Study row, which counts
    /// today's study to the minute, changes what it says: as the session's first second
    /// shows `<1m`, and as its first minute shows `1m`.
    ///
    /// The window's redraws are counted as layout passes of its hosting view, which SwiftUI
    /// asks for whenever anything the window reads changes; the end of the test proves the
    /// count would have seen one. The clock is a reference the test moves, so moving it
    /// writes nothing the window reads either.
    func testTheLabelTicksOnceASecondWithoutRedrawingTheWindow() async throws {
        let clock = SteppingClock(now: AppFixtures.now, calendar: AppFixtures.calendar)
        let store = makeStore(clock: clock)
        store.add(title: "read chapter 5 #history", dueAt: AppFixtures.date(2026, 9, 22))
        let scheduler = TickScheduler()
        let (timer, controller) = makeTimer(store, scheduler: scheduler)
        store.startTimer(page: "history", kind: .study)
        await settle()
        XCTAssertEqual(timer.button.title, "0:00")

        let host = CountingHostingView(rootView: RootContent(controller: controller).frame(width: 420, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        await settle(host)

        var titles: [String] = []
        var redrawn: [Int] = []
        var counted: [Int] = []
        var count = StudySidebarRow.count(store.studyTime(in: .day(containing: store.now)))
        var last = host.layouts
        for second in 1...60 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            XCTAssertLessThanOrEqual(delay, .milliseconds(1_010), "never more than a second away")
            XCTAssertGreaterThan(delay, .zero)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            titles.append(timer.button.title)
            await settle(host)
            if host.layouts != last { redrawn.append(second) }
            last = host.layouts
            let now = StudySidebarRow.count(store.studyTime(in: .day(containing: store.now)))
            if now != count { counted.append(second) }
            count = now
        }
        XCTAssertEqual(titles, (1...60).map { StudyTime.clock(TimeInterval($0)) }, "one change a second, none skipped")
        XCTAssertEqual(counted, [1, 60], "the Study row's count says <1m, then 1m")
        XCTAssertEqual(redrawn, counted, "the window redrew only as the Study row's count changed")
        XCTAssertEqual(count, "1m")
        let layouts = host.layouts

        // The count sees a redraw when something the window reads changes.
        store.selectedTaskID = store.tasks.first?.id
        await settle(host)
        XCTAssertGreaterThan(host.layouts, layouts, "a change the window reads redraws it")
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

    /// The label hears the timer change from anywhere, the window included, and stops
    /// ticking once the timer is idle.
    func testTheLabelHearsTheTimerChangeWhereverItChanges() async throws {
        let store = makeStore()
        let scheduler = TickScheduler()
        let (timer, _) = makeTimer(store, scheduler: scheduler)
        store.startTimer(page: "history", kind: .study)
        await settle()
        XCTAssertEqual(timer.label, MenuBarLabel(store.studyTimer, now: store.now))
        XCTAssertEqual(timer.button.title, "0:00")
        XCTAssertTrue(scheduler.hasPending)

        undo.undo()
        await settle()
        XCTAssertEqual(timer.label, MenuBarLabel(.idle, now: store.now))
        scheduler.runPending()
        XCTAssertFalse(scheduler.hasPending, "idle again, so nothing more ticks")
    }

    /// The slice 1 review: after the clock is set, the label never shows a time before the
    /// store has followed it, whether the tick or the clock-change notification comes first.
    func testTheLabelFollowsAClockThatWasSetBeforeItShowsTheTime() async throws {
        let clock = SteppingClock(now: AppFixtures.now, calendar: AppFixtures.calendar)
        let store = makeStore(clock: clock)
        let scheduler = TickScheduler()
        let (timer, _) = makeTimer(store, scheduler: scheduler)
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
        clock.advance(by: 600)
        timer.tick()
        XCTAssertEqual(timer.button.title, "10:00")

        // The clock is set back an hour, behind the start; the tick comes before the
        // notification does.
        clock.setTime(by: -3_600)
        clock.advance(by: 1)
        timer.tick()
        XCTAssertEqual(timer.button.title, "10:01", "the time that really passed, not 0:00")
        XCTAssertEqual(store.runningSession?.startedAt, started.startedAt.addingTimeInterval(-3_600))

        // Set forward a day; before any notification, the other Mac's session arrives,
        // and the label hears the sessions change.
        clock.setTime(by: 86_400)
        let theirs = StudySession(pageTag: "math", kind: .homework, startedAt: clock.now, createdAt: clock.now, updatedAt: clock.now)
        store.upsertSession(theirs)
        await settle()
        XCTAssertEqual(timer.button.title, "10:01", "not a day more")
        XCTAssertEqual(store.runningSession?.startedAt, started.startedAt.addingTimeInterval(86_400 - 3_600))

        // The notification, when it comes, finds nothing more to follow.
        store.rollDayForwardIfNeeded()
        timer.tick()
        XCTAssertEqual(timer.button.title, "10:01")
    }

    /// As the clock ticks, the timer is noted as seen once a minute, for a crash.
    func testTheTickNotesTheTimerSeenOnceAMinute() throws {
        let clock = SteppingClock(now: AppFixtures.now, calendar: AppFixtures.calendar)
        let remembered = RememberedSession()
        let store = TaskStore(clock: clock, session: remembered)
        let scheduler = TickScheduler()
        let (timer, _) = makeTimer(store, scheduler: scheduler)
        let started = try XCTUnwrap(store.startTimer(page: nil, kind: .study))
        for _ in 0..<125 {
            clock.advance(by: 1)
            timer.tick()
        }
        XCTAssertEqual(remembered.timerSeen, TimerSeen(sessionID: started.id, at: AppFixtures.now.addingTimeInterval(121)))
    }

    // MARK: - The slice 2 review

    /// macOS may nap a Tick with no window in front and gather its tick into a wake-up
    /// seconds later; the timer holds a process activity against both exactly while it runs
    /// or is on a break, and lets go while idle.
    func testTheActivityIsHeldExactlyWhileRunningOrOnABreak() async throws {
        let store = makeStore()
        let activity = RecordingActivity()
        let scheduler = TickScheduler()
        let (timer, controller) = makeTimer(store, scheduler: scheduler, activity: activity)
        let ticker = controller.studyTicker
        func expect(held: Bool, begins: Int, _ message: String) async {
            await settle()
            XCTAssertEqual(activity.isHeld, held, message)
            XCTAssertEqual(ticker.holdsActivity, held, message)
            XCTAssertEqual(activity.begins, begins, message)
        }
        await expect(held: false, begins: 0, "idle: nothing held")

        store.startTimer(page: "history", kind: .study)
        await expect(held: true, begins: 1, "running")
        for _ in 0..<5 {
            advance(store, by: 1)
            timer.tick()
        }
        await expect(held: true, begins: 1, "held once, not once a tick")
        advance(store, by: 600)
        store.pauseTimer()
        await expect(held: true, begins: 1, "on a break the label still ticks")
        store.resumeTimer()
        await expect(held: true, begins: 1, "running again")
        advance(store, by: 600)
        store.stopTimer()
        await expect(held: false, begins: 1, "idle again")
        XCTAssertEqual(activity.ends, 1)
        undo.undo()
        await expect(held: true, begins: 2, "an undo of Stop runs the timer again")
        // The other Mac's session never makes this Mac's timer run.
        store.stopTimer()
        let theirs = StudySession(pageTag: "math", kind: .study, startedAt: store.now, createdAt: store.now, updatedAt: store.now)
        store.upsertSession(theirs)
        await expect(held: false, begins: 2, "the other Mac's session is that Mac's")
    }

    /// Stopping from a break lets the activity go, as stopping a running session does.
    func testStoppingABreakLetsTheActivityGo() async throws {
        let store = makeStore()
        let activity = RecordingActivity()
        let (_, controller) = makeTimer(store, activity: activity)
        store.startTimer(page: "history", kind: .study)
        advance(store, by: 600)
        store.pauseTimer()
        await settle()
        XCTAssertTrue(activity.isHeld, "held on the break")
        store.stopTimer()
        await settle()
        XCTAssertFalse(activity.isHeld, "let go once the break is stopped")
        XCTAssertFalse(controller.studyTicker.holdsActivity)
        XCTAssertEqual(activity.ends, 1)
    }

    /// The other Mac deleting the session this Mac is timing leaves the timer idle here,
    /// and the activity goes with it.
    func testARemoteDeleteOfTheRunningSessionLetsTheActivityGo() async throws {
        let container = try makeTemporaryCloudDrive(for: self)
        let root = container.appendingPathComponent("Tick Sync", isDirectory: true)
        let a = try await makeSyncingStore("mac-a", root: root, container: container)
        let b = try await makeSyncingStore("mac-b", root: root, container: container)
        let activity = RecordingActivity()
        let ticker = StudyTicker(store: a.environment.store, scheduler: TickScheduler(), activity: activity,
                                 notifications: NotificationCenter())
        ticker.start()
        let session = try XCTUnwrap(a.environment.store.startTimer(page: nil, kind: .study))
        await settle()
        XCTAssertTrue(activity.isHeld)
        await a.publish()
        await b.folderChanged()
        XCTAssertNotNil(b.environment.store.sessions[session.id], "B has A's running session")

        b.environment.store.deleteSession(session.id)
        await b.publish()
        await a.folderChanged()
        await settle()
        XCTAssertNil(a.environment.store.sessions[session.id], "A took the delete")
        XCTAssertEqual(a.environment.store.studyTimer, .idle)
        XCTAssertFalse(activity.isHeld, "and let the activity go")
        XCTAssertFalse(ticker.holdsActivity)
    }

    /// A break kept from before a quit is recovered at launch, holds the activity as soon
    /// as the ticker starts, and lets it go when stopped.
    func testABreakRecoveredAtLaunchHoldsTheActivityUntilStopped() async throws {
        let remembered = RememberedSession()
        remembered.studyBreak = StudyBreak(pageTag: "history", kind: .homework, since: AppFixtures.now.addingTimeInterval(-300))
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: AppFixtures.clock, database: database, writeQueue: WriteQueue(database: database),
                              session: remembered)
        store.undoManager = undo
        try await store.load()
        XCTAssertEqual(store.studyTimer, .onBreak(StudyBreak(pageTag: "history", kind: .homework,
                                                             since: AppFixtures.now.addingTimeInterval(-300))))
        let activity = RecordingActivity()
        let ticker = StudyTicker(store: store, scheduler: TickScheduler(), activity: activity, notifications: NotificationCenter())
        ticker.start()
        await settle()
        XCTAssertTrue(activity.isHeld, "the recovered break holds it")
        store.stopTimer()
        await settle()
        XCTAssertFalse(activity.isHeld, "and Stop lets it go")
        XCTAssertNil(remembered.studyBreak)
    }

    /// One Mac running the real app wiring over a shared sync folder, for a change that
    /// arrives from the other Mac.
    @MainActor
    private struct SyncingStore {
        let environment: AppEnvironment
        let scheduler: SyncAppWiringTests.ManualScheduler
        let watcher: SyncAppWiringTests.ManualWatcher

        func publish() async {
            scheduler.runPending()
            await environment.syncRunner?.idle()
        }

        func folderChanged() async {
            watcher.fire()
            await environment.syncRunner?.idle()
            try? await environment.store.flush()
        }
    }

    private func makeSyncingStore(_ name: String, root: URL, container: URL) async throws -> SyncingStore {
        let scheduler = SyncAppWiringTests.ManualScheduler()
        let watcher = SyncAppWiringTests.ManualWatcher()
        let databaseURL = container.appendingPathComponent("\(name)/tasks.sqlite")
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let configuration = try XCTUnwrap(AppSyncConfiguration.make(
            root: root, databaseURL: databaseURL, hardware: "hardware-\(name)", name: name, today: AppFixtures.now,
            makeWatcher: { _ in watcher }, scheduler: scheduler, quitTimer: SyncAppWiringTests.ManualScheduler()))
        let environment = AppEnvironment(openDatabase: { try TaskDatabase.open(at: databaseURL) }, session: nil, sync: configuration)
        environment.store.clock = AppFixtures.clock
        environment.store.lastSeenAt = AppFixtures.now
        environment.undoManager.groupsByEvent = false
        await environment.load()
        await environment.syncStarted()
        await environment.syncRunner?.idle()
        return SyncingStore(environment: environment, scheduler: scheduler, watcher: watcher)
    }

    /// When the Mac's clock is set, the label follows it at once, rather than showing the
    /// wrong time until the next tick.
    func testAClockSetIsFollowedAndShownAtOnce() async throws {
        let clock = SteppingClock(now: AppFixtures.now, calendar: AppFixtures.calendar)
        let store = makeStore(clock: clock)
        let scheduler = TickScheduler()
        let notifications = NotificationCenter()
        let (timer, _) = makeTimer(store, scheduler: scheduler, notifications: notifications)
        let started = try XCTUnwrap(store.startTimer(page: "history", kind: .study))
        await settle()
        clock.advance(by: 600)
        timer.tick()
        XCTAssertEqual(timer.button.title, "10:00")

        clock.setTime(by: -3_600)
        let pending = scheduler.delays.count
        notifications.post(name: .NSSystemClockDidChange, object: nil)
        XCTAssertEqual(store.runningSession?.startedAt, started.startedAt.addingTimeInterval(-3_600), "followed")
        XCTAssertEqual(timer.button.title, "10:00", "shown with no tick")
        XCTAssertEqual(scheduler.delays.count, pending + 1, "and the next tick is scheduled from the new clock")
    }

    /// VoiceOver hears the timer to the minute, and its words are written only when the
    /// state or the minute changes, never once a second.
    func testWhatVoiceOverHearsIsWrittenOnlyWhenTheStateOrTheMinuteChanges() async throws {
        let clock = SteppingClock(now: AppFixtures.now, calendar: AppFixtures.calendar)
        let store = makeStore(clock: clock)
        let button = SpokenButton()
        let (timer, _) = makeTimer(store, button: button)
        XCTAssertEqual(button.spoken, ["Tick study timer, not timing"])

        store.startTimer(page: "history", kind: .study)
        await settle()
        for _ in 0..<125 {
            clock.advance(by: 1)
            timer.tick()
        }
        XCTAssertEqual(timer.button.title, "2:05")
        XCTAssertEqual(button.spoken, [
            "Tick study timer, not timing",
            "Tick study timer, timing, under a minute",
            "Tick study timer, timing, " + SpokenTime.length(minutes: 1),
            "Tick study timer, timing, " + SpokenTime.length(minutes: 2),
        ])
        store.pauseTimer()
        await settle()
        XCTAssertEqual(button.spoken.last, "Tick study timer, on a break, under a minute")
        XCTAssertEqual(button.spoken.count, 5)
    }

    /// A page with a very long name gives way in its middle in Start's submenus and in the
    /// running class's line, so the menu never stretches across the screen; its tooltip
    /// says it whole, and choosing it still starts that page.
    func testAVeryLongClassNameGivesWayInItsMiddle() throws {
        let store = makeStore()
        let long = "Introduction to the History of Mathematics and Its Many Applications in Science"
        XCTAssertNotNil(store.createPage(tag: "maths-history", title: long))
        let (timer, _) = makeTimer(store)
        timer.rebuildMenu()
        let study = try XCTUnwrap(timer.menu.item(withTitle: "Start Study")?.submenu)
        let item = try XCTUnwrap(study.items.first { $0.toolTip == long })
        XCTAssertTrue(item.title.contains("…"), item.title)
        XCTAssertTrue(item.title.hasPrefix("Introduction"), item.title)
        XCTAssertTrue(item.title.hasSuffix("Science"), item.title)
        let font = NSFont.menuFont(ofSize: 0)
        XCTAssertLessThanOrEqual(NSAttributedString(string: item.title, attributes: [.font: font]).size().width,
                                 MenuBarMenu.titleMaxWidth)
        let short = try XCTUnwrap(study.items.first { $0.title == "History" })
        XCTAssertNil(short.toolTip, "a name that fits is left whole")

        XCTAssertTrue(item.isEnabled)
        XCTAssertNotNil(item.target)
        XCTAssertNotNil(item.action)
        XCTAssertGreaterThanOrEqual(study.index(of: item), 0)
        study.performActionForItem(at: study.index(of: item))
        XCTAssertEqual(store.runningSession?.pageTag, "maths-history")
        timer.rebuildMenu()
        let status = try XCTUnwrap(timer.menu.items.first { $0.toolTip == long + " · Study" })
        XCTAssertTrue(status.title.hasSuffix("· Study"), "the kind stays readable: \(status.title)")
    }

    /// The preview's item looks unlike Tick's at a glance, idle, running and on a break:
    /// a clock with a badge, a ring for the dot, and a ring before the break.
    func testThePreviewsItemLooksUnlikeTicksInEveryState() throws {
        let store = makeStore()
        let (tick, controller) = makeTimer(store)
        // The preview's label on the same ticker, so one tick writes both.
        let preview = MenuBarTimer(controller: controller, flavor: .preview, button: NSButton())
        preview.start()
        XCTAssertEqual(MenuBarLabel.idleSymbolName(.standard), "clock")
        XCTAssertEqual(MenuBarLabel.idleSymbolName(.preview), "clock.badge")
        XCTAssertNotNil(NSImage(systemSymbolName: MenuBarLabel.idleSymbolName(.preview), accessibilityDescription: nil))
        XCTAssertNotEqual(tick.button.image?.tiffRepresentation, preview.button.image?.tiffRepresentation, "idle")

        store.startTimer(page: "history", kind: .study)
        tick.tick()
        XCTAssertTrue(tick.button.image === MenuBarLabel.dot)
        XCTAssertTrue(preview.button.image === MenuBarLabel.ring)
        XCTAssertEqual(preview.button.image?.isTemplate, false, "the ring keeps the accent colour")
        XCTAssertEqual(tick.button.title, preview.button.title)

        advance(store, by: 600)
        store.pauseTimer()
        tick.tick()
        XCTAssertNil(tick.button.image)
        XCTAssertTrue(preview.button.image === MenuBarLabel.breakRing)
        XCTAssertEqual(preview.button.image?.isTemplate, true, "a quiet ring, in the menu bar's own colour")
        XCTAssertEqual(tick.button.title, preview.button.title)
    }

    // MARK: - The window closed

    /// Closing the window leaves Tick running, its timer in the menu bar, and a click on the
    /// Dock icon opens the window again; nothing lets the system quit it while it waits.
    func testClosingTheWindowLeavesTickRunning() throws {
        XCTAssertFalse(TickAppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
        let plist = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Info.plist")
        let info = try XCTUnwrap(NSDictionary(contentsOf: plist))
        XCTAssertEqual(info["NSSupportsAutomaticTermination"] as? Bool, false,
                       "with its window closed Tick must not be quit by the system as idle")
    }
}

extension MenuBarMenu.Entry {
    /// A short name for an entry, for reading a menu's order at a glance: `-` for a rule.
    var title: String {
        switch self {
        case .header(let title), .status(let title), .action(let title, _, _), .submenu(let title, _): title
        case .separator: "-"
        }
    }
}

/// A clock the test moves without writing the store's ``TaskStore/clock``, which the window
/// reads: moving it is time passing, and ``setTime(by:)`` sets the Mac's clock, as
/// ``FixedClock`` does.
final class SteppingClock: TickClock, @unchecked Sendable {
    private(set) var now: Date
    let calendar: Calendar
    private var timeSetting: TimeInterval = 0

    init(now: Date, calendar: Calendar) {
        self.now = now
        self.calendar = calendar
    }

    var uptime: TimeInterval { now.timeIntervalSinceReferenceDate - timeSetting }

    func advance(by interval: TimeInterval) {
        now += interval
    }

    func setTime(by offset: TimeInterval) {
        now += offset
        timeSetting += offset
    }
}

/// A scheduler the test runs by hand, recording every delay it was asked for.
@MainActor
final class TickScheduler: SyncScheduler {
    private(set) var delays: [Duration] = []
    private var pending: (@MainActor () -> Void)?

    var hasPending: Bool { pending != nil }

    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) {
        delays.append(delay)
        pending = work
    }

    func runPending() {
        let work = pending
        pending = nil
        work?()
    }
}

/// A hosting view that counts its layout passes: one for every redraw SwiftUI asks for.
final class CountingHostingView<Content: View>: NSHostingView<Content> {
    private(set) var layouts = 0

    override func layout() {
        layouts += 1
        super.layout()
    }
}

/// A ``TimerActivity`` that records when it is held.
@MainActor
final class RecordingActivity: TimerActivity {
    private(set) var isHeld = false
    private(set) var begins = 0
    private(set) var ends = 0

    func begin() {
        XCTAssertFalse(isHeld, "never begun while held")
        isHeld = true
        begins += 1
    }

    func end() {
        XCTAssertTrue(isHeld, "never ended while not held")
        isHeld = false
        ends += 1
    }
}

/// A button that records every label VoiceOver is given.
final class SpokenButton: NSButton {
    private(set) var spoken: [String] = []

    override func setAccessibilityLabel(_ label: String?) {
        spoken.append(label ?? "")
        super.setAccessibilityLabel(label)
    }
}
