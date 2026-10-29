import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The Study view: its sidebar row, its totals against the day maths, what the main view
/// shows and what waits in Details, its legible figures, its day list, the week's lines
/// and calendar columns, hovering and clicking them, and a beat that redraws only its live
/// times.
///
/// Every clock is injected and every beat is run by hand; nothing waits for real time.
@MainActor
final class StudyViewTests: XCTestCase {
    private var undo: UndoManager?

    private func fixture(running: Bool = true) -> TaskStore {
        let (store, undo) = StudyFixtures.store(running: running)
        self.undo = undo
        return store
    }

    private func makeController(_ store: TaskStore, scheduler: TickScheduler = TickScheduler(),
                                activity: RecordingActivity = RecordingActivity()) -> AppController {
        AppController(store: store, studyTicker: StudyTicker(
            store: store, scheduler: scheduler, activity: activity, notifications: NotificationCenter()))
    }

    private var calendar: Calendar { AppFixtures.calendar }

    /// The days of the interval, midnight to midnight, worked out apart from the maths
    /// under test.
    private func days(of interval: DateInterval) -> [DateInterval] {
        var days: [DateInterval] = []
        var start = interval.start
        while start < interval.end, let day = calendar.dateInterval(of: .day, for: start) {
            days.append(day)
            start = day.end
        }
        return days
    }

    /// The time `sessions` spent inside `interval`, by plain interval overlap.
    private func overlap(_ sessions: some Sequence<StudySession>, _ interval: DateInterval, now: Date) -> TimeInterval {
        sessions.reduce(0) { total, session in
            let end = session.endedAt ?? now
            let start = max(session.startedAt, interval.start)
            return total + max(0, min(end, interval.end).timeIntervalSince(start))
        }
    }

    // MARK: - The sidebar's Study row

    /// The Study row is a destination like the others: shown, and opened on today and this
    /// week with nothing picked; Tick still opens on the Inbox.
    func testTheStudyRowShowsTheStudyView() throws {
        let remembered = RememberedSession()
        let store = TaskStore(clock: AppFixtures.clock, session: remembered)
        let controller = makeController(store)
        XCTAssertTrue(controller.canPerform(.show(.study)))
        controller.perform(.show(.study))
        XCTAssertEqual(store.destination, .study)
        XCTAssertEqual(TaskStore(clock: AppFixtures.clock, session: remembered).destination, .inbox, "Tick opens on the Inbox")

        // Leaving and coming back opens on today and this week, with nothing picked.
        controller.stepStudyWeek(by: -2)
        controller.showStudyDay(AppFixtures.date(2026, 9, 8))
        controller.selectStudySession(UUID(), on: AppFixtures.date(2026, 9, 1))
        controller.perform(.show(.today))
        controller.perform(.show(.study))
        XCTAssertNil(controller.studyDay)
        XCTAssertNil(controller.studyWeek)
        XCTAssertNil(controller.selectedSessionID)
    }

    /// The row counts today's study time, `1h 25m`, and nothing at zero, and `Cmd-3` opens
    /// it, the one digit it takes, so the pages keep `Cmd-4` to `Cmd-9`.
    func testTheStudyRowCountsTodayAndTakesCommandThree() {
        XCTAssertNil(StudySidebarRow.count(0), "nothing at zero")
        XCTAssertEqual(StudySidebarRow.count(85 * 60), "1h 25m")
        XCTAssertEqual(StudySidebarRow.count(40), "<1m")
        let store = fixture()
        XCTAssertEqual(StudySidebarRow.count(store.studyTime(in: .day(containing: store.now))), "2h 30m")

        for digit in 1...9 {
            for mode in [FocusMode.browsing, .capturing] {
                let action = KeyRouter.action(for: .letter(Character(String(digit)), .command), in: mode, hasSelection: false)
                XCTAssertEqual(action == .show(.study), digit == 3, "Cmd-\(digit)")
            }
        }
        let controller = makeController(store)
        XCTAssertEqual(controller.numberedPages, ["calc", "chem", "spanish", "history"], "the pages keep their digits")
        controller.perform(.show(.study))
        controller.perform(.showPage(number: 4))
        XCTAssertEqual(store.destination, .page("calc"), "Cmd-4 is still the first page")
    }

