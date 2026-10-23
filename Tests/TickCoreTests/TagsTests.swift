import Foundation
import XCTest
@testable import TickCore

/// `#tags` in titles: what counts as one, how the row reads without them, how they sit
/// beside the date parser, and what a tag filter shows.
@MainActor
final class TagsTests: XCTestCase {
    private let parser = DueDateParser(calendar: Fixtures.calendar)

    // MARK: - What a tag is

    func testTagsAreFoundAnywhereInTheTitleLowercasedAndDeduplicated() {
        XCTAssertEqual(Tags.names(in: "math pset #School #pset"), ["school", "pset"])
        XCTAssertEqual(Tags.names(in: "#email Dieter about #lab-work and #lab_work"), ["email", "lab-work", "lab_work"])
        XCTAssertEqual(Tags.names(in: "#PSet then #pset again"), ["pset"])
        XCTAssertEqual(Tags.names(in: "stats #pset3"), ["pset3"])
    }

    func testThingsThatLookLikeTagsButAreNot() {
        XCTAssertEqual(Tags.names(in: "fix issue #42"), [], "a number is not a tag")
        XCTAssertEqual(Tags.names(in: "C# homework"), [], "a # inside a word is not a tag")
        XCTAssertEqual(Tags.names(in: "email a#b@example.com"), [])
        XCTAssertEqual(Tags.names(in: "rank # 1"), [], "a lone # is not a tag")
        XCTAssertEqual(Tags.names(in: "##double"), [])
    }

    func testTagsEndAtPunctuation() {
        XCTAssertEqual(Tags.names(in: "do the #pset, then sleep"), ["pset"])
        XCTAssertEqual(Tags.names(in: "(#math)"), [], "the # has to start a word")
    }

    func testTagsInOtherScripts() {
        XCTAssertEqual(Tags.names(in: "作业 #数学"), ["数学"])
        XCTAssertEqual(Tags.names(in: "#Économie devoir"), ["économie"])
    }

    // MARK: - The row's title

    func testTheRowShowsTheTitleWithoutItsTags() {
        XCTAssertEqual(Tags.strippingTags(from: "math pset #school"), "math pset")
        XCTAssertEqual(Tags.strippingTags(from: "#email Dieter"), "Dieter")
        XCTAssertEqual(Tags.strippingTags(from: "email #work Dieter #urgent"), "email Dieter")
        XCTAssertEqual(Tags.strippingTags(from: "no tags here"), "no tags here")
        XCTAssertEqual(Tags.strippingTags(from: "fix issue #42"), "fix issue #42")
    }

    func testStrippingTagsKeepsTheTitlesOwnSpacing() {
        XCTAssertEqual(Tags.strippingTags(from: "a  b #x"), "a  b")
        XCTAssertEqual(Tags.strippingTags(from: "a  #x  b"), "a b")
    }

    func testATitleThatIsOnlyTagsIsShownAsWritten() {
        XCTAssertEqual(Tags.strippingTags(from: "#pset"), "#pset")
        XCTAssertEqual(Tags.strippingTags(from: "#pset #math"), "#pset #math")
    }

    // MARK: - Beside the date parser

    func testATrailingTagDoesNotHideTheDateBeforeIt() {
        let parse = parser.parse("math pset tomorrow #school", now: Fixtures.now)
        XCTAssertEqual(parse.title, "math pset #school")
        XCTAssertEqual(parse.dueAt, Fixtures.date(2026, 9, 23))
        XCTAssertFalse(parse.hasTime)
    }

    func testSeveralTrailingTagsAndATime() {
        let input = "call mom friday 3pm #family #weekly  "
        let parse = parser.parse(input, now: Fixtures.now)
        XCTAssertEqual(parse.title, "call mom #family #weekly")
        XCTAssertEqual(parse.dueAt, Fixtures.date(2026, 9, 25, 15))
        XCTAssertTrue(parse.hasTime)
        // The highlighted phrase is located in the original input, tags and all.
        let matched = try? XCTUnwrap(parse.matchedRange)
        XCTAssertEqual(matched.map { String(input[$0]) }, "friday 3pm")
    }

    func testATagBeforeTheDateIsJustPartOfTheTitle() {
        let parse = parser.parse("math pset #school tomorrow", now: Fixtures.now)
        XCTAssertEqual(parse.title, "math pset #school")
        XCTAssertEqual(parse.dueAt, Fixtures.date(2026, 9, 23))
    }

