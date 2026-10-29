import Foundation
import XCTest
@testable import TickCore

/// The parser is the feature the whole app exists for, so it carries the most tests.
///
/// Everything here runs against ``Fixtures/clock``: Tuesday 22 September 2026, 10:00 in
/// America/Los_Angeles. No case reads the real wall clock and no case sleeps.
final class DueDateParserTests: XCTestCase {
    private let parser = DueDateParser(calendar: Fixtures.calendar)

    // MARK: - Table plumbing

    /// One row of a parse table.
    private struct Row {
        let input: String
        let title: String
        let due: Date?
        let hasTime: Bool
        /// `true` when the phrase names a deadline (`by`, `due`, `before`) rather than the
        /// day to do it.
        let isDeadline: Bool
        let file: StaticString
        let line: UInt

        /// A row that matches a date: the day to do it, or with `deadline` a deadline.
        init(
            _ input: String,
            _ title: String,
            _ due: Date,
            time hasTime: Bool = false,
            deadline isDeadline: Bool = false,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            self.input = input
            self.title = title
            self.due = due
            self.hasTime = hasTime
            self.isDeadline = isDeadline
            self.file = file
            self.line = line
        }

        /// A row that must NOT match: the title survives untouched.
        init(none input: String, file: StaticString = #filePath, line: UInt = #line) {
            self.input = input
            self.title = input.trimmingCharacters(in: .whitespacesAndNewlines)
            self.due = nil
            self.hasTime = false
            self.isDeadline = false
            self.file = file
            self.line = line
        }
    }

    private func check(_ rows: [Row], now: Date = Fixtures.now, parser: DueDateParser? = nil) {
        let parser = parser ?? self.parser
        for row in rows {
            let parse = parser.parse(row.input, now: now)
            XCTAssertEqual(parse.title, row.title, "title of [\(row.input)]", file: row.file, line: row.line)
            if row.isDeadline {
                XCTAssertEqual(parse.deadline?.date, row.due, "deadline of [\(row.input)]", file: row.file, line: row.line)
                XCTAssertEqual(parse.deadline?.hasTime ?? false, row.hasTime, "deadline time of [\(row.input)]",
                               file: row.file, line: row.line)
                XCTAssertNil(parse.dueAt, "a deadline leaves the day to do it unset: [\(row.input)]", file: row.file, line: row.line)
            } else {
                XCTAssertEqual(parse.dueAt, row.due, "due of [\(row.input)]", file: row.file, line: row.line)
                XCTAssertEqual(parse.hasTime, row.hasTime, "hasTime of [\(row.input)]", file: row.file, line: row.line)
                XCTAssertNil(parse.deadline, "no deadline in [\(row.input)]", file: row.file, line: row.line)
            }
            XCTAssertEqual(parse.hasDate, row.due != nil, "hasDate of [\(row.input)]", file: row.file, line: row.line)
            if row.due == nil {
                XCTAssertNil(parse.matchedRange, "matchedRange of [\(row.input)]", file: row.file, line: row.line)
            } else {
                XCTAssertNotNil(parse.matchedRange, "matchedRange of [\(row.input)]", file: row.file, line: row.line)
            }
        }
    }

    private func day(_ month: Int, _ day: Int, _ year: Int = 2026) -> Date {
        Fixtures.date(year, month, day)
    }

