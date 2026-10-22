import Foundation
import TickCore

// MARK: - What the card shows

/// The quick start card's face: which of its four looks it has, and its large digits.
///
/// Worked out from the timer, the run and the remembered setup alone, so a test reads what
/// the card shows without drawing it.
struct StudyCardFace: Equatable {
    enum Phase: Equatable {
        /// Nothing runs: the setup's chips, the digits ready, and Start.
        case ready
        /// A session runs: the setup as text, the digits counting, Pause and Stop.
        case running
        /// On a break: the setup as text, the digits held, Resume and Stop.
        case onBreak
        /// A timer reached zero: `Done` at `0:00:00`, with the chips and Start for the next.
        case done
    }

    var phase: Phase

    /// The run's clock, hours, minutes and seconds: the stopwatch's total across breaks,
    /// a countdown's time left, or, ready, `0:00:00` for the stopwatch and the length for
    /// a timer.
    var digits: String

    /// `true` while the setup can change: nothing runs, and no break waits.
    var takesChoices: Bool { phase == .ready || phase == .done }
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
        case .onBreak: .onBreak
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
        case .running, .onBreak:
            guard let run else { return StudyCardFace(phase: phase, digits: StudyTime.dial(0)) }
            if let left = store.timeLeft(in: run) {
                return StudyCardFace(phase: phase, digits: StudyTime.dial(left, roundingUp: true))
            }
            return StudyCardFace(phase: phase, digits: StudyTime.dial(store.timeWorked(in: run)))
        }
    }

    /// While a run goes on, what it is as one line of text: `World History · Homework ·
    /// 45m timer`, or `· Stopwatch`; `nil` while the card takes choices.
    var studyRunLine: (studyClass: StudyClass, words: String)? {
        let pageTag: String?
        let kind: StudySession.Kind
        switch store.studyTimer {
        case .idle: return nil
        case .running(let session): (pageTag, kind) = (session.pageTag, session.kind)
        case .onBreak(let onBreak): (pageTag, kind) = (onBreak.pageTag, onBreak.kind)
        }
        let studyClass = StudyClass.of(pageTag, pages: store.takenPageTags, in: store)
        let mode = store.currentStudyRun?.countdown.map { StudyTime.text($0) + " timer" } ?? "Stopwatch"
        return (studyClass, kind.title + " · " + mode)
    }

    /// The classes the card offers, in the sidebar's order, so a chip never moves.
    var studyCardClasses: [SidebarPage] { store.sidebarPages() }

    // MARK: Choosing

    /// Pick the class the card starts: a page's tag, or `nil` for no class. Like every
    /// choice on the card, it waits while a run goes on, whose setup cannot change.
    func pickStudyClass(_ tag: String?) {
        if let tag, !store.takenPageTags.contains(tag) { return }
        changeStudySetup { $0.pageTag = tag }
    }

    func pickStudyKind(_ kind: StudySession.Kind) {
        changeStudySetup { $0.kind = kind }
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

    /// Change the remembered setup, while the card takes choices. The length field moves
    /// on first, keeping a length it can read.
    private func changeStudySetup(_ change: (inout StudySetup) -> Void) {
        guard acceptsInput, !isShowingShortcuts, studyCardFace.takesChoices else { return }
        settleStudyLength()
        var setup = studyCardSetup
        change(&setup)
        store.studySetup = setup
    }

    // MARK: Starting

    /// `Return` on the card, its Start button, or the menu bar's `Start <setup>`: start the
    /// remembered setup, while nothing runs.
    func startStudySetup() {
        guard store.studyTimer == .idle else { return }
        startStudy(studyCardSetup)
    }

    /// Start a stopwatch on `page` as `kind`, keeping the timer's remembered length: the
    /// menu bar's Start Study and Start Homework, and a page's play button.
    func startStopwatch(page: String?, kind: StudySession.Kind) {
        startStudy(StudySetup(pageTag: page, kind: kind, mode: .stopwatch, length: store.studySetup.length))
    }

    /// Every start from the window and the menu bar comes through here. The first time a
    /// timer starts in a launch, Tick asks to post notifications, so the timer can say when
    /// it is done; the system asks the user only once.
    @discardableResult
    func startStudy(_ setup: StudySetup) -> StudySession? {
        guard acceptsInput, let session = store.startStudy(setup) else { return nil }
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

    /// A click on the card's Pause or Resume, as `Space`.
    func pressStudyPause() {
        guard acceptsInput, !isShowingShortcuts else { return }
        touch()
        switch store.studyTimer {
        case .running: store.pauseTimer()
        case .onBreak: store.resumeTimer()
        case .idle: break
        }
    }

    // MARK: The length field

    /// A click in the card's length field: it takes the keyboard, holding the length
    /// picked when it is not one of the four named ones.
    func beginStudyLength() {
        guard acceptsInput, !isShowingShortcuts, !isEditingStudyLength, studyCardFace.takesChoices else { return }
        let setup = studyCardSetup
        studyLengthDraft = StudySetup.lengths.contains(setup.length) ? "" : StudyTime.text(setup.length)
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
    /// `45 min of Organic Chemistry homework done`, which the system shows when the user
    /// allowed it.
    func countdownDidFinish(_ done: StudyCountdownDone) {
        studySound.play()
        let name = done.pageTag.map { StudyClass.of($0, pages: store.takenPageTags, in: store).name }
        studyNotifier.post(StudyText.done(done, className: name))
    }
}
