import Foundation
import XCTest
@testable import TickCore

/// Pages as the user meets them: the tag New Page makes from a name, Rename, Delete Page
/// and its undo, a page's own list, the sidebar's counts, and a page keeping its whole
/// history while Today's Done keeps only untagged tasks.
///
/// Pinned to Tuesday 22 September 2026, 10:00 in Los Angeles.
@MainActor
final class PagesTests: XCTestCase {
    private let today = Fixtures.date(2026, 9, 22)
    private let undo = UndoManager()

    private func store(_ tasks: [TickTask]) -> TaskStore {
        let store = Fixtures.store(tasks: tasks)
        undo.groupsByEvent = false
        store.undoManager = undo
        return store
    }

    private func task(_ title: String, due: Date? = nil, completed: Date? = nil, sortKey: Double = 0) -> TickTask {
        Fixtures.task(title: title, dueAt: due, plannedFor: due, completedAt: completed, sortKey: sortKey)
    }

    private func titles(_ rows: [TickTask]) -> [String] { rows.map(\.title) }

    // MARK: - New Page's tag

    func testTheTagIsTheNameLowercasedWithSpacesAsDashes() {
        XCTAssertEqual(PageSlug.tag(for: "Japan Trip", taken: []), .success("japan-trip"))
        XCTAssertEqual(PageSlug.tag(for: "  School  ", taken: []), .success("school"))
        XCTAssertEqual(PageSlug.tag(for: "Q3 - Launch!!", taken: []), .success("q3-launch"), "runs of dashes close up")
        XCTAssertEqual(PageSlug.tag(for: "Café & Bakery", taken: []), .success("café-bakery"), "letters beyond ASCII stay")
        XCTAssertEqual(PageSlug.tag(for: "read_later", taken: []), .success("read_later"))
    }

    func testANameThatDoesNotStartWithALetterGetsAPrefix() {
        XCTAssertEqual(PageSlug.tag(for: "2027 trips", taken: []), .success("p-2027-trips"))
        XCTAssertEqual(PageSlug.tag(for: "_drafts", taken: []), .success("p-_drafts"))
        if case .success(let tag) = PageSlug.tag(for: "2027 trips", taken: []) {
            XCTAssertTrue(Tags.isName(tag), "what New Page makes is always a tag a title can carry")
        }
    }

    func testANameWithNothingATagCanHoldIsRefused() {
        XCTAssertEqual(PageSlug.tag(for: "", taken: []), .failure(.empty))
        XCTAssertEqual(PageSlug.tag(for: "   ", taken: []), .failure(.empty))
        XCTAssertEqual(PageSlug.tag(for: "!!! ???", taken: []), .failure(.empty))
        XCTAssertEqual(PageSlug.Refusal.empty.message, "A page name needs a letter or a number.")
    }

    func testATakenTagGetsTheNextFreeNumber() {
        XCTAssertEqual(PageSlug.tag(for: "School", taken: ["school"]), .success("school-2"))
        XCTAssertEqual(PageSlug.tag(for: "School", taken: ["school", "school-2", "school-3"]), .success("school-4"))
    }

    func testNewPageMakesARecordWithTheTypedNameAndTakesTagsOnlyTasksCarry() {
        let store = store([task("math pset #school")])
        XCTAssertEqual(store.createPage(named: "  School "), .success("school-2"),
                       "a tag on a task is a page already, record or not")
        XCTAssertEqual(store.page("school-2")?.title, "School", "the name as typed, trimmed")
        XCTAssertNil(store.page("school"))
        XCTAssertEqual(store.createPage(named: "?"), .failure(.empty))
        XCTAssertEqual(store.pages.count, 1, "a refused name makes nothing")
        XCTAssertEqual(undo.undoActionName, "New Page")
    }

    // MARK: - Rename

