import Foundation
import TickCore

// MARK: - What the clock shows

/// The Study view's clock: which of its three looks it has, and its large digits.
///
/// Worked out from the timer, the run and the remembered setup alone, so a test reads what
/// the clock shows without drawing it.
struct StudyCardFace: Equatable {
    enum Phase: Equatable {
        /// Nothing runs: the class picker, the switch, the digits ready, and Start.
        case ready
        /// A session runs: the setup as one line of text, the digits counting, and Stop.
        case running
        /// A timer reached zero: `Done` at `0:00:00`, with the setup and Start for the next.
        case done
    }

    var phase: Phase

    /// The run's clock, hours, minutes and seconds: the stopwatch's time, a countdown's
    /// time left, or, ready, `0:00:00` for the stopwatch and the length for
    /// a timer.
    var digits: String

    /// `true` while the setup can change: nothing runs.
    var takesChoices: Bool { phase == .ready || phase == .done }
}

/// A class the clock offers: a page's tag and name, or No class, with this week's time.
struct StudyClassChoice: Equatable, Identifiable {
    /// The page's tag, or `nil` for No class.
    let tag: String?
    let name: String
    /// This week's time on the class, Monday to Sunday, the running session up to now.
    let week: TimeInterval
    /// The page's tag colour, as its sidebar dot wears it, or `nil` for grey: No class.
    var colorSlot: Int? = nil

    var id: String { tag ?? "" }

    static let noClassName = "No class"

    /// `choices` whose name or tag holds `query` anywhere, ignoring case and the spaces
    /// around it, in their order; all of them for an empty query.
    static func matching(_ query: String, in choices: [StudyClassChoice]) -> [StudyClassChoice] {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return choices }
        return choices.filter {
            $0.name.localizedCaseInsensitiveContains(words) || ($0.tag?.localizedCaseInsensitiveContains(words) ?? false)
        }
    }
}

extension AppController {
    // MARK: The capture bar

    /// `true` while the window shows no capture bar: on the Study view, which lists no task,
    /// unless a search is open, which shows its field and its matches there.
    var isCaptureBarHidden: Bool {
        store.destination == .study && !isFilterActive && !store.isSearching
    }

    /// The capture bar went away while it held the keyboard, as when the Study view is
    /// shown with the field holding it: the list takes the keyboard, keeping any draft for
    /// the bar's return.
    func leaveTheHiddenCaptureBar() {
        guard isCaptureBarHidden, store.focus == .capturing, !isSideFieldActive else { return }
        focusTheList()
    }

    // MARK: The card

    /// The setup the card shows and starts: the remembered one, with its class let go once
    /// no page has it any more.
    var studyCardSetup: StudySetup {
        var setup = store.studySetup
        if let tag = setup.pageTag, !store.takenPageTags.contains(tag) { setup.pageTag = nil }
        return setup
    }

    /// Which of its four looks the card has now, read without the clock, so the card
    /// redraws only when that changes.
    var studyCardPhase: StudyCardFace.Phase {
        switch store.studyTimer {
        case .running: .running
        case .idle: store.studyRun?.isDone == true ? .done : .ready
        }
    }

    /// The card's look and digits now.
    var studyCardFace: StudyCardFace {
        let run = store.currentStudyRun
        let phase = studyCardPhase
        switch phase {
        case .ready:
            let setup = studyCardSetup
            return StudyCardFace(phase: phase, digits: StudyTime.dial(setup.mode == .timer ? setup.length : 0))
        case .done:
            return StudyCardFace(phase: phase, digits: StudyTime.dial(0))
        case .running:
            guard let run else { return StudyCardFace(phase: phase, digits: StudyTime.dial(0)) }
            if let left = store.timeLeft(in: run) {
                return StudyCardFace(phase: phase, digits: StudyTime.dial(left, roundingUp: true))
            }
            return StudyCardFace(phase: phase, digits: StudyTime.dial(store.timeWorked(in: run)))
        }
    }