    /// The Study view lists no task and has no capture bar: a key that acts on a row finds
    /// none, the footer counts none, the list holds the keyboard, a typed letter is nobody's,
    /// `Cmd-N` shows the Inbox with its field ready, and a search shows its field over the
    /// Study view and every list's matches in its place.
    func testTheStudyViewListsNoTaskHasNoCaptureBarAndSearchStillWorks() throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.inbox))
        store.selectedTaskID = store.orderedTaskIDs().first
        XCTAssertNotNil(store.selectedTaskID)
        controller.perform(.focusCapture)
        controller.captureText = "half typed"
        controller.perform(.show(.study))
        XCTAssertEqual(store.orderedTaskIDs(), [])
        XCTAssertNil(store.selectedTaskID, "no hidden row stays selected for Space or a date key")
        XCTAssertFalse(controller.canPerform(.toggleComplete))
        XCTAssertEqual(store.openCountOnScreen, 0)
        XCTAssertTrue(controller.isCaptureBarHidden)
        XCTAssertEqual(store.focus, .browsing, "the list holds the keyboard, though the field had it")
        XCTAssertEqual(controller.captureText, "half typed", "the draft waits for the lists")

        XCTAssertFalse(controller.handle(.letter("b")), "a letter is nobody's, and goes through")
        XCTAssertEqual(controller.captureText, "half typed")
        XCTAssertEqual(store.destination, .study)

        XCTAssertTrue(controller.handle(.letter("n", .command)))
        XCTAssertEqual(store.destination, .inbox, "Cmd-N shows the Inbox")
        XCTAssertEqual(store.focus, .capturing)
        XCTAssertFalse(controller.isCaptureBarHidden)
        controller.captureText = "buy flashcards"
        controller.perform(.commitCapture(verbatim: false))
        XCTAssertTrue(store.tasks.contains { $0.title == "buy flashcards" }, "added, to the Inbox")

        controller.perform(.show(.study))
        controller.perform(.beginFilter)
        XCTAssertFalse(controller.isCaptureBarHidden, "a search shows its field")
        XCTAssertEqual(store.focus, .capturing)
        store.filterText = "chapter"
        XCTAssertTrue(store.isSearching)
        XCTAssertFalse(controller.isStudyViewShown, "its matches stand in for the Study view")
        XCTAssertEqual(store.groupedTasks().flatMap(\.tasks).map(\.title), ["read chapter 5 #history"])
        controller.perform(.clearFilter)
        controller.perform(.clearFilter)
        XCTAssertTrue(controller.isCaptureBarHidden, "closing the search hides the bar again")
        XCTAssertEqual(store.focus, .browsing)
    }

    /// Tick opening on the Study view, its capture field holding the keyboard as at every
    /// launch, hands the keyboard to the list once it is drawn, so `Return` reaches the card.
    func testOpeningOnTheStudyViewHandsTheKeyboardToTheList() async throws {
        let store = fixture(running: false)
        store.destination = .study
        let controller = makeController(store)
        XCTAssertEqual(store.focus, .capturing, "as at launch")
        let host = NSHostingView(rootView: RootContent(controller: controller).frame(width: 420, height: 640))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.titled],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        await settle(host)
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        XCTAssertNotEqual(store.studyTimer, .idle, "Return started the card's setup")
    }

    /// The Study view holds no rows, so a drag has nothing to pick up there and the drop
    /// rule offers it no place, and `Cmd-Up` moves nothing; a search shown in its place is
    /// a filtered list, where no drag begins in any list.
    func testTheStudyViewOffersNoDragAndTakesNoDrop() throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        XCTAssertTrue(store.groupedTasks().isEmpty, "no group to drag in or drop into")
        let task = try XCTUnwrap(store.tasks.first { $0.title == "call mom" })
        XCTAssertNil(store.group(of: task))
        let rule = store.dropRule(for: task.id, into: store.groupedTasks().map(\.group))
        for group in [ListGroup.section(.today), .noDate, .page("history")] {
            XCTAssertNil(rule.landing(at: 0, in: group))
        }
        let before = store.tasks
        store.moveWithinSection(task.id, by: 1)
        XCTAssertEqual(store.tasks, before, "Cmd-Down moves nothing")
    }

    // MARK: - Every total matches the day maths

    /// Today, this week, this month and all time are each the sum of their days, every
    /// day the sessions' overlap with it, the running session up to now and the session
    /// across midnight on both days; time by class adds up to the period's total for every
    /// choice of the period picker.
    func testEveryTotalMatchesTheDayMaths() throws {
        let store = fixture()
        let now = store.now
        let sessions = Array(store.sessions.values)
        let totals = store.studyTotals()
        let today = try XCTUnwrap(calendar.dateInterval(of: .day, for: now))
        var monday = calendar
        monday.firstWeekday = 2
        let week = try XCTUnwrap(monday.dateInterval(of: .weekOfYear, for: now))
        let month = try XCTUnwrap(calendar.dateInterval(of: .month, for: now))

        XCTAssertEqual(totals.today, overlap(sessions, today, now: now))
        XCTAssertEqual(totals.today, (45 + 65 + 40) * 60, "Thursday: Spanish, History, and History running for 40 minutes")
        XCTAssertEqual(totals.week, days(of: week).reduce(0) { $0 + overlap(sessions, $1, now: now) })
        XCTAssertEqual(totals.week, store.studyWeek(containing: now).days.reduce(0) { total, day in
            total + overlap(sessions, day.interval, now: now)
        })
        XCTAssertEqual(totals.month, days(of: month).reduce(0) { $0 + overlap(sessions, $1, now: now) })
        XCTAssertEqual(totals.allTime, sessions.reduce(0) { $0 + (($1.endedAt ?? now).timeIntervalSince($1.startedAt)) })
        XCTAssertEqual(StudyTime.text(totals.today), "2h 30m")
        XCTAssertEqual(StudyTime.text(totals.week), "11h 25m")
        XCTAssertEqual(store.studyWeek(containing: now).total, totals.week, "the week's lines add up to the same")

        // Tuesday night's session counts 30 minutes on Tuesday and 40 on Wednesday.
        let tuesday = try XCTUnwrap(calendar.dateInterval(of: .day, for: AppFixtures.date(2026, 9, 22, 12)))
        let late = try XCTUnwrap(sessions.first { $0.startedAt == AppFixtures.date(2026, 9, 22, 23, 30) })
        XCTAssertEqual(overlap([late], tuesday, now: now), 30 * 60)
        XCTAssertEqual(store.studySessions(on: tuesday.end).map(\.id).contains(late.id), true, "listed on Wednesday too")

        for range in AppController.StudyRange.allCases {
            let period = range.period(at: now)
            let total = store.studyTime(in: period)
            let classes = store.studyTimeByClass(in: period)
            XCTAssertEqual(classes.reduce(0) { $0 + $1.time }, total, accuracy: 0.001, "\(range)")
            XCTAssertEqual(classes.map(\.time), classes.map(\.time).sorted(by: >), "largest first, \(range)")
        }
        XCTAssertEqual(store.studyTime(in: AppController.StudyRange.week.period(at: now)), totals.week)
        XCTAssertEqual(store.studyTime(in: AppController.StudyRange.month.period(at: now)), totals.month)
        XCTAssertEqual(store.studyTime(in: AppController.StudyRange.allTime.period(at: now)), totals.allTime)
    }

    /// The period picker starts on This Week and covers time by class.
    func testThePeriodPicker() {
        let store = fixture()
        let controller = makeController(store)
        XCTAssertEqual(controller.studyRange, .week, "This Week by default")
        XCTAssertEqual(AppController.StudyRange.allCases.map(\.title), ["Week", "Month", "All Time"])
        controller.studyRange = .allTime
        XCTAssertTrue(store.studyTimeByClass(in: controller.studyRange.period(at: store.now)).contains { $0.pageTag == "econ" })
        XCTAssertFalse(store.studyTimeByClass(in: .week(containing: store.now)).contains { $0.pageTag == "econ" })

        XCTAssertEqual(StudyClassTimes.emptyText(.week), "No study this week")
    }

    // MARK: - The main view and Details

    /// The main view is the clock, the week's lines under one total, and a day's sessions;
    /// the totals, the calendar columns, time by class and the week's sessions wait in
    /// Details, closed until opened. Joseph: "keep the page more simple".
    func testTheMainViewIsSimpleAndDetailsHoldTheRest() async throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let (host, window) = mountForVoiceOver(controller)
        defer { unmountForVoiceOver(window) }
        await settle(host)

        func identifiers() -> Set<String> {
            Set(accessibilityElements(under: host).compactMap { $0.accessibilityIdentifier?() })
        }
        let main = identifiers()
        for part in ["study-lanes", "study-legend", "study-week-header", "study-day-header", "study-session", "study-details-header"] {
            XCTAssertTrue(main.contains(part), "\(part) is on the main view: \(main)")
        }
        for part in ["study-totals", "study-week-graphic", "study-period", "study-week-sessions"] {
            XCTAssertFalse(main.contains(part), "\(part) waits in Details")
        }
        let total = SpokenTime.length(store.studyWeek(containing: store.now).total)
        XCTAssertTrue(accessibilityElements(under: host).contains { $0.accessibilityLabel?() == total },
                      "the week's one total, \(total), is beside its name")

        controller.toggleStudyDetails()
        await settle(host)
        let open = identifiers()
        for part in ["study-totals", "study-week-graphic", "study-period", "study-week-sessions", "study-lanes"] {
            XCTAssertTrue(open.contains(part), "\(part) shows with Details open: \(open)")
        }
    }

    /// Details start closed at every launch and are not remembered; Study ▸ Show Details
    /// opens them while the Study view shows, and nowhere else.
    func testDetailsStartClosedAndAreNotRemembered() {
        let remembered = RememberedSession()
        let store = TaskStore(clock: AppFixtures.clock, session: remembered)
        let controller = makeController(store)
        XCTAssertFalse(controller.isStudyDetailsOpen, "closed until opened")
        XCTAssertFalse(controller.canPerform(.toggleStudyDetails), "only on the Study view")
        controller.perform(.show(.study))
        XCTAssertTrue(controller.canPerform(.toggleStudyDetails))
        controller.perform(.toggleStudyDetails)
        XCTAssertTrue(controller.isStudyDetailsOpen)
        XCTAssertFalse(makeController(TaskStore(clock: AppFixtures.clock, session: remembered)).isStudyDetailsOpen,
                       "closed again next launch")
        controller.perform(.toggleStudyDetails)
        XCTAssertFalse(controller.isStudyDetailsOpen)
    }

    /// VoiceOver opens and closes Details from its header, as a click does, and hears
    /// whether they are open.
    func testVoiceOverTogglesDetailsFromTheirHeader() async throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let (host, window) = mountForVoiceOver(controller)
        defer { unmountForVoiceOver(window) }
        await settle(host)

        func header() throws -> AnyObject {
            try XCTUnwrap(accessibilityElements(under: host).first { $0.accessibilityLabel?() == "Details" },
                          "Details' header is one element")
        }
        XCTAssertFalse(controller.isStudyDetailsOpen)
        XCTAssertEqual((try header() as? NSObject)?.value(forKey: "accessibilityValue") as? String, "Collapsed")
        XCTAssertEqual(try header().accessibilityPerformPress?(), true)
        await settle(host)
        XCTAssertTrue(controller.isStudyDetailsOpen, "pressed, they opened")
        XCTAssertEqual((try header() as? NSObject)?.value(forKey: "accessibilityValue") as? String, "Expanded")
        XCTAssertEqual(try header().accessibilityPerformPress?(), true)
        await settle(host)
        XCTAssertFalse(controller.isStudyDetailsOpen, "and closed again")
    }

    // MARK: - Legible figures

    /// A duration or a range is cut into its figures, digits and the colons between them,
    /// drawn as numbers, and everything else, units and meridiems, drawn smaller.
    func testFiguresAreCutFromTheirUnits() {
        func cut(_ words: String) -> [String] {
            StudyFigure.runs(of: words).map { ($0.isFigure ? "#" : "") + $0.text }
        }
        XCTAssertEqual(cut("1h 5m"), ["#1", "h ", "#5", "m"])
        XCTAssertEqual(cut("11h 25m"), ["#11", "h ", "#25", "m"])
        XCTAssertEqual(cut("<1m"), ["<", "#1", "m"])
        XCTAssertEqual(cut("2:20 – 3:25\u{202F}PM"), ["#2:20", " – ", "#3:25", "\u{202F}PM"])
        XCTAssertEqual(cut("9:00 – now"), ["#9:00", " – now"])
        XCTAssertEqual(cut(":5"), [":", "#5"], "a colon is a figure only between digits")
        XCTAssertEqual(cut(""), [])
        XCTAssertLessThan(StudyFigure.unitScale, 1, "units are smaller than their digits")
    }

    /// A session's times as its row and its block's callout write them: the meridiem once
    /// when both share it, twice when they do not, and `now` while it runs.
    func testASessionsRangeSaysItsMeridiemOnce() {
        XCTAssertEqual(StudyText.range(AppFixtures.date(2026, 9, 24, 14, 20), AppFixtures.date(2026, 9, 24, 15, 25), calendar: calendar),
                       "2:20 – 3:25\u{202F}PM")
        XCTAssertEqual(StudyText.range(AppFixtures.date(2026, 9, 24, 10), AppFixtures.date(2026, 9, 24, 10, 45), calendar: calendar),
                       "10:00 – 10:45\u{202F}AM")
        XCTAssertEqual(StudyText.range(AppFixtures.date(2026, 9, 24, 11, 30), AppFixtures.date(2026, 9, 24, 12, 15), calendar: calendar),
                       "11:30\u{202F}AM – 12:15\u{202F}PM")
        XCTAssertEqual(StudyText.range(AppFixtures.date(2026, 9, 22, 23, 30), AppFixtures.date(2026, 9, 23, 0, 40), calendar: calendar),
                       "11:30\u{202F}PM – 12:40\u{202F}AM")
        XCTAssertEqual(StudyText.range(AppFixtures.date(2026, 9, 24, 21), nil, calendar: calendar), "9:00 – now")
        var day = calendar
        day.locale = Locale(identifier: "en_GB")
        XCTAssertEqual(StudyText.range(AppFixtures.date(2026, 9, 24, 14, 20), AppFixtures.date(2026, 9, 24, 15, 25), calendar: day),
                       "14:20 – 15:25", "no meridiem where the locale has none")
    }

    // MARK: - The day list

    /// Today's sessions, newest first, each its from and to and its length; a click on a
    /// day's line lists that day, never a day still to come; another week lists its latest
    /// day with study; This Week comes back to today.
    func testTheDayListAndTheDayItLists() throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        func listed() throws -> [Date] {
            let day = try XCTUnwrap(calendar.dateInterval(of: .day, for: controller.shownStudyDay))
            return StudyDaySection.sessions(on: day, in: controller).map(\.startedAt)
        }
        XCTAssertEqual(try listed(), [AppFixtures.date(2026, 9, 24, 21), AppFixtures.date(2026, 9, 24, 14, 20),
                                      AppFixtures.date(2026, 9, 24, 10)], "today's, newest first")
        XCTAssertEqual(StudyText.day(controller.shownStudyDay, now: store.now, calendar: calendar).title, "Today")

        controller.showStudyDay(AppFixtures.date(2026, 9, 23, 8))
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 23))
        XCTAssertEqual(try listed(), [AppFixtures.date(2026, 9, 23, 20, 15), AppFixtures.date(2026, 9, 23, 18),
                                      AppFixtures.date(2026, 9, 23, 13)], "Tuesday night's session is not Wednesday's")
        controller.showStudyDay(AppFixtures.date(2026, 9, 22))
        XCTAssertEqual(try listed().first, AppFixtures.date(2026, 9, 22, 23, 30), "it is Tuesday's, the night it began")
        controller.showStudyDay(AppFixtures.date(2026, 9, 25))
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 22), "a day still to come lists nothing new")

        controller.stepStudyWeek(by: -1)
        XCTAssertNil(controller.studyDay)
        XCTAssertEqual(controller.shownStudyDay, AppFixtures.date(2026, 9, 20), "last week's latest day with study, its Sunday")
        controller.stepStudyWeek(by: -6)
        XCTAssertEqual(try listed(), [], "an empty week lists its Sunday, empty")
        controller.showThisStudyWeek()
        XCTAssertEqual(controller.shownStudyDay, store.now)

        let late = try XCTUnwrap(store.sessions.values.first { $0.startedAt == AppFixtures.date(2026, 9, 22, 23, 30) })
        controller.selectStudySession(late.id, on: AppFixtures.date(2026, 9, 22))
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 22))
        XCTAssertEqual(try listed().first, late.startedAt, "a picked session's day is the one listed")
        controller.showStudyDay(AppFixtures.date(2026, 9, 21))
        XCTAssertNil(controller.selectedSessionID, "another day lets the pick go")
    }

    /// A week steps by the calendar, across the week the clocks go back.
    func testAWeekStepsByTheCalendarAcrossDST() throws {
        let clock = FixedClock(now: AppFixtures.date(2026, 11, 2, 9), calendar: calendar)
        let store = TaskStore(clock: clock)
        let controller = makeController(store)
        controller.stepStudyWeek(by: -1)
        XCTAssertEqual(controller.studyWeek, AppFixtures.date(2026, 10, 26), "the week the clocks went back, from its Monday")
        controller.stepStudyWeek(by: -1)
        XCTAssertEqual(controller.studyWeek, AppFixtures.date(2026, 10, 19))
    }

    // MARK: - The week's lines

    /// Each block sits on its day's line from its start to its end; Tuesday night's
    /// session sits on Tuesday's, clipped at midnight and fading there, counting all its
    /// 70 minutes; the running block grows with the clock and never moves the axis; and the
    /// week's one total is its blocks'.
    func testTheLinesPlaceEachSessionOnItsDayFromStartToEnd() throws {
        let store = fixture()
        let week = store.studyWeek(containing: store.now)
        XCTAssertEqual(week.hours, 6...24)
        XCTAssertEqual(week.days.map(\.total), [175, 175, 185, 150, 0, 0, 0].map { Double($0) * 60 })
        XCTAssertEqual(week.total, store.studyTotals().week, "the header's one total")
        for width: CGFloat in [Theme.windowMinWidth, 1_180] {
            let layout = StudyLaneLayout(width: width, rows: StudyLaneLayout.rows(of: week))
            XCTAssertEqual(layout.x(hour: 6), layout.stripMinX, accuracy: 0.001)
            XCTAssertEqual(layout.x(hour: 24), width - StudyLaneLayout.trailingInset, accuracy: 0.001)
            for placed in week.placedBlocks {
                let frame = layout.frame(of: placed.block, day: placed.day)
                let lane = layout.lane(placed.day)
                XCTAssertGreaterThanOrEqual(frame.minX, lane.minX - 0.001)
                XCTAssertLessThanOrEqual(frame.maxX, lane.maxX + 0.001)
                XCTAssertGreaterThanOrEqual(frame.minY, lane.minY + StudyLaneLayout.blockInsetY - 0.001)
                XCTAssertLessThanOrEqual(frame.maxY, lane.maxY - StudyLaneLayout.blockInsetY + 0.001)
                guard !placed.block.endsLater else { continue }
                XCTAssertEqual(frame.minX, layout.x(hour: placed.block.startHour), accuracy: 0.001, "from its start")
                XCTAssertEqual(frame.maxX, max(layout.x(hour: placed.block.endHour), frame.minX + StudyLaneLayout.blockMinWidth),
                               accuracy: 0.001, "to its end")
            }
            let late = try XCTUnwrap(week.placedBlocks.first { $0.session.startedAt == AppFixtures.date(2026, 9, 22, 23, 30) })
            XCTAssertEqual(late.day, 1)
            XCTAssertTrue(late.block.endsLater)
            XCTAssertEqual(week.placedBlocks.filter { $0.session.id == late.session.id }.count, 1, "one block, not two")
            let frame = layout.frame(of: late.block, day: 1)
            XCTAssertEqual(frame.maxX, layout.lane(1).maxX, accuracy: 0.001, "held at midnight, the strip's end")
            XCTAssertEqual(frame.minX, min(layout.x(hour: 23.5), layout.lane(1).maxX - StudyLaneLayout.clippedMinWidth), accuracy: 0.001,
                           "from its start, wide enough for its fade")
        }

        let running = try XCTUnwrap(week.placedBlocks.first { $0.session.isRunning })
        XCTAssertEqual(running.day, 3)
        XCTAssertEqual(running.block.endHour, 21 + 40.0 / 60, accuracy: 0.0001)
        store.clock = FixedClock(now: store.now.addingTimeInterval(20 * 60), calendar: calendar)
        let grown = store.studyWeek(containing: store.now)
        XCTAssertEqual(try XCTUnwrap(grown.placedBlocks.first { $0.session.isRunning }).block.endHour, 22, accuracy: 0.0001,
                       "the running block grows with the clock")
        XCTAssertEqual(grown.total, week.total + 20 * 60, "and the week's total with it")
        store.clock = FixedClock(now: store.now.addingTimeInterval(5 * 3_600), calendar: calendar)
        let forgotten = store.studyWeek(containing: AppFixtures.date(2026, 9, 24))
        XCTAssertEqual(forgotten.hours, 6...24, "a stopwatch left running past midnight moves nothing")
        XCTAssertEqual(try XCTUnwrap(forgotten.placedBlocks.first { $0.session.isRunning }).block.endsLater, true)
    }

    /// A clipped block fades at its clipped end: across the strip it is solid where the
    /// session is inside it, and fades toward the edge it runs past.
    func testAClippedBlockFadesAtItsClippedEnd() throws {
        let frame = CGRect(x: 0, y: 0, width: 40, height: 12)
        func pixels(fadesBefore: Bool, fadesAfter: Bool) throws -> (first: CGFloat, middle: CGFloat, last: CGFloat) {
            let renderer = ImageRenderer(content: Canvas { context, _ in
                StudyBlockShape.fill(frame, color: .black, radius: 0, axis: .horizontal,
                                     fadesBefore: fadesBefore, fadesAfter: fadesAfter, in: &context)
            }.frame(width: 40, height: 12))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.nsImage?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let bitmap = NSBitmapImageRep(cgImage: image)
            func alpha(_ x: Int) -> CGFloat { bitmap.colorAt(x: x, y: 6)?.alphaComponent ?? 0 }
            return (alpha(0), alpha(20), alpha(39))
        }
        let solid = try pixels(fadesBefore: false, fadesAfter: false)
        XCTAssertGreaterThan(solid.first, 0.95)
        XCTAssertGreaterThan(solid.last, 0.95)
        let after = try pixels(fadesBefore: false, fadesAfter: true)
        XCTAssertGreaterThan(after.first, 0.95)
        XCTAssertGreaterThan(after.middle, 0.95)
        XCTAssertLessThan(after.last, 0.4, "it fades where the session runs on past midnight")
        let before = try pixels(fadesBefore: true, fadesAfter: false)
        XCTAssertLessThan(before.first, 0.4, "and where it started before 6 AM")
        XCTAssertGreaterThan(before.last, 0.95)
    }

    /// The axis labels every third hour from 6 AM where there is room and every sixth where
    /// there is not, always both ends; the lines are a fixed height but for a day whose
    /// sessions overlap.
    func testTheAxisLabelsItsHoursWithoutCrowding() {
        XCTAssertEqual(StudyLaneLayout(width: 900).ticks, [6, 9, 12, 15, 18, 21, 24])
        XCTAssertEqual(StudyLaneLayout(width: 300).ticks, [6, 12, 18, 24], "every sixth where narrow")
        XCTAssertEqual(StudyLaneLayout(width: 900).height,
                       StudyLaneLayout.axisHeight + 7 * StudyLaneLayout.laneHeight + 6 * StudyLaneLayout.laneGap)
        XCTAssertEqual(StudyText.hour(24, calendar: calendar), "12\u{202F}AM", "midnight")
        XCTAssertEqual(StudyText.column(AppFixtures.date(2026, 9, 21), calendar: calendar), "Mon 21")
    }

    /// The legend names the week's classes, each once, in the order their first block
    /// appears, so every colour on the lines can be read.
    func testTheLegendNamesTheWeeksClassesInOrder() {
        let store = fixture()
        let week = store.studyWeek(containing: store.now)
        let pages = store.takenPageTags
        let classes = Dictionary(week.blocks.map { ($0.session.pageTag ?? "", StudyClass.of($0.session.pageTag, pages: pages, in: store)) },
                                 uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(StudyWeekLanes.legend(of: week, classes: classes).map(\.name),
                       ["Calculus", "World History", "Organic Chemistry", "Spanish", "No class"])
        XCTAssertEqual(StudyWeekLanes.legend(of: store.studyWeek(containing: AppFixtures.date(2026, 7, 1)), classes: classes), [])
    }

    /// Colour stays within the colour rule: a class wears its page's tag colour, time with
    /// no class and time whose page is gone are grey, and every block takes its class's
    /// colour and nothing else.
    func testTheColoursStayWithinTheColourRule() throws {
        let store = fixture()
        let pages = store.takenPageTags
        for page in StudyFixtures.pages {
            let studyClass = StudyClass.of(page.tag, pages: pages, in: store)
            XCTAssertEqual(studyClass.name, page.title)
            XCTAssertNotNil(studyClass.colorSlot)
            XCTAssertEqual(studyClass.colorSlot, store.tagColors.slot(for: page.tag), "the tag's own colour")
        }
        XCTAssertEqual(StudyClass.of(nil, pages: pages, in: store), StudyClass(name: "No class", colorSlot: nil))
        XCTAssertEqual(StudyClass.of("econ", pages: pages, in: store), StudyClass(name: "econ", colorSlot: nil),
                       "a deleted page's time keeps its name, in grey")
        store.deletePage("chem")
        XCTAssertNil(StudyClass.of("chem", pages: store.takenPageTags, in: store).colorSlot, "grey once its page is gone")
        XCTAssertEqual(Theme.tagColor(slot: nil), .secondary, "grey is the secondary colour")
    }

    // MARK: - Hovering and clicking the lines

    /// A point finds the block under it, else the day's line, else nothing; a block's
    /// callout and a day's sit inside the lines, never over the day labels.
    func testHoveringFindsABlockOrADay() throws {
        let store = fixture()
        let week = store.studyWeek(containing: store.now)
        let layout = StudyLaneLayout(width: 600, rows: StudyLaneLayout.rows(of: week))
        let blocks = week.placedBlocks
        for placed in blocks {
            let frame = layout.frame(of: placed.block, day: placed.day)
            XCTAssertEqual(StudyWeekLanes.spot(at: CGPoint(x: frame.midX, y: frame.midY), in: blocks, layout: layout), .block(placed.id))
        }
        let saturday = layout.lane(5)
        XCTAssertEqual(StudyWeekLanes.spot(at: CGPoint(x: saturday.midX, y: saturday.midY), in: blocks, layout: layout), .day(5))
        let wednesday = layout.lane(2)
        XCTAssertEqual(StudyWeekLanes.spot(at: CGPoint(x: layout.x(hour: 8), y: wednesday.minY - 1), in: blocks, layout: layout),
                       .day(2), "the gap between lines splits between them")
        XCTAssertNil(StudyWeekLanes.spot(at: CGPoint(x: 300, y: 2), in: blocks, layout: layout), "the axis is nobody's")

        let size = CGSize(width: 170, height: 36)
        for placed in blocks {
            let origin = StudyCalloutPlacement.origin(of: size, anchor: layout.frame(of: placed.block, day: placed.day), in: layout.calloutArea)
            XCTAssertGreaterThanOrEqual(origin.x, layout.stripMinX, "clear of the day labels")
            XCTAssertLessThanOrEqual(origin.x + size.width, layout.width + 0.001)
        }
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 300)
        let callout = CGSize(width: 160, height: 36)
        XCTAssertEqual(StudyCalloutPlacement.origin(of: callout, anchor: CGRect(x: 200, y: 100, width: 80, height: 20), in: bounds),
                       CGPoint(x: 160, y: 100 - StudyCalloutPlacement.gap - 36), "centred above")
        XCTAssertEqual(StudyCalloutPlacement.origin(of: callout, anchor: CGRect(x: 200, y: 10, width: 80, height: 20), in: bounds).y,
                       30 + StudyCalloutPlacement.gap, "below, with no room above")
        XCTAssertEqual(StudyCalloutPlacement.origin(of: callout, anchor: CGRect(x: 560, y: 100, width: 40, height: 20), in: bounds).x,
                       440, "slid along to stay whole")
    }

    /// A real click on a block of the mounted lines picks its session and lists its day;
    /// a click on a day's line away from its blocks lists that day and lets the pick go.
    func testAClickOnTheMountedLinesPicksASessionOrADay() async throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let lanes = StudyWeekLanes(controller: controller, pages: store.takenPageTags, today: store.sectionDate)
        let host = NSHostingView(rootView: lanes.frame(width: 600))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.setContentSize(host.fittingSize)
        await settle(host)

        let week = store.studyWeek(containing: store.now)
        let layout = StudyLaneLayout(width: 600, rows: StudyLaneLayout.rows(of: week))
        func click(_ at: CGPoint) async throws {
            // The lines sit under a hair of padding.
            let point = NSPoint(x: at.x, y: host.isFlipped ? at.y + 2 : host.bounds.height - at.y - 2)
            let location = host.convert(point, to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1))
            }
            let hit = try XCTUnwrap(host.hitTest(host.convert(point, to: host.superview)))
            hit.mouseDown(with: try event(.leftMouseDown))
            hit.mouseUp(with: try event(.leftMouseUp))
            await settle(host)
        }
        let target = try XCTUnwrap(week.placedBlocks.first { $0.day == 0 && $0.session.pageTag == "chem" })
        let frame = layout.frame(of: target.block, day: 0)
        try await click(CGPoint(x: frame.midX, y: frame.midY))
        XCTAssertEqual(controller.selectedSessionID, target.session.id, "the click picked Monday's Chemistry")
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 21), "and listed Monday")

        try await click(CGPoint(x: layout.x(hour: 8), y: layout.lane(2).midY))
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 23), "Wednesday's line lists Wednesday")
        XCTAssertNil(controller.selectedSessionID)
    }

    /// Moving the pointer over the lines redraws only what it moves, the hovered block's
    /// shade and the callout, never the lines under it, and works out no week.
    func testHoverRedrawsTheOverlayAloneAndWorksOutNoWeek() async throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let lanes = StudyWeekLanes(controller: controller, pages: store.takenPageTags, today: store.sectionDate)
        let host = NSHostingView(rootView: lanes.frame(width: 600))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.close()
            RedrawProbe.counts = nil
        }
        window.setContentSize(host.fittingSize)
        await settle(host)

        let week = store.studyWeek(containing: store.now)
        let layout = StudyLaneLayout(width: 600, rows: StudyLaneLayout.rows(of: week))
        let area = try XCTUnwrap(host.trackingAreas.first { $0.owner === host }, "SwiftUI tracks the pointer")
        func location(_ at: CGPoint) -> NSPoint {
            host.convert(NSPoint(x: at.x, y: host.isFlipped ? at.y + 2 : host.bounds.height - at.y - 2), to: nil)
        }
        func move(to at: CGPoint) async throws {
            host.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: location(at), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 0)))
            await settle(host)
        }
        let first = try XCTUnwrap(week.placedBlocks.first)
        host.mouseEntered(with: try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: location(.zero),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
            userData: nil)))
        await settle(host)
        RedrawProbe.counts = [:]
        let builds = store.studyWeekBuilds
        for placed in week.placedBlocks {
            let frame = layout.frame(of: placed.block, day: placed.day)
            try await move(to: CGPoint(x: frame.midX, y: frame.midY))
        }
        try await move(to: CGPoint(x: layout.x(hour: 8), y: layout.lane(5).midY))
        _ = first
        let counts = RedrawProbe.counts ?? [:]
        XCTAssertGreaterThanOrEqual(counts["study.lane-hover"] ?? 0, week.placedBlocks.count, "the overlay follows the pointer: \(counts)")
        XCTAssertEqual(counts["study.lanes"] ?? 0, 0, "the lines never redraw for it: \(counts)")
        XCTAssertEqual(store.studyWeekBuilds, builds, "and no week is worked out for it")
    }

    /// A pass over the whole Study view, Details open, works the week out once, however
    /// many of its parts read it, and a minute of the running session once more.
    func testAPassWorksTheWeekOutOnce() async throws {
        let store = fixture()
        let clock = SteppingClock(now: store.now, calendar: calendar)
        store.clock = clock
        let scheduler = TickScheduler()
        let controller = makeController(store, scheduler: scheduler)
        controller.perform(.show(.study))
        controller.isStudyDetailsOpen = true
        controller.studyTicker.start()
        store.studyWeekCache = [:]
        let before = store.studyWeekBuilds
        let host = NSHostingView(rootView: StudyView(controller: controller).frame(width: 600, height: 2_400))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 2_400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        await settle(host)
        XCTAssertEqual(store.studyWeekBuilds - before, 1, "the first pass works the week out once")

        let start = store.studyWeekBuilds
        for _ in 0..<60 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            await settle(host)
        }
        XCTAssertEqual(store.studyWeekBuilds - start, 1, "a minute on, once more, for the minute's redraw")
        let session = try XCTUnwrap(store.studySessions(on: store.now).first { !$0.isRunning })
        controller.selectStudySession(session.id, on: store.now)
        await settle(host)
        XCTAssertEqual(store.studyWeekBuilds - start, 1, "a pick changes no session, so the week is the one worked out")
    }

    /// With Details open, every session of the week is listed once: the day listed above
    /// is left out of Details' week.
    func testDetailsListEachSessionOnce() {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let week = store.studyWeek(containing: store.now)
        XCTAssertEqual(StudyWeekSessions.days(of: week, listed: controller.shownStudyDay), [2, 1, 0], "Today is listed above")
        controller.showStudyDay(AppFixtures.date(2026, 9, 22))
        XCTAssertEqual(StudyWeekSessions.days(of: week, listed: controller.shownStudyDay), [3, 2, 0], "Tuesday above, Today back")
        XCTAssertEqual(week.days.firstIndex { $0.holds(controller.shownStudyDay) }, 1,
                       "Tuesday's midnight is Tuesday's, not the end of Monday")
        let shown = StudyWeekSessions.days(of: week, listed: controller.shownStudyDay)
            .flatMap { StudyDaySection.sessions(on: week.days[$0].interval, in: controller) }
        let above = StudyDaySection.sessions(on: week.days[1].interval, in: controller)
        XCTAssertEqual(Set((shown + above).map(\.id)).count, shown.count + above.count, "no session twice")
        XCTAssertEqual(shown.count + above.count, week.blocks.count, "and every one once")
    }

    // MARK: - The calendar columns, in Details

    /// Each block sits in its day's column from its start to its end over the week's own
    /// hours, 6 AM to midnight, Tuesday night's session in Tuesday's column, clipped at midnight.
    func testTheCalendarColumnsPlaceEachSessionInItsDaysColumn() throws {
        let store = fixture()
        let week = store.studyWeek(containing: store.now)
        let hours = week.hours.lowerBound..<week.hours.upperBound
        for width: CGFloat in [420, 1_180] {
            let layout = StudyWeekLayout(hours: hours, width: width)
            XCTAssertEqual(layout.column(6).maxX, width - StudyWeekLayout.trailingInset, accuracy: 0.001)
            for placed in week.placedBlocks {
                let frame = layout.frame(of: placed.block, day: placed.day)
                let column = layout.column(placed.day)
                XCTAssertGreaterThanOrEqual(frame.minX, column.minX)
                XCTAssertLessThanOrEqual(frame.maxX, column.maxX)
                guard !placed.block.endsLater else { continue }
                XCTAssertEqual(frame.minY, layout.y(hour: placed.block.startHour), accuracy: 0.001, "from its start")
                XCTAssertEqual(frame.maxY, max(layout.y(hour: placed.block.endHour), frame.minY + StudyWeekLayout.blockMinHeight),
                               accuracy: 0.001, "to its end")
            }
            let late = try XCTUnwrap(week.placedBlocks.first { $0.session.startedAt == AppFixtures.date(2026, 9, 22, 23, 30) })
            let frame = layout.frame(of: late.block, day: 1)
            XCTAssertEqual(frame.maxY, layout.y(hour: 24), accuracy: 0.001, "held at midnight, the column's foot")
            XCTAssertGreaterThanOrEqual(frame.height, StudyWeekLayout.clippedMinHeight - 0.001, "tall enough for its fade")
        }
        let layout = StudyWeekLayout(hours: 6..<24, width: 420)
        XCTAssertEqual(layout.hourHeight, StudyWeekLayout.gridTargetHeight / 18, accuracy: 0.001)
        XCTAssertEqual(StudyWeekLayout(hours: 0..<24, width: 420).hourHeight, 12, "a whole day at its smallest")
        XCTAssertEqual(StudyWeekLayout(hours: 20..<21, width: 420).hourHeight, 40, "one hour at its largest")
        XCTAssertEqual(StudyText.week(try XCTUnwrap(StudyPeriod.week(containing: AppFixtures.date(2026, 9, 16)).interval(in: calendar)),
                                      now: store.now, calendar: calendar).title, "Last Week")
    }

    /// A point finds the block under it in the columns, a hair's slack for a short one.
    func testAPointInTheColumnsFindsItsBlock() throws {
        let store = fixture()
        let week = store.studyWeek(containing: store.now)
        let layout = StudyWeekLayout(hours: week.hours.lowerBound..<week.hours.upperBound, width: 600)
        let blocks = week.placedBlocks
        for placed in blocks {
            let frame = layout.frame(of: placed.block, day: placed.day)
            XCTAssertEqual(StudyWeekGraphic.block(at: CGPoint(x: frame.midX, y: frame.midY), in: blocks, layout: layout)?.id, placed.id)
        }
        XCTAssertNil(StudyWeekGraphic.block(at: CGPoint(x: layout.column(5).midX, y: layout.column(5).midY), in: blocks, layout: layout),
                     "Saturday has no study")
        let size = CGSize(width: 170, height: 36)
        for placed in blocks {
            let origin = StudyCalloutPlacement.origin(of: size, anchor: layout.frame(of: placed.block, day: placed.day), in: layout.calloutArea)
            XCTAssertGreaterThanOrEqual(origin.x, layout.columnsMinX, "clear of the hour labels")
        }
    }

    /// A real click on a block of the mounted columns picks its session and lists its day.
    func testAClickOnAMountedColumnBlockPicksItsSession() async throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let graphic = StudyWeekGraphic(controller: controller, pages: store.takenPageTags, colors: store.tagColors, today: store.sectionDate)
        let host = NSHostingView(rootView: graphic.frame(width: 600))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.setContentSize(host.fittingSize)
        await settle(host)

        let week = store.studyWeek(containing: store.now)
        let layout = StudyWeekLayout(hours: week.hours.lowerBound..<week.hours.upperBound, width: 600)
        XCTAssertEqual(host.fittingSize.height, layout.height, accuracy: 0.5, "the columns are their layout's height")
        let target = try XCTUnwrap(week.placedBlocks.first { $0.day == 0 && $0.session.pageTag == "chem" })
        let frame = layout.frame(of: target.block, day: target.day)
        let point = NSPoint(x: frame.midX, y: host.isFlipped ? frame.midY : host.bounds.height - frame.midY)
        let location = host.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let hit = try XCTUnwrap(host.hitTest(host.convert(point, to: host.superview)))
        hit.mouseDown(with: try event(.leftMouseDown))
        hit.mouseUp(with: try event(.leftMouseUp))
        await settle(host)
        XCTAssertEqual(controller.selectedSessionID, target.session.id, "the click picked Monday's Chemistry")
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 21), "and listed Monday")
    }

    // MARK: - Sessions that share an hour

    /// Two Macs timing at once: blocks that share an hour stack in their day's line and sit
    /// side by side in its column, each whole and never under another, and a point in each
    /// finds it; the running block takes a row beside the other Mac's.
    func testOverlappingBlocksShareTheirLineAndColumnAndEachCanBePicked() throws {
        let store = fixture()
        let overlaps = StudyFixtures.addOverlaps(to: store)
        let week = store.studyWeek(containing: store.now)
        let blocks = week.placedBlocks
        let wednesday = blocks.filter { $0.day == 2 && $0.block.startHour >= 18 && $0.block.startHour < 19 }
        XCTAssertEqual(wednesday.map { "\($0.session.pageTag ?? ""): \($0.block.row) of \($0.block.rows)" },
                       ["chem: 0 of 3", "calc: 1 of 3", "spanish: 2 of 3"])
        let running = try XCTUnwrap(blocks.first { $0.session.isRunning })
        let beside = try XCTUnwrap(blocks.first { $0.session.id == overlaps[2].id })
        XCTAssertEqual([beside.block.row, running.block.row], [0, 1])
        XCTAssertEqual(running.block.rows, 2)

        for width: CGFloat in [Theme.windowMinWidth, 1_180] {
            let lines = StudyLaneLayout(width: width, rows: StudyLaneLayout.rows(of: week))
            let columns = StudyWeekLayout(hours: 6..<24, width: width)
            for placed in blocks {
                let line = lines.frame(of: placed.block, day: placed.day)
                let column = columns.frame(of: placed.block, day: placed.day)
                XCTAssertGreaterThanOrEqual(line.height, StudyLaneLayout.rowMinHeight - 0.001, "every row readable, never a sliver")
                XCTAssertGreaterThan(column.width, 0)
                for other in blocks where other.id != placed.id && other.day == placed.day {
                    XCTAssertFalse(line.intersects(lines.frame(of: other.block, day: other.day)),
                                   "\(placed.session.pageTag ?? "none") is never under \(other.session.pageTag ?? "none") on the line")
                    XCTAssertFalse(column.intersects(columns.frame(of: other.block, day: other.day)), "nor in the column")
                }
                XCTAssertEqual(StudyWeekLanes.spot(at: CGPoint(x: line.midX, y: line.midY), in: blocks, layout: lines), .block(placed.id))
                XCTAssertEqual(StudyWeekGraphic.block(at: CGPoint(x: column.midX, y: column.midY), in: blocks, layout: columns)?.id,
                               placed.id)
            }
            XCTAssertGreaterThan(lines.lane(2).height, StudyLaneLayout.laneHeight, "Wednesday's three rows grow its line")
            XCTAssertEqual(lines.lane(0).height, StudyLaneLayout.laneHeight, "a day with no overlap keeps its height")
            XCTAssertEqual(lines.lane(2).minY, lines.lane(1).maxY + StudyLaneLayout.laneGap, accuracy: 0.001)
            XCTAssertEqual(lines.lane(3).minY, lines.lane(2).maxY + StudyLaneLayout.laneGap, accuracy: 0.001)
            let alone = try XCTUnwrap(blocks.first { $0.day == 2 && $0.block.startHour == 20.25 })
            let lane = lines.lane(2)
            XCTAssertEqual(lines.frame(of: alone.block, day: 2).height, lane.height - 2 * StudyLaneLayout.blockInsetY, accuracy: 0.001,
                           "a block overlapping none keeps the whole line")
            XCTAssertLessThan(lines.frame(of: beside.block, day: 3).maxY, lines.frame(of: running.block, day: 3).minY)
        }
    }

    // MARK: - The keyboard and VoiceOver

    /// With the list's keyboard on the Study view, `Shift-Left` and `Shift-Right` step its
    /// weeks, never past this one; elsewhere, or in the capture field, the keys go
    /// through untouched. Bare `Left` and `Right` are the clock's classes (`StudyClockTests`).
    func testShiftArrowsStepTheWeeks() {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.today))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow, .shift)), "Today has no weeks to step")
        XCTAssertFalse(controller.canPerform(.stepStudyWeek(delta: -1)))

        controller.perform(.show(.study))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertFalse(controller.handle(KeyChord(.rightArrow, .shift)), "nothing after this week")
        XCTAssertTrue(controller.handle(KeyChord(.leftArrow, .shift)))
        XCTAssertTrue(controller.canStepStudyWeekForward)
        XCTAssertEqual(StudyPeriod.week(containing: controller.shownStudyWeek).interval(in: calendar)?.start, AppFixtures.date(2026, 9, 14))
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow, .shift)))
        XCTAssertFalse(controller.canStepStudyWeekForward)

        controller.perform(.focusCapture)
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow, .shift)), "the capture field's caret takes the arrows")
        XCTAssertFalse(controller.canStepStudyWeekForward)
    }

    /// What VoiceOver hears of the running session's row keeps up with the minute, as the
    /// week's total does, rather than the length it had when the row was drawn.
    func testARunningRowsSpokenLengthKeepsUpWithTheMinute() async throws {
        let store = fixture()
        let clock = SteppingClock(now: store.now, calendar: calendar)
        store.clock = clock
        let scheduler = TickScheduler()
        let controller = makeController(store, scheduler: scheduler)
        controller.perform(.show(.study))
        controller.studyTicker.start()
        let (host, window) = mountForVoiceOver(controller)
        defer { unmountForVoiceOver(window) }
        await settle(host)

        func spoken() -> [String] {
            accessibilityElements(under: host)
                .filter { $0.accessibilityIdentifier?() == "study-session" }
                .compactMap { $0.accessibilityLabel?() ?? nil }
                .filter { $0.hasPrefix("World History, 9:00") }
        }
        XCTAssertEqual(spoken(), ["World History, 9:00\u{202F}PM, 40 minutes"])
        for _ in 0..<60 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            await settle(host)
        }
        XCTAssertEqual(spoken(), ["World History, 9:00\u{202F}PM, 41 minutes"], "a minute on, it says so")
    }

    /// The Study view in a window, with its accessibility elements built as they are for
    /// VoiceOver: SwiftUI builds them only for an assistive app, which turns on the app's
    /// enhanced user interface, so the test does the same until it unmounts.
    private func mountForVoiceOver(_ controller: AppController) -> (NSView, NSWindow) {
        NSApplication.shared.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        let host = NSHostingView(rootView: StudyView(controller: controller).frame(width: 600, height: 2_000))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 2_000), styleMask: [.titled],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        return (host, window)
    }

    private func unmountForVoiceOver(_ window: NSWindow) {
        window.close()
        NSApplication.shared.setValue(false, forKey: "accessibilityEnhancedUserInterface")
    }

    /// Every accessibility element under `root`, as VoiceOver walks them. SwiftUI's own
    /// elements are plain objects answering the accessibility methods, so each is asked
    /// through `AnyObject`.
    private func accessibilityElements(under root: NSView) -> [AnyObject] {
        var found: [AnyObject] = []
        var stack: [AnyObject] = [root]
        while let element = stack.popLast() {
            found.append(element)
            stack.append(contentsOf: (element.accessibilityChildren?() ?? nil)?.map { $0 as AnyObject } ?? [])
        }
        return found
    }

    // MARK: - Only the live times redraw with the clock

    /// While this Mac's session runs, with Details open, a minute of beats redraws the
    /// clock's digits once a beat; the week's total, its lines, the totals, the classes and
    /// each listed day's total only as a new minute begins; and never the day list, the
    /// week's sessions or the columns' grid. A second window on the same store, keeping to
    /// a ticker that never beats, takes no layout pass at all, so a beat writes nothing
    /// else.
    func testOnlyTheLiveTimesRedrawWithTheClock() async throws {
        let store = fixture()
        let clock = SteppingClock(now: store.now, calendar: calendar)
        store.clock = clock
        let scheduler = TickScheduler()
        let ticking = makeController(store, scheduler: scheduler)
        let still = makeController(store)
        for controller in [ticking, still] {
            controller.perform(.show(.study))
            controller.isStudyDetailsOpen = true
            controller.isSidebarVisible = true
        }
        ticking.studyTicker.start()

        func mount(_ controller: AppController) -> (CountingHostingView<some View>, NSWindow) {
            let width = Theme.windowMinWidth(sidebar: true)
            let host = CountingHostingView(rootView: RootContent(controller: controller).frame(width: width, height: 2_400))
            let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 2_400), styleMask: [.titled],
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
            RedrawProbe.counts = nil
        }
        await settle(live)
        await settle(list)
        try await settleTheGridsComparison(ticking, in: live)
        RedrawProbe.counts = [:]
        let listLayouts = list.layouts

        for _ in 0..<60 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            await settle(live)
            await settle(list)
        }
        let counts = RedrawProbe.counts ?? [:]
        XCTAssertGreaterThanOrEqual(counts["study.card-dial"] ?? 0, 60, "the running clock redrew with every beat: \(counts)")
        for minute in ["study.totals", "study.classes", "study.week-total", "study.lanes"] {
            XCTAssertEqual(counts[minute] ?? 0, 1, "\(minute) redrew once, as the session's 41st minute began: \(counts)")
        }
        XCTAssertEqual(counts["study.day-total"] ?? 0, 0, "Details' days, today listed above, hold no running session: \(counts)")
        XCTAssertEqual(counts["study.day-list"] ?? 0, 0, "the day list never redrew for the clock: \(counts)")
        XCTAssertEqual(counts["study.week-sessions"] ?? 0, 0, "nor the week's sessions: \(counts)")
        XCTAssertEqual(counts["study.week-grid"] ?? 0, 0, "nor the columns' grid and ended blocks: \(counts)")
        XCTAssertEqual(list.layouts, listLayouts, "nothing but the beat changed")

        // A change the still parts read redraws them.
        let ended = try XCTUnwrap(store.studySessions(on: store.now).first { !$0.isRunning })
        ticking.selectStudySession(ended.id, on: store.now)
        await settle(live)
        XCTAssertGreaterThan(RedrawProbe.counts?["study.day-list"] ?? 0, 0)
        XCTAssertGreaterThan(RedrawProbe.counts?["study.week-grid"] ?? 0, 0)
    }

    /// Settle what SwiftUI needs before the week graphic's grid keeps still: the first
    /// time a process compares two ``StudyWeekGrid`` values, AttributeGraph has not yet
    /// built the type's comparison layout (it builds one off the main thread on first
    /// use), so it calls them different without asking `==` and the grid redraws once,
    /// whatever changed. Picking and letting go of the running session, which the grid
    /// does not draw, compares the grid with itself until a round passes with no redraw:
    /// a condition the framework reaches, not a time waited out.
    private func settleTheGridsComparison(_ controller: AppController, in host: NSView) async throws {
        let store = controller.store
        let running = try XCTUnwrap(store.runningSession)
        for _ in 0..<50 {
            RedrawProbe.counts = [:]
            controller.selectStudySession(running.id, on: store.now)
            await settle(host)
            controller.letGoOfSession(running.id)
            await settle(host)
            if (RedrawProbe.counts?["study.week-grid"] ?? 0) == 0 { return }
        }
        XCTFail("the grid kept redrawing for a change it does not draw: \(RedrawProbe.counts ?? [:])")
    }

    /// The ticker's minute changes exactly when a time to the minute does: as each whole
    /// minute of the running session ends, and once as it first has length, when a day with
    /// no other study goes from nothing to `<1m`.
    func testTheTickersMinuteChangesExactlyWhenATimeToTheMinuteDoes() {
        let start = AppFixtures.now
        let session = StudySession(startedAt: start, createdAt: start, updatedAt: start, timedHere: true)
        XCTAssertEqual(StudyTicker.minute(of: .idle, now: start), 0)
        for earlier: TimeInterval in [0, 85 * 60] {
            var minute = StudyTicker.minute(of: .running(session), now: start)
            var text = StudySidebarRow.count(earlier)
            for tenth in 1...3_000 {
                let now = start + Double(tenth) / 10
                let nextMinute = StudyTicker.minute(of: .running(session), now: now)
                let nextText = StudySidebarRow.count(earlier + session.length(now: now))
                let firstLength = tenth == 1
                XCTAssertEqual(nextMinute != minute, nextText != text || firstLength, "at \(now.timeIntervalSince(start)) s")
                if nextText != text { XCTAssertNotEqual(nextMinute, minute, "a new text always comes with a new minute") }
                (minute, text) = (nextMinute, nextText)
            }
        }
    }

    /// With the timer idle, nothing beats, so a new day must redraw by itself whatever
    /// names it: Friday's midnight moves the totals, the classes, the lines' and the
    /// columns' today, the day listed and the sidebar's count for today, and nothing
    /// redraws before it.
    func testANewDayRedrawsWhatNamesTheDay() async throws {
        let store = fixture(running: false)
        let clock = SteppingClock(now: AppFixtures.date(2026, 9, 24, 23, 59), calendar: calendar)
        store.clock = clock
        store.rollDayForward()
        let controller = makeController(store)
        controller.perform(.show(.study))
        controller.isStudyDetailsOpen = true
        controller.isSidebarVisible = true
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: RootContent(controller: controller).frame(width: width, height: 2_400))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 2_400), styleMask: [.titled],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.close()
            RedrawProbe.counts = nil
        }
        await settle(host)
        RedrawProbe.counts = [:]
        await settle(host)
        XCTAssertEqual(RedrawProbe.counts ?? [:], [:], "nothing redraws by itself")

        clock.advance(by: 120)
        store.rollDayForward()
        await settle(host)
        let counts = RedrawProbe.counts ?? [:]
        for part in ["study.totals", "study.classes", "study.week-grid", "study.lanes", "study.day-list", "study.sidebar-row"] {
            XCTAssertGreaterThan(counts[part] ?? 0, 0, "\(part) redrew for the new day: \(counts)")
        }
        XCTAssertEqual(store.studyTotals().today, 0, "a new day")
    }

    /// A day or week picked before the clock was set back is today, or this week, again,
    /// and the forward arrow has nowhere to go.
    func testAPickedDayAfterTheClockIsSetBackIsTodayAgain() {
        let store = fixture(running: false)
        let controller = makeController(store)
        controller.stepStudyWeek(by: -1)
        controller.showStudyDay(AppFixtures.date(2026, 9, 15))
        XCTAssertTrue(controller.canStepStudyWeekForward)
        XCTAssertEqual(controller.shownStudyDay, AppFixtures.date(2026, 9, 15))
        store.clock = FixedClock(now: AppFixtures.date(2026, 9, 10, 9), calendar: calendar)
        XCTAssertFalse(controller.canStepStudyWeekForward)
        XCTAssertEqual(controller.shownStudyDay, store.now)
        XCTAssertEqual(controller.shownStudyWeek, store.now)
    }

    /// Idle, nothing beats, so nothing in the Study view redraws with the clock: no total
    /// moves.
    func testNothingRedrawsWithTheClockWhileIdle() async throws {
        let store = fixture()
        let clock = SteppingClock(now: store.now, calendar: calendar)
        store.clock = clock
        store.stopTimer()
        let scheduler = TickScheduler()
        let controller = makeController(store, scheduler: scheduler)
        controller.perform(.show(.study))
        controller.isStudyDetailsOpen = true
        controller.studyTicker.start()
        let host = CountingHostingView(rootView: RootContent(controller: controller).frame(width: 621, height: 1_000))
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: 621, height: 1_000), styleMask: [.titled],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.close()
            RedrawProbe.counts = nil
        }
        await settle(host)
        RedrawProbe.counts = [:]
        XCTAssertFalse(scheduler.hasPending, "idle: no beat")
        for _ in 0..<10 {
            clock.advance(by: 1)
            scheduler.runPending()
            await settle(host)
        }
        XCTAssertEqual(RedrawProbe.counts?["study.totals"] ?? 0, 0, "\(RedrawProbe.counts ?? [:])")
        XCTAssertEqual(RedrawProbe.counts?["study.classes"] ?? 0, 0)
    }

    // MARK: - Done means 7 for the Study view

    /// Everything the Study view reads to draw itself at 5,000 sessions, with a session
    /// running: the totals, time by class with each class's name and colour, the week
    /// graphic's blocks and the day's sessions, each beat. Bound in
    /// multiples of a sort of the sessions, as the store's reads are; it costs about 0.3,
    /// held under 2.
    func testTheStudyViewsReadsAtFiveThousandSessionsCostAFewSorts() {
        let (store, undo) = AppFixtures.store()
        _ = undo
        for page in StudyFixtures.pages { store.createPage(tag: page.tag, title: page.title) }
        let hours: [Double] = [8, 10.5, 13, 15.25, 17, 20.5, 23.5]
        let tags: [String?] = StudyFixtures.pages.map(\.tag) + [nil, "econ"]
        for index in 0..<4_999 {
            let start = AppFixtures.date(2026, 9, 21).addingTimeInterval(Double(-(index / 7)) * 86_400 + hours[index % 7] * 3_600)
            store.upsertSession(StudySession(pageTag: tags[index % tags.count],
                                             startedAt: start, endedAt: start + Double(25 + index % 70) * 60, createdAt: start,
                                             updatedAt: start, timedHere: true))
        }
        XCTAssertNotNil(store.startTimer(page: "history"))
        store.clock = FixedClock(now: AppFixtures.now.addingTimeInterval(1_800), calendar: calendar)
        XCTAssertEqual(store.sessions.count, 5_000)
        let pages = store.takenPageTags

        func read() -> Int {
            let now = store.now
            let totals = store.studyTotals()
            let classes = store.studyTimeByClass(in: .week(containing: now)).map { StudyClass.of($0.pageTag, pages: pages, in: store) }
            let week = store.studyWeek(containing: now)
            let blocks = week.placedBlocks.map { StudyClass.of($0.session.pageTag, pages: pages, in: store).colorSlot }
            let day = store.studySessions(on: now)
            return Int(totals.allTime) + classes.count + blocks.count + day.count
        }
        var elapsed = Duration.seconds(1_000)
        var sort = Duration.seconds(1_000)
        var result = 0
        for _ in 0..<9 {
            let start = ContinuousClock.now
            result = read()
            elapsed = min(elapsed, ContinuousClock.now - start)
            let sortStart = ContinuousClock.now
            _ = store.sessions.values.sorted { $0.startedAt < $1.startedAt }
            sort = min(sort, ContinuousClock.now - sortStart)
        }
        XCTAssertGreaterThan(result, 0)
        XCTAssertLessThan(elapsed / sort, 2, "the Study view's reads took \(elapsed), \(elapsed / sort) sorts")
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