    func testRenameChangesTheNameAPageShowsAndNeverItsTag() {
        let store = store([task("math pset #school")])
        store.renamePage("school", to: "Fall semester")
        XCTAssertEqual(store.page("school")?.title, "Fall semester")
        XCTAssertEqual(store.sidebarPages().map(\.displayName), ["Fall semester"])
        XCTAssertEqual(store.tasks.first?.title, "math pset #school", "membership is the tag, which stays")
        store.undo()
        XCTAssertNil(store.page("school"), "the first edit of a tag made its record; undo takes it away")
        XCTAssertEqual(store.sidebarPages().map(\.displayName), ["school"])
    }

    func testRenameSendsOnlyTheTitle() async throws {
        let database = try TaskDatabase.inMemory()
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        try await store.startSync(SyncReplica(device: SyncDeviceID(rawValue: "mac-a")))
        store.createPage(tag: "school", title: "School")
        try await store.flush()
        let before = try database.loadOutbox().count

        store.renamePage("school", to: "Fall semester")
        try await store.flush()
        let fields = try database.loadOutbox().dropFirst(before).compactMap(\.pageOp).compactMap { op -> PageField? in
            if case .set(let field, _) = op.action { return field }
            return nil
        }
        XCTAssertEqual(fields, [.title])
    }

    // MARK: - Delete Page

    func testDeletePageTakesItsOwnTasksDoneOnesIncludedAndOnlyItsTagFromTheRest() {
        let store = store([
            task("math pset #school", due: today),
            task("old quiz #school", completed: Fixtures.date(2026, 8, 1, 9)),
            task("read #school dune #reading"),
            task("#school #reading syllabus"),
            task("call mom"),
        ])
        store.createPage(tag: "school", title: "School")
        store.destination = .page("school")
        XCTAssertEqual(store.tasks(inPage: "school").count, 4, "what the confirmation counts, history included")

        store.deletePage("school")
        XCTAssertNil(store.page("school"))
        XCTAssertEqual(Set(titles(store.tasks)), ["read dune #reading", "#reading syllabus", "call mom"])
        XCTAssertEqual(store.destination, .today, "the page on screen is gone")
        XCTAssertEqual(store.sidebarPages().map(\.tag), ["reading"])
        XCTAssertEqual(undo.undoActionName, "Delete Page")

        store.undo()
        XCTAssertEqual(store.page("school")?.title, "School")
        XCTAssertEqual(Set(titles(store.tasks)), [
            "math pset #school", "old quiz #school", "read #school dune #reading", "#school #reading syllabus", "call mom",
        ], "one undo step brings back every task and every tag")
        store.redo()
        XCTAssertEqual(store.tasks.count, 3)
    }

    func testDeletingAPageWithNoRecordStillDeletesItsTasks() {
        let store = store([task("water plants #home"), task("buy milk")])
        store.deletePage("home")
        XCTAssertEqual(titles(store.tasks), ["buy milk"])
        XCTAssertTrue(store.pages.isEmpty)
        store.undo()
        XCTAssertEqual(store.tasks.count, 2)
    }

    func testAPageThatVanishesGivesWayToToday() {
        let only = task("water plants #home")
        let store = store([only, task("buy milk")])
        store.destination = .page("home")
        store.editTitle(only.id, to: "water plants", reparse: false)
        XCTAssertEqual(store.destination, .today, "its last task left it")

        store.createPage(tag: "essay", title: "Essay")
        store.destination = .page("essay")
        store.deletePageRecord("essay")
        XCTAssertEqual(store.destination, .today, "its record went and no task carries it")
    }

