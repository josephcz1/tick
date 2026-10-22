import Foundation
import XCTest
@testable import Tick
@testable import TickCore

/// The list's drag geometry, which is arithmetic over fixed row and header heights
/// rather than a measurement pass. No window, no clock.
///
/// A drop is aimed against the list with the dragged block taken out
/// (``ListLayout/dropPlan(liftedMinY:)``), by where the lifted block's top is drawn, and
/// the list parts for it: a gap the block's height opens where it would land
/// (``ListLayout/init(blocks:parting:)``).
@MainActor
final class ListLayoutTests: XCTestCase {
    private let rowHeight = Theme.rowHeight
    private let headerHeight = Theme.sectionHeaderHeight
    private let subtask = Theme.subtaskRowHeight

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

    /// The list a drop is aimed against: `taskID`'s block taken out, no gap.
    private func closedUp(_ blocks: [SectionBlock], dragging taskID: UUID) -> ListLayout {
        ListLayout(blocks: blocks, parting: .init(taskID: taskID, gapAt: nil))
    }

    /// The list as it is drawn while `taskID` is dragged and would land at `plan`.
    private func parted(_ blocks: [SectionBlock], dragging taskID: UUID, at plan: DropPlan) -> ListLayout {
        ListLayout(blocks: blocks, parting: .init(taskID: taskID, gapAt: plan))
    }

    private func id(_ blocks: [SectionBlock], _ group: Int, _ index: Int) -> UUID {
        blocks[group].entries[index].task.id
    }

    // MARK: - Scheduled's groups

    /// A drop under a day or a month of Scheduled names that group, so the store gives the
    /// row that group's date; a folded month takes the drop at its top.
    func testDropsUnderScheduledsDaysAndMonthsNameTheirGroup() {
        let tomorrow = ListGroup.day(AppFixtures.date(2026, 9, 23))
        let october = ListGroup.month(AppFixtures.date(2026, 10, 1))
        let november = ListGroup.month(AppFixtures.date(2026, 11, 1))
        let blocks = [block(tomorrow, 2), block(october, 16, collapsed: true), block(november, 1)]
        let layout = closedUp(blocks, dragging: id(blocks, 0, 0))
        // Taken out: tomorrow's other row ends at 74, October is its header alone to 114,
        // and November's row runs from 154 to 188.
        let octoberTop = headerHeight + rowHeight
        XCTAssertEqual(layout.blocks[1].headerMinY, octoberTop)
        XCTAssertEqual(layout.blocks[2].headerMinY, octoberTop + headerHeight, "a folded month is its header alone")

        XCTAssertEqual(layout.dropPlan(liftedMinY: octoberTop - 4), DropPlan(group: tomorrow, index: 1))
        XCTAssertEqual(layout.dropPlan(liftedMinY: octoberTop + headerHeight - 4), DropPlan(group: october, index: 0),
                       "a folded month still takes a drop")
        XCTAssertEqual(layout.dropPlan(liftedMinY: octoberTop + headerHeight * 2 + rowHeight - 4),
                       DropPlan(group: november, index: 1))
    }

    // MARK: - Geometry

