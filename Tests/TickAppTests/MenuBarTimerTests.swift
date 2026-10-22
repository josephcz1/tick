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
        _ store: TaskStore, flavor: AppFlavor = .standard, scheduler: TickScheduler = TickScheduler()
    ) -> (MenuBarTimer, AppController) {
        let controller = AppController(store: store)
        let timer = MenuBarTimer(store: store, controller: controller, flavor: flavor, button: NSButton(), scheduler: scheduler)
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
        return [.pause, .resume, .stop] + classes.flatMap { page in
            StudySession.Kind.allCases.map { MenuBarAction.start(page: page, kind: $0) }
        }
    }

    /// The oracle, independent of the menu: an action is allowed when its intent, run on
    /// the store, does something, which it records as an undo step. Undone at once, so the
    /// next candidate starts from the same state.
    private func allowed(_ store: TaskStore) -> Set<MenuBarAction> {
        var allowed: Set<MenuBarAction> = []
        for action in candidates(store) {
            let before = store.studyTimer
            switch action {
            case .pause: store.pauseTimer()
            case .resume: store.resumeTimer()
            case .stop: store.stopTimer()
            case .start(let page, let kind): store.startTimer(page: page, kind: kind)
            }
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
            XCTAssertEqual(offered.subtracting([.pause, .resume, .stop]).count, 3 * 2, "every class, as both kinds, always")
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

    // MARK: - What the menu says

    func testTheMenuNamesTheRunningClassAndKind() {
        let store = makeStore()
        store.renamePage("history", to: "World History")
        let (timer, _) = makeTimer(store)
        XCTAssertEqual(timer.entries.first, .submenu("Start Study", classes(store, .study)), "idle: only Start")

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
        guard case .submenu(let title, let entries) = timer.entries.first else { return XCTFail("Start first while idle") }
        XCTAssertEqual(title, "Start Study")
        XCTAssertEqual(entries.map(\.title), ["Chem", "Math", "-", "Art", "History", "-", "No class"])
        guard case .submenu(let homework, _) = timer.entries.last else { return XCTFail("Start Homework last") }
        XCTAssertEqual(homework, "Start Homework")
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
        XCTAssertNil(MenuBarLabel.untilNextChange(of: .idle, now: start))
        XCTAssertEqual(try XCTUnwrap(MenuBarLabel.untilNextChange(of: .running(session), now: start)), 1.01, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(MenuBarLabel.untilNextChange(of: .running(session), now: start + 41.75)), 0.26, accuracy: 1e-6)
        let onBreak = StudyBreak(pageTag: nil, kind: .study, since: start)
        XCTAssertEqual(try XCTUnwrap(MenuBarLabel.untilNextChange(of: .onBreak(onBreak), now: start + 0.5)), 0.51, accuracy: 1e-6)
    }

    /// The slice's rule: over a simulated minute the label changes once a second, and the
    /// window, mounted beside it, never redraws.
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
        let layouts = host.layouts

        var titles: [String] = []
        for _ in 0..<60 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            XCTAssertLessThanOrEqual(delay, .milliseconds(1_010), "never more than a second away")
            XCTAssertGreaterThan(delay, .zero)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            titles.append(timer.button.title)
            await settle(host)
        }
        XCTAssertEqual(titles, (1...60).map { StudyTime.clock(TimeInterval($0)) }, "one change a second, none skipped")
        XCTAssertEqual(host.layouts, layouts, "the window never redrew for the clock")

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