    private func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, year: Int = 2026) -> Date {
        Fixtures.date(year, month, day, hour, minute)
    }

    // MARK: - The spec's own table

    /// Every row of the table in `docs/PLAN.md`, exactly as written. The four
    /// non-matches are as important as the eight matches.
    func testSpecTable() {
        check([
            Row("ship the deck by friday 3pm", "ship the deck", at(9, 25, 15), time: true, deadline: true),
            Row("call mom tomorrow at 6", "call mom", at(9, 23, 18), time: true),
            Row("taxes oct 15", "taxes", day(10, 15)),
            Row("standup in 2 days", "standup", day(9, 24)),
            Row("water the plants tonight", "water the plants", at(9, 22, 20), time: true),
            Row("renew passport next thu", "renew passport", day(10, 1)),
            Row("dentist on 23/9", "dentist", day(9, 23)),
            Row("review at noon", "review", at(9, 22, 12), time: true),
            Row(none: "read chapter 5"),
            Row(none: "buy 2 tickets"),
            Row(none: "section 3 review"),
            Row(none: "pay invoice 5"),
        ])
    }

    // MARK: - Relative days

    func testRelativeDays() {
        check([
            Row("water the plants today", "water the plants", day(9, 22)),
            Row("water the plants tod", "water the plants", day(9, 22)),
            Row("water the plants TODAY", "water the plants", day(9, 22)),
            Row("water the plants Today", "water the plants", day(9, 22)),
            Row("water the plants by today", "water the plants", day(9, 22), deadline: true),
            Row("water the plants due today", "water the plants", day(9, 22), deadline: true),
            Row("water the plants tomorrow", "water the plants", day(9, 23)),
            Row("water the plants TOMORROW", "water the plants", day(9, 23)),
            Row("water the plants tmr", "water the plants", day(9, 23)),
            Row("water the plants tmrw", "water the plants", day(9, 23)),
            Row("water the plants before tomorrow", "water the plants", day(9, 22), deadline: true),
            Row("water the plants tonight", "water the plants", at(9, 22, 20), time: true),
            Row("water the plants Tonight", "water the plants", at(9, 22, 20), time: true),
            Row("drinks tonight at 9", "drinks", at(9, 22, 21), time: true),
            Row("drinks tonight at 11", "drinks", at(9, 22, 23), time: true),
            Row("drinks tonight at 9pm", "drinks", at(9, 22, 21), time: true),
            Row("standup today at noon", "standup", at(9, 22, 12), time: true),
            Row("standup tomorrow at 9am", "standup", at(9, 23, 9), time: true),
            Row("standup tomorrow at 7", "standup", at(9, 23, 19), time: true),
            Row("standup tomorrow morning", "standup", at(9, 23, 9), time: true),
            Row("standup tomorrow afternoon", "standup", at(9, 23, 14), time: true),
            Row("standup tomorrow evening", "standup", at(9, 23, 19), time: true),
            // The spec lists `tom` as a relative day, so `call tom` is a date. The cost of
            // that abbreviation is locked here deliberately.
            Row("call tom", "call", day(9, 23)),
            Row(none: "tom will call"),
        ])
    }

    // MARK: - Weekdays

    func testWeekdays() {
        check([
            Row("renew passport friday", "renew passport", day(9, 25)),
            Row("renew passport Friday", "renew passport", day(9, 25)),
            Row("renew passport FRIDAY", "renew passport", day(9, 25)),
            Row("renew passport fri", "renew passport", day(9, 25)),
            Row("renew passport on friday", "renew passport", day(9, 25)),
            Row("renew passport by fri", "renew passport", day(9, 25), deadline: true),
            Row("renew passport this friday", "renew passport", day(9, 25)),
            Row("renew passport next friday", "renew passport", day(10, 2)),
            Row("renew passport saturday", "renew passport", day(9, 26)),
            Row("renew passport sat", "renew passport", day(9, 26)),
            Row("renew passport sunday", "renew passport", day(9, 27)),
            Row("renew passport monday", "renew passport", day(9, 28)),
            Row("renew passport mon", "renew passport", day(9, 28)),
            Row("renew passport wednesday", "renew passport", day(9, 23)),
            Row("renew passport wed", "renew passport", day(9, 23)),
            Row("renew passport weds", "renew passport", day(9, 23)),
            Row("renew passport thursday", "renew passport", day(9, 24)),
            Row("renew passport thu", "renew passport", day(9, 24)),
            Row("renew passport thur", "renew passport", day(9, 24)),
            Row("renew passport thurs", "renew passport", day(9, 24)),
            // Today is a Tuesday: a bare weekday never means today, `this` does.
            Row("renew passport tuesday", "renew passport", day(9, 29)),
            Row("renew passport tues", "renew passport", day(9, 29)),
            Row("renew passport this tuesday", "renew passport", day(9, 22)),
            // `next X` is the X of the week that starts on the coming Monday, so
            // `next monday` and the `N` shortcut agree.
            Row("renew passport next monday", "renew passport", day(9, 28)),
            Row("renew passport next tuesday", "renew passport", day(9, 29)),
            Row("renew passport next wed", "renew passport", day(9, 30)),
            Row("renew passport next thu", "renew passport", day(10, 1)),
            Row("renew passport next sat", "renew passport", day(10, 3)),
            Row("renew passport next sunday", "renew passport", day(10, 4)),
            Row("renew passport next week", "renew passport", day(9, 28)),
            Row("renew passport this weekend", "renew passport", day(9, 26)),
            Row("renew passport next weekend", "renew passport", day(10, 3)),
            Row("standup wednesday 5pm", "standup", at(9, 23, 17), time: true),
            Row("standup sat at noon", "standup", at(9, 26, 12), time: true),
            Row("standup friday morning", "standup", at(9, 25, 9), time: true),
            Row("standup monday evening", "standup", at(9, 28, 19), time: true),
            Row("standup friday at 6", "standup", at(9, 25, 18), time: true),
        ])
    }

    // MARK: - Month and day

    func testMonthAndDay() {
        check([
            Row("taxes oct 15", "taxes", day(10, 15)),
            Row("taxes october 15", "taxes", day(10, 15)),
            Row("taxes OCT 15", "taxes", day(10, 15)),
            Row("taxes Oct 15th", "taxes", day(10, 15)),
            Row("taxes 15 oct", "taxes", day(10, 15)),
            Row("taxes 15 october", "taxes", day(10, 15)),
            Row("taxes 15th oct", "taxes", day(10, 15)),
            Row("taxes on oct 15", "taxes", day(10, 15)),
            Row("taxes due oct 15", "taxes", day(10, 15), deadline: true),
            Row("taxes sept 30", "taxes", day(9, 30)),
            Row("taxes dec 31", "taxes", day(12, 31)),
            Row("taxes may 1", "taxes", day(5, 1, 2027)),
            Row("taxes jan 5", "taxes", day(1, 5, 2027)),
            // Today still counts as this year; yesterday has to wait a year.
            Row("taxes sep 22", "taxes", day(9, 22)),
            Row("taxes sep 21", "taxes", day(9, 21, 2027)),
            // The search reaches forward far enough to find a leap year.
            Row("taxes feb 29", "taxes", day(2, 29, 2028)),
            Row("taxes oct 15 2027", "taxes", day(10, 15, 2027)),
            Row("taxes oct 15, 2027", "taxes", day(10, 15, 2027)),
            Row("taxes oct 15th, 2027", "taxes", day(10, 15, 2027)),
            Row("taxes 15 oct 2027", "taxes", day(10, 15, 2027)),
            Row("taxes december 25 2027", "taxes", day(12, 25, 2027)),
            Row("taxes dec 25 2027 at 5pm", "taxes", at(12, 25, 17, year: 2027), time: true),
            Row("taxes oct 15 at 5pm", "taxes", at(10, 15, 17), time: true),
            Row("taxes oct 15 5pm", "taxes", at(10, 15, 17), time: true),
            Row(none: "taxes feb 30"),
            Row(none: "taxes oct 32"),
            Row(none: "taxes oct 0"),
            Row(none: "taxes apr 31"),
        ])
    }

    // MARK: - Slash dates

    func testSlashDates() {
        check([
            Row("dentist on 23/9", "dentist", day(9, 23)),
            Row("dentist 23/9", "dentist", day(9, 23)),
            Row("dentist 9/23", "dentist", day(9, 23)),
            Row("dentist 12/25", "dentist", day(12, 25)),
            Row("dentist 31/12", "dentist", day(12, 31)),
            // Both numbers could be a month, so the calendar's locale decides: en_US_POSIX
            // reads month first, and March 2026 has already gone by.
            Row("dentist 3/4", "dentist", day(3, 4, 2027)),
            Row("dentist 1/1", "dentist", day(1, 1, 2027)),
            Row("dentist 10/15/2026", "dentist", day(10, 15)),
            Row("dentist 23/9/2027", "dentist", day(9, 23, 2027)),
            Row("dentist 23/9 at 4pm", "dentist", at(9, 23, 16), time: true),
            Row(none: "dentist 13/13"),
            Row(none: "dentist 0/5"),
            Row(none: "dentist 2/30"),
            Row(none: "dentist 10/15/26"),
            Row(none: "dentist 5/5/5"),
        ])
    }

    /// A day-first locale reads the same ambiguous input the other way round.
    func testSlashDatesFollowTheCalendarLocale() {
        var british = Calendar(identifier: .gregorian)
        british.timeZone = Fixtures.timeZone
        british.locale = Locale(identifier: "en_GB")
        british.firstWeekday = 2
        check(
            [
                Row("dentist 3/4", "dentist", day(4, 3, 2027)),
                Row("dentist 23/9", "dentist", day(9, 23)),
                Row("dentist 9/23", "dentist", day(9, 23)),
            ],
            parser: DueDateParser(calendar: british)
        )
    }

    // MARK: - Offsets

    func testOffsets() {
        check([
            Row("standup in 2 days", "standup", day(9, 24)),
            Row("standup in 1 day", "standup", day(9, 23)),
            Row("standup in 0 days", "standup", day(9, 22)),
            Row("standup in 5 d", "standup", day(9, 27)),
            Row("standup in 10 days", "standup", day(10, 2)),
            Row("standup in 1 week", "standup", day(9, 29)),
            Row("standup in 3 weeks", "standup", day(10, 13)),
            Row("standup in 2 w", "standup", day(10, 6)),
            Row("standup in 2 wks", "standup", day(10, 6)),
            Row("standup in 1 month", "standup", day(10, 22)),
            Row("standup in 2 months", "standup", day(11, 22)),
            Row("standup in 1 mo", "standup", day(10, 22)),
            Row("standup in 30 min", "standup", at(9, 22, 10, 30), time: true),
            Row("standup in 30 mins", "standup", at(9, 22, 10, 30), time: true),
            Row("standup in 90 minutes", "standup", at(9, 22, 11, 30), time: true),
            Row("standup in 2 hours", "standup", at(9, 22, 12), time: true),
            Row("standup in 1 hr", "standup", at(9, 22, 11), time: true),
            Row("standup in 2 h", "standup", at(9, 22, 12), time: true),
            Row("standup in 2 days at 3pm", "standup", at(9, 24, 15), time: true),
            Row("standup in 2 days 3pm", "standup", at(9, 24, 15), time: true),
            Row(none: "standup in 2 minds"),
            Row(none: "standup in two days"),
            Row(none: "standup in 2"),
            Row(none: "standup in days"),
            Row(none: "standup in 99999 days"),
            // A real phrasal verb the parser cannot save; locked so the behaviour is known.
            Row("check in 2 days", "check", day(9, 24)),
        ])
    }

    /// A due date is never carrying stray seconds from the clock it was resolved against.
    func testOffsetsAreAlignedToTheMinute() {
        let ragged = Fixtures.now.addingTimeInterval(47)
        check(
            [
                Row("standup in 30 min", "standup", at(9, 22, 10, 30), time: true),
                Row("standup in 2 hours", "standup", at(9, 22, 12), time: true),
                Row("standup in 2 days", "standup", day(9, 24)),
                Row("standup at 3pm", "standup", at(9, 22, 15), time: true),
            ],
            now: ragged
        )
    }

    // MARK: - Times

    func testNamedTimes() {
        check([
            Row("review at noon", "review", at(9, 22, 12), time: true),
            Row("review by noon", "review", at(9, 22, 12), time: true, deadline: true),
            Row("review noon", "review", at(9, 22, 12), time: true),
            Row("review at midnight", "review", at(9, 22, 0), time: true),
            Row("review friday noon", "review", at(9, 25, 12), time: true),
            Row("review this morning", "review", at(9, 22, 9), time: true),
            Row("review this afternoon", "review", at(9, 22, 14), time: true),
            Row("review this evening", "review", at(9, 22, 19), time: true),
            Row("review at morning", "review", at(9, 22, 9), time: true),
            Row("review tomorrow morning", "review", at(9, 23, 9), time: true),
            // `morning`, `afternoon` and `evening` are ordinary words: nothing introduced
            // them here, so the title stays whole.
            Row(none: "review in the morning"),
            Row(none: "send the good morning"),
            Row(none: "review the evening"),
            Row(none: "plan the afternoon"),
        ])
    }

    func testClockTimes() {
        check([
            Row("ship it at 3pm", "ship it", at(9, 22, 15), time: true),
            Row("ship it at 3 pm", "ship it", at(9, 22, 15), time: true),
            Row("ship it at 3PM", "ship it", at(9, 22, 15), time: true),
            Row("ship it 3pm", "ship it", at(9, 22, 15), time: true),
            Row("ship it 3:30pm", "ship it", at(9, 22, 15, 30), time: true),
            Row("ship it at 3:05pm", "ship it", at(9, 22, 15, 5), time: true),
            Row("ship it at 3a", "ship it", at(9, 22, 3), time: true),
            Row("ship it at 3p", "ship it", at(9, 22, 15), time: true),
            Row("ship it 9am", "ship it", at(9, 22, 9), time: true),
            Row("ship it 12am", "ship it", at(9, 22, 0), time: true),
            Row("ship it 12pm", "ship it", at(9, 22, 12), time: true),
            Row("ship it 11:59pm", "ship it", at(9, 22, 23, 59), time: true),
            Row("ship it at 15:00", "ship it", at(9, 22, 15), time: true),
            Row("ship it 14:30", "ship it", at(9, 22, 14, 30), time: true),
            Row("ship it 10:30", "ship it", at(9, 22, 10, 30), time: true),
            // A colon is unambiguous, so it needs no preposition; and an hour in 1...7
            // with no meridiem means the evening.
            Row("ship it 6:30", "ship it", at(9, 22, 18, 30), time: true),
            Row("ship it at 6", "ship it", at(9, 22, 18), time: true),
            Row("ship it at 7", "ship it", at(9, 22, 19), time: true),
            Row("ship it at 8", "ship it", at(9, 22, 8), time: true),
            Row("ship it at 12", "ship it", at(9, 22, 12), time: true),
            Row("ship it at 13", "ship it", at(9, 22, 13), time: true),
            Row("ship it at 23", "ship it", at(9, 22, 23), time: true),
            Row("ship it at 0", "ship it", at(9, 22, 0), time: true),
            // A time that has already gone by today stays today: the row simply goes red.
            Row("ship it at 9", "ship it", at(9, 22, 9), time: true),
            Row(none: "ship it at 24"),
            Row(none: "ship it at 25"),
            Row(none: "ship it at 99"),
            Row(none: "ship it 13pm"),
            Row(none: "ship it 0pm"),
            Row(none: "ship it at 3:75"),
        ])
    }

    func testPrepositions() {
        check([
            Row("ship it by friday", "ship it", day(9, 25), deadline: true),
            Row("ship it on friday", "ship it", day(9, 25)),
            Row("ship it at friday", "ship it", day(9, 25)),
            Row("ship it due friday", "ship it", day(9, 25), deadline: true),
            Row("ship it before friday", "ship it", day(9, 24), deadline: true),
            Row("ship it @ friday", "ship it", day(9, 25)),
            Row("email bob @ 3pm", "email bob", at(9, 22, 15), time: true),
            Row("email bob @3pm", "email bob", at(9, 22, 15), time: true),
            // A dangling preposition is swallowed so the preview does not flicker while
            // the hour is still being typed.
            Row("see her friday at", "see her", day(9, 25)),
            Row(none: "ship it at"),
            Row(none: "the report is due"),
            Row(none: "by the way"),
            Row(none: "on the phone"),
            Row(none: "at the office"),
            Row(none: "due diligence"),
        ])
    }

    // MARK: - Non-matches

    /// The bias is toward not matching: a butchered title is a lost thought.
    func testAdversarialNonMatches() {
        check([
            Row(none: "read chapter 5"),
            Row(none: "buy 2 tickets"),
            Row(none: "section 3 review"),
            Row(none: "pay invoice 5"),
            Row(none: "call 911"),
            Row(none: "route 66 road trip"),
            Row(none: "catch flight 1245"),
            Row(none: "level 7 clearance"),
            Row(none: "apollo 11 documentary"),
            Row(none: "order 6 chairs"),
            Row(none: "meeting room 3"),
            Row(none: "ticket 12 follow up"),
            Row(none: "buy 12 eggs"),
            Row(none: "reply to 3 emails"),
            Row(none: "chapter 5"),
            Row(none: "may the force be with you"),
            Row(none: "march on washington"),
            Row(none: "sat exam prep"),
            Row(none: "sun protection"),
            Row(none: "wed planning"),
            Row(none: "the mon dieu cafe"),
            Row(none: "walk the dog"),
            Row(none: "refactor the tokenizer"),
            Row(none: "3 things to do"),
            Row(none: "42"),
            Row(none: "friday night lights review"),
            Row(none: "next steps"),
            Row(none: "this week in review"),
            Row(none: "in a bit"),
            Row(none: "oct"),
            Row(none: "ship it /"),
            Row(none: "ship it :"),
            Row(none: "ship it @"),
        ])
    }

    /// A phrase with nothing in front of it is a title, not a date. `parsePhrase` is the
    /// entry point that resolves a bare phrase.
    func testWholeInputIsAPhrase() {
        check([
            Row(none: "tomorrow"),
            Row(none: "friday"),
            Row(none: "next thu"),
            Row(none: "at noon"),
            Row(none: "in 2 days"),
            Row(none: "oct 15"),
            Row(none: "3pm"),
            Row(none: "23/9"),
            Row(none: "  tonight  "),
        ])
    }

    // MARK: - Shape of the input

    func testPunctuationCasingAndWhitespace() {
        check([
            Row("taxes oct 15.", "taxes", day(10, 15)),
            Row("taxes oct 15!", "taxes", day(10, 15)),
            Row("taxes oct 15?", "taxes", day(10, 15)),
            Row("taxes oct 15,", "taxes", day(10, 15)),
            Row("TAXES OCT 15", "TAXES", day(10, 15)),
            Row("Taxes Oct 15", "Taxes", day(10, 15)),
            Row("taxes, oct 15", "taxes", day(10, 15)),
            Row("taxes: oct 15", "taxes", day(10, 15)),
            Row("taxes - oct 15", "taxes", day(10, 15)),
            Row("   ship it friday   ", "ship it", day(9, 25)),
            Row("ship\tit\tfriday", "ship\tit", day(9, 25)),
            Row("ship  it   friday", "ship  it", day(9, 25)),
        ])
    }

    func testEmptyInput() {
        let parse = parser.parse("", now: Fixtures.now)
        XCTAssertEqual(parse.title, "")
        XCTAssertNil(parse.dueAt)
        XCTAssertNil(parse.matchedRange)

        let blank = parser.parse("     ", now: Fixtures.now)
        XCTAssertEqual(blank.title, "")
        XCTAssertNil(blank.dueAt)
    }

    func testMatchedRangeCoversExactlyThePhrase() {
        let input = "ship the deck by friday 3pm"
        let parse = parser.parse(input, now: Fixtures.now)
        guard let range = parse.matchedRange else {
            XCTFail("expected a matched range")
            return
        }
        XCTAssertEqual(String(input[range]), "by friday 3pm")
        XCTAssertEqual(String(input[input.startIndex..<range.lowerBound]), "ship the deck ")

        let punctuated = "taxes oct 15."
        guard let trailing = parser.parse(punctuated, now: Fixtures.now).matchedRange else {
            XCTFail("expected a matched range")
            return
        }
        XCTAssertEqual(String(punctuated[trailing]), "oct 15")
    }

    /// Cost is O(1) in title length because only the last six tokens are ever examined.
    func testOnlyTheTrailingTokensAreConsidered() {
        let long = String(repeating: "alpha beta ", count: 40)
        check([
            Row(long + "by friday 3pm", (long + "by friday 3pm").replacingOccurrences(of: "by friday 3pm", with: "").trimmingCharacters(in: .whitespaces), at(9, 25, 15), time: true, deadline: true),
            Row(long + "on friday 3pm", (long + "on friday 3pm").replacingOccurrences(of: "on friday 3pm", with: "").trimmingCharacters(in: .whitespaces), at(9, 25, 15), time: true),
        ])
        // A date buried further back than six tokens, and not at the start, is left alone.
        check([Row(none: "so friday 3pm is when alpha beta gamma delta epsilon zeta happens")])
    }

    // MARK: - What the words mean

    /// The simpler plan's table, row by row: no date words means no date; `today`,
    /// `tomorrow`, a weekday or `next week` name the day to do it; `by` and `due` name the
    /// deadline; `before` names the day before as the deadline.
    func testWhatTheWordsMean() {
        check([
            Row(none: "call mom"),
            Row("call mom today", "call mom", day(9, 22)),
            Row("call mom tomorrow", "call mom", day(9, 23)),
            Row("call mom thursday", "call mom", day(9, 24)),
            Row("call mom next week", "call mom", day(9, 28)),
            Row("essay by friday", "essay", day(9, 25), deadline: true),
            Row("essay due friday", "essay", day(9, 25), deadline: true),
            Row("essay by tomorrow", "essay", day(9, 23), deadline: true),
            Row("essay before thursday", "essay", day(9, 23), deadline: true),
        ])
        let none = parser.parse("call mom", now: Fixtures.now)
        XCTAssertNil(none.dueAt)
        XCTAssertNil(none.deadline, "no date words means no deadline either")
    }

    /// The same words at the start of the line say the same: `today do this` is `do this`
    /// today, as `do this today` is. A title opens with ordinary words more often than it
    /// ends with them, so the start is held to more, and what it leaves alone is locked
    /// here too.
    func testAPhraseAtTheStartNamesTheSameDay() {
        check([
            Row("today do this this this", "do this this this", day(9, 22)),
            Row("Today call mom", "call mom", day(9, 22)),
            Row("tomorrow call mom", "call mom", day(9, 23)),
            Row("tmrw call mom", "call mom", day(9, 23)),
            Row("tonight water the plants", "water the plants", at(9, 22, 20), time: true),
            Row("thursday call mom", "call mom", day(9, 24)),
            Row("next thu renew passport", "renew passport", day(10, 1)),
            Row("this weekend clean the garage", "clean the garage", day(9, 26)),
            Row("next week call mom", "call mom", day(9, 28)),
            Row("oct 15 taxes", "taxes", day(10, 15)),
            Row("15 oct taxes", "taxes", day(10, 15)),
            Row("in 2 days standup", "standup", day(9, 24)),
            Row("on 23/9 dentist", "dentist", day(9, 23)),
            Row("at noon review", "review", at(9, 22, 12), time: true),
            Row("at 6pm call mom", "call mom", at(9, 22, 18), time: true),
            Row("at 6:30 call mom", "call mom", at(9, 22, 18, 30), time: true),
            Row("5pm call mom", "call mom", at(9, 22, 17), time: true),
            Row("10:30 standup", "standup", at(9, 22, 10, 30), time: true),
            Row("this evening call mom", "call mom", at(9, 22, 19), time: true),
            // Longest match wins, a time and all.
            Row("tomorrow at 6 call mom", "call mom", at(9, 23, 18), time: true),
            Row("friday 3pm review the deck", "review the deck", at(9, 25, 15), time: true),
            Row("monday morning standup", "standup", at(9, 28, 9), time: true),
            // A deadline reads the same at either end.
            Row("by friday essay", "essay", day(9, 25), deadline: true),
            Row("due friday 3pm ship the deck", "ship the deck", at(9, 25, 15), time: true, deadline: true),
            Row("before thursday essay", "essay", day(9, 23), deadline: true),
            // What sets the phrase apart from the title is not the title.
            Row("today: call mom", "call mom", day(9, 22)),
            Row("today, call mom", "call mom", day(9, 22)),
            Row("today - call mom", "call mom", day(9, 22)),
            // A preposition the title goes on with is the title's, not a time's.
            Row("tomorrow at the gym do pushups", "at the gym do pushups", day(9, 23)),
            Row("today read chapter 5", "read chapter 5", day(9, 22)),
            Row("today 5 things to do", "5 things to do", day(9, 22)),
            // Tags at the end still step aside.
            Row("today do this #school", "do this #school", day(9, 22)),
            // The end of the line still wins when both name a day.
            Row("today call mom tomorrow", "today call mom", day(9, 23)),
        ])
        check([
            Row(none: "tom will call"),
            Row(none: "tod is coming over"),
            Row(none: "sat exam prep"),
            Row(none: "sun protection"),
            Row(none: "wed planning"),
            Row(none: "mon dieu cafe"),
            Row(none: "friday night lights review"),
            Row(none: "may the force be with you"),
            Row(none: "march on washington"),
            Row(none: "this week in review"),
            Row(none: "next steps"),
            Row(none: "noon run"),
            Row(none: "midnight snack"),
            Row(none: "morning run"),
            Row(none: "1/2 cup flour"),
            Row(none: "5 a day fruit"),
            Row(none: "1:1 with sam"),
            Row(none: "3 things to do"),
            Row(none: "2nd floor meeting"),
            // A bare number after a preposition is a count at the start, not a time.
            Row(none: "at 6 call mom"),
            Row(none: "before 5 things"),
            Row(none: "on 3 projects"),
            Row(none: "today's list"),
            Row(none: "tomorrowland tickets"),
            Row(none: "10:30-11 standup"),
            Row(none: "in a bit call mom"),
            Row(none: "at the office print"),
            Row(none: "#today call mom"),
            Row(none: "today"),
            Row(none: "today:"),
            // One phrase from end to end is a title, as at the end of the line.
            Row(none: "friday noon"),
            Row(none: "tomorrow at 6"),
        ])
    }

    /// `before` names the last day before the one it says, for every form a day takes,
    /// across month, year and daylight saving edges, never earlier than today; a phrase
    /// with a time keeps that time as the deadline.
    func testBeforeNamesTheDayBeforeForEveryFormOfDay() {
        check([
            Row("essay before thursday", "essay", day(9, 23), deadline: true),
            Row("essay before thu", "essay", day(9, 23), deadline: true),
            Row("essay before this thursday", "essay", day(9, 23), deadline: true),
            Row("essay before next thursday", "essay", day(9, 30), deadline: true),
            Row("essay before next week", "essay", day(9, 27), deadline: true),
            Row("essay before this weekend", "essay", day(9, 25), deadline: true),
            Row("essay before next weekend", "essay", day(10, 2), deadline: true),
            Row("essay before oct 15", "essay", day(10, 14), deadline: true),
            Row("essay before 15 oct", "essay", day(10, 14), deadline: true),
            Row("essay before 15/10", "essay", day(10, 14), deadline: true),
            Row("essay before oct 1", "essay", day(9, 30), deadline: true),
            Row("essay before jan 1", "essay", day(12, 31), deadline: true),
            Row("essay before in 3 days", "essay", day(9, 24), deadline: true),
            Row("essay before in 2 weeks", "essay", day(10, 5), deadline: true),
            // The day before today or tomorrow is no earlier than today.
            Row("essay before tomorrow", "essay", day(9, 22), deadline: true),
            Row("essay before today", "essay", day(9, 22), deadline: true),
            // A time already says when: it is the deadline's time, on its own day.
            Row("essay before 5pm", "essay", at(9, 22, 17), time: true, deadline: true),
            Row("essay before noon", "essay", at(9, 22, 12), time: true, deadline: true),
            Row("essay before tonight", "essay", at(9, 22, 20), time: true, deadline: true),
            Row("essay before friday 3pm", "essay", at(9, 25, 15), time: true, deadline: true),
            Row("essay before thursday morning", "essay", at(9, 24, 9), time: true, deadline: true),
            Row("essay before in 2 hours", "essay", at(9, 22, 12), time: true, deadline: true),
            // The detector's dates, with a year, too.
            Row("essay before October 15, 2026", "essay", day(10, 14), deadline: true),
            // Tags at the end are stepped over as for any phrase.
            Row("essay before thursday #school", "essay #school", day(9, 23), deadline: true),
        ])
        // Spring forward: Sunday 8 March 2026 is 23 hours long, and the day before Monday
        // is still that Sunday.
        check([Row("essay before monday", "essay", day(3, 8), deadline: true)], now: Fixtures.date(2026, 3, 6, 10))
        // Fall back: Sunday 1 November 2026 is 25 hours long.
        check([Row("essay before monday", "essay", day(11, 1), deadline: true)], now: Fixtures.date(2026, 10, 30, 10))
    }

    /// The popover's field reads `before` the same way.
    func testThePopoversFieldReadsBeforeAsTheDayBefore() {
        let cases: [(String, Date, Bool, UInt)] = [
            ("before thursday", day(9, 23), false, #line),
            ("before oct 15", day(10, 14), false, #line),
            ("before tomorrow", day(9, 22), false, #line),
            ("before 5pm", at(9, 22, 17), true, #line),
            ("before October 15, 2026", day(10, 14), false, #line),
            ("by thursday", day(9, 24), false, #line),
        ]
        for (input, date, hasTime, line) in cases {
            let phrase = parser.parsePhrase(input, now: Fixtures.now)
            XCTAssertEqual(phrase?.date, ResolvedDate(date: date, hasTime: hasTime), input, line: line)
            XCTAssertEqual(phrase?.isDeadline, true, input, line: line)
        }
    }

    // MARK: - parsePhrase

    func testParsePhrase() {
        let cases: [(String, Date?, Bool, UInt)] = [
            ("tomorrow", day(9, 23), false, #line),
            ("today", day(9, 22), false, #line),
            ("tonight", at(9, 22, 20), true, #line),
            ("friday", day(9, 25), false, #line),
            ("next thu", day(10, 1), false, #line),
            ("this tuesday", day(9, 22), false, #line),
            ("next week", day(9, 28), false, #line),
            ("this weekend", day(9, 26), false, #line),
            ("oct 15", day(10, 15), false, #line),
            ("15 oct", day(10, 15), false, #line),
            ("23/9", day(9, 23), false, #line),
            ("in 2 days", day(9, 24), false, #line),
            ("in 30 min", at(9, 22, 10, 30), true, #line),
            ("3pm", at(9, 22, 15), true, #line),
            ("noon", at(9, 22, 12), true, #line),
            ("morning", at(9, 22, 9), true, #line),
            ("at 6", at(9, 22, 18), true, #line),
            ("friday 3pm", at(9, 25, 15), true, #line),
            ("October 15, 2026", day(10, 15), false, #line),
            ("2026-10-15", day(10, 15), false, #line),
            ("garbage", nil, false, #line),
            ("6", nil, false, #line),
            ("chapter 5", nil, false, #line),
            ("", nil, false, #line),
            ("   ", nil, false, #line),
            ("ship the deck by friday", nil, false, #line),
        ]
        for (input, due, hasTime, line) in cases {
            let resolved = parser.parsePhrase(input, now: Fixtures.now)?.date
            XCTAssertEqual(resolved?.date, due, "date of [\(input)]", line: line)
            XCTAssertEqual(resolved?.hasTime ?? false, hasTime, "hasTime of [\(input)]", line: line)
        }
    }

    // MARK: - Presets

    func testThisWeekendIsTheComingSaturday() {
        let expected: [(Date, Date)] = [
            (Fixtures.date(2026, 9, 21, 10, 0), day(9, 26)),
            (Fixtures.date(2026, 9, 22, 10, 0), day(9, 26)),
            (Fixtures.date(2026, 9, 25, 10, 0), day(9, 26)),
            (Fixtures.date(2026, 9, 26, 10, 0), day(10, 3)),
            (Fixtures.date(2026, 9, 27, 10, 0), day(10, 3)),
        ]
        for (now, saturday) in expected {
            XCTAssertEqual(parser.thisWeekend(from: now), saturday)
        }
    }

    func testNextWeekIsTheComingMonday() {
        let expected: [(Date, Date)] = [
            (Fixtures.date(2026, 9, 21, 10, 0), day(9, 28)),
            (Fixtures.date(2026, 9, 22, 10, 0), day(9, 28)),
            (Fixtures.date(2026, 9, 26, 10, 0), day(9, 28)),
            (Fixtures.date(2026, 9, 27, 10, 0), day(9, 28)),
            (Fixtures.date(2026, 9, 28, 23, 59), day(10, 5)),
        ]
        for (now, monday) in expected {
            XCTAssertEqual(parser.nextWeek(from: now), monday)
        }
    }

    // MARK: - Daylight saving and timezones

    /// America/Los_Angeles springs forward on 8 March 2026: 02:30 does not exist that day.
    /// The phrase still resolves, but as an all-day task rather than a butchered title.
    func testSpringForwardSkippedTimeFallsBackToAllDay() {
        let now = Fixtures.date(2026, 3, 7, 10, 0)
        check(
            [
                Row("call the team sun 2:30am", "call the team", day(3, 8)),
                Row("call the team sun 3:30am", "call the team", at(3, 8, 3, 30), time: true),
                Row("call the team sunday", "call the team", day(3, 8)),
                Row("call the team tomorrow", "call the team", day(3, 8)),
                Row("call the team in 1 day", "call the team", day(3, 8)),
            ],
            now: now
        )
        XCTAssertNil(TimeOfDay(hour: 2, minute: 30)?.applied(to: day(3, 8), calendar: Fixtures.calendar))
        XCTAssertNotNil(TimeOfDay(hour: 3, minute: 30)?.applied(to: day(3, 8), calendar: Fixtures.calendar))
    }

    /// America/Los_Angeles falls back on 1 November 2026: 01:30 happens twice, and the
    /// first occurrence is the one the parser picks.
    func testFallBackRepeatedTimeTakesTheFirstOccurrence() {
        let now = Fixtures.date(2026, 10, 31, 10, 0)
        check(
            [
                Row("call the team sun 1:30am", "call the team", at(11, 1, 1, 30), time: true),
                Row("call the team sunday at 1am", "call the team", at(11, 1, 1), time: true),
                Row("call the team tomorrow", "call the team", day(11, 1)),
                Row("call the team in 1 day", "call the team", day(11, 1)),
            ],
            now: now
        )
        guard let resolved = TimeOfDay(hour: 1, minute: 30)?.applied(to: day(11, 1), calendar: Fixtures.calendar) else {
            XCTFail("01:30 exists on the fall-back day")
            return
        }
        XCTAssertEqual(resolved, Fixtures.date(2026, 11, 1, 1, 30))
    }

    /// The parser never touches `Calendar.current`: the same sentence resolves in whatever
    /// calendar it is handed.
    func testResolutionFollowsTheInjectedCalendar() {
        let berlin = Fixtures.makeCalendar(timeZone: Fixtures.easternTimeZone)
        let berlinParser = DueDateParser(calendar: berlin)
        let berlinNow = Fixtures.date(2026, 9, 22, 10, 0, calendar: berlin)
        let parse = berlinParser.parse("ship the deck by friday 3pm", now: berlinNow)
        XCTAssertEqual(parse.title, "ship the deck")
        XCTAssertEqual(parse.deadline?.date, Fixtures.date(2026, 9, 25, 15, 0, calendar: berlin))
        XCTAssertEqual(parse.deadline?.hasTime, true)
        XCTAssertNotEqual(parse.deadline?.date, Fixtures.date(2026, 9, 25, 15, 0))
    }

    // MARK: - NSDataDetector fallback

    /// The detector only runs when the scanner found nothing, only on the trailing half,
    /// and only for text carrying an explicit four-digit year.
    func testDataDetectorFallback() {
        check([
            Row("file the paperwork 2026-10-15", "file the paperwork", day(10, 15)),
            // The preposition before a detected date goes with it, as the scanner's would.
            Row("file the paperwork on 2026-10-15", "file the paperwork", day(10, 15)),
            Row("pay rent by 2026-10-01", "pay rent", day(10, 1), deadline: true),
            Row("renew the lease 2027-01-31", "renew the lease", day(1, 31, 2027)),
            // No year, so the looser pass is refused and the title survives.
            Row(none: "wash the car 10-15"),
            Row(none: "wash the car 2026-13-45"),
            Row(none: "read pages 100-200"),
        ])
    }

    // MARK: - Invariants

    /// A deterministic shuffle of date-ish and title-ish fragments. Nothing here asserts a
    /// particular date; it asserts the invariants the capture bar relies on for any input.
    func testInvariantsHoldForGeneratedInput() {
        let fragments = [
            "ship", "the deck", "by", "on", "at", "@", "friday", "fri", "next", "this",
            "tomorrow", "tonight", "oct", "15", "3pm", "23/9", "in", "2", "days", "noon",
            "chapter", "5", ":", "/", "-", ",", ".", "12:30", "am", "pm", "2027", "", "  ",
        ]
        var seed: UInt64 = 0x5DEE_CE66_D1CE_1234
        func next(_ bound: Int) -> Int {
            // A plain xorshift, so the corpus is identical on every run and every machine.
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            return Int(seed % UInt64(bound))
        }

        for _ in 0..<2_000 {
            var input = ""
            for _ in 0..<next(9) {
                input += fragments[next(fragments.count)] + " "
            }
            let parse = parser.parse(input, now: Fixtures.now)
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)

            XCTAssertEqual(parse.hasDate, parse.dueAt != nil || parse.deadline != nil, "[\(input)]")
            XCTAssertEqual(parse.matchedRange != nil, parse.hasDate, "[\(input)]")
            XCTAssertEqual(parse.resolved?.date, parse.dueAt, "[\(input)]")
            XCTAssertFalse(parse.dueAt != nil && parse.deadline != nil, "one phrase names one date: [\(input)]")
            if trimmed.isEmpty {
                XCTAssertEqual(parse.title, "", "[\(input)]")
                XCTAssertNil(parse.dueAt, "[\(input)]")
                continue
            }
            // A title is never silently emptied, and it is never longer than the input.
            XCTAssertFalse(parse.title.isEmpty, "[\(input)]")
            XCTAssertLessThanOrEqual(parse.title.count, trimmed.count, "[\(input)]")
            if let range = parse.matchedRange {
                XCTAssertTrue(input.indices.contains(range.lowerBound), "[\(input)]")
                XCTAssertFalse(String(input[range]).isEmpty, "[\(input)]")
                // The phrase is always at one end of the line: only whitespace and
                // punctuation may follow it, or only whitespace come before it.
                let tail = input[range.upperBound...]
                let head = input[..<range.lowerBound]
                XCTAssertTrue(
                    tail.allSatisfy { $0.isWhitespace || $0.isPunctuation || $0.isSymbol }
                        || head.allSatisfy(\.isWhitespace),
                    "[\(input)] left [\(head)] before the phrase and [\(tail)] after it"
                )
            }
            if !parse.hasTime {
                XCTAssertEqual(
                    parse.dueAt.map { Fixtures.calendar.startOfDay(for: $0) },
                    parse.dueAt,
                    "an all-day result must sit at the start of its day: [\(input)]"
                )
            }
        }
    }

    // MARK: - Performance

    /// The keystroke budget is 4 ms. The worst case is a long title that matches nothing,
    /// because only then does the `NSDataDetector` pass run at all.
    func testWorstCaseParseIsUnderFourMilliseconds() {
        let input = Self.worstCaseInput
        XCTAssertEqual(input.count, 300)
        XCTAssertNil(parser.parse(input, now: Fixtures.now).dueAt, "the worst case is the one that matches nothing")

        let iterations = 200
        let start = ContinuousClock.now
        for _ in 0..<iterations {
            _ = parser.parse(input, now: Fixtures.now)
        }
        let elapsed = ContinuousClock.now - start
        let average = elapsed / iterations
        XCTAssertLessThan(
            average,
            .milliseconds(4),
            "a 300-character worst case must parse in under 4 ms, measured \(average)"
        )
    }

    func testWorstCaseParsePerformance() {
        let input = Self.worstCaseInput
        measure {
            for _ in 0..<100 {
                _ = parser.parse(input, now: Fixtures.now)
            }
        }
    }

    func testMatchingParsePerformance() {
        let input = String(repeating: "alpha beta gamma ", count: 17) + "by friday 3pm"
        measure {
            for _ in 0..<100 {
                _ = parser.parse(input, now: Fixtures.now)
            }
        }
    }

    /// 300 characters that must not parse, with digits in the tail so the detector pass
    /// is not short-circuited.
    private static let worstCaseInput: String = {
        var input = ""
        while input.count < 294 {
            input += "review chapter 5 and section 3 of the 12 notes "
        }
        return String(input.prefix(294)) + " notes"
    }()
}