    func testContentHeightIsHeadersPlusRows() {
        let layout = ListLayout(blocks: [block(.today, 2), block(.tomorrow, 3)])
        XCTAssertEqual(layout.contentHeight, headerHeight * 2 + rowHeight * 5)
        XCTAssertNil(layout.gap, "at rest the list has no gap")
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

    // MARK: - Drop place

    /// Completed rows sit below the open ones by completion time, so a drop over them
    /// lands after the last open row and the gap opens there, not between them.
    func testDropOverCompletedRowsClampsToTheLastOpenPlace() {
        var rows = (0..<2).map { AppFixtures.task("open \($0)", sortKey: Double($0)) }
        for index in 0..<2 {
            var done = AppFixtures.task("done \(index)", sortKey: Double(index))
            done.completedAt = Date(timeIntervalSince1970: Double(index))
            rows.append(done)
        }
        let blocks = [SectionBlock(group: .section(.today), entries: rows.map { ListEntry(task: $0, steps: []) },
                                   isCollapsed: false, isCollapsible: false)]
        let plan = closedUp(blocks, dragging: rows[0].id).dropPlan(liftedMinY: headerHeight + rowHeight * 3)
        XCTAssertEqual(plan, DropPlan(group: .section(.today), index: 1), "after the other open row")
        let drawn = parted(blocks, dragging: rows[0].id, at: DropPlan(group: .section(.today), index: 1))
        XCTAssertEqual(drawn.gap, .init(minY: headerHeight + rowHeight, height: rowHeight))
        XCTAssertEqual(drawn.frame(of: rows[2].id)?.minY, headerHeight + rowHeight * 2, "the done rows stay below the gap")
    }

    func testDropAboveTheFirstRowIsPlaceZero() {
        let blocks = [block(.today, 3)]
        let plan = closedUp(blocks, dragging: id(blocks, 0, 2)).dropPlan(liftedMinY: 0)
        XCTAssertEqual(plan, DropPlan(group: .section(.today), index: 0))
        XCTAssertEqual(parted(blocks, dragging: id(blocks, 0, 2), at: DropPlan(group: .section(.today), index: 0)).gap?.minY,
                       headerHeight, "the gap opens under the header")
    }

    /// The block moves on to the next place once its top is past the middle of the row
    /// between them, which is when it covers more of that row than of the gap it leaves.
    func testThePlaceFlipsAtEachRowMidpoint() {
        let blocks = [block(.today, 4)]
        let layout = closedUp(blocks, dragging: id(blocks, 0, 0))
        let rowsTop = headerHeight

        XCTAssertEqual(layout.dropPlan(liftedMinY: rowsTop + rowHeight * 0.49)?.index, 0, "its own place")
        XCTAssertEqual(layout.dropPlan(liftedMinY: rowsTop + rowHeight * 0.51)?.index, 1)
        XCTAssertEqual(layout.dropPlan(liftedMinY: rowsTop + rowHeight * 1.51)?.index, 2)
        XCTAssertEqual(layout.dropPlan(liftedMinY: rowsTop + rowHeight * 2.51)?.index, 3)
        XCTAssertEqual(layout.dropPlan(liftedMinY: rowsTop + rowHeight * 2.49)?.index, 2)
    }

    /// Dropping into a later section resolves to that section, which is reschedule
    /// path four: the row takes that section's date. The switch is halfway across the
    /// header between the two places.
    func testALiftedBlockPastTheMiddleOfAHeaderBelongsToThatSection() {
        let blocks = [block(.today, 2), block(.tomorrow, 2)]
        let layout = closedUp(blocks, dragging: id(blocks, 0, 0))
        // Taken out, Today's end is at 74 and Tomorrow's first place at 114.
        let todayEnd = headerHeight + rowHeight
        XCTAssertEqual(layout.dropPlan(liftedMinY: todayEnd + headerHeight / 2 - 1), DropPlan(group: .section(.today), index: 1))
        XCTAssertEqual(layout.dropPlan(liftedMinY: todayEnd + headerHeight / 2 + 1), DropPlan(group: .section(.tomorrow), index: 0))
    }

    // MARK: - Refusals

    /// Done is not a drop target. Completing is how a task gets there; dragging is not.
    /// While the block's own place keeps its gap Done's header is drawn a block lower, and
    /// the block lands nowhere once it is nearer that header than the end of its group.
    func testDoneRefusesDrops() {
        let blocks = [block(.today, 2), block(.done, 2)]
        let layout = closedUp(blocks, dragging: id(blocks, 0, 0))
        let todayEnd = headerHeight + rowHeight
        let doneHeader = todayEnd + rowHeight
        XCTAssertEqual(layout.dropPlan(liftedMinY: (todayEnd + doneHeader) / 2 - 1), DropPlan(group: .section(.today), index: 1))
        XCTAssertNil(layout.dropPlan(liftedMinY: (todayEnd + doneHeader) / 2 + 1))
        XCTAssertNil(layout.dropPlan(liftedMinY: layout.contentHeight + 500), "below Done too")
    }

    /// Past the end of the content the block still belongs to the last section, so a
    /// drag released below everything drops at the bottom rather than vanishing.
    func testBelowTheContentClampsToTheLastSection() {
        let october = ListGroup.month(AppFixtures.date(2026, 10, 1))
        let blocks = [block(ListGroup.day(AppFixtures.date(2026, 9, 23)), 2), block(october, 2)]
        let layout = closedUp(blocks, dragging: id(blocks, 0, 0))
        XCTAssertEqual(layout.dropPlan(liftedMinY: layout.contentHeight + 500), DropPlan(group: october, index: 2))
    }

    func testAnEmptyListHasNoDropPlan() {
        let layout = ListLayout(blocks: [])
        XCTAssertNil(layout.dropPlan(liftedMinY: 0))
        XCTAssertEqual(layout.contentHeight, 0)
    }

    /// A drop is aimed against the list with the block taken out, so a list with nothing
    /// taken out offers none.
    func testNothingTakenOutHasNoDropPlan() {
        XCTAssertNil(ListLayout(blocks: [block(.today, 3)]).dropPlan(liftedMinY: headerHeight))
    }

    // MARK: - The gap

    /// At its own place the gap stands exactly where the block was: every other row is
    /// where it was at rest, so lifting a block moves nothing.
    func testTheGapAtItsOwnPlaceIsTheListAtRest() {
        let blocks = [block(.today, 3), block(.tomorrow, 2)]
        let rest = ListLayout(blocks: blocks)
        let lifted = id(blocks, 0, 1)
        let drawn = parted(blocks, dragging: lifted, at: DropPlan(group: .section(.today), index: 1))
        XCTAssertEqual(drawn.gap, .init(minY: headerHeight + rowHeight, height: rowHeight))
        XCTAssertEqual(drawn.contentHeight, rest.contentHeight)
        for row in blocks.flatMap(\.entries).map(\.task.id) where row != lifted {
            XCTAssertEqual(drawn.frame(of: row)?.minY, rest.frame(of: row)?.minY)
        }
        XCTAssertEqual(drawn.blocks[1].headerMinY, rest.blocks[1].headerMinY)
    }

    /// Down: the rows between the block's place and the gap close up over its place, the
    /// gap opens the block's height, and nothing past the gap moves.
    func testTheRowsPartForAGapBelowTheBlocksPlace() {
        let blocks = [block(.today, 5)]
        let rest = ListLayout(blocks: blocks)
        let rows = blocks[0].entries.map(\.task.id)
        let drawn = parted(blocks, dragging: rows[1], at: DropPlan(group: .section(.today), index: 3))
        XCTAssertEqual(drawn.gap, .init(minY: headerHeight + rowHeight * 3, height: rowHeight))
        XCTAssertEqual(drawn.frame(of: rows[0])?.minY, rest.frame(of: rows[0])?.minY)
        XCTAssertEqual(drawn.frame(of: rows[2])?.minY, rest.frame(of: rows[1])?.minY, "up into the block's place")
        XCTAssertEqual(drawn.frame(of: rows[3])?.minY, rest.frame(of: rows[2])?.minY)
        XCTAssertEqual(drawn.frame(of: rows[4])?.minY, rest.frame(of: rows[4])?.minY, "past the gap nothing moves")
        XCTAssertEqual(drawn.contentHeight, rest.contentHeight, "the list keeps its height, so a scroll keeps its place")
    }

    /// Up: the rows from the gap to the block's place move down the block's height.
    func testTheRowsPartForAGapAboveTheBlocksPlace() {
        let blocks = [block(.today, 5)]
        let rest = ListLayout(blocks: blocks)
        let rows = blocks[0].entries.map(\.task.id)
        let drawn = parted(blocks, dragging: rows[3], at: DropPlan(group: .section(.today), index: 1))
        XCTAssertEqual(drawn.gap, .init(minY: headerHeight + rowHeight, height: rowHeight))
        XCTAssertEqual(drawn.frame(of: rows[0])?.minY, rest.frame(of: rows[0])?.minY)
        XCTAssertEqual(drawn.frame(of: rows[1])?.minY, rest.frame(of: rows[2])?.minY, "down under the gap")
        XCTAssertEqual(drawn.frame(of: rows[2])?.minY, rest.frame(of: rows[3])?.minY, "down into the block's place")
        XCTAssertEqual(drawn.frame(of: rows[4])?.minY, rest.frame(of: rows[4])?.minY)
    }

    /// The gap is the dragged block's height, a task with its subtasks, wherever it opens.
    func testTheGapIsTheHeightOfATaskWithItsSubtasks() {
        let (blocks, _, tasks) = todayWithSubtasks()
        let block = rowHeight + subtask * 2
        let layout = closedUp(blocks, dragging: tasks[0].id)
        // Taken out, the other two rows run from the header down, 40 to 74 to 108.
        XCTAssertEqual(layout.dropPlan(liftedMinY: headerHeight + rowHeight * 0.51), DropPlan(group: .section(.today), index: 1))
        let drawn = parted(blocks, dragging: tasks[0].id, at: DropPlan(group: .section(.today), index: 1))
        XCTAssertEqual(drawn.gap, .init(minY: headerHeight + rowHeight, height: block))
        XCTAssertEqual(drawn.frame(of: tasks[1].id)?.minY, headerHeight)
        XCTAssertEqual(drawn.frame(of: tasks[2].id)?.minY, headerHeight + rowHeight + block)
        XCTAssertEqual(drawn.contentHeight, ListLayout(blocks: blocks).contentHeight)
    }

    /// In another group the gap opens there and every row and header between moves the
    /// block's height: up from below the block's place, down from above it.
    func testAGapInAnotherGroupMovesTheHeadersBetween() {
        let tomorrow = ListGroup.day(AppFixtures.date(2026, 9, 23))
        let friday = ListGroup.day(AppFixtures.date(2026, 9, 25))
        let blocks = [block(tomorrow, 2), block(friday, 2)]
        let rest = ListLayout(blocks: blocks)
        let drawn = parted(blocks, dragging: id(blocks, 0, 0), at: DropPlan(group: friday, index: 1))
        XCTAssertEqual(drawn.blocks[1].headerMinY, rest.blocks[1].headerMinY - rowHeight)
        XCTAssertEqual(drawn.frame(of: id(blocks, 1, 0))?.minY, rest.frame(of: id(blocks, 1, 0)).map { $0.minY - rowHeight })
        XCTAssertEqual(drawn.blocks[1].gap, .init(minY: (rest.frame(of: id(blocks, 1, 1))?.minY ?? 0) - rowHeight, height: rowHeight),
                       "where Friday's second row was, closed up over the block's place")
        XCTAssertNil(drawn.blocks[0].gap)
        XCTAssertEqual(drawn.frame(of: id(blocks, 1, 1))?.minY, rest.frame(of: id(blocks, 1, 1))?.minY)

        let up = parted(blocks, dragging: id(blocks, 1, 1), at: DropPlan(group: tomorrow, index: 2))
        XCTAssertEqual(up.blocks[0].gap, .init(minY: rest.blocks[1].headerMinY, height: rowHeight), "at Tomorrow's end")
        XCTAssertEqual(up.blocks[1].headerMinY, rest.blocks[1].headerMinY + rowHeight)
        XCTAssertEqual(up.frame(of: id(blocks, 1, 0))?.minY, rest.frame(of: id(blocks, 1, 0)).map { $0.minY + rowHeight })
    }

    /// A folded month opens its gap under its header, where a drop on it lands.
    func testAFoldedGroupOpensItsGapUnderItsHeader() {
        let tomorrow = ListGroup.day(AppFixtures.date(2026, 9, 23))
        let october = ListGroup.month(AppFixtures.date(2026, 10, 1))
        let november = ListGroup.month(AppFixtures.date(2026, 11, 1))
        let blocks = [block(tomorrow, 2), block(october, 16, collapsed: true), block(november, 1)]
        let rest = ListLayout(blocks: blocks)
        let drawn = parted(blocks, dragging: id(blocks, 0, 0), at: DropPlan(group: october, index: 0))
        XCTAssertEqual(drawn.blocks[1].gap, .init(minY: drawn.blocks[1].headerMinY + headerHeight, height: rowHeight))
        XCTAssertEqual(drawn.blocks[2].headerMinY, rest.blocks[2].headerMinY)
    }

    /// While the drop would land nowhere the drag's gap is its own place, so the list
    /// stands as it did.
    func testADragThatWouldLandNowhereKeepsItsOwnPlaceOpen() {
        let blocks = [block(.today, 2), block(.done, 1)]
        let layout = ListLayout(blocks: blocks)
        var drag = DragState(taskID: id(blocks, 0, 0), originGroup: .section(.today), originIndex: 0, blocks: blocks,
                             layout: layout, closedUp: closedUp(blocks, dragging: id(blocks, 0, 0)),
                             originMinY: headerHeight, startContentY: headerHeight + 17,
                             contentY: headerHeight + 17, viewportY: 0, plan: nil)
        drag.contentY += rowHeight * 3
        drag.plan = drag.closedUp.dropPlan(liftedMinY: drag.liftedMinY)
        XCTAssertNil(drag.plan, "over Done")
        XCTAssertEqual(drag.gap, DropPlan(group: .section(.today), index: 0))
        drag.contentY -= rowHeight * 2
        drag.plan = drag.closedUp.dropPlan(liftedMinY: drag.liftedMinY)
        XCTAssertEqual(drag.gap, DropPlan(group: .section(.today), index: 1))
    }

    // MARK: - Subtasks

    /// Today with three tasks, the first with two subtasks under it.
    private func todayWithSubtasks() -> (blocks: [SectionBlock], steps: [TickTask], tasks: [TickTask]) {
        let tasks = (0..<3).map { AppFixtures.task("t\($0)", sortKey: Double($0)) }
        let steps = (0..<2).map { index -> TickTask in
            var step = AppFixtures.task("s\(index)", sortKey: Double(index))
            step.parentID = tasks[0].id
            return step
        }
        let entries = tasks.enumerated().map { ListEntry(task: $1, steps: $0 == 0 ? steps : []) }
        let block = SectionBlock(group: .section(.today), entries: entries, isCollapsed: false, isCollapsible: false)
        return ([block], steps, tasks)
    }

    /// A task's block is its row and a subtask row per subtask, so every row below it
    /// sits that much lower, and each row's frame is known without measuring.
    func testSubtaskRowsAreLaidOutUnderTheirTask() {
        let (blocks, steps, tasks) = todayWithSubtasks()
        let layout = ListLayout(blocks: blocks)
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
        let (blocks, _, tasks) = todayWithSubtasks()
        let block = rowHeight + subtask * 2
        let layout = closedUp(blocks, dragging: tasks[2].id)
        // The first block's midpoint is inside its subtasks.
        XCTAssertEqual(layout.dropPlan(liftedMinY: headerHeight + block * 0.49)?.index, 0)
        XCTAssertEqual(layout.dropPlan(liftedMinY: headerHeight + block * 0.51)?.index, 1)
        let drawn = parted(blocks, dragging: tasks[2].id, at: DropPlan(group: .section(.today), index: 1))
        XCTAssertEqual(drawn.gap?.minY, headerHeight + block, "the gap opens under the last subtask")
    }

    /// The add row a task's `+` opens is one more subtask row at the end of its block: the
    /// rows below sit a subtask row lower, so their frames, the drops and the scrolling
    /// stay right while it is open.
    func testTheAddRowIsASubtaskRowAtTheEndOfItsTasksBlock() {
        let (blocks, steps, tasks) = todayWithSubtasks()
        let closed = ListLayout(blocks: blocks)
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
