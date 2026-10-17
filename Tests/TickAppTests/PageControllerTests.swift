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

        // A tag label, and the page's notes box.
        controller.perform(.newPage)
        controller.openPage("school")
        XCTAssertNil(controller.pageNaming)
        controller.perform(.renamePage)
        controller.beginPageNotes()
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
        XCTAssertEqual(controller.pageNameDraft, "School", "the name the page shows")

        controller.pageNameDraft = "Fall semester"
        controller.commitPageName()
        XCTAssertEqual(store.page("school")?.title, "Fall semester")
        XCTAssertEqual(store.destination, .page("school"))
        XCTAssertEqual(store.tasks.first?.title, "math pset #school")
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

    func testClearDoneIsOnlyOfferedOnToday() {
        var done = AppFixtures.task("filed taxes", dueAt: AppFixtures.date(2026, 9, 21))
        done.completedAt = AppFixtures.date(2026, 9, 21, 9)
        let controller = makeController(tasks: [done, AppFixtures.task("math pset #school")])
        controller.store.focus = .browsing
        XCTAssertTrue(controller.canPerform(.clearDone))
        controller.perform(.show(.page("school")))
        XCTAssertFalse(controller.canPerform(.clearDone), "Today's Done is not on screen")
        controller.perform(.clearDone)
        XCTAssertEqual(controller.store.tasks.count, 2)
        controller.perform(.show(.upcoming))
        XCTAssertFalse(controller.canPerform(.clearDone))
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

    func testCommandThreeToNineOpenThePagesWithARecordInSidebarOrder() {
        let controller = makeController(tasks: [AppFixtures.task("water plants #home")])
        let store = controller.store
        store.createPage(tag: "reading", title: "Reading")
        store.createPage(tag: "essay", title: nil)
        XCTAssertEqual(controller.numberedPages, ["essay", "reading"], "a tag with no record has no number")

        XCTAssertTrue(controller.handle(.letter("4", .command)))
        XCTAssertEqual(store.destination, .page("reading"))
        XCTAssertFalse(controller.canPerform(.showPage(number: 5)), "there is no fifth")
        XCTAssertFalse(controller.handle(.letter("5", .command)))
        XCTAssertEqual(store.destination, .page("reading"))

        // A new tag sorting first moves no number.
        store.add(title: "aaa #aardvark", dueAt: nil, hasTime: false)
        XCTAssertEqual(controller.numberedPages, ["essay", "reading"])
    }

    // MARK: - The page's notes box

    func testThePagesNotesAreSavedOnceWhenTheBoxLetsGo() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        let store = controller.store
        controller.perform(.show(.page("school")))
        controller.beginPageNotes()
        XCTAssertTrue(controller.isEditingPageNotes)
        XCTAssertFalse(controller.canPerform(.toggleComplete), "the box owns the keyboard")
        controller.pageNotesDraft = "office"
        controller.pageNotesDraft = "office hours tue"
        XCTAssertNil(store.page("school"), "nothing is saved while typing")
        XCTAssertEqual(controller.pageNotesText(for: "school"), "office hours tue")

        controller.endPageNotes()
        XCTAssertFalse(controller.isEditingPageNotes)
        XCTAssertEqual(store.page("school")?.notes, "office hours tue")
        controller.perform(.undo)
        XCTAssertNil(store.page("school"), "one undo step takes the whole edit")
    }

    func testOpeningAndLeavingTheBoxWithoutTypingRecordsNothing() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        controller.perform(.show(.page("school")))
        controller.beginPageNotes()
        controller.endPageNotes()
        XCTAssertNil(controller.store.page("school"))
        XCTAssertFalse(undo?.canUndo ?? true)
    }

    func testTheCaptureFieldStandsAsideWhileTheNotesBoxHasTheKeyboard() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        controller.perform(.show(.page("school")))
        controller.store.focus = .capturing
        controller.beginPageNotes()
        XCTAssertFalse(controller.canPerform(.commitCapture(verbatim: false)))
        XCTAssertTrue(controller.isEditingPageNotes)
    }

    func testShowingAnotherListOrClickingARowSavesTheNotes() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        let store = controller.store
        controller.perform(.show(.page("school")))
        controller.beginPageNotes()
        controller.pageNotesDraft = "office hours tue"
        controller.perform(.show(.today))
        XCTAssertEqual(store.page("school")?.notes, "office hours tue")

        controller.perform(.show(.page("school")))
        controller.beginPageNotes()
        controller.pageNotesDraft = "office hours wed"
        controller.setFocus(.browsing)
        XCTAssertFalse(controller.isEditingPageNotes)
        XCTAssertEqual(store.page("school")?.notes, "office hours wed")
    }

    // MARK: - Capture inside a page

    func testACaptureInsideAPageCarriesItsTagAndStaysUndated() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        let store = controller.store
        controller.perform(.show(.page("school")))
        store.focus = .capturing
        controller.captureText = "office hours"
        XCTAssertEqual(controller.captureChipText(for: controller.capturePreview), "School")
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

    func testQuickCaptureLeavesAPageForToday() {
        let controller = makeController(tasks: [AppFixtures.task("math pset #school")])
        controller.perform(.show(.page("school")))
        controller.summonCapture()
        XCTAssertEqual(controller.store.destination, .today)
    }
}
