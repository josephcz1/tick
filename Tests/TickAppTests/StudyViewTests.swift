import AppKit
import SwiftUI
import XCTest
@testable import Tick
@testable import TickCore

/// The Study view: its sidebar row, its totals against the day maths, its period picker,
/// its day list, its week graphic's geometry and colours, hovering and clicking a block,
/// and a beat that redraws only its live times.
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

    /// The Study row is a destination like the others: shown, remembered between launches,
    /// and opened on today and this week with nothing picked.
    func testTheStudyRowShowsTheStudyViewAndIsRemembered() throws {
        XCTAssertEqual(Destination(rawValue: "study"), .study)
        XCTAssertEqual(Destination.study.rawValue, "study")
        let remembered = RememberedSession()
        let store = TaskStore(clock: AppFixtures.clock, session: remembered)
        let controller = makeController(store)
        XCTAssertTrue(controller.canPerform(.show(.study)))
        controller.perform(.show(.study))
        XCTAssertEqual(store.destination, .study)
        XCTAssertEqual(remembered.destination, .study, "remembered like the other lists")
        XCTAssertEqual(TaskStore(clock: AppFixtures.clock, session: remembered).destination, .study, "and shown at the next launch")

        // Leaving and coming back opens on today and this week, with nothing picked.
        controller.stepStudyDay(by: -3)
        controller.stepStudyWeek(by: -2)
        controller.selectStudySession(UUID(), on: AppFixtures.date(2026, 9, 1))
        controller.perform(.show(.today))
        controller.perform(.show(.study))
        XCTAssertNil(controller.studyDay)
        XCTAssertNil(controller.studyWeek)
        XCTAssertNil(controller.selectedSessionID)
    }

    /// The row counts today's study time, `1h 25m`, and nothing at zero, and no `Cmd`
    /// digit opens it, so the pages keep `Cmd-4` to `Cmd-9`.
    func testTheStudyRowCountsTodayAndTakesNoCommandDigit() {
        XCTAssertNil(StudySidebarRow.count(0), "nothing at zero")
        XCTAssertEqual(StudySidebarRow.count(85 * 60), "1h 25m")
        XCTAssertEqual(StudySidebarRow.count(40), "<1m")
        let store = fixture()
        XCTAssertEqual(StudySidebarRow.count(store.studyTime(in: .day(containing: store.now))), "2h 30m")

        for digit in 1...9 {
            for mode in [FocusMode.browsing, .capturing] {
                let action = KeyRouter.action(for: .letter(Character(String(digit)), .command), in: mode, hasSelection: false)
                XCTAssertNotEqual(action, .show(.study), "Cmd-\(digit)")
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
        controller.perform(.show(.scheduled))
        store.selectedTaskID = store.orderedTaskIDs().first
        XCTAssertNotNil(store.selectedTaskID)
        controller.perform(.focusCapture)
        controller.captureText = "half typed"
        controller.perform(.show(.study))
        XCTAssertEqual(store.orderedTaskIDs(), [])
        XCTAssertNil(store.selectedTaskID, "no hidden row stays selected for Space or a date key")
        XCTAssertFalse(controller.canPerform(.toggleComplete))
        XCTAssertEqual(store.openCountOnScreen, 0)
        XCTAssertFalse(store.offersClearDone)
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.titled],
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
        for group in [ListGroup.section(.today), .inbox, .page("history")] {
            XCTAssertNil(rule.landing(at: 0, in: group))
        }
        let before = store.tasks
        store.moveWithinSection(task.id, by: 1)
        XCTAssertEqual(store.tasks, before, "Cmd-Down moves nothing")
    }

    // MARK: - Every total matches the day maths

    /// Today, this week, this month and all time are each the sum of their days, every
    /// day the sessions' overlap with it, the running session up to now and the session
    /// across midnight on both days; time by class and by kind add up to the period's total
    /// for every choice of the period picker.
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

        // Tuesday night's session counts 30 minutes on Tuesday and 40 on Wednesday.
        let tuesday = try XCTUnwrap(calendar.dateInterval(of: .day, for: AppFixtures.date(2026, 9, 22, 12)))
        let late = try XCTUnwrap(sessions.first { $0.startedAt == AppFixtures.date(2026, 9, 22, 23, 30) })
        XCTAssertEqual(overlap([late], tuesday, now: now), 30 * 60)
        XCTAssertEqual(store.studySessions(on: tuesday.end).map(\.id).contains(late.id), true, "listed on Wednesday too")

        for range in AppController.StudyRange.allCases {
            let period = range.period(at: now)
            let total = store.studyTime(in: period)
            let classes = store.studyTimeByClass(in: period)
            let kinds = store.studyTimeByKind(in: period)
            XCTAssertEqual(classes.reduce(0) { $0 + $1.time }, total, accuracy: 0.001, "\(range)")
            XCTAssertEqual(kinds.homework + kinds.study, total, accuracy: 0.001, "\(range)")
            XCTAssertEqual(classes.map(\.time), classes.map(\.time).sorted(by: >), "largest first, \(range)")
        }
        XCTAssertEqual(store.studyTime(in: AppController.StudyRange.week.period(at: now)), totals.week)
        XCTAssertEqual(store.studyTime(in: AppController.StudyRange.month.period(at: now)), totals.month)
        XCTAssertEqual(store.studyTime(in: AppController.StudyRange.allTime.period(at: now)), totals.allTime)
    }

    /// The period picker starts on This Week and covers both time by class and Homework
    /// against Study; the bar's two parts are in proportion, and a sliver still shows.
    func testThePeriodPickerAndTheKindBar() {
        let store = fixture()
        let controller = makeController(store)
        XCTAssertEqual(controller.studyRange, .week, "This Week by default")
        XCTAssertEqual(AppController.StudyRange.allCases.map(\.title), ["Week", "Month", "All Time"])
        let week = store.studyTimeByKind(in: controller.studyRange.period(at: store.now))
        XCTAssertEqual(StudyTime.text(week.homework), "5h 25m")
        XCTAssertEqual(StudyTime.text(week.study), "6h")
        controller.studyRange = .allTime
        XCTAssertTrue(store.studyTimeByClass(in: controller.studyRange.period(at: store.now)).contains { $0.pageTag == "econ" })
        XCTAssertFalse(store.studyTimeByClass(in: .week(containing: store.now)).contains { $0.pageTag == "econ" })

        let widths = StudyKindBar.widths(KindTime(homework: 3_600, study: 3 * 3_600), in: 202)
        XCTAssertEqual(widths.homework, 50, accuracy: 0.001)
        XCTAssertEqual(widths.study, 150, accuracy: 0.001)
        XCTAssertEqual(StudyKindBar.widths(KindTime(homework: 1, study: 100_000), in: 202).homework, 2, "a sliver shows")
        XCTAssertEqual(StudyKindBar.widths(KindTime(homework: 0, study: 60), in: 202).study, 202, "no gap with one part")
        XCTAssertEqual(StudyKindBar.widths(KindTime(), in: 202).homework, 0)
        XCTAssertEqual(StudyClassTimes.emptyText(.week), "No study this week")
    }

    // MARK: - The day list

    /// A day's sessions, newest first, each with its class, kind, start time and length:
    /// `2:20 PM · 1h 5m`, a session from the night before saying which night it began,
    /// and the running one with its running clock. The arrows step through earlier days,
    /// never past today, and Today comes back.
    func testTheDayListAndItsArrows() throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let today = try XCTUnwrap(calendar.dateInterval(of: .day, for: store.now))
        let sessions = store.studySessions(on: controller.shownStudyDay)
        XCTAssertEqual(sessions.map(\.startedAt), [AppFixtures.date(2026, 9, 24, 21), AppFixtures.date(2026, 9, 24, 14, 20),
                                                   AppFixtures.date(2026, 9, 24, 10)], "newest first")
        XCTAssertTrue(sessions[0].isRunning && sessions[0].timedHere)
        XCTAssertEqual(StudyText.line(sessions[1], in: today, now: store.now, calendar: calendar), "2:20\u{202F}PM · 1h 5m")
        XCTAssertEqual(StudyText.line(sessions[2], in: today, now: store.now, calendar: calendar), "10:00\u{202F}AM · 45m")
        XCTAssertEqual(StudyTime.clock(sessions[0].length(now: store.now)), "40:00")
        XCTAssertEqual(StudyText.title(.of(sessions[2].pageTag, pages: store.takenPageTags, in: store), sessions[2].kind),
                       "Spanish · Homework")
        XCTAssertEqual(StudyText.day(store.now, now: store.now, calendar: calendar).title, "Today")

        XCTAssertFalse(controller.canStepStudyDayForward)
        controller.stepStudyDay(by: 1)
        XCTAssertNil(controller.studyDay, "never past today")
        controller.stepStudyDay(by: -1)
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 23))
        XCTAssertEqual(StudyText.day(controller.shownStudyDay, now: store.now, calendar: calendar).title, "Yesterday")
        let wednesday = try XCTUnwrap(calendar.dateInterval(of: .day, for: controller.shownStudyDay))
        let late = try XCTUnwrap(store.studySessions(on: controller.shownStudyDay).last)
        XCTAssertEqual(StudyText.line(late, in: wednesday, now: store.now, calendar: calendar), "Tue 11:30\u{202F}PM · 1h 10m",
                       "the part after midnight says which night it began, and the whole length")
        controller.stepStudyDay(by: -2)
        XCTAssertEqual(StudyText.day(controller.shownStudyDay, now: store.now, calendar: calendar).title, "Monday")
        controller.stepStudyDay(by: 5)
        XCTAssertNil(controller.studyDay, "a step past today lands on today")
        controller.stepStudyDay(by: -1)
        controller.showStudyToday()
        XCTAssertNil(controller.studyDay)
    }

    /// A day steps by the calendar, so the day the clocks go back, 25 hours long, steps
    /// to the day before it and not to its own last hour.
    func testADayStepsByTheCalendarAcrossDST() throws {
        let clock = FixedClock(now: AppFixtures.date(2026, 11, 2, 9), calendar: calendar)
        let store = TaskStore(clock: clock)
        let controller = makeController(store)
        controller.stepStudyDay(by: -1)
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 11, 1), "Sunday 1 November, 25 hours long")
        controller.stepStudyDay(by: -1)
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 10, 31))
        controller.stepStudyWeek(by: -1)
        XCTAssertEqual(controller.studyWeek, AppFixtures.date(2026, 10, 26), "the week the clocks went back, from its Monday")
    }

    // MARK: - The week graphic

    /// Each block sits in its day's column from its start to its end; the session across
    /// midnight is two blocks, Tuesday's ending at the bottom of the axis and Wednesday's
    /// starting at its top; and the running block grows with the clock.
    func testTheWeekGraphicPlacesEachSessionInItsDaysColumnFromStartToEnd() throws {
        let store = fixture()
        let week = store.studyWeek(containing: store.now)
        let hours = try XCTUnwrap(week.hours)
        XCTAssertEqual(hours, 0..<24, "the session past midnight reaches both ends of the day")
        for width: CGFloat in [420, 1_180] {
            let layout = StudyWeekLayout(hours: hours, width: width)
            XCTAssertEqual(layout.column(6).maxX, width - StudyWeekLayout.trailingInset, accuracy: 0.001)
            for placed in week.placedBlocks {
                let frame = layout.frame(of: placed.block, day: placed.day)
                let column = layout.column(placed.day)
                let day = week.days[placed.day].interval
                XCTAssertTrue(day.contains(placed.block.start), "in its own day's column")
                XCTAssertGreaterThanOrEqual(frame.minX, column.minX)
                XCTAssertLessThanOrEqual(frame.maxX, column.maxX)
                let start = calendar.dateComponents([.hour, .minute], from: placed.block.start)
                let startHour = Double(start.hour ?? 0) + Double(start.minute ?? 0) / 60
                XCTAssertEqual(frame.minY, layout.y(hour: startHour), accuracy: 0.001, "from its start")
                let endHour = placed.block.end >= day.end ? 24 : {
                    let end = calendar.dateComponents([.hour, .minute], from: placed.block.end)
                    return Double(end.hour ?? 0) + Double(end.minute ?? 0) / 60
                }()
                XCTAssertEqual(frame.maxY, max(layout.y(hour: endHour), frame.minY + StudyWeekLayout.blockMinHeight), accuracy: 0.001,
                               "to its end")
            }
            let late = try XCTUnwrap(store.sessions.values.first { $0.startedAt == AppFixtures.date(2026, 9, 22, 23, 30) })
            let halves = week.placedBlocks.filter { $0.session.id == late.id }
            XCTAssertEqual(halves.map(\.day), [1, 2], "split at midnight into Tuesday and Wednesday")
            XCTAssertEqual(layout.frame(of: halves[0].block, day: 1).maxY, layout.column(1).maxY, accuracy: 0.001)
            XCTAssertEqual(layout.frame(of: halves[1].block, day: 2).minY, layout.column(2).minY, accuracy: 0.001)
        }

        let running = try XCTUnwrap(week.placedBlocks.first { $0.session.isRunning })
        XCTAssertEqual(running.day, 3)
        XCTAssertEqual(running.block.endHour, 21 + 40.0 / 60, accuracy: 0.0001)
        store.clock = FixedClock(now: store.now.addingTimeInterval(20 * 60), calendar: calendar)
        let grown = try XCTUnwrap(store.studyWeek(containing: store.now).placedBlocks.first { $0.session.isRunning })
        XCTAssertEqual(grown.block.endHour, 22, accuracy: 0.0001, "the running block grows with the clock")
    }

    /// The axis spans the week's earliest start to its latest end, rounded out to whole
    /// hours, and the graphic is that many hours tall; an empty week has no axis at all.
    func testTheWeekGraphicFitsItsHourAxisToTheWeek() throws {
        let store = fixture()
        let lastWeek = store.studyWeek(containing: AppFixtures.date(2026, 9, 16, 12))
        let blocks = lastWeek.blocks
        let earliest = try XCTUnwrap(blocks.map { calendar.component(.hour, from: $0.start) }.min())
        let latest = try XCTUnwrap(blocks.map(\.endHour).max())
        XCTAssertEqual(lastWeek.hours, earliest..<Int(latest.rounded(.up)))
        XCTAssertEqual(lastWeek.hours, 14..<23, "a week of afternoons and evenings is drawn over them alone")
        let layout = StudyWeekLayout(hours: try XCTUnwrap(lastWeek.hours), width: 420)
        XCTAssertEqual(layout.hourHeight, StudyWeekLayout.gridTargetHeight / 9, accuracy: 0.001)
        XCTAssertEqual(layout.height, StudyWeekLayout.labelHeight + 2 * StudyWeekLayout.gridInsetY + 9 * layout.hourHeight, accuracy: 0.001)
        XCTAssertEqual(layout.labelledHours, Array(14...23))
        XCTAssertEqual(StudyWeekLayout(hours: 0..<24, width: 420).hourHeight, 12, "a whole day at its smallest")
        XCTAssertEqual(StudyWeekLayout(hours: 0..<24, width: 420).labelledHours, Array(stride(from: 0, through: 24, by: 2)))
        XCTAssertEqual(StudyWeekLayout(hours: 20..<21, width: 420).hourHeight, 40, "one hour at its largest")
        XCTAssertNil(store.studyWeek(containing: AppFixtures.date(2026, 7, 1)).hours, "an empty week has no axis")
        XCTAssertEqual(StudyText.week(try XCTUnwrap(StudyPeriod.week(containing: AppFixtures.date(2026, 9, 16)).interval(in: calendar)),
                                      now: store.now, calendar: calendar).title, "Last Week")
        XCTAssertEqual(StudyText.column(AppFixtures.date(2026, 9, 21), calendar: calendar), "Mon 21")
        XCTAssertEqual(StudyText.hour(18, calendar: calendar), "6\u{202F}PM")
    }

    /// Colour stays within the colour rule: a class wears its page's tag colour, time with
    /// no class and time whose page is gone are grey, and every block the graphic draws
    /// takes its class's colour and nothing else.
    func testTheGraphicsColoursStayWithinTheColourRule() throws {
        let store = fixture()
        let pages = store.takenPageTags
        for page in StudyFixtures.pages {
            let studyClass = StudyClass.of(page.tag, pages: pages, in: store)
            XCTAssertEqual(studyClass.name, page.title)
            XCTAssertNotNil(studyClass.colorSlot)
            XCTAssertEqual(studyClass.colorSlot, store.tagColors.slot(for: page.tag), "the tag's own colour")
        }
        XCTAssertEqual(StudyClass.of(nil, pages: pages, in: store), StudyClass(name: "No class", colorSlot: nil))
        XCTAssertEqual(StudyClass.of("econ", pages: pages, in: store), StudyClass(name: "Econ", colorSlot: nil),
                       "a deleted page's time keeps its name, in grey")
        store.deletePage("chem")
        XCTAssertNil(StudyClass.of("chem", pages: store.takenPageTags, in: store).colorSlot, "grey once its page is gone")
        XCTAssertEqual(Theme.tagColor(slot: nil), .secondary, "grey is the secondary colour")
    }

    // MARK: - Hovering and clicking a block

    /// A point finds the block under it, a hair's slack for a short one; a click picks the
    /// session and shows its day in the list, today following the clock; a hovered block's
    /// callout sits above it, below it when there is no room, and inside the graphic.
    func testHoveringAndClickingABlock() throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let week = store.studyWeek(containing: store.now)
        let layout = StudyWeekLayout(hours: try XCTUnwrap(week.hours), width: 600)
        let blocks = week.placedBlocks
        for placed in blocks {
            let frame = layout.frame(of: placed.block, day: placed.day)
            XCTAssertEqual(StudyWeekGraphic.block(at: CGPoint(x: frame.midX, y: frame.midY), in: blocks, layout: layout)?.id, placed.id)
        }
        let empty = CGPoint(x: layout.column(5).midX, y: layout.column(5).midY)
        XCTAssertNil(StudyWeekGraphic.block(at: empty, in: blocks, layout: layout), "Saturday has no study")

        let late = try XCTUnwrap(blocks.first { $0.day == 2 && $0.session.startedAt < week.days[2].interval.start })
        controller.selectStudySession(late.session.id, on: week.days[2].interval.start)
        XCTAssertEqual(controller.selectedSessionID, late.session.id)
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 23))
        XCTAssertTrue(store.studySessions(on: controller.shownStudyDay).contains { $0.id == late.session.id }, "it is in the list shown")
        let running = try XCTUnwrap(blocks.first { $0.session.isRunning })
        controller.selectStudySession(running.session.id, on: week.days[3].interval.start)
        XCTAssertNil(controller.studyDay, "today's block shows today, which follows the clock")
        controller.stepStudyDay(by: -1)
        XCTAssertNil(controller.selectedSessionID, "stepping lets the pick go")

        let bounds = CGRect(x: 0, y: 0, width: 600, height: 300)
        let size = CGSize(width: 160, height: 36)
        XCTAssertEqual(StudyCalloutPlacement.origin(of: size, anchor: CGRect(x: 200, y: 100, width: 80, height: 20), in: bounds),
                       CGPoint(x: 160, y: 100 - StudyCalloutPlacement.gap - 36), "centred above")
        XCTAssertEqual(StudyCalloutPlacement.origin(of: size, anchor: CGRect(x: 200, y: 10, width: 80, height: 20), in: bounds).y,
                       30 + StudyCalloutPlacement.gap, "below, with no room above")
        XCTAssertEqual(StudyCalloutPlacement.origin(of: size, anchor: CGRect(x: 560, y: 100, width: 40, height: 20), in: bounds).x,
                       440, "slid along to stay whole")
        XCTAssertEqual(StudyCalloutPlacement.origin(of: size, anchor: CGRect(x: 0, y: 100, width: 40, height: 20), in: bounds).x, 0)
    }

    // MARK: - Sessions that share an hour

    /// Two Macs timing at once: blocks that share an hour sit side by side in their day's
    /// column, a cluster splitting it evenly, each whole and never under another, and a
    /// point in each finds it, so every one can be hovered and clicked; the session inside
    /// another is drawn too, and the running block takes a lane beside the other Mac's.
    func testOverlappingBlocksSitSideBySideAndEachCanBePicked() throws {
        let store = fixture()
        let overlaps = StudyFixtures.addOverlaps(to: store)
        let week = store.studyWeek(containing: store.now)
        let blocks = week.placedBlocks
        for width: CGFloat in [Theme.windowMinWidth, 1_180] {
            let layout = StudyWeekLayout(hours: try XCTUnwrap(week.hours), width: width)
            for placed in blocks {
                let frame = layout.frame(of: placed.block, day: placed.day)
                let column = layout.column(placed.day)
                XCTAssertGreaterThanOrEqual(frame.minX, column.minX + StudyWeekLayout.blockInsetX - 0.001)
                XCTAssertLessThanOrEqual(frame.maxX, column.maxX - StudyWeekLayout.blockInsetX + 0.001)
                XCTAssertGreaterThan(frame.width, 0)
                for other in blocks where other.id != placed.id && other.day == placed.day {
                    XCTAssertFalse(frame.intersects(layout.frame(of: other.block, day: other.day)),
                                   "\(placed.session.pageTag ?? "none") is never under \(other.session.pageTag ?? "none")")
                }
                XCTAssertEqual(StudyWeekGraphic.block(at: CGPoint(x: frame.midX, y: frame.midY), in: blocks, layout: layout)?.id,
                               placed.id, "every block can be hovered and clicked")
            }

            // Wednesday: Organic Chemistry's Homework, Calculus inside it and Spanish across both.
            let wednesday = blocks.filter { $0.day == 2 && $0.block.startHour >= 18 && $0.block.startHour < 19 }
            XCTAssertEqual(wednesday.map { "\($0.session.pageTag ?? ""): \($0.block.lane) of \($0.block.lanes)" },
                           ["chem: 0 of 3", "calc: 1 of 3", "spanish: 2 of 3"])
            let room = layout.column(2).width - 2 * StudyWeekLayout.blockInsetX - 2 * StudyWeekLayout.laneGap
            for placed in wednesday {
                XCTAssertEqual(layout.frame(of: placed.block, day: 2).width, room / 3, accuracy: 0.001, "the column split evenly")
            }
            let inside = try XCTUnwrap(wednesday.first { $0.session.id == overlaps[0].id })
            XCTAssertEqual(layout.frame(of: inside.block, day: 2).height,
                           layout.y(hour: 19) - layout.y(hour: 18 + 20.0 / 60), accuracy: 0.001, "the session inside is drawn whole")
            let alone = try XCTUnwrap(blocks.first { $0.day == 2 && $0.block.startHour == 20.25 })
            XCTAssertEqual(layout.frame(of: alone.block, day: 2).width, layout.column(2).width - 2 * StudyWeekLayout.blockInsetX,
                           accuracy: 0.001, "a block overlapping none keeps the whole column")

            // Thursday: the session running here beside the other Mac's.
            let running = try XCTUnwrap(blocks.first { $0.session.isRunning })
            let beside = try XCTUnwrap(blocks.first { $0.session.id == overlaps[2].id })
            XCTAssertEqual([beside.block.lane, running.block.lane], [0, 1])
            XCTAssertEqual(running.block.lanes, 2)
            XCTAssertLessThan(layout.frame(of: beside.block, day: 3).maxX, layout.frame(of: running.block, day: 3).minX)
        }
    }

    /// The hovered block's callout never covers the hour labels: over Monday's column it
    /// reaches away from the axis, and it is kept inside the columns.
    func testTheCalloutNeverCoversTheHourLabels() throws {
        let store = fixture()
        let week = store.studyWeek(containing: store.now)
        let layout = StudyWeekLayout(hours: try XCTUnwrap(week.hours), width: Theme.windowMinWidth)
        let size = CGSize(width: 170, height: 36)
        for placed in week.placedBlocks {
            let anchor = layout.frame(of: placed.block, day: placed.day)
            let origin = StudyCalloutPlacement.origin(of: size, anchor: anchor, in: layout.calloutArea)
            XCTAssertGreaterThanOrEqual(origin.x, layout.columnsMinX, "clear of the hour labels")
            XCTAssertLessThanOrEqual(origin.x + size.width, layout.width + 0.001)
        }
        let monday = try XCTUnwrap(week.placedBlocks.first { $0.day == 0 })
        let anchor = layout.frame(of: monday.block, day: 0)
        XCTAssertLessThan(anchor.midX - size.width / 2, layout.columnsMinX, "centred, it would have reached over the axis")
        XCTAssertEqual(StudyCalloutPlacement.origin(of: size, anchor: anchor, in: layout.calloutArea).x, layout.columnsMinX)
    }

    // MARK: - The keyboard and VoiceOver

    /// With the list's keyboard, `Left` and `Right` step the Study view's days, never past
    /// today, and with Shift its weeks while the graphic is open; elsewhere, in the capture
    /// field or with the graphic closed, the keys go through untouched. Study ▸ Show Week
    /// opens the graphic, and none of it acts outside the Study view.
    func testTheArrowsStepTheStudyViewsDaysAndWeeks() {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.today))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertEqual(store.focus, .browsing)
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow)), "Today has no days to step")
        XCTAssertFalse(controller.canPerform(.toggleStudyWeek))

        controller.perform(.show(.study))
        controller.perform(.clearCaptureAndBrowse)
        XCTAssertFalse(controller.handle(KeyChord(.rightArrow)), "nothing after today")
        XCTAssertTrue(controller.handle(KeyChord(.leftArrow)))
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 23))
        XCTAssertTrue(controller.handle(KeyChord(.leftArrow)))
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 22))
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow)))
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 23))

        XCTAssertFalse(controller.isStudyWeekOpen)
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow, .shift)), "the weeks step only while the graphic shows")
        XCTAssertTrue(controller.canPerform(.toggleStudyWeek))
        controller.perform(.toggleStudyWeek)
        XCTAssertTrue(controller.isStudyWeekOpen)
        XCTAssertFalse(controller.handle(KeyChord(.rightArrow, .shift)), "nothing after this week")
        XCTAssertTrue(controller.handle(KeyChord(.leftArrow, .shift)))
        XCTAssertTrue(controller.canStepStudyWeekForward)
        XCTAssertEqual(StudyPeriod.week(containing: controller.shownStudyWeek).interval(in: calendar)?.start, AppFixtures.date(2026, 9, 14))
        XCTAssertTrue(controller.handle(KeyChord(.rightArrow, .shift)))
        XCTAssertFalse(controller.canStepStudyWeekForward)

        controller.perform(.focusCapture)
        let day = controller.studyDay
        XCTAssertFalse(controller.handle(KeyChord(.leftArrow)), "the capture field's caret takes the arrows")
        XCTAssertEqual(controller.studyDay, day)
    }

    /// VoiceOver opens and closes the week graphic from its header, as a click does, and
    /// hears whether it is open.
    func testVoiceOverTogglesTheWeekFromItsHeader() async throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let (host, window) = mountForVoiceOver(controller)
        defer { unmountForVoiceOver(window) }
        await settle(host)

        func header() throws -> AnyObject {
            try XCTUnwrap(accessibilityElements(under: host).first { $0.accessibilityLabel?()?.hasPrefix("This Week, ") == true },
                          "the week's header, its name and dates, is one element")
        }
        XCTAssertFalse(controller.isStudyWeekOpen)
        XCTAssertEqual((try header() as? NSObject)?.value(forKey: "accessibilityValue") as? String, "Collapsed")
        XCTAssertEqual(try header().accessibilityPerformPress?(), true)
        await settle(host)
        XCTAssertTrue(controller.isStudyWeekOpen, "pressed, it opened")
        XCTAssertEqual((try header() as? NSObject)?.value(forKey: "accessibilityValue") as? String, "Expanded")
        XCTAssertEqual(try header().accessibilityPerformPress?(), true)
        await settle(host)
        XCTAssertFalse(controller.isStudyWeekOpen, "and closed again")
    }

    /// What VoiceOver hears of the running session's row keeps up with the minute, as the
    /// header totals do, rather than the length it had when the row was drawn.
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
                .filter { $0.hasPrefix("World History, Study, 9:00") }
        }
        XCTAssertEqual(spoken(), ["World History, Study, 9:00\u{202F}PM, 40 minutes"])
        for _ in 0..<60 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            await settle(host)
        }
        XCTAssertEqual(spoken(), ["World History, Study, 9:00\u{202F}PM, 41 minutes"], "a minute on, it says so")
    }

    /// The Study view in a window, with its accessibility elements built as they are for
    /// VoiceOver: SwiftUI builds them only for an assistive app, which turns on the app's
    /// enhanced user interface, so the test does the same until it unmounts.
    private func mountForVoiceOver(_ controller: AppController) -> (NSView, NSWindow) {
        NSApplication.shared.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        let host = NSHostingView(rootView: StudyView(controller: controller).frame(width: 600, height: 1_000))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 1_000), styleMask: [.titled],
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

    /// The graphic's open or closed state is remembered on this Mac, and starts closed.
    func testTheWeekGraphicsOpenOrClosedIsRemembered() {
        let remembered = RememberedSession()
        let store = TaskStore(clock: AppFixtures.clock, session: remembered)
        let controller = makeController(store)
        XCTAssertFalse(controller.isStudyWeekOpen, "closed until opened")
        controller.toggleStudyWeek()
        XCTAssertTrue(remembered.isStudyWeekOpen, "remembered open")
        XCTAssertTrue(makeController(TaskStore(clock: AppFixtures.clock, session: remembered)).isStudyWeekOpen, "and open next launch")
        controller.toggleStudyWeek()
        XCTAssertFalse(remembered.isStudyWeekOpen)
    }

    /// A real click on a block of the mounted graphic picks its session and shows its day,
    /// and a real hover over it shows its callout.
    func testAClickOnAMountedBlockPicksItsSession() async throws {
        let store = fixture()
        let controller = makeController(store)
        controller.perform(.show(.study))
        let graphic = StudyWeekGraphic(controller: controller, pages: store.takenPageTags, colors: store.tagColors, today: store.sectionDate)
        let host = NSHostingView(rootView: graphic.frame(width: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.setContentSize(host.fittingSize)
        await settle(host)

        let week = store.studyWeek(containing: store.now)
        let layout = StudyWeekLayout(hours: try XCTUnwrap(week.hours), width: 600)
        XCTAssertEqual(host.fittingSize.height, layout.height, accuracy: 0.5, "the graphic is its layout's height")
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
        XCTAssertEqual(controller.studyDay, AppFixtures.date(2026, 9, 21), "and showed Monday")
    }

    // MARK: - Only the live times redraw with the clock

    /// While this Mac's session runs, a minute of beats redraws the running row's clock
    /// once a beat, the totals, the classes and the headers' totals only as a new minute
    /// begins, and never the day list or the week graphic's grid; a second window on the
    /// same store, keeping to a ticker that never beats, takes no layout pass at all, so a
    /// beat writes nothing else.
    func testOnlyTheLiveTimesRedrawWithTheClock() async throws {
        let store = fixture()
        let clock = SteppingClock(now: store.now, calendar: calendar)
        store.clock = clock
        let scheduler = TickScheduler()
        let ticking = makeController(store, scheduler: scheduler)
        let still = makeController(store)
        for controller in [ticking, still] {
            controller.perform(.show(.study))
            controller.isStudyWeekOpen = true
            controller.isSidebarVisible = true
        }
        ticking.studyTicker.start()

        func mount(_ controller: AppController) -> (CountingHostingView<some View>, NSWindow) {
            let width = Theme.windowMinWidth(sidebar: true)
            let host = CountingHostingView(rootView: RootContent(controller: controller).frame(width: width, height: 1_000))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 1_000), styleMask: [.titled],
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
        XCTAssertGreaterThanOrEqual(counts["study.running-row"] ?? 0, 60, "the running clock redrew with every beat: \(counts)")
        for minute in ["study.totals", "study.classes", "study.week-total", "study.day-total"] {
            XCTAssertEqual(counts[minute] ?? 0, 1, "\(minute) redrew once, as the session's 41st minute began: \(counts)")
        }
        XCTAssertEqual(counts["study.day-list"] ?? 0, 0, "the day list never redrew for the clock: \(counts)")
        XCTAssertEqual(counts["study.week-grid"] ?? 0, 0, "nor the graphic's grid and ended blocks: \(counts)")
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
        let session = StudySession(kind: .study, startedAt: start, createdAt: start, updatedAt: start, timedHere: true)
        XCTAssertEqual(StudyTicker.minute(of: .idle, now: start), 0)
        XCTAssertEqual(StudyTicker.minute(of: .onBreak(StudyBreak(pageTag: nil, kind: .study, since: start)), now: start + 90), 0)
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
    /// names it: Friday's midnight moves the totals, the classes, the graphic's
    /// today and the sidebar's count for today, and nothing redraws before it.
    func testANewDayRedrawsWhatNamesTheDay() async throws {
        let store = fixture(running: false)
        let clock = SteppingClock(now: AppFixtures.date(2026, 9, 24, 23, 59), calendar: calendar)
        store.clock = clock
        store.rollDayForward()
        let controller = makeController(store)
        controller.perform(.show(.study))
        controller.isStudyWeekOpen = true
        controller.isSidebarVisible = true
        let width = Theme.windowMinWidth(sidebar: true)
        let host = NSHostingView(rootView: RootContent(controller: controller).frame(width: width, height: 1_000))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 1_000), styleMask: [.titled],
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
        for part in ["study.totals", "study.classes", "study.week-grid", "study.day-list", "study.sidebar-row"] {
            XCTAssertGreaterThan(counts[part] ?? 0, 0, "\(part) redrew for the new day: \(counts)")
        }
        XCTAssertEqual(store.studyTotals().today, 0, "a new day")
    }

    /// A day or week picked before the clock was set back is today, or this week, again,
    /// and the forward arrow has nowhere to go.
    func testAPickedDayAfterTheClockIsSetBackIsTodayAgain() {
        let store = fixture(running: false)
        let controller = makeController(store)
        controller.stepStudyDay(by: -1)
        controller.stepStudyWeek(by: -1)
        XCTAssertTrue(controller.canStepStudyDayForward)
        store.clock = FixedClock(now: AppFixtures.date(2026, 9, 10, 9), calendar: calendar)
        XCTAssertFalse(controller.canStepStudyDayForward, "no day after today")
        XCTAssertFalse(controller.canStepStudyWeekForward)
        XCTAssertEqual(controller.shownStudyDay, store.now)
        XCTAssertEqual(controller.shownStudyWeek, store.now)
    }

    /// On a break or idle, nothing in the Study view redraws with the beat: no total moves.
    func testNothingRedrawsWithTheBeatOnABreak() async throws {
        let store = fixture()
        let clock = SteppingClock(now: store.now, calendar: calendar)
        store.clock = clock
        store.pauseTimer()
        let scheduler = TickScheduler()
        let controller = makeController(store, scheduler: scheduler)
        controller.perform(.show(.study))
        controller.isStudyWeekOpen = true
        controller.studyTicker.start()
        let host = CountingHostingView(rootView: RootContent(controller: controller).frame(width: 621, height: 1_000))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 621, height: 1_000), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.close()
            RedrawProbe.counts = nil
        }
        await settle(host)
        RedrawProbe.counts = [:]
        for _ in 0..<10 {
            let delay = try XCTUnwrap(scheduler.delays.last)
            clock.advance(by: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            scheduler.runPending()
            await settle(host)
        }
        XCTAssertEqual(RedrawProbe.counts?["study.totals"] ?? 0, 0, "\(RedrawProbe.counts ?? [:])")
        XCTAssertEqual(RedrawProbe.counts?["study.classes"] ?? 0, 0)
    }

    // MARK: - Done means 7 for the Study view

    /// Everything the Study view reads to draw itself at 5,000 sessions, with a session
    /// running: the totals, time by class with each class's name and colour, Homework
    /// against Study, the week graphic's blocks and the day's sessions, each beat. Bound in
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
            store.upsertSession(StudySession(pageTag: tags[index % tags.count], kind: index.isMultiple(of: 3) ? .homework : .study,
                                             startedAt: start, endedAt: start + Double(25 + index % 70) * 60, createdAt: start,
                                             updatedAt: start, timedHere: true))
        }
        XCTAssertNotNil(store.startTimer(page: "history", kind: .study))
        store.clock = FixedClock(now: AppFixtures.now.addingTimeInterval(1_800), calendar: calendar)
        XCTAssertEqual(store.sessions.count, 5_000)
        let pages = store.takenPageTags

        func read() -> Int {
            let now = store.now
            let totals = store.studyTotals()
            let classes = store.studyTimeByClass(in: .week(containing: now)).map { StudyClass.of($0.pageTag, pages: pages, in: store) }
            let kinds = store.studyTimeByKind(in: .week(containing: now))
            let week = store.studyWeek(containing: now)
            let blocks = week.placedBlocks.map { StudyClass.of($0.session.pageTag, pages: pages, in: store).colorSlot }
            let day = store.studySessions(on: now)
            return Int(totals.allTime) + classes.count + Int(kinds.study) + blocks.count + day.count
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
