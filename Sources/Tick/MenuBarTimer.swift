import AppKit
import Observation
import TickCore

// MARK: - What the menu does

/// What a choice in the menu bar's menu does: one of the timer's four intents.
enum MenuBarAction: Hashable {
    case pause
    case resume
    case stop
    /// Start a session in a class (a page's tag, or `nil` for none) as a kind.
    case start(page: String?, kind: StudySession.Kind)
}

extension StudySession.Kind {
    /// The kind as the menu bar names it.
    var title: String {
        switch self {
        case .homework: "Homework"
        case .study: "Study"
        }
    }
}

// MARK: - The label

/// What the menu bar item shows: a quiet clock symbol while idle, `● 0:42` while running,
/// with the dot in the accent colour, and `Break 5:10` while on a break.
///
/// The clock counts whole seconds (``StudyTime/clock(_:)``) in monospaced digits, so it
/// never jiggles as it ticks. Worked out from the timer and the clock alone, so a test
/// reads it without a menu bar.
struct MenuBarLabel: Equatable {
    enum State: Equatable {
        case idle
        /// The running session's length, as the clock writes it.
        case running(String)
        /// The break's length, as the clock writes it.
        case onBreak(String)
    }

    var state: State

    init(_ timer: StudyTimer, now: Date) {
        switch timer {
        case .idle: state = .idle
        case .running(let session): state = .running(StudyTime.clock(session.length(now: now)))
        case .onBreak(let studyBreak): state = .onBreak(StudyTime.clock(studyBreak.length(now: now)))
        }
    }

    /// The words the item shows, as the evidence reads them: none while idle.
    var text: String {
        switch state {
        case .idle: ""
        case .running(let clock): clock
        case .onBreak(let clock): "Break " + clock
        }
    }

    /// How long until the label next changes: just past the next whole second of the
    /// running session or the break, or `nil` while idle, when nothing ticks at all.
    static func untilNextChange(of timer: StudyTimer, now: Date) -> TimeInterval? {
        let elapsed: TimeInterval
        switch timer {
        case .idle: return nil
        case .running(let session): elapsed = session.length(now: now)
        case .onBreak(let studyBreak): elapsed = studyBreak.length(now: now)
        }
        // A hair past the second, so the clock is sure to read the new one.
        return elapsed.rounded(.down) + 1 - elapsed + 0.01
    }

    /// The menu bar's own font size, in monospaced digits.
    @MainActor static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)

    /// The running dot's diameter: a little under the digits' height, so it reads as a mark
    /// beside them rather than a letter.
    static let dotDiameter: CGFloat = 7

    /// The running dot, filled with the accent colour as it is when the dot is drawn.
    @MainActor static let dot: NSImage = {
        let size = NSSize(width: dotDiameter, height: dotDiameter)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }()

    /// The idle clock: a template, so the menu bar draws it in its own quiet colour.
    @MainActor static func clockSymbol(named name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: "clock", accessibilityDescription: name)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: NSFont.menuBarFont(ofSize: 0).pointSize + 1, weight: .regular))
        image?.isTemplate = true
        return image
    }

    /// What the item is called, for its tooltip and VoiceOver: the flavor's name, so the
    /// preview's item says `Tick Preview` and is never taken for Tick's.
    static func name(_ flavor: AppFlavor) -> String {
        flavor.displayName + " study timer"
    }

    /// Draw the label on `button`: the status item's own, or the evidence's stand-in.
    @MainActor func apply(to button: NSButton, flavor: AppFlavor) {
        let name = Self.name(flavor)
        button.font = Self.font
        button.toolTip = name
        switch state {
        case .idle:
            if let symbol = Self.clockSymbol(named: name) {
                button.image = symbol
                button.title = ""
                button.imagePosition = .imageOnly
            } else {
                button.image = nil
                button.title = flavor.displayName
                button.imagePosition = .noImage
            }
            button.setAccessibilityLabel(name + ", not timing")
        case .running(let clock):
            button.image = Self.dot
            button.imagePosition = .imageLeading
            button.title = clock
            button.setAccessibilityLabel(name + ", timing, " + clock)
        case .onBreak(let clock):
            button.image = nil
            button.imagePosition = .noImage
            button.title = text
            button.setAccessibilityLabel(name + ", on a break, " + clock)
        }
    }
}

