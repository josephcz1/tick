import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// Pages through the controller, as the keyboard, the menus and the sidebar drive them:
/// New Page's name field, Rename, Delete Page's question, the numbered pages, the page's
/// notes box, and capture inside a page.
@MainActor
final class PageControllerTests: XCTestCase {
    private var undo: UndoManager?

    private func makeController(tasks: [TickTask] = []) -> AppController {
        let made = AppFixtures.store(tasks: tasks)
        // `TaskStore.undoManager` is weak, so the test has to hold the manager itself.
        undo = made.undo
        return AppController(store: made.store)
    }

    // MARK: - New Page

    func testShiftCommandNOpensTheNameFieldAndReturnMakesAndShowsThePage() {
        let controller = makeController()
        let store = controller.store
        controller.isSidebarVisible = false
        store.focus = .browsing

        XCTAssertTrue(controller.handle(.letter("n", [.command, .shift])))
        XCTAssertEqual(controller.pageNaming, .new)
        XCTAssertTrue(controller.isSidebarVisible, "the field is in the sidebar, so the sidebar shows")
        XCTAssertEqual(store.focus, .capturing, "the field holds the keyboard as the capture field does")
        XCTAssertFalse(controller.handle(.letter("t")), "typed letters go to the field, not to the list")

        controller.pageNameDraft = "Japan Trip"
        controller.commitPageName()
        XCTAssertNil(controller.pageNaming)
        XCTAssertEqual(store.page("japan-trip")?.title, "Japan Trip")
        XCTAssertEqual(store.destination, .page("japan-trip"))
        XCTAssertEqual(store.focus, .browsing)
    }

    func testANameNoPageCanHaveKeepsTheFieldOpenAndSaysWhy() {
        let controller = makeController()
        controller.perform(.newPage)
        controller.pageNameDraft = "!!!"
        controller.commitPageName()
        XCTAssertEqual(controller.pageNaming, .new)
        XCTAssertEqual(controller.pageNameRefusal, "A page name needs a letter or a number.")
        XCTAssertTrue(controller.store.pages.isEmpty)

        controller.cancelPageName()
        XCTAssertNil(controller.pageNaming)
        XCTAssertNil(controller.pageNameRefusal)
        XCTAssertEqual(controller.store.focus, .browsing)
        XCTAssertTrue(controller.store.pages.isEmpty, "Esc makes nothing")
    }

    func testEscInTheNameFieldIsNotTheCaptureFieldsEsc() {
        let controller = makeController()
        controller.captureText = "half a thought"
        controller.perform(.newPage)
        controller.pageNameDraft = "School"
        XCTAssertFalse(controller.canPerform(.clearCaptureAndBrowse) && controller.captureText.isEmpty,
                       "the capture field keeps its text while the name field has the keyboard")
        controller.cancelPageName()
        XCTAssertEqual(controller.captureText, "half a thought")
    }

    func testMovingOnFromTheNameFieldKeepsNothingAndFreesTheCaptureField() {
        let row = AppFixtures.task("call mom", dueAt: AppFixtures.date(2026, 9, 22))
        let controller = makeController(tasks: [row, AppFixtures.task("math pset #school")])
        let store = controller.store

        // A click on a row.
        controller.perform(.newPage)
        controller.pageNameDraft = "Japan Trip"
        controller.setFocus(.browsing)
        XCTAssertNil(controller.pageNaming)
        XCTAssertTrue(store.pages.isEmpty)

        // Another list.
        controller.perform(.newPage)
        controller.pageNameDraft = "Japan Trip"
        XCTAssertTrue(controller.handle(.letter("1", .command)))
        XCTAssertNil(controller.pageNaming)
        XCTAssertEqual(store.focus, .browsing)

        // The capture field.
        controller.perform(.newPage)
        controller.perform(.focusCapture)
        XCTAssertNil(controller.pageNaming, "the capture field gets the keyboard back")
        XCTAssertEqual(store.focus, .capturing)

        // A tag label.
        controller.perform(.newPage)
        controller.openPage("school")
        XCTAssertNil(controller.pageNaming)
        XCTAssertTrue(store.pages.isEmpty)
    }

    // MARK: - Rename