    /// While a run goes on, what it is as one line of text: `World History · 45 min timer`,
    /// or `World History · Stopwatch`; `nil` while the clock takes choices.
    var studyRunLine: (studyClass: StudyClass, words: String)? {
        guard case .running(let session) = store.studyTimer else { return nil }
        let studyClass = StudyClass.of(session.pageTag, pages: store.takenPageTags, in: store)
        return (studyClass, (store.currentStudyRun ?? StudyRun(sessionID: session.id)).words)
    }

    // MARK: The classes

    /// Every class the clock offers, in the order its picker lists them and `Left` and
    /// `Right` step through them: the pages timed most recently first, the other Mac's
    /// sessions included, then every other page in the sidebar's order, then No class.
    /// Each carries this week's time on it.
    var studyClassChoices: [StudyClassChoice] {
        let classes = store.studyClasses(recent: .max)
        var week: [String: TimeInterval] = [:]
        for time in store.studyTimeByClass(in: .week(containing: store.now)) {
            week[time.pageTag ?? "", default: 0] += time.time
        }
        return (classes.recent + classes.others).map { page in
            StudyClassChoice(tag: page.tag, name: page.displayName, week: week[page.tag] ?? 0,
                             colorSlot: store.tagColors.slot(for: page.tag))
        } + [StudyClassChoice(tag: nil, name: StudyClassChoice.noClassName, week: week[""] ?? 0)]
    }

    /// The classes the picker lists for what is typed in its find field: every class
    /// whose name, or tag, holds the words anywhere in it, ignoring case, in the picker's
    /// order; all of them while nothing is typed. Read from the classes the picker took as
    /// it opened, so typing and moving the highlight work them out no more.
    var classPickerMatches: [StudyClassChoice] {
        StudyClassChoice.matching(classPickerQuery, in: classPickerChoices)
    }

    /// The order `Left` and `Right` step the class in: the sidebar's, then No class. Not
    /// the picker's, which moves with every start, so `Right` from a class means the same
    /// class tomorrow as today.
    var studyClassStepOrder: [String?] {
        store.sidebarPages().map { Optional($0.tag) } + [nil]
    }

    // MARK: The class picker

    /// A click on the class button, or `Cmd-K` on the Study view: open the picker, its find
    /// field holding the keyboard and the class picked now highlighted; or close it when
    /// it is open. Only while the clock takes choices.
    func toggleClassPicker() {
        if isClassPickerOpen { return closeClassPicker() }
        guard acceptsInput, !isShowingShortcuts, isStudyViewShown, studyCardFace.takesChoices else { return }
        settleStudyLength()
        classPickerQuery = ""
        classPickerChoices = studyClassChoices
        let picked = studyCardSetup.pageTag
        classPickerHighlight = classPickerChoices.firstIndex { $0.tag == picked } ?? 0
        isClassPickerOpen = true
    }

    /// `Esc` in the picker, a click outside it, or the window moving on: it closes, the
    /// class as it was.
    func closeClassPicker() {
        guard isClassPickerOpen else { return }
        isClassPickerOpen = false
        classPickerQuery = ""
        classPickerHighlight = 0
        classPickerChoices = []
        // The window's list takes the keyboard back from the popover's find field, so
        // `Return` and `Space` reach the clock at once.
        listKeyboardRequests &+= 1
    }

    /// The find field's text changed: the list filters, and the first match is highlighted.
    func typeInClassPicker(_ query: String) {
        guard query != classPickerQuery else { return }
        classPickerQuery = query
        classPickerHighlight = 0
    }

    /// `Up` or `Down` in the picker: the highlight moves, stopping at either end.
    func moveClassPickerHighlight(by delta: Int) {
        let count = classPickerMatches.count
        guard count > 0 else { return }
        classPickerHighlight = min(max(0, classPickerHighlight + delta), count - 1)
    }

    /// The pointer over a row of the picker highlights it, as a menu does.
    func highlightClassPickerRow(_ index: Int) {
        guard classPickerMatches.indices.contains(index) else { return }
        classPickerHighlight = index
    }