// MARK: - The menu

/// The menu bar item's menu, as plain values: what the running class and kind are, then
/// exactly the actions the timer's state allows.
///
/// While running: the class and kind, Pause, Stop. On a break: the class and kind,
/// Resume, Stop. Always: Start Study and Start Homework, each with the classes, recent
/// pages first, then the others, then No class. Nothing acts while Tick cannot take
/// input, as while its saved sessions load.
enum MenuBarMenu {
    indirect enum Entry: Equatable {
        /// A line that names what follows and never acts, such as `Tick Preview`.
        case header(String)
        /// A line that says what the timer is doing, and never acts.
        case status(String)
        case action(String, MenuBarAction, enabled: Bool)
        case submenu(String, [Entry])
        case separator
    }

    /// The menu for `timer`, its classes named by `className`.
    static func entries(
        timer: StudyTimer,
        classes: StudyClasses,
        className: (String?) -> String,
        flavor: AppFlavor,
        enabled: Bool
    ) -> [Entry] {
        var entries: [Entry] = []
        if flavor == .preview { entries.append(.header(flavor.displayName)) }
        switch timer {
        case .idle:
            break
        case .running(let session):
            entries += [
                .status(className(session.pageTag) + " · " + session.kind.title),
                .action("Pause", .pause, enabled: enabled),
                .action("Stop", .stop, enabled: enabled),
                .separator,
            ]
        case .onBreak(let studyBreak):
            entries += [
                .status(className(studyBreak.pageTag) + " · " + studyBreak.kind.title),
                .action("Resume", .resume, enabled: enabled),
                .action("Stop", .stop, enabled: enabled),
                .separator,
            ]
        }
        for kind in [StudySession.Kind.study, .homework] {
            entries.append(.submenu("Start " + kind.title, classEntries(classes, kind: kind, enabled: enabled)))
        }
        return entries
    }

    /// Recent pages, then the others, then No class, each starting `kind`.
    private static func classEntries(_ classes: StudyClasses, kind: StudySession.Kind, enabled: Bool) -> [Entry] {
        let groups = [classes.recent, classes.others].filter { !$0.isEmpty }
        var entries: [Entry] = []
        for group in groups {
            entries += group.map { .action($0.displayName, .start(page: $0.tag, kind: kind), enabled: enabled) }
            entries.append(.separator)
        }
        entries.append(.action("No class", .start(page: nil, kind: kind), enabled: enabled))
        return entries
    }

    /// Every action the entries offer and allow, submenus included.
    static func offered(_ entries: [Entry]) -> Set<MenuBarAction> {
        var actions: Set<MenuBarAction> = []
        for entry in entries {
            switch entry {
            case .action(_, let action, true): actions.insert(action)
            case .submenu(_, let inner): actions.formUnion(offered(inner))
            case .header, .status, .action, .separator: break
            }
        }
        return actions
    }
}

// MARK: - The item

/// The study timer in the menu bar: its label and its menu, working with Tick's window
/// open or closed.
///
/// The label ticks from a clock of its own: it schedules itself just past the next whole
/// second while a session or a break runs, and not at all while idle. A tick writes
/// nothing any view observes, so the window never redraws for it; it reads the store's
/// timer and clock and writes only to the item's button. Before every reading it lets the
/// store follow a clock that was set (``TaskStore/followClockSetting()``), so it never
/// shows a time the follow has yet to put right, and once a minute it notes that the
/// timer is running (``TaskStore/noteTimerSeen()``).
///
/// It hears the timer start, pause, resume and stop, from the menu, the window, an undo
/// or the other Mac's sessions, by observing ``TaskStore/studyTimer`` alone.
/// The menu is built afresh each time it opens, and every choice in it goes through the
/// timer's own intents.
@MainActor
final class MenuBarTimer: NSObject, NSMenuDelegate {
    let store: TaskStore
    let controller: AppController
    let flavor: AppFlavor