    /// The list a vanished page gives way to selects its own first row unless it shows the
    /// selected one, as showing any list does: the selection never stays on a row out of
    /// sight, nor lands on a row of the page's that happens to be on the new list.
    func testAPageThatVanishesUnderTheSelectionSelectsTheFirstRowOfTheListInItsPlace() throws {
        let essay = task("essay #school", sortKey: 1)
        let quiz = task("quiz #school", due: today, sortKey: 0)
        let milk = task("buy milk", due: today, sortKey: -1)
        let store = store([essay, quiz, milk])
        store.destination = .page("school")
        store.selectedTaskID = essay.id
        XCTAssertEqual(store.orderedTaskIDs(), [quiz.id, essay.id])

        // Both lose the tag in one change: the page vanishes, and Today does not show the
        // undated essay, so its first row, buy milk, is selected rather than the quiz the
        // old list had next.
        store.perform(CompositeCommand(undoName: "Edit", [essay, quiz].map { row in
            EditTitle(taskID: row.id, previousTitle: row.title, newTitle: Tags.removing("school", from: row.title),
                      previousUpdatedAt: row.updatedAt, newUpdatedAt: store.now)
        }))
        XCTAssertEqual(store.destination, .today)
        XCTAssertEqual(store.orderedTaskIDs(), [milk.id, quiz.id])
        XCTAssertEqual(store.selectedTaskID, milk.id)

        // Delete Page with the selected task keeping another tag: it is not on Today, so
        // Today's first row is selected.
        let reading = task("dune #school #reading")
        let other = self.store([reading, milk])
        other.destination = .page("school")
        other.selectedTaskID = reading.id
        other.deletePage("school")
        XCTAssertEqual(other.destination, .today)
        XCTAssertEqual(other.selectedTaskID, milk.id)
    }

    // MARK: - A page's own list

    func testAPageListsOnlyItsOpenTasks() {
        let store = store([
            task("draft outline #essay", due: Fixtures.date(2026, 9, 30), sortKey: 2),
            task("pick a topic #essay", sortKey: 1),
            task("ticked off today #essay", due: today, completed: Fixtures.date(2026, 9, 22, 9), sortKey: 3),
            task("ticked off last month #essay", completed: Fixtures.date(2026, 8, 20, 9)),
            task("not this page #reading"),
        ])
        store.destination = .page("essay")
        let groups = store.groupedTasks()
        XCTAssertEqual(groups.map(\.group), [.page("essay")])
        XCTAssertEqual(titles(groups[0].tasks), ["pick a topic #essay", "draft outline #essay"],
                       "by sortKey, dated or not, with nothing ticked off")
        XCTAssertEqual(store.openCountOnScreen, 2)
    }

    func testAnEmptyPageStillShowsItsList() {
        let store = store([])
        store.createPage(tag: "essay", title: nil)
        store.destination = .page("essay")
        XCTAssertEqual(store.groupedTasks().map(\.group), [.page("essay")])
        XCTAssertEqual(store.groupedTasks().first?.tasks, [])
    }

    func testTheSidebarCountsEachPagesOpenTasksInBothOfATasksPages() {
        let store = store([
            task("read dune #reading #books"),
            task("read piranesi #reading"),
            task("returned #books", completed: Fixtures.date(2026, 9, 21, 9)),
        ])
        store.createPage(tag: "hobbies", title: "Hobbies")
        let pages = store.sidebarPages()
        XCTAssertEqual(pages.map(\.displayName), ["books", "Hobbies", "reading"])
        XCTAssertEqual(pages.map(\.openCount), [1, 0, 2])
        XCTAssertEqual(pages.map(\.hasRecord), [false, true, false])
    }

    /// A page made from a tag is called the tag as the tasks write it, never capitalised for
    /// it: `#hw` is "hw" and `#SBP` "SBP". When tasks write it differently, the newest
    /// task's way wins, so writing it once a new way renames the page; a name of its own
    /// wins over both.
    func testAPageIsCalledItsTagAsTheTasksWriteIt() {
        let store = store([
            task("stats pset #hw"),
            Fixtures.task(title: "budget #sbp", createdAt: Fixtures.date(2026, 9, 20)),
            Fixtures.task(title: "funding #SBP", createdAt: Fixtures.date(2026, 9, 21)),
            task("visa forms #Japan-Trip"),
        ])
        XCTAssertEqual(store.sidebarPages().map(\.displayName), ["hw", "Japan Trip", "SBP"])
        XCTAssertEqual(store.pageName("hw"), "hw")
        XCTAssertEqual(store.pageName("sbp"), "SBP", "the newest task's way")

        store.upsert(Fixtures.task(title: "pitch #Sbp", createdAt: Fixtures.date(2026, 9, 22, 9)))
        XCTAssertEqual(store.pageName("sbp"), "Sbp", "written a new way, the page is renamed")

        store.renamePage("sbp", to: "Startup")
        XCTAssertEqual(store.pageName("sbp"), "Startup", "a name of its own wins")
        XCTAssertEqual(store.pageName("essay"), "essay", "a tag no task carries shows as stored")
    }

