import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The Study view's clock, One Clock slice 3: the class picker, which lists the classes
/// timed most recently first and No class last, filters by any part of a name, and takes
/// `Up`, `Down`, `Return` and `Esc`; `Cmd-K` opening it; `Left` and `Right` stepping the
/// class while it is closed; the length stepper; the setup as text while a run goes on;
/// and a long class name giving way in the button and the list.
///
/// Every clock is injected; nothing waits for real time.
@MainActor
final class StudyClockTests: XCTestCase {
    /// The store holds its undo manager weakly; the test keeps it.
    private let undo: UndoManager = {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return undo
    }()

    private func minutes(_ count: Double) -> TimeInterval { count * 60 }

    /// Four pages in the sidebar's order, `art`, `chem`, `history` and `math`; Calculus timed
    /// on Monday morning, then Organic Chemistry that afternoon, so the most recent first is Organic
    /// Chemistry, then Calculus, then Art and World History, then No class.
    private func makeStore() -> TaskStore {
        let store = TaskStore(clock: AppFixtures.clock)
        store.undoManager = undo
        store.lastSeenAt = AppFixtures.now
        for (tag, title) in [("art", nil), ("chem", "Organic Chemistry"), ("history", "World History"), ("math", "Calculus")] {
            XCTAssertNotNil(store.createPage(tag: tag, title: title))
        }
        for (tag, hour, length) in [("math", 9, 50.0), ("chem", 14, 75.0)] {
            let start = AppFixtures.date(2026, 9, 21, hour)
            store.upsertSession(StudySession(pageTag: tag, startedAt: start, endedAt: start + minutes(length),
                                             createdAt: start, updatedAt: start, timedHere: true))
        }
        undo.removeAllActions()
        return store
    }