    /// The status item's button, or the evidence's stand-in.
    let button: NSButton

    /// The item's menu, built afresh as it opens.
    let menu = NSMenu()

    /// What the next tick waits on. Injected, so a test ticks by hand.
    private let scheduler: any SyncScheduler

    /// The label on the button now; `nil` before ``start()``.
    private(set) var label: MenuBarLabel?

    private var isStarted = false

    init(store: TaskStore, controller: AppController, flavor: AppFlavor, button: NSButton, scheduler: any SyncScheduler) {
        self.store = store
        self.controller = controller
        self.flavor = flavor
        self.button = button
        self.scheduler = scheduler
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
    }

    /// Show the label and keep it true for the life of the object. Idempotent.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        observe()
    }

    /// Read the timer under observation and show it. A change re-reads on the next turn of
    /// the main actor, so a burst of changes costs one read.
    private func observe() {
        store.followClockSetting()
        let timer = withObservationTracking {
            store.studyTimer
        } onChange: {
            _Concurrency.Task { @MainActor [weak self] in self?.observe() }
        }
        show(timer)
    }

    /// The clock's tick: follow a clock that was set, note the timer as seen, and show the
    /// time. Called by the scheduler, and by tests standing in for it.
    func tick() {
        store.followClockSetting()
        store.noteTimerSeen()
        show(store.studyTimer)
    }

    /// Write the label when it changed, and schedule the next tick while anything runs.
    private func show(_ timer: StudyTimer) {
        let next = MenuBarLabel(timer, now: store.now)
        if next != label {
            label = next
            next.apply(to: button, flavor: flavor)
        }
        guard let delay = MenuBarLabel.untilNextChange(of: timer, now: store.now) else { return }
        scheduler.schedule(after: .milliseconds(Int((delay * 1_000).rounded(.up)))) { [weak self] in
            self?.tick()
        }
    }

    // MARK: The menu

    /// The menu as values, for the state the timer is in now.
    var entries: [MenuBarMenu.Entry] {
        MenuBarMenu.entries(
            timer: store.studyTimer,
            classes: store.studyClasses(),
            className: { [store] tag in tag.map { Page.displayName(title: store.page($0)?.title, tag: $0) } ?? "No class" },
            flavor: flavor,
            enabled: controller.acceptsInput)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    /// Fill ``menu`` from ``entries``.
    func rebuildMenu() {
        fill(menu, with: entries)
    }

    private func fill(_ menu: NSMenu, with entries: [MenuBarMenu.Entry]) {
        menu.removeAllItems()
        for entry in entries {
            menu.addItem(item(for: entry))
        }
    }

    private func item(for entry: MenuBarMenu.Entry) -> NSMenuItem {
        switch entry {
        case .header(let title):
            return NSMenuItem.sectionHeader(title: title)
        case .status(let title):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        case .action(let title, let action, let enabled):
            let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = Choice(action)
            item.isEnabled = enabled
            return item
        case .submenu(let title, let entries):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            submenu.autoenablesItems = false
            fill(submenu, with: entries)
            item.submenu = submenu
            return item
        case .separator:
            return .separator()
        }
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? Choice else { return }
        perform(choice.action)
    }

    /// Run `action` through the timer's intent, as the window would. Does nothing while
    /// Tick cannot take input.
    func perform(_ action: MenuBarAction) {
        guard controller.acceptsInput else { return }
        switch action {
        case .pause: store.pauseTimer()
        case .resume: store.resumeTimer()
        case .stop: store.stopTimer()
        case .start(let page, let kind): store.startTimer(page: page, kind: kind)
        }
    }

    /// An action, held by its menu item.
    private final class Choice: NSObject {
        let action: MenuBarAction
        init(_ action: MenuBarAction) { self.action = action }
    }
}