    /// Rename opens on the name the page shows, so a page with no name of its own, renamed to
    /// that name, is given none: it goes on being called the tag as the newest task writes
    /// it.
    func testRenamingAPageToTheNameItAlreadyShowsLeavesItFollowingTheTasks() {
        let store = store([Fixtures.task(title: "stats pset #hw", createdAt: Fixtures.date(2026, 9, 20))])
        store.renamePage("hw", to: " hw ")
        XCTAssertNil(store.page("hw"), "no record made, so no name of its own")

        store.upsert(Fixtures.task(title: "essay #HW", createdAt: Fixtures.date(2026, 9, 21)))
        XCTAssertEqual(store.pageName("hw"), "HW", "still written the newest task's way")

        store.renamePage("hw", to: "Homework")
        store.renamePage("hw", to: "HW")
        XCTAssertEqual(store.page("hw")?.title, "HW", "a page with a name of its own is renamed to what is typed")
    }

    /// Which task is newest can change with no title changing, when the other Mac's
    /// record of when a task was made wins: the page's name follows it.
    func testAPageNameFollowsATaskWhoseCreationDateAloneChanges() {
        let older = Fixtures.task(title: "budget #sbp", createdAt: Fixtures.date(2026, 9, 20))
        let newer = Fixtures.task(title: "funding #SBP", createdAt: Fixtures.date(2026, 9, 21))
        let store = store([older, newer])
        XCTAssertEqual(store.pageName("sbp"), "SBP")

        var moved = older
        moved.createdAt = Fixtures.date(2026, 9, 22)
        store.upsert(moved)
        XCTAssertEqual(store.pageName("sbp"), "sbp", "one row upserted")

        var back = moved
        back.createdAt = Fixtures.date(2026, 9, 19)
        store.applyRows(upserting: [back], removing: [])
        XCTAssertEqual(store.pageName("sbp"), "SBP", "a batch from the other Mac")
    }

    // MARK: - History

    func testAPageKeepsItsWholeHistoryAcrossARelaunchWhileUntaggedHistoryIsTrimmed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tick-pages-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("tasks.sqlite")
        let longAgo = Fixtures.date(2026, 6, 1, 9)
        do {
            let database = try TaskDatabase.open(at: url, now: Fixtures.now)
            try database.apply([
                .upsert(task("filed taxes", completed: longAgo), .local),
                .upsert(task("math pset #school", completed: longAgo), .local),
            ])
            try database.close()
        }
        let database = try TaskDatabase.open(at: url, now: Fixtures.now)
        defer { try? database.close() }
        let store = TaskStore(clock: Fixtures.clock, database: database, writeQueue: WriteQueue(database: database))
        try await store.load()
        XCTAssertEqual(titles(store.tasks), ["math pset #school"], "untagged history past seven days stays on disk, hidden")
        XCTAssertEqual(store.tasks(inPage: "school").count, 1)
        XCTAssertEqual(try database.loadAll().count, 2)
    }

    // MARK: - Search

    func testASearchFindsNothingTickedOffInAPage() {
        let store = store([
            task("filed taxes", completed: Fixtures.date(2026, 9, 21, 9)),
            task("filed the essay #school", completed: Fixtures.date(2026, 9, 1, 9)),
            task("file the reading #school"),
        ])
        store.filterText = "fil"
        let groups = store.groupedTasks()
        XCTAssertEqual(groups.map(\.group), [.noDate], "grouped as the Inbox groups it")
        XCTAssertEqual(titles(groups[0].tasks), ["file the reading #school"])
    }
}
