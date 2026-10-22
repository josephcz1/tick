import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The list's drag geometry, which is arithmetic over fixed row and header heights
/// rather than a measurement pass. No window, no clock.
@MainActor
final class ListLayoutTests: XCTestCase {
    private let rowHeight = Theme.rowHeight
    private let headerHeight = Theme.sectionHeaderHeight

    private func block(
        _ section: TickCore.Section,
        _ count: Int,
        collapsed: Bool = false
    ) -> SectionBlock {
        SectionBlock(
            group: .section(section),
            entries: (0..<count).map { ListEntry(task: AppFixtures.task("t\($0)", sortKey: Double($0)), steps: []) },
            isCollapsed: collapsed,
            isCollapsible: section == .done || section == .later
        )
    }

    private func block(_ group: ListGroup, _ count: Int, collapsed: Bool = false) -> SectionBlock {
        SectionBlock(
            group: group,
            entries: (0..<count).map { ListEntry(task: AppFixtures.task("g\($0)", sortKey: Double($0)), steps: []) },
            isCollapsed: collapsed,
            isCollapsible: group.isCollapsible(rowCount: count)
        )
    }

    // MARK: - Scheduled's groups

    /// A drop under a day or a month of Scheduled names that group, so the store gives the
    /// row that group's date; a folded month takes the drop at its top.
    func testDropsUnderScheduledsDaysAndMonthsNameTheirGroup() {
        let tomorrow = ListGroup.day(AppFixtures.date(2026, 9, 23))
        let october = ListGroup.month(AppFixtures.date(2026, 10, 1))
        let november = ListGroup.month(AppFixtures.date(2026, 11, 1))
        let layout = ListLayout(blocks: [block(tomorrow, 2), block(october, 16, collapsed: true), block(november, 1)])

        let underTomorrow = layout.dropPlan(pointerY: headerHeight + rowHeight * 1.6, dragging: UUID())
        XCTAssertEqual(underTomorrow?.group, tomorrow)
        XCTAssertEqual(underTomorrow?.index, 2)

        let octoberTop = headerHeight + rowHeight * 2
        let underOctober = layout.dropPlan(pointerY: octoberTop + 2, dragging: UUID())
        XCTAssertEqual(underOctober?.group, october, "a folded month still takes a drop")
        XCTAssertEqual(underOctober?.index, 0)
        XCTAssertEqual(layout.blocks[2].headerMinY, octoberTop + headerHeight, "a folded month is its header alone")

        let underNovember = layout.dropPlan(pointerY: octoberTop + headerHeight * 2 + rowHeight * 0.6, dragging: UUID())
        XCTAssertEqual(underNovember?.group, november)
        XCTAssertEqual(underNovember?.index, 1)
    }

    // MARK: - Geometry

    func testContentHeightIsHeadersPlusRows() {
        let layout = ListLayout(blocks: [block(.today, 2), block(.tomorrow, 3)])
        XCTAssertEqual(layout.contentHeight, headerHeight * 2 + rowHeight * 5)
    }

    /// Today is the only section that can be visible and empty, and it renders a
    /// one-row placeholder. The layout has to reserve that row or every offset below it
    /// is 34 pt wrong.
    func testEmptyTodayStillReservesOneRow() {
        let layout = ListLayout(blocks: [block(.today, 0), block(.tomorrow, 1)])
        XCTAssertEqual(layout.contentHeight, headerHeight * 2 + rowHeight * 2)
        XCTAssertEqual(layout.blocks[1].headerMinY, headerHeight + rowHeight)
    }

    /// A collapsed section is a bare header: its rows occupy nothing and are not drop
    /// targets, because they are not on screen.
    func testCollapsedSectionIsJustItsHeader() {
        let layout = ListLayout(blocks: [block(.today, 1), block(.done, 4, collapsed: true)])
        XCTAssertEqual(layout.contentHeight, headerHeight * 2 + rowHeight)
        XCTAssertTrue(layout.blocks[1].entries.isEmpty)
    }

    // MARK: - Drop index