    func testRenameStartsFromTheNameThePageShowsAndChangesOnlyIt() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        let store = controller.store
        controller.perform(.show(.page("school")))
        XCTAssertTrue(controller.canPerform(.renamePage))
        controller.perform(.renamePage)
        XCTAssertEqual(controller.pageNaming, .rename("school"))
        XCTAssertEqual(controller.pageNameDraft, "school", "the name the page shows")

        controller.pageNameDraft = "Fall semester"
        controller.commitPageName()
        XCTAssertEqual(store.page("school")?.title, "Fall semester")
        XCTAssertEqual(store.destination, .page("school"))
        XCTAssertEqual(store.tasks.first?.title, "math pset #school")
    }

    /// `Return` on the name Rename opens with, unchanged, leaves a page with no name of its
    /// own without one, so writing its tag a new way still renames it.
    func testRenameLeftUnchangedKeepsThePageFollowingHowTasksWriteItsTag() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        let store = controller.store
        controller.perform(.show(.page("school")))
        controller.perform(.renamePage)
        XCTAssertEqual(controller.pageNameDraft, "school")
        controller.commitPageName()
        XCTAssertNil(controller.pageNaming)
        XCTAssertNil(store.page("school")?.title)

        var later = AppFixtures.task("office hours #School")
        later.createdAt = later.createdAt.addingTimeInterval(60)
        store.upsert(later)
        XCTAssertEqual(store.pageName("school"), "School")
    }

    func testThePageMenuIsOnlyForAPage() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        XCTAssertFalse(controller.canPerform(.renamePage))
        XCTAssertFalse(controller.canPerform(.deletePage))
        controller.perform(.show(.page("school")))
        XCTAssertTrue(controller.canPerform(.deletePage))
    }

    // MARK: - Delete Page

    func testDeletePageAsksFirstAndCancelChangesNothing() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        controller.perform(.show(.page("school")))
        controller.perform(.deletePage)
        XCTAssertEqual(controller.pageToDelete, "school")
        XCTAssertFalse(controller.canPerform(.toggleComplete), "nothing else runs while the question is up")
        controller.cancelDeletePage()
        XCTAssertNil(controller.pageToDelete)
        XCTAssertEqual(controller.store.tasks.count, 1)
        XCTAssertEqual(controller.store.destination, .page("school"))
    }

    func testDeletingAPageWhileRenamingItClosesTheField() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        controller.perform(.show(.page("school")))
        controller.perform(.renamePage)
        controller.requestDeletePage("school")
        XCTAssertNil(controller.pageNaming)
        controller.confirmDeletePage()
        XCTAssertNil(controller.pageNaming)
        controller.perform(.focusCapture)
        XCTAssertEqual(controller.store.focus, .capturing)
    }

    func testConfirmedDeletePageIsOneUndoStep() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school"), AppFixtures.task("call mom")])
        let store = controller.store
        controller.requestDeletePage("school")
        controller.confirmDeletePage()
        XCTAssertEqual(store.tasks.map(\.title), ["call mom"])
        XCTAssertEqual(store.destination, .today)
        controller.perform(.undo)
        XCTAssertEqual(store.tasks.count, 2)
    }

    // MARK: - Numbered pages

    func testCommandFourToNineOpenThePagesWithARecordInSidebarOrder() {
        let controller = makeController(tasks: [AppFixtures.task("water plants #home")])
        let store = controller.store
        store.createPage(tag: "reading", title: "Reading")
        store.createPage(tag: "essay", title: nil)
        XCTAssertEqual(controller.numberedPages, ["essay", "reading"], "a tag with no record has no number")

        XCTAssertTrue(controller.handle(.letter("4", .command)))
        XCTAssertEqual(store.destination, .page("essay"), "Cmd-4 is the first page")
        XCTAssertTrue(controller.handle(.letter("5", .command)))
        XCTAssertEqual(store.destination, .page("reading"))
        XCTAssertFalse(controller.canPerform(.showPage(number: 6)), "there is no third page")
        XCTAssertFalse(controller.handle(.letter("6", .command)))
        XCTAssertEqual(store.destination, .page("reading"))
        XCTAssertTrue(controller.handle(.letter("3", .command)))
        XCTAssertEqual(store.destination, .study, "Cmd-3 is Study, never a page")

        // Six pages at most have a number: Cmd-4 to Cmd-9.
        for tag in ["p1", "p2", "p3", "p4", "p5"] { store.createPage(tag: tag, title: nil) }
        XCTAssertEqual(controller.numberedPages, ["essay", "p1", "p2", "p3", "p4", "p5"])
        XCTAssertTrue(controller.handle(.letter("9", .command)))
        XCTAssertEqual(store.destination, .page("p5"))

        // A new tag sorting first moves no number.
        store.add(title: "aaa #aardvark", dueAt: nil, hasTime: false)
        XCTAssertEqual(controller.numberedPages, ["essay", "p1", "p2", "p3", "p4", "p5"])
    }

    // MARK: - Capture inside a page

    func testACaptureInsideAPageCarriesItsTagAndStaysUndated() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        let store = controller.store
        controller.perform(.show(.page("school")))
        store.focus = .capturing
        controller.captureText = "office hours"
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "school")
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        let added = store.tasks.first { $0.title.hasPrefix("office hours") }
        XCTAssertEqual(added?.title, "office hours #school")
        XCTAssertNil(added?.dueAt, "undated, in the page and not in Today")
        XCTAssertTrue(store.groupedTasks().first?.tasks.contains { $0.id == added?.id } ?? false)
    }

    func testADatedCaptureInsideAPageLandsOnItsDayAndTheChipSaysBoth() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        let store = controller.store
        store.renamePage("school", to: "Fall semester")
        controller.perform(.show(.page("school")))
        store.focus = .capturing
        controller.captureText = "quiz friday #school"
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "Fall semester · Fri")
        XCTAssertTrue(controller.handle(KeyChord(.return)))
        let added = store.tasks.first { $0.title.hasPrefix("quiz") }
        XCTAssertEqual(added?.title, "quiz #school", "a tag the text names already is not added twice")
        XCTAssertEqual(added?.dueAt, AppFixtures.date(2026, 9, 25))
    }

    /// The chip keeps the place it names apart from the day, so a narrow bar can shorten a
    /// long page name and keep the day whole; and it never takes more than its share of
    /// the line, so the field always keeps the larger part to type in.
    func testTheChipKeepsThePlaceApartFromTheDayAndIsCappedToItsShare() {
        let controller = makeController(tasks: [AppFixtures.task("lab report #chem")])
        let store = controller.store
        store.renamePage("chem", to: "Introduction to Organic Chemistry Lab")
        func chip(_ text: String) -> CaptureChip {
            controller.captureText = text
            return controller.captureChip(for: controller.capturePreview)
        }
        controller.perform(.show(.page("chem")))
        XCTAssertEqual(chip("titration by friday 3pm").place, "Introduction to Organic Chemistry Lab")
        XCTAssertEqual(chip("titration by friday 3pm").day?.replacingOccurrences(of: "\u{202F}", with: " "), "due Fri, 3:00 PM")
        XCTAssertEqual(chip("titration").day, nil)
        controller.perform(.show(.inbox))
        XCTAssertEqual(chip("call mom"), CaptureChip(place: "No date", day: nil))
        XCTAssertEqual(chip("call mom friday"), CaptureChip(place: nil, day: "Fri"))
        XCTAssertEqual(chip("titration #chem"), CaptureChip(place: "Introduction to Organic Chemistry Lab", day: nil))
        XCTAssertEqual(CaptureChip(place: "School", day: "due Fri").text, "School · due Fri")

        // The bar's line at the 420 pt minimum window: the window less the bar's and the
        // field's padding.
        let line = Theme.windowMinWidth - 2 * Theme.capturePaddingX - 16
        XCTAssertEqual(CaptureLineLayout.chipWidth(ideal: 80, line: line), 80, "a short chip keeps its width")
        let capped = CaptureLineLayout.chipWidth(ideal: 400, line: line)
        XCTAssertLessThan(capped, line / 2, "a long chip stops short of half the line")
        XCTAssertGreaterThan(line - capped, 190, "and the field keeps room to type")
    }

    func testQuickCaptureLeavesAPageForTheInbox() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        controller.perform(.show(.page("school")))
        controller.summonCapture()
        XCTAssertEqual(controller.store.destination, .inbox)
    }
}