    /// A controller on the Study view, the list holding the keyboard.
    private func onTheClock(_ store: TaskStore) -> AppController {
        let controller = AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: TickScheduler(), activity: RecordingActivity(), notifications: NotificationCenter()))
        controller.perform(.show(.study))
        XCTAssertEqual(store.focus, .browsing)
        return controller
    }

    private func names(_ choices: [StudyClassChoice]) -> [String] { choices.map(\.name) }

    // MARK: - The picker's list

    func testThePickerListsRecentClassesFirstAndNoClassLast() {
        let store = makeStore()
        let controller = onTheClock(store)
        XCTAssertEqual(names(controller.studyClassChoices),
                       ["Organic Chemistry", "Calculus", "Art", "World History", "No class"],
                       "the most recently started first, then the sidebar's order, then No class")
        XCTAssertEqual(controller.studyClassChoices.map(\.week), [minutes(75), minutes(50), 0, 0, 0],
                       "each with this week's time on it")

        // Starting a class makes it the most recent.
        controller.startStopwatch(page: "history")
        XCTAssertEqual(names(controller.studyClassChoices).first, "World History")
        XCTAssertEqual(names(controller.studyClassChoices).last, "No class")
    }

    func testTypingFiltersByAnyPartOfAName() {
        let store = makeStore()
        let controller = onTheClock(store)
        controller.perform(.openClassPicker)
        XCTAssertEqual(controller.classPickerMatches.count, 5, "everything while nothing is typed")
        controller.typeInClassPicker("IST")
        XCTAssertEqual(names(controller.classPickerMatches), ["Organic Chemistry", "World History"],
                       "the middle of a name, ignoring case, in the list's order")
        XCTAssertEqual(controller.classPickerHighlight, 0, "the first match is highlighted")
        controller.typeInClassPicker("  calc ")
        XCTAssertEqual(names(controller.classPickerMatches), ["Calculus"], "the spaces around it are ignored")
        controller.typeInClassPicker("math")
        XCTAssertEqual(names(controller.classPickerMatches), ["Calculus"], "a page's tag finds it too")
        controller.typeInClassPicker("no cl")
        XCTAssertEqual(names(controller.classPickerMatches), ["No class"])
        controller.typeInClassPicker("zzz")
        XCTAssertEqual(controller.classPickerMatches, [])
        controller.perform(.openClassPicker)
    }

    // MARK: - Its keys

    /// The picker opens on the class picked now; `Down` and `Up` move, stopping at either
    /// end; `Return` picks and closes; `Esc` closes and changes nothing.
    func testUpDownReturnAndEscInTheList() {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "math")
        let controller = onTheClock(store)
        controller.toggleClassPicker()
        XCTAssertTrue(controller.isClassPickerOpen)
        XCTAssertEqual(controller.classPickerHighlight, 1, "on Calculus, the class picked now")
        controller.moveClassPickerHighlight(by: 1)
        controller.moveClassPickerHighlight(by: 1)
        XCTAssertEqual(controller.classPickerHighlight, 3)
        for _ in 0..<5 { controller.moveClassPickerHighlight(by: 1) }
        XCTAssertEqual(controller.classPickerHighlight, 4, "stops at No class")
        for _ in 0..<9 { controller.moveClassPickerHighlight(by: -1) }
        XCTAssertEqual(controller.classPickerHighlight, 0, "stops at the top")
        controller.moveClassPickerHighlight(by: 2)
        controller.chooseHighlightedClass()
        XCTAssertFalse(controller.isClassPickerOpen, "Return closes it")
        XCTAssertEqual(store.studySetup.pageTag, "art", "and picks the highlighted class")

        controller.toggleClassPicker()
        controller.moveClassPickerHighlight(by: 1)
        controller.closeClassPicker()
        XCTAssertFalse(controller.isClassPickerOpen)
        XCTAssertEqual(store.studySetup.pageTag, "art", "Esc changes nothing")

        controller.toggleClassPicker()
        controller.typeInClassPicker("zzz")
        controller.chooseHighlightedClass()
        XCTAssertTrue(controller.isClassPickerOpen, "Return with nothing matching does nothing")
        XCTAssertEqual(store.studySetup.pageTag, "art")
    }

    /// The same keys as real key presses in the popover's find field, which holds the
    /// keyboard the moment the picker opens.
    func testThePickersFindFieldTakesTheKeysAsTheyArePressed() async throws {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "chem")
        let controller = onTheClock(store)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: StudyView(controller: controller).frame(width: 420, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            controller.closeClassPicker()
            window.close()
        }
        await settle(host)

        XCTAssertTrue(controller.handle(KeyChord.letter("k", .command)), "Cmd-K opens it")
        let (popover, field) = try await pickerField(besides: window, host: host)
        XCTAssertTrue(popover.firstResponder === field.currentEditor() || popover.firstResponder === field,
                      "the find field holds the keyboard")

        popover.sendEvent(try key(XCTUnwrap(Self.down), code: 125, in: popover))
        await settle(host)
        XCTAssertEqual(controller.classPickerHighlight, 1, "Down moves from Organic Chemistry")
        field.currentEditor()?.insertText("hist")
        await settle(host)
        XCTAssertEqual(names(controller.classPickerMatches), ["World History"])
        popover.sendEvent(try key("\r", code: 36, in: popover))
        await settle(host)
        XCTAssertFalse(controller.isClassPickerOpen, "Return picked and closed")
        XCTAssertEqual(store.studySetup.pageTag, "history")

        controller.toggleClassPicker()
        let (again, _) = try await pickerField(besides: window, host: host)
        again.sendEvent(try key("\u{1b}", code: 53, in: again))
        await settle(host)
        XCTAssertFalse(controller.isClassPickerOpen, "Esc closed it")
        XCTAssertEqual(store.studySetup.pageTag, "history", "and changed nothing")
    }

    private static let down = String(UnicodeScalar(NSDownArrowFunctionKey).map(Character.init) ?? " ")

    func testCmdKOpensThePickerOnlyOnTheStudyViewWhileIdle() {
        let store = makeStore()
        let controller = onTheClock(store)
        XCTAssertTrue(controller.handle(KeyChord.letter("k", .command)))
        XCTAssertTrue(controller.isClassPickerOpen)
        XCTAssertFalse(controller.canPerform(.toggleTimer), "no command runs under the picker")
        controller.closeClassPicker()

        controller.perform(.toggleStudy)
        XCTAssertFalse(controller.handle(KeyChord.letter("k", .command)), "running: the setup cannot change")
        XCTAssertFalse(controller.isClassPickerOpen)
        controller.toggleClassPicker()
        XCTAssertFalse(controller.isClassPickerOpen, "nor from the button")
        controller.perform(.stopTimer)

        controller.perform(.show(.today))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertFalse(controller.handle(KeyChord.letter("k", .command)), "Today has no clock: the key goes through")
        XCTAssertFalse(controller.isClassPickerOpen)
    }

    /// Showing another list closes the picker, as it closes every popover.
    func testShowingAnotherListClosesThePicker() {
        let store = makeStore()
        let controller = onTheClock(store)
        controller.toggleClassPicker()
        controller.typeInClassPicker("calc")
        controller.closeClassPicker()
        controller.toggleClassPicker()
        XCTAssertEqual(controller.classPickerQuery, "", "it opens empty")
        controller.perform(.show(.inbox))
        XCTAssertTrue(controller.isClassPickerOpen, "no command runs while it is open")
        controller.closeClassPicker()
        controller.perform(.show(.inbox))
        controller.perform(.show(.study))
        controller.toggleClassPicker()
        controller.startStudySetup()
        XCTAssertFalse(controller.isClassPickerOpen, "a start from elsewhere, such as the menu bar, closes it")
    }

    // MARK: - Left and Right

    /// While the picker is closed, `Left` and `Right` step to the class before or after
    /// the one picked, in the picker's order, stopping at either end, where the key goes
    /// through; while it is open or a run goes on they do nothing.
    func testLeftAndRightStepTheClassWhileThePickerIsClosed() {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "chem")
        let controller = onTheClock(store)
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow)), "Organic Chemistry is first")
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertEqual(store.studySetup.pageTag, "math")
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertNil(store.studySetup.pageTag, "No class, last")
        XCTAssertFalse(controller.handle(KeyChord(.rightArrow)), "nothing after No class")
        XCTAssertTrue(controller.handle(KeyChord(.leftArrow)))
        XCTAssertEqual(store.studySetup.pageTag, "history")

        controller.toggleClassPicker()
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow)), "the picker is open")
        XCTAssertEqual(store.studySetup.pageTag, "history")
        controller.closeClassPicker()

        controller.perform(.toggleStudy)
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow)), "running: the setup cannot change")
        XCTAssertFalse(controller.handle(KeyChord(.rightArrow)), "either way")
        XCTAssertEqual(store.studySetup.pageTag, "history")
    }

    // MARK: - The length stepper

    func testTheLengthStepsByFiveMinutesAndCanBeTyped() {
        XCTAssertEqual(AppController.steppedStudyLength(minutes(45), by: 1), minutes(50))
        XCTAssertEqual(AppController.steppedStudyLength(minutes(45), by: -1), minutes(40))
        XCTAssertEqual(AppController.steppedStudyLength(minutes(52), by: 1), minutes(55), "to the next multiple of 5")
        XCTAssertEqual(AppController.steppedStudyLength(minutes(52), by: -1), minutes(50))
        XCTAssertNil(AppController.steppedStudyLength(minutes(5), by: -1), "never under 5 minutes")
        XCTAssertEqual(AppController.steppedStudyLength(minutes(3), by: 1), minutes(5))
        XCTAssertNil(AppController.steppedStudyLength(StudyLength.longest, by: 1), "never over a day")

        let store = makeStore()
        let controller = onTheClock(store)
        XCTAssertEqual(store.studySetup.mode, .stopwatch)
        controller.stepStudyLength(by: 1)
        XCTAssertEqual(store.studySetup, StudySetup(mode: .timer, length: minutes(50)), "a step picks the timer")
        controller.beginStudyLength()
        controller.studyLengthDraft = "1:15"
        controller.stepStudyLength(by: -1)
        XCTAssertFalse(controller.isEditingStudyLength)
        XCTAssertEqual(store.studySetup.length, minutes(70), "a length being typed is read before the step")
        XCTAssertEqual(controller.studyCardFace.digits, "1:10:00")
    }

    // MARK: - While a run goes on

    func testWhileRunningTheSetupShowsAsText() {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "chem", mode: .timer, length: minutes(45))
        let controller = onTheClock(store)
        XCTAssertNil(controller.studyRunLine, "ready: the controls")
        controller.perform(.toggleStudy)
        XCTAssertEqual(controller.studyRunLine?.studyClass.name, "Organic Chemistry")
        XCTAssertEqual(controller.studyRunLine?.words, "45 min timer")
        controller.perform(.stopTimer)
        store.studySetup = StudySetup(pageTag: nil, mode: .timer, length: minutes(75))
        controller.perform(.toggleStudy)
        XCTAssertEqual(controller.studyRunLine?.studyClass.name, "No class")
        XCTAssertEqual(controller.studyRunLine?.words, "1 hr 15 min timer")
        controller.perform(.stopTimer)
        controller.startStopwatch(page: "math")
        XCTAssertEqual(controller.studyRunLine?.words, "Stopwatch")
    }

    /// Once a timer is done, a change of the setup lets `Done` go, so the clock shows what
    /// it will start.
    func testAChoiceAfterZeroShowsTheSetupItWillStart() {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "chem", mode: .timer, length: minutes(25))
        let controller = onTheClock(store)
        controller.perform(.toggleStudy)
        store.clock = AppFixtures.clock.advanced(by: minutes(30))
        controller.studyTicker.tick()
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .done, digits: "0:00:00"))
        controller.stepStudyClass(by: 1)
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .ready, digits: "0:25:00"))
        XCTAssertNotNil(store.sessions.values.first { $0.pageTag == "chem" && $0.endedAt != nil }, "the record stays")
    }

    // MARK: - A long class name

    /// A very long name gives way at its end, in the button, which never grows past its
    /// widest, and in a row of the picker, which stays one line.
    func testALongClassNameTruncatesInTheButtonAndTheList() {
        let store = makeStore()
        let controller = onTheClock(store)
        let long = "Introduction to the History of Mathematics and Its Many Applications in Science"
        let button = NSHostingView(rootView: StudyClassButton(controller: controller, name: long))
        XCTAssertEqual(button.fittingSize.width, Theme.studyClassButtonMaxWidth, accuracy: 0.5, "it stops at its widest")
        XCTAssertEqual(button.fittingSize.height, Theme.studyControlHeight, accuracy: 0.5, "on one line")
        let short = NSHostingView(rootView: StudyClassButton(controller: controller, name: "Art"))
        XCTAssertLessThan(short.fittingSize.width, 100, "a short name keeps the button short")

        let row = NSHostingView(rootView: StudyClassPickerRow(
            choice: StudyClassChoice(tag: "x", name: long, week: minutes(95)), isPicked: true, isHighlighted: false,
            action: {}, hover: {}).frame(width: Theme.studyPickerWidth - 2 * Theme.studyPickerPadding))
        XCTAssertEqual(row.fittingSize.height, Theme.studyPickerRowHeight, accuracy: 0.5, "one line, its time kept")
    }

    // MARK: - Helpers

    private func pickerField(besides window: NSWindow, host: NSView) async throws -> (NSWindow, NSTextField) {
        for _ in 0..<40 {
            await settle(host)
            for candidate in NSApp.windows where candidate.isVisible && candidate !== window {
                if let field = descendants(candidate.contentView ?? NSView()).compactMap({ $0 as? NSTextField })
                    .first(where: { $0.placeholderString == "Find a class" }) {
                    return (candidate, field)
                }
            }
            try await _Concurrency.Task.sleep(for: .milliseconds(25))
        }
        XCTFail("the picker never opened")
        throw CancellationError()
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func key(_ characters: String, code: UInt16, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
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
