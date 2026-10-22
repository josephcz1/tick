import AppKit
import Observation
import TickCore

// MARK: - What the menu does

/// What a choice in the menu bar's menu does: one of the timer's four intents.
enum MenuBarAction: Hashable {
    case pause
    case resume
    case stop
    /// Start a stopwatch in a class (a page's tag, or `nil` for none) as a kind.
    case start(page: String?, kind: StudySession.Kind)
    /// Start the quick start card's remembered setup, as `Return` on the card does.
    case startSetup
    /// Bring the window forward on the Study view, its card ready.
    case openStudy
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

// MARK: - Times as VoiceOver says them

/// A study time as VoiceOver says it, to the minute: `under a minute`, `42 minutes`,
/// `1 hour, 5 minutes`, in the Mac's language, where the screen writes `<1m` or `1h 5m`.
enum SpokenTime {
    @MainActor static func length(minutes: Int) -> String {
        guard minutes > 0 else { return "under a minute" }
        return formatter.string(from: TimeInterval(minutes) * 60) ?? StudyTime.text(TimeInterval(minutes) * 60)
    }

    /// `time`, counted down to whole minutes, as a running clock counts.
    @MainActor static func length(_ time: TimeInterval) -> String {
        length(minutes: Int(min(max(0, time) / 60, 1e12).rounded(.down)))
    }

    @MainActor private static let formatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute]
        return formatter
    }()
}

// MARK: - The label