    /// `Return` in the picker: the highlighted class is picked and the picker closes. With
    /// nothing matching, `Return` does nothing and the picker stays open.
    func chooseHighlightedClass() {
        let matches = classPickerMatches
        guard matches.indices.contains(classPickerHighlight) else { return }
        chooseClass(matches[classPickerHighlight].tag)
    }

    /// A click on a row of the picker: that class is picked and the picker closes.
    func chooseClass(_ tag: String?) {
        pickStudyClass(tag)
        closeClassPicker()
    }

    /// `Left` or `Right` on the Study view while the picker is closed and nothing in the
    /// list is picked: the class before or after the one picked, in
    /// ``studyClassStepOrder``, stopping at either end.
    func stepStudyClass(by delta: Int) {
        guard let next = steppedStudyClass(by: delta) else { return }
        pickStudyClass(studyClassStepOrder[next])
    }

    /// Where in ``studyClassStepOrder`` `Left` or `Right` would land, or `nil` at that end,
    /// while the clock takes no choices, or while a session in the list is picked, whose
    /// keys they would otherwise steal.
    func steppedStudyClass(by delta: Int) -> Int? {
        guard studyCardFace.takesChoices, selectedSessionID == nil, store.selectedTaskID == nil else { return nil }
        let order = studyClassStepOrder
        let picked = studyCardSetup.pageTag
        let index = order.firstIndex { $0 == picked } ?? 0
        let next = index + delta
        return order.indices.contains(next) && next != index ? next : nil
    }

    // MARK: Choosing

    /// Pick the class the card starts: a page's tag, or `nil` for no class. Like every
    /// choice on the card, it waits while a run goes on, whose setup cannot change.
    func pickStudyClass(_ tag: String?) {
        if let tag, !store.takenPageTags.contains(tag) { return }
        changeStudySetup { $0.pageTag = tag }
    }

    func pickStudyMode(_ mode: StudyMode) {
        changeStudySetup { $0.mode = mode }
    }

    /// Pick a timer's length, which also picks the timer.
    func pickStudyLength(_ length: TimeInterval) {
        guard length > 0, length <= StudyLength.longest else { return }
        changeStudySetup {
            $0.length = length
            $0.mode = .timer
        }
    }

    /// The length stepper's `-` and `+`: the timer's length to the 5 minutes before or after
    /// it, so `50` steps to 45 and 55, and `52` to 50 and 55; never under 5 minutes or over
    /// a day.
    func stepStudyLength(by delta: Int) {
        settleStudyLength()
        guard let length = Self.steppedStudyLength(studyCardSetup.length, by: delta) else { return }
        pickStudyLength(length)
    }

    /// `length` stepped by `delta` steps of 5 minutes, landing on a multiple of 5, or `nil`
    /// past either end.
    static func steppedStudyLength(_ length: TimeInterval, by delta: Int) -> TimeInterval? {
        let step = StudySetup.lengthStep
        let minutes = (length / step).rounded(.towardZero) * step
        let snapped = delta > 0 ? minutes : (length > minutes ? minutes + step : minutes)
        let next = snapped + Double(delta) * step
        guard next >= step, next <= StudyLength.longest, next != length else { return nil }
        return next
    }

    /// Change the remembered setup, while the card takes choices. The length field moves
    /// on first, keeping a length it can read.
    private func changeStudySetup(_ change: (inout StudySetup) -> Void) {
        guard acceptsInput, !isShowingShortcuts, studyCardFace.takesChoices else { return }
        settleStudyLength()
        let before = studyCardSetup
        var setup = before
        change(&setup)
        guard setup != before else { return }
        store.studySetup = setup
        // A choice after a timer reached zero is for the next run: the clock shows it.
        store.clearFinishedRun()
    }

    // MARK: Starting

    /// `Return` on the clock, its Start button, or the menu bar's `Start <setup>`: start the
    /// remembered setup, while nothing runs.
    func startStudySetup() {
        guard store.studyTimer == .idle else { return }
        startStudy(studyCardSetup)
    }

    /// Start a stopwatch on `page`, keeping the timer's remembered length: the menu bar's
    /// Start, and a page's play button.
    func startStopwatch(page: String?) {
        startStudy(StudySetup(pageTag: page, mode: .stopwatch, length: store.studySetup.length))
    }