    /// Completed rows sit below the open ones by completion time, so a drop over them
    /// lands after the last open row and the indicator is drawn there, not between them.
    func testDropOverCompletedRowsClampsToTheLastOpenSlot() {
        var rows = (0..<2).map { AppFixtures.task("open \($0)", sortKey: Double($0)) }
        for index in 0..<2 {
            var done = AppFixtures.task("done \(index)", sortKey: Double(index))
            done.completedAt = Date(timeIntervalSince1970: Double(index))
            rows.append(done)
        }
        let today = SectionBlock(group: .section(.today), entries: rows.map { ListEntry(task: $0, steps: []) }, isCollapsed: false, isCollapsible: false)
        let layout = ListLayout(blocks: [today])

        let plan = layout.dropPlan(pointerY: headerHeight + rowHeight * 3.9, dragging: UUID())
        XCTAssertEqual(plan?.index, 2)
        XCTAssertEqual(plan?.indicatorY, headerHeight + rowHeight * 2)
    }

    func testDropAboveTheFirstRowIsIndexZero() {
        let layout = ListLayout(blocks: [block(.today, 3)])
        let plan = layout.dropPlan(pointerY: headerHeight + 1, dragging: UUID())
        XCTAssertEqual(plan?.index, 0)
        XCTAssertEqual(plan?.group, .section(.today))
        XCTAssertEqual(plan?.indicatorY, headerHeight)
    }

    /// The index flips at each row's midpoint, which is what makes the indicator land
    /// where the eye expects rather than a row late.
    func testDropIndexFlipsAtEachRowMidpoint() {
        let layout = ListLayout(blocks: [block(.today, 3)])
        let rowsTop = headerHeight

        XCTAssertEqual(layout.dropPlan(pointerY: rowsTop + rowHeight * 0.49, dragging: UUID())?.index, 0)
        XCTAssertEqual(layout.dropPlan(pointerY: rowsTop + rowHeight * 0.51, dragging: UUID())?.index, 1)
        XCTAssertEqual(layout.dropPlan(pointerY: rowsTop + rowHeight * 1.51, dragging: UUID())?.index, 2)
        XCTAssertEqual(layout.dropPlan(pointerY: rowsTop + rowHeight * 2.51, dragging: UUID())?.index, 3)
    }

    func testIndicatorSitsOnTheRowBoundary() {
        let layout = ListLayout(blocks: [block(.today, 3)])
        let plan = layout.dropPlan(pointerY: headerHeight + rowHeight * 1.6, dragging: UUID())
        XCTAssertEqual(plan?.index, 2)
        XCTAssertEqual(plan?.indicatorY, headerHeight + rowHeight * 2)
    }

    /// Dropping into a later section resolves to that section, which is reschedule
    /// path four: the row takes that section's date.
    func testPointerInASecondSectionResolvesToThatSection() {
        let layout = ListLayout(blocks: [block(.today, 2), block(.tomorrow, 2)])
        let secondHeader = headerHeight + rowHeight * 2
        let plan = layout.dropPlan(pointerY: secondHeader + headerHeight + 1, dragging: UUID())
        XCTAssertEqual(plan?.group, .section(.tomorrow))
        XCTAssertEqual(plan?.index, 0)
    }

    /// A pointer over a section *header* belongs to that section, not the one above it:
    /// the header is the drop target the user aimed at.
    func testPointerOverAHeaderBelongsToThatSection() {
        let layout = ListLayout(blocks: [block(.today, 1), block(.tomorrow, 1)])
        let plan = layout.dropPlan(pointerY: headerHeight + rowHeight + 1, dragging: UUID())
        XCTAssertEqual(plan?.group, .section(.tomorrow))
    }

    // MARK: - Refusals

    /// Done is not a drop target. Completing is how a task gets there; dragging is not.
    func testDoneRefusesDrops() {
        let layout = ListLayout(blocks: [block(.today, 1), block(.done, 2)])
        let doneRows = headerHeight + rowHeight + headerHeight
        XCTAssertNil(layout.dropPlan(pointerY: doneRows + 1, dragging: UUID()))
    }

    /// Past the end of the content the pointer still belongs to the last section, so a
    /// drag released below everything drops at the bottom rather than vanishing.
    func testBelowTheContentClampsToTheLastSection() {
        let october = ListGroup.month(AppFixtures.date(2026, 10, 1))
        let layout = ListLayout(blocks: [block(ListGroup.day(AppFixtures.date(2026, 9, 23)), 2), block(october, 2)])
        let plan = layout.dropPlan(pointerY: layout.contentHeight + 500, dragging: UUID())
        XCTAssertEqual(plan?.group, october)
        XCTAssertEqual(plan?.index, 2)
    }