/// What the menu bar item shows: a quiet clock symbol while idle, `● 0:42` while running,
/// with the dot in the accent colour, and `Break 5:10` while on a break.
///
/// The preview's item carries marks Tick's never does, so the two tell apart at a glance
/// side by side: a clock with a badge while idle, a ring in the accent colour where Tick
/// has its dot while running, and a quiet ring before `Break 5:10`.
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

    /// The whole minutes the clock shows, for VoiceOver, which hears the time to the
    /// minute; 0 while idle.
    var minutes: Int

    /// `true` while the clock counts a timer down, so VoiceOver hears the time as left.
    var countsDown: Bool

    /// The label for `timer` at `now`. While running, the clock shows `shown`, the run's
    /// time as the card counts it (``running(in:)``), or else the session's own length.
    init(_ timer: StudyTimer, now: Date, shown: TimeInterval? = nil, countsDown: Bool = false) {
        let elapsed: TimeInterval
        // Only a running clock counts down; idle and a break count nothing down.
        if case .running = timer { self.countsDown = countsDown } else { self.countsDown = false }
        switch timer {
        case .idle:
            state = .idle
            elapsed = 0
        case .running(let session):
            elapsed = shown ?? session.length(now: now)
            state = .running(StudyTime.clock(elapsed))
        case .onBreak(let studyBreak):
            elapsed = studyBreak.length(now: now)
            state = .onBreak(StudyTime.clock(elapsed))
        }
        // Capped far past any real time, so a corrupt start centuries away cannot trap.
        minutes = Int(min(elapsed / 60, 1e12).rounded(.down))
    }

    /// The label for what `store`'s timer is doing now: while it runs, a timer's time left
    /// or the stopwatch's run total, as the card counts them.
    @MainActor static func of(_ store: TaskStore) -> MenuBarLabel {
        let running = running(in: store)
        return MenuBarLabel(store.studyTimer, now: store.now, shown: running?.time, countsDown: running?.countsDown ?? false)
    }

    /// What a running clock shows, the menu bar's and a page header's alike: a timer's time
    /// left, whole seconds rounded up so it reads `0:00` only at zero, or the stopwatch's
    /// total across the run's breaks; `nil` unless this Mac's timer is running.
    @MainActor static func running(in store: TaskStore) -> (time: TimeInterval, countsDown: Bool)? {
        guard case .running = store.studyTimer, let run = store.currentStudyRun else { return nil }
        if let left = store.timeLeft(in: run) { return (left.rounded(.up), true) }
        return (store.timeWorked(in: run), false)
    }

    /// The words the item shows, as the evidence reads them: none while idle.
    var text: String {
        switch state {
        case .idle: ""
        case .running(let clock): clock
        case .onBreak(let clock): "Break " + clock
        }
    }

    /// The menu bar's own font size, in monospaced digits.
    @MainActor static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)

    /// The running dot's diameter: a little under the digits' height, so it reads as a mark
    /// beside them rather than a letter.
    static let dotDiameter: CGFloat = 7

    /// The preview's ring: as wide as the dot, its stroke this thick.
    static let ringLineWidth: CGFloat = 1.5

    /// Tick's running dot, filled with the accent colour as it is when the dot is drawn.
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

    /// The preview's running mark: a ring in the accent colour where Tick has its dot.
    @MainActor static let ring = ring(template: false)

    /// The preview's mark on a break: a ring the menu bar draws in its own quiet colour,
    /// where Tick's break shows no mark.
    @MainActor static let breakRing = ring(template: true)

    @MainActor private static func ring(template: Bool) -> NSImage {
        let size = NSSize(width: dotDiameter, height: dotDiameter)
        let image = NSImage(size: size, flipped: false) { rect in
            (template ? NSColor.black : NSColor.controlAccentColor).setStroke()
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: ringLineWidth / 2, dy: ringLineWidth / 2))
            path.lineWidth = ringLineWidth
            path.stroke()
            return true
        }
        image.isTemplate = template
        return image
    }

    /// The idle clock's symbol: a clock for Tick, and for the preview a clock with a badge.
    static func idleSymbolName(_ flavor: AppFlavor) -> String {
        flavor == .preview ? "clock.badge" : "clock"
    }

    /// The idle clock: a template, so the menu bar draws it in its own quiet colour.
    @MainActor static func clockSymbol(_ flavor: AppFlavor, named name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: idleSymbolName(flavor), accessibilityDescription: name)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: NSFont.menuBarFont(ofSize: 0).pointSize + 1, weight: .regular))
        image?.isTemplate = true
        return image
    }

    /// What VoiceOver hears: the item's name and what the timer is doing, its time to the
    /// minute, so the words change once a minute rather than every second.
    @MainActor func spoken(_ flavor: AppFlavor) -> String {
        let name = Self.name(flavor)
        switch state {
        case .idle: return name + ", not timing"
        case .running: return name + ", timing, " + SpokenTime.length(minutes: minutes) + (countsDown ? " left" : "")
        case .onBreak: return name + ", on a break, " + SpokenTime.length(minutes: minutes)
        }
    }

    /// What the item is called, for its tooltip and VoiceOver: the flavor's name, so the
    /// preview's item says `Tick Preview` and is never taken for Tick's.
    static func name(_ flavor: AppFlavor) -> String {
        flavor.displayName + " study timer"
    }

    /// Draw the label on `button`: the status item's own, or the evidence's stand-in.
    ///
    /// What VoiceOver hears is written only when it changes, with the state or the minute,
    /// so a running clock does not announce itself every second.
    @MainActor func apply(to button: NSButton, flavor: AppFlavor) {
        let name = Self.name(flavor)
        button.font = Self.font
        button.toolTip = name
        switch state {
        case .idle:
            if let symbol = Self.clockSymbol(flavor, named: name) {
                button.image = symbol
                button.title = ""
                button.imagePosition = .imageOnly
            } else {
                button.image = nil
                button.title = flavor.displayName
                button.imagePosition = .noImage
            }
        case .running(let clock):
            button.image = flavor == .preview ? Self.ring : Self.dot
            button.imagePosition = .imageLeading
            button.title = clock
        case .onBreak:
            button.image = flavor == .preview ? Self.breakRing : nil
            button.imagePosition = flavor == .preview ? .imageLeading : .noImage
            button.title = text
        }
        let spoken = spoken(flavor)
        if button.accessibilityLabel() != spoken {
            button.setAccessibilityLabel(spoken)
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

    /// The menu for `timer`, its classes named by `className`; idle, it starts with the
    /// card's remembered `setup`.
    static func entries(
        timer: StudyTimer,
        setup: StudySetup = .standard,
        classes: StudyClasses,
        className: (String?) -> String,
        flavor: AppFlavor,
        enabled: Bool
    ) -> [Entry] {
        var entries: [Entry] = []
        if flavor == .preview { entries.append(.header(flavor.displayName)) }
        switch timer {
        case .idle:
            entries += [.action(startTitle(setup, className: className), .startSetup, enabled: enabled), .separator]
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
        entries += [.separator, .action("Open Study…", .openStudy, enabled: enabled)]
        return entries
    }

    /// The idle menu's first line, naming the setup it starts: `Start Chem Homework · 45
    /// min`, `Start World History Study · Stopwatch`, or with no class `Start Homework · 1
    /// hr`.
    static func startTitle(_ setup: StudySetup, className: (String?) -> String) -> String {
        let what = [setup.pageTag.map { className($0) }, setup.kind.title].compactMap { $0 }.joined(separator: " ")
        let how = setup.mode == .timer ? StudyText.minutes(setup.length) : "Stopwatch"
        return "Start " + what + " · " + how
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

    /// The widest a line of the menu may be before its middle gives way to `…`, so a page
    /// with a very long name never stretches the menu across the screen.
    static let titleMaxWidth: CGFloat = 280

    /// `title` as a menu shows it, in `font`: whole when it fits in ``titleMaxWidth``, else
    /// its start and its end around `…`, so both the class and the kind stay readable.
    @MainActor static func fitted(_ title: String, font: NSFont = .menuFont(ofSize: 0)) -> String {
        func width(_ text: String) -> CGFloat {
            NSAttributedString(string: text, attributes: [.font: font]).size().width
        }
        guard width(title) > titleMaxWidth else { return title }
        let characters = Array(title)
        // The most characters that fit, half from each end.
        var (low, high) = (0, characters.count)
        while low < high {
            let kept = (low + high + 1) / 2
            if width(middleTruncated(characters, keeping: kept)) <= titleMaxWidth { low = kept } else { high = kept - 1 }
        }
        return middleTruncated(characters, keeping: low)
    }

    private static func middleTruncated(_ characters: [Character], keeping kept: Int) -> String {
        let head = (kept + 1) / 2
        let tail = kept - head
        return String(characters.prefix(head)).trimmingCharacters(in: .whitespaces) + "…"
            + String(characters.suffix(tail)).trimmingCharacters(in: .whitespaces)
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
/// The label keeps to the controller's ``StudyTicker``, the one beat every live study time
/// keeps to: it is written on every beat, just past each whole second while a session or
/// a break runs, at once when the timer changes from anywhere or the Mac's clock is set,
/// and not at all while idle. Writing it writes nothing any view observes, only the
/// item's button, so the window never redraws for it.
/// The menu is built afresh each time it opens, and every choice in it goes through the
/// timer's own intents.
@MainActor
final class MenuBarTimer: NSObject, NSMenuDelegate {
    let controller: AppController
    let flavor: AppFlavor
    var store: TaskStore { controller.store }

    /// The status item's button, or the evidence's stand-in.
    let button: NSButton

    /// The item's menu, built afresh as it opens.
    let menu = NSMenu()

    /// The label on the button now; `nil` before ``start()``.
    private(set) var label: MenuBarLabel?

    private var isStarted = false

    /// `Open Study…`: brings the window forward, opening it again when it was closed, on
    /// the Study view. The app's own environment hands this in; by default the window's
    /// controller only shows the Study view.
    let openStudy: @MainActor () -> Void

    init(controller: AppController, flavor: AppFlavor, button: NSButton, openStudy: (@MainActor () -> Void)? = nil) {
        self.controller = controller
        self.flavor = flavor
        self.button = button
        self.openStudy = openStudy ?? { [controller] in controller.summonStudy() }
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
    }

    /// Show the label and keep it true for the life of the object, starting the ticker if
    /// nothing has yet. Idempotent.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        controller.studyTicker.onBeat { [weak self] in self?.show() }
        controller.studyTicker.start()
        show()
    }

    /// The ticker's beat, run by hand: for tests standing in for its clock.
    func tick() {
        controller.studyTicker.tick()
    }

    /// Write the label when it changed.
    private func show() {
        let next = MenuBarLabel.of(store)
        guard next != label else { return }
        label = next
        next.apply(to: button, flavor: flavor)
    }

    // MARK: The menu

    /// The menu as values, for the state the timer is in now.
    var entries: [MenuBarMenu.Entry] {
        MenuBarMenu.entries(
            timer: store.studyTimer,
            setup: controller.studyCardSetup,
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
            fit(item)
            return item
        case .action(let title, let action, let enabled):
            let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = Choice(action)
            item.isEnabled = enabled
            fit(item)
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

    /// A title too wide for the menu gives way in its middle, and its tooltip says it whole.
    private func fit(_ item: NSMenuItem) {
        let fitted = MenuBarMenu.fitted(item.title)
        guard fitted != item.title else { return }
        item.toolTip = item.title
        item.title = fitted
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
        case .start(let page, let kind): controller.startStopwatch(page: page, kind: kind)
        case .startSetup: controller.startStudySetup()
        case .openStudy: openStudy()
        }
    }

    /// An action, held by its menu item.
    private final class Choice: NSObject {
        let action: MenuBarAction
        init(_ action: MenuBarAction) { self.action = action }
    }
}