    /// Every start from the window and the menu bar comes through here. The first time a
    /// timer starts in a launch, Tick asks to post notifications, so the timer can say when
    /// it is done; the system asks the user only once.
    @discardableResult
    func startStudy(_ setup: StudySetup) -> StudySession? {
        guard acceptsInput, let session = store.startStudy(setup) else { return nil }
        closeClassPicker()
        if setup.mode == .timer, !hasAskedToNotify {
            hasAskedToNotify = true
            studyNotifier.askPermission()
        }
        return session
    }

    /// A click on the card's Start: a length still being typed is read first, and started
    /// with when it reads, as `Return` in the field does.
    func pressStudyStart() {
        guard acceptsInput, !isShowingShortcuts else { return }
        if isEditingStudyLength {
            commitStudyLength(andStart: true)
        } else {
            perform(.startStudy)
        }
    }

    // MARK: The length field

    /// A click in the length stepper's value: it takes the keyboard, empty, with the length
    /// there is as its placeholder, so what is typed replaces it.
    func beginStudyLength() {
        guard acceptsInput, !isShowingShortcuts, !isEditingStudyLength, studyCardFace.takesChoices else { return }
        closeClassPicker()
        studyLengthDraft = ""
        isStudyLengthRefused = false
        isEditingStudyLength = true
        transitionToCapture()
    }

    /// The length field's text changed: a refusal shown for the old text goes.
    func studyLengthDraftChanged() {
        isStudyLengthRefused = false
    }

    /// `Return` in the length field: a length it reads becomes the timer's, the timer is
    /// picked and, with `andStart`, it starts at once, so `50` `Return` is a 50 minute timer.
    /// A length it cannot read keeps the field open and says what it reads; an empty field
    /// closes, keeping the length there was.
    func commitStudyLength(andStart: Bool) {
        guard isEditingStudyLength else { return }
        let typed = studyLengthDraft.trimmingCharacters(in: .whitespaces)
        if typed.isEmpty {
            endStudyLength()
            if andStart { perform(.startStudy) }
            return
        }
        guard let length = StudyLength.parse(typed) else {
            isStudyLengthRefused = true
            return
        }
        endStudyLength()
        var setup = studyCardSetup
        setup.length = length
        setup.mode = .timer
        store.studySetup = setup
        if andStart { perform(.startStudy) }
    }

    /// `Esc` in the length field, or the window moving on to anything else: the length
    /// stays as it was, and the list takes the keyboard.
    func cancelStudyLength() {
        guard isEditingStudyLength else { return }
        endStudyLength()
    }

    /// Before another choice on the card: a length the field reads is kept, anything else
    /// let go, and the field closes.
    private func settleStudyLength() {
        guard isEditingStudyLength else { return }
        if let length = StudyLength.parse(studyLengthDraft) {
            store.studySetup.length = length
            store.studySetup.mode = .timer
        }
        endStudyLength()
    }

    private func endStudyLength() {
        dropStudyLength()
        focusTheList()
    }

    /// Close the length field, if open, leaving the keyboard to whatever takes it next.
    func dropStudyLength() {
        guard isEditingStudyLength else { return }
        isEditingStudyLength = false
        studyLengthDraft = ""
        isStudyLengthRefused = false
    }

    // MARK: Zero

    /// A timer reached zero: the system's `Glass`, and a notification naming what was done,
    /// `45 min of Organic Chemistry done`, which the system shows when the user
    /// allowed it.
    func countdownDidFinish(_ done: StudyCountdownDone) {
        studySound.play()
        let name = done.pageTag.map { StudyClass.of($0, pages: store.takenPageTags, in: store).name }
        studyNotifier.post(StudyText.done(done, className: name))
    }
}

extension StudyRun {
    /// What the run is, as the clock's running line and the menu bar say it: `45 min timer`
    /// for a timer, `Stopwatch` for the stopwatch.
    var words: String {
        countdown.map { StudyText.minutes($0) + " timer" } ?? "Stopwatch"
    }
}
