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
        // Joseph: "i think I want the color back into the search so it's easier to identify".
        for choice in controller.studyClassChoices {
            XCTAssertEqual(choice.colorSlot, choice.tag.flatMap { store.tagColors.slot(for: $0) },
                           "\(choice.name) wears its page's colour, as its sidebar dot does")
        }
        XCTAssertNotNil(controller.studyClassChoices.first?.colorSlot)
        XCTAssertNil(controller.studyClassChoices.last?.colorSlot, "No class is grey")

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

    /// The find field takes the keyboard once, after the popover is up: claimed while the
    /// popover was still being presented, its first edit was ended without its field
    /// editor going, and the field drew `Find a class` behind what was typed.
    func testThePickersFindFieldDrawsOnlyWhatIsTyped() async throws {
        let controller = onTheClock(makeStore())
        _ = NSApplication.shared
        let host = NSHostingView(rootView: StudyView(controller: controller).frame(width: 420, height: 640))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640), styleMask: [.titled],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            controller.closeClassPicker()
            window.close()
        }
        await settle(host)

        XCTAssertTrue(controller.handle(KeyChord.letter("k", .command)))
        let (_, field) = try await pickerField(besides: window, host: host)
        field.currentEditor()?.insertText("hw")
        await settle(host)

        let editors = field.subviews.compactMap { ($0 as? NSClipView)?.documentView as? NSTextView }
        XCTAssertEqual(editors.map(\.string), ["hw"], "one field editor, holding what was typed")
        let rep = try XCTUnwrap(field.bitmapImageRepForCachingDisplay(in: field.bounds))
        field.cacheDisplay(in: field.bounds, to: rep)
        let inked = (0..<rep.pixelsWide).filter { x in
            (0..<rep.pixelsHigh).contains { y in
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return color.alphaComponent > 0.3 && color.redComponent + color.greenComponent + color.blueComponent < 2.4
            }
        }
        let typed = ("hw" as NSString).size(withAttributes: [.font: try XCTUnwrap(field.font)]).width
        let scale = CGFloat(rep.pixelsWide) / field.bounds.width
        XCTAssertLessThan(CGFloat(try XCTUnwrap(inked.last)), (typed + 6) * scale, "no placeholder drawn past the text")
    }

    /// The same keys as real key presses in the popover's find field, which holds the
    /// keyboard the moment the picker opens.
    func testThePickersFindFieldTakesTheKeysAsTheyArePressed() async throws {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "chem")
        let controller = onTheClock(store)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: StudyView(controller: controller).frame(width: 420, height: 640))
        let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640), styleMask: [.titled],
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

    /// Quick Capture's summon shows the Inbox through `show(_:)`, which closes the picker,
    /// as it closes every popover, and hands the keyboard to the capture field.
    func testShowingAnotherListClosesThePicker() {
        let store = makeStore()
        let controller = onTheClock(store)
        controller.toggleClassPicker()
        controller.typeInClassPicker("calc")
        controller.closeClassPicker()
        controller.toggleClassPicker()
        XCTAssertEqual(controller.classPickerQuery, "", "it opens empty")
        XCTAssertTrue(controller.isClassPickerOpen)
        controller.perform(.show(.inbox))
        XCTAssertTrue(controller.isClassPickerOpen, "no command runs while it is open")
        controller.summonCapture()
        XCTAssertFalse(controller.isClassPickerOpen, "showing the Inbox closed it")
        XCTAssertEqual(store.destination, .inbox)
        XCTAssertEqual(store.focus, .capturing)

        controller.perform(.show(.study))
        controller.toggleClassPicker()
        controller.startStudySetup()
        XCTAssertFalse(controller.isClassPickerOpen, "a start from elsewhere, such as the menu bar, closes it")
    }

    /// `Cmd-K`, and Study ▸ Choose Class…, close the picker they opened.
    func testCmdKClosesThePickerItOpened() {
        let store = makeStore()
        let controller = onTheClock(store)
        controller.perform(.openClassPicker)
        XCTAssertTrue(controller.isClassPickerOpen)
        XCTAssertTrue(controller.canPerform(.openClassPicker), "enabled while it is open")
        controller.perform(.openClassPicker)
        XCTAssertFalse(controller.isClassPickerOpen)
    }

    // MARK: - Left and Right

    /// While the picker is closed and nothing in the list is picked, `Left` and `Right`
    /// step to the class before or after the one picked, in the sidebar's order then No
    /// class, which no start changes, stopping at either end, where the key goes through;
    /// while it is open or a run goes on they do nothing.
    func testLeftAndRightStepTheClassInTheSidebarsOrder() {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "art")
        let controller = onTheClock(store)
        XCTAssertEqual(controller.studyClassStepOrder, ["art", "math", "chem", "history", nil],
                       "Art, Calculus, Organic Chemistry, World History, as the sidebar lists them")
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow)), "Art is first")
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertEqual(store.studySetup.pageTag, "math")
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertNil(store.studySetup.pageTag, "No class, last")
        XCTAssertFalse(controller.handle(KeyChord(.rightArrow)), "nothing after No class")
        XCTAssertTrue(controller.handle(KeyChord(.leftArrow)))
        XCTAssertEqual(store.studySetup.pageTag, "history")

        // A start makes a class the most recent in the picker, and moves nothing here.
        controller.startStopwatch(page: "history")
        controller.perform(.stopTimer)
        store.studySetup = StudySetup(pageTag: "chem")
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertEqual(store.studySetup.pageTag, "history", "the same next class as before")

        controller.toggleClassPicker()
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow)), "the picker is open")
        XCTAssertEqual(store.studySetup.pageTag, "history")
        controller.closeClassPicker()

        controller.perform(.toggleStudy)
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow)), "running: the setup cannot change")
        XCTAssertFalse(controller.handle(KeyChord(.rightArrow)), "either way")
        XCTAssertEqual(store.studySetup.pageTag, "history")
    }

    /// With a session picked in the list, `Left` and `Right` leave the class alone and go
    /// through; once nothing is picked they step it again.
    func testLeftAndRightLeaveTheClassAloneWhileASessionIsPicked() throws {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "chem")
        let controller = onTheClock(store)
        let session = try XCTUnwrap(store.sessions.values.first)
        controller.selectStudySession(session.id, on: session.startedAt)
        XCTAssertFalse(controller.handle(KeyChord(.rightArrow)), "a session is picked")
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow)))
        XCTAssertEqual(store.studySetup.pageTag, "chem")
        controller.letGoOfSession(session.id)
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertEqual(store.studySetup.pageTag, "history")
    }

    // MARK: - The keyboard after the picker

    /// The picker opened with `Cmd-K` in a mounted window, a class typed and picked with
    /// `Return`, then `Return` pressed in the window starts the timer: the list has the
    /// keyboard back. The same after `Esc`.
    func testTheWindowTakesTheKeyboardBackAsThePickerCloses() async throws {
        for closing in ["Return", "Esc"] {
            let store = makeStore()
            store.studySetup = StudySetup(pageTag: "chem")
            let controller = onTheClock(store)
            _ = NSApplication.shared
            let host = NSHostingView(rootView: RootContent(controller: controller).frame(width: 420, height: 640))
            let window = OffScreenWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 640), styleMask: [.titled],
                                         backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            await settle(host)

            window.sendEvent(try key("k", code: 40, modifiers: .command, in: window))
            let (popover, field) = try await pickerField(besides: window, host: host)
            field.currentEditor()?.insertText("hist")
            await settle(host)
            popover.sendEvent(try key(closing == "Return" ? "\r" : "\u{1b}", code: closing == "Return" ? 36 : 53, in: popover))
            await settle(host)
            XCTAssertFalse(controller.isClassPickerOpen, closing)
            XCTAssertEqual(store.studySetup.pageTag, closing == "Return" ? "history" : "chem", closing)

            window.sendEvent(try key("\r", code: 36, in: window))
            await settle(host)
            guard case .running(let session) = store.studyTimer else {
                window.close()
                return XCTFail("\(closing): Return in the window started nothing")
            }
            XCTAssertEqual(session.pageTag, closing == "Return" ? "history" : "chem", closing)
            window.close()
        }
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
        controller.pickStudyClass("chem")
        controller.pickStudyMode(.timer)
        XCTAssertEqual(controller.studyCardFace.phase, .done, "a choice that changes nothing keeps Done")
        controller.stepStudyClass(by: 1)
        XCTAssertEqual(controller.studyCardFace, StudyCardFace(phase: .ready, digits: "0:25:00"))
        XCTAssertNotNil(store.sessions.values.first { $0.pageTag == "chem" && $0.endedAt != nil }, "the record stays")
    }

    /// Idle, running and at `Done` the clock is one height, and its round button sits at
    /// one place, so starting and stopping never moves the digits or the button.
    func testTheClockKeepsItsHeightAndItsButtonInEveryState() async throws {
        let store = makeStore()
        store.studySetup = StudySetup(pageTag: "chem", mode: .timer, length: minutes(25))
        let controller = onTheClock(store)
        for width in [Theme.windowMinWidth, 900] {
            func measure() async throws -> (height: CGFloat, buttonFoot: Int) {
                let host = NSHostingView(rootView: StudyClockView(controller: controller).frame(width: width))
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                await settle(host)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                // Down the middle, the last strongly coloured pixel: the foot of the button's
                // ring, below the digits, which are coloured too while running.
                let column = bitmap.pixelsWide / 2
                let foot = (0..<bitmap.pixelsHigh).last { row in
                    guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return false }
                    return color.saturationComponent > 0.5 && color.brightnessComponent > 0.4
                }
                return (host.fittingSize.height, try XCTUnwrap(foot, "the button is drawn"))
            }
            let idle = try await measure()
            controller.perform(.toggleStudy)
            let running = try await measure()
            store.clock = AppFixtures.clock.advanced(by: minutes(30))
            controller.studyTicker.tick()
            XCTAssertEqual(controller.studyCardPhase, .done)
            let done = try await measure()
            XCTAssertEqual(running.height, idle.height, "\(width): running is the height idle is")
            XCTAssertEqual(done.height, idle.height, "\(width): and so is Done")
            XCTAssertEqual(running.buttonFoot, idle.buttonFoot, "\(width): Stop sits where Start does")
            XCTAssertEqual(done.buttonFoot, idle.buttonFoot, "\(width)")
            store.clock = AppFixtures.clock
            controller.pickStudyClass("chem")
            controller.pickStudyMode(.stopwatch)
            controller.pickStudyMode(.timer)
        }
        XCTAssertEqual(StudyClockHint.text(for: .running), "Return or Space stops", "the line under Stop says how")
        XCTAssertEqual(StudyClockHint.text(for: .ready), "Return starts  ·  ⌘K picks a class")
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
        XCTAssertEqual(button.fittingSize.height, Theme.studyClassTitleHeight, accuracy: 0.5, "on one line")
        let short = NSHostingView(rootView: StudyClassButton(controller: controller, name: "Art"))
        XCTAssertLessThan(short.fittingSize.width, 100, "a short name keeps the button short")

        let row = NSHostingView(rootView: StudyClassPickerRow(
            choice: StudyClassChoice(tag: "x", name: long, week: minutes(95)), isPicked: true, isHighlighted: false,
            action: {}, hover: {}).frame(width: Theme.studyPickerWidth - 2 * Theme.studyPickerPadding))
        XCTAssertEqual(row.fittingSize.height, Theme.studyPickerRowHeight, accuracy: 0.5, "one line, its time kept")
    }

    // MARK: - The class title

    /// The class button is a title, not a pop-up: no bezel, no accent square, a faint tint
    /// only while hovered, open or pressed. Joseph: "the drop down is fine but the initial
    /// thing is bad".
    func testTheClassButtonIsATitleWithATintOnlyWhenTouched() throws {
        XCTAssertEqual(StudyClassTitleStyle.tint(isPressed: false, isHovering: false, isOpen: false), 0, "at rest, no fill at all")
        XCTAssertEqual(StudyClassTitleStyle.tint(isPressed: false, isHovering: true, isOpen: false), Theme.studyClassHoverOpacity)
        XCTAssertEqual(StudyClassTitleStyle.tint(isPressed: false, isHovering: false, isOpen: true), Theme.studyClassHoverOpacity,
                       "and while its picker is open")
        XCTAssertGreaterThan(StudyClassTitleStyle.tint(isPressed: true, isHovering: true, isOpen: false), Theme.studyClassHoverOpacity)

        // At rest it draws only its words: no bezel at its edge, nothing in the accent's hue.
        let store = makeStore()
        let controller = onTheClock(store)
        let host = NSHostingView(rootView: StudyClassButton(controller: controller, name: "Art")
            .background(Color.white).environment(\.colorScheme, .light))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        for y in 0..<bitmap.pixelsHigh {
            let color = try XCTUnwrap(bitmap.colorAt(x: 1, y: y)?.usingColorSpace(.deviceRGB))
            XCTAssertGreaterThan(color.brightnessComponent, 0.99, "the edge before the name is the background: row \(y)")
        }
        var saturated = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.saturationComponent > 0.4 { saturated += 1 }
            }
        }
        XCTAssertEqual(saturated, 0, "no accent square")
    }

    // MARK: - Helpers

    /// The popover's window and its find field, once the popover is up: a condition met
    /// within turns of the main queue, never a time waited out.
    private func pickerField(besides window: NSWindow, host: NSView) async throws -> (NSWindow, NSTextField) {
        for _ in 0..<50 {
            await settle(host)
            for candidate in NSApp.windows where candidate.isVisible && candidate !== window {
                if let field = descendants(candidate.contentView ?? NSView()).compactMap({ $0 as? NSTextField })
                    .first(where: { $0.placeholderString == "Find a class" }), field.currentEditor() != nil {
                    return (candidate, field)
                }
            }
        }
        XCTFail("the picker never opened")
        throw CancellationError()
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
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