    func testATagIsNeverReadAsADate() {
        let parse = parser.parse("call mom #tomorrow", now: Fixtures.now)
        XCTAssertEqual(parse.title, "call mom #tomorrow")
        XCTAssertNil(parse.dueAt)

        let noDate = parser.parse("math pset #school", now: Fixtures.now)
        XCTAssertEqual(noDate.title, "math pset #school")
        XCTAssertNil(noDate.dueAt)
    }

    func testATagFollowedByMoreDateWordsIsNotReadAsADate() {
        for input in ["call mom #tomorrow 3pm", "prep #due-friday 3pm", "call mom #friday at 3pm"] {
            let parse = parser.parse(input, now: Fixtures.now)
            XCTAssertEqual(parse.title, input)
            XCTAssertNil(parse.dueAt, input)
        }
    }

    func testADateAloneBeforeTagsStillNeedsATitle() {
        // As without tags, a phrase that would leave nothing but the date is the title.
        let parse = parser.parse("tomorrow #pset", now: Fixtures.now)
        XCTAssertEqual(parse.title, "tomorrow #pset")
        XCTAssertNil(parse.dueAt)
    }

    func testTrailingRunStart() {
        let input = "call mom tomorrow #family #weekly"
        let start = Tags.trailingRunStart(in: input)
        XCTAssertEqual(start.map { String(input[$0...]) }, "#family #weekly")
        XCTAssertNil(Tags.trailingRunStart(in: "#family call mom"))
        XCTAssertNil(Tags.trailingRunStart(in: "call mom #family, please"))
    }

    // MARK: - Filtering

    func testATagFilterShowsThatTagOnlyAcrossSections() {
        let store = Fixtures.store(tasks: [
            Fixtures.task(title: "math pset #pset", dueAt: Fixtures.date(2026, 9, 22)),
            Fixtures.task(title: "stats pset #PSET", dueAt: Fixtures.date(2026, 9, 23)),
            Fixtures.task(title: "reading #psets", dueAt: Fixtures.date(2026, 9, 22)),
            Fixtures.task(title: "the pset about #pset notation", dueAt: nil),
            Fixtures.task(title: "email Dieter", notes: "#pset is due", dueAt: Fixtures.date(2026, 9, 22)),
        ])

        store.filterText = "  #PSet "
        let shown = store.sectionedTasks().flatMap { $0.tasks.map(\.title) }

        XCTAssertEqual(Set(shown), ["math pset #pset", "stats pset #PSET", "the pset about #pset notation"])
        XCTAssertEqual(store.visibleSections(), [.today, .tomorrow, .undated])
    }

    func testOrdinaryTextFilterIsUnchanged() {
        let store = Fixtures.store(tasks: [
            Fixtures.task(title: "math pset #school"),
            Fixtures.task(title: "reading #psets"),
            Fixtures.task(title: "email Dieter", notes: "about the pset"),
            Fixtures.task(title: "laundry"),
        ])

        store.filterText = "pset"
        XCTAssertEqual(Set(store.sectionedTasks().flatMap { $0.tasks.map(\.title) }),
                       ["math pset #school", "reading #psets", "email Dieter"])

        // Two words, or a tag with more after it, is text search too.
        store.filterText = "#school math"
        XCTAssertTrue(store.sectionedTasks().flatMap(\.tasks).isEmpty)
    }

    func testTagQuery() {
        XCTAssertEqual(Tags.query("#pset"), "pset")
        XCTAssertEqual(Tags.query(" #PSet "), "pset")
        XCTAssertNil(Tags.query("pset"))
        XCTAssertNil(Tags.query("#pset math"))
        XCTAssertNil(Tags.query("#42"))
        XCTAssertNil(Tags.query("#"))
    }

    // MARK: - Editing

    func testEditingATitleKeepsItsTagsAndReadsItsDate() {
        let task = Fixtures.task(title: "math pset #school", dueAt: Fixtures.date(2026, 9, 22))
        let store = Fixtures.store(tasks: [task])

        store.editTitle(task.id, to: "math pset 4 friday #school")

        let edited = store.task(id: task.id)
        XCTAssertEqual(edited?.title, "math pset 4 #school")
        XCTAssertEqual(edited?.dueAt, Fixtures.date(2026, 9, 25))
        XCTAssertEqual(edited?.tags, ["school"])
    }
}