    func testAnEmptyListHasNoDropPlan() {
        let layout = ListLayout(blocks: [])
        XCTAssertNil(layout.dropPlan(pointerY: 0, dragging: UUID()))
        XCTAssertEqual(layout.contentHeight, 0)
    }

    // MARK: - Subtasks

    /// Today with three tasks, the first with two subtasks under it.
    private func todayWithSubtasks() -> (layout: ListLayout, steps: [TickTask], tasks: [TickTask]) {
        let tasks = (0..<3).map { AppFixtures.task("t\($0)", sortKey: Double($0)) }
        let steps = (0..<2).map { index -> TickTask in
            var step = AppFixtures.task("s\(index)", sortKey: Double(index))
            step.parentID = tasks[0].id
            return step
        }
        let entries = tasks.enumerated().map { ListEntry(task: $1, steps: $0 == 0 ? steps : []) }
        let block = SectionBlock(group: .section(.today), entries: entries, isCollapsed: false, isCollapsible: false)
        return (ListLayout(blocks: [block]), steps, tasks)
    }

    /// A task's block is its row and a subtask row per subtask, so every row below it
    /// sits that much lower, and each row's frame is known without measuring.
    func testSubtaskRowsAreLaidOutUnderTheirTask() {
        let (layout, steps, tasks) = todayWithSubtasks()
        let subtask = Theme.subtaskRowHeight
        XCTAssertEqual(layout.contentHeight, headerHeight + rowHeight * 3 + subtask * 2)
        XCTAssertEqual(layout.frame(of: tasks[0].id)?.minY, headerHeight)
        XCTAssertEqual(layout.frame(of: steps[0].id)?.minY, headerHeight + rowHeight)
        XCTAssertEqual(layout.frame(of: steps[1].id)?.minY, headerHeight + rowHeight + subtask)
        XCTAssertEqual(layout.frame(of: steps[1].id)?.height, subtask)
        XCTAssertEqual(layout.frame(of: tasks[1].id)?.minY, headerHeight + rowHeight + subtask * 2)
    }

    /// A drop lands between tasks' blocks, never among a task's subtasks: over the
    /// subtasks of the first task it is still above or below that whole block.
    func testADropLandsBetweenBlocksNeverAmongSubtasks() {
        let (layout, _, _) = todayWithSubtasks()
        let block = rowHeight + Theme.subtaskRowHeight * 2
        // The first block's midpoint is inside its subtasks.
        XCTAssertEqual(layout.dropPlan(pointerY: headerHeight + block * 0.49, dragging: UUID())?.index, 0)
        let below = layout.dropPlan(pointerY: headerHeight + block * 0.51, dragging: UUID())
        XCTAssertEqual(below?.index, 1)
        XCTAssertEqual(below?.indicatorY, headerHeight + block, "the indicator sits under the last subtask")
        XCTAssertEqual(layout.dropPlan(pointerY: headerHeight + block + rowHeight * 0.6, dragging: UUID())?.index, 2)
    }

    /// The add row a task's `+` opens is one more subtask row at the end of its block: the
    /// rows below sit a subtask row lower, so their frames, the drops and the scrolling
    /// stay right while it is open.
    func testTheAddRowIsASubtaskRowAtTheEndOfItsTasksBlock() {
        let (closed, steps, tasks) = todayWithSubtasks()
        let subtask = Theme.subtaskRowHeight
        for (owner, under) in [(tasks[0], steps[1].id), (tasks[1], tasks[1].id)] {
            let entries = tasks.enumerated().map { ListEntry(task: $1, steps: $0 == 0 ? steps : []) }
            let open = ListLayout(blocks: [SectionBlock(group: .section(.today), entries: entries, isCollapsed: false,
                                                        isCollapsible: false, addRowTaskID: owner.id)])
            let above = closed.frame(of: under)
            let row = open.frameOfAddRow(under: owner.id)
            XCTAssertEqual(row?.minY, above.map { $0.minY + $0.height }, "right under \(owner.title)'s last row")
            XCTAssertEqual(row?.height, subtask)
            XCTAssertEqual(open.contentHeight, closed.contentHeight + subtask)
            XCTAssertEqual(open.frame(of: tasks[2].id)?.minY, closed.frame(of: tasks[2].id).map { $0.minY + subtask },
                           "the rows below move down one subtask row")
            XCTAssertNil(open.frameOfAddRow(under: tasks[2].id))
        }
        XCTAssertNil(closed.frameOfAddRow(under: tasks[0].id))
    }
}
