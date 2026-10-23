# Renderer notes

Why the list is a `ScrollView` + `LazyVStack` and not a SwiftUI `List` or an `NSTableView`, what was measured, and what would change the answer.

Owned by the list slice.
`Sources/Tick/Views/TaskListView.swift`, `TaskRowView.swift`, `SectionHeaderView.swift`, `FooterView.swift`, `Sources/Tick/Theme.swift`.

## The choice

`ScrollView` + `LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders])`.

Every task's row is exactly `Theme.rowHeight` (34 pt), every subtask's row under it exactly `Theme.subtaskRowHeight` (28 pt), and every section header exactly `Theme.sectionHeaderHeight` (16 + 18 + 6 = 40 pt).
Two fixed heights are still arithmetic: a task's block is 34 pt plus 28 pt per subtask, known from the step index without building a row.
The add row a task's `+` opens is one more 28 pt row at the end of its block while it is open.
Nothing in the list is self-sizing.
That single constraint is what the rest of this document rests on, because it makes the list's vertical geometry arithmetic rather than measurement.

Three consequences follow, and they are the actual reasons for the choice.

**Scrolling never measures content.**
A `LazyVStack` only realises the rows in and near the viewport.
Because the rows it has not realised have a known height, the stack never has to build a row to find out how tall it is.
A self-sizing row - a two-line title, a notes subtitle - would destroy this, which is why notes live in a tooltip and a long title truncates rather than wrapping.

**A drag can snapshot the whole layout.**
`ListLayout(blocks:)` walks the visible sections and produces every header's and every row's y position by adding fixed heights.
It runs once, on the first `onChanged` of the gesture, and nothing recomputes it until the gesture ends.
From it, once, come the places the block may land (`ListLayout.dropPlaces(honouring:)`), sorted by where each gap would open, so each pointer event is a binary search among numbers that cannot move under the pointer mid-gesture.
No `GeometryReader` per row, no anchor preferences, no layout pass per frame, and no walk of the rows per event: at 5,000 rows a step costs a small fraction of one walk (`ListLayoutTests.testADragStepAtFiveThousandRowsIsABinarySearch`).

**The gap a drag opens is layout too.**
`ListLayout(blocks:parting:)` takes the dragged block out and opens a gap its height where it would land, so the rows below the gap are a gap lower and nothing is drawn over anything.
The drop is aimed against the same list with the block taken out and no gap, taken once at drag start, so where the gap was a moment ago can never change where it goes next.

**Where a row lands is the store's to say, once.**
`TaskStore.dropRule(for:into:)` is the rule `TaskStore.move(_:toIndex:in:)` performs: for each group and each place, where a drop there lands the row, or nowhere.
In Today a row planned for today stays below the deadlines and the carried rows, and a carried row among its own day's rows or today's; a month of the Inbox lands a row among the rows due its day, and No date takes a row's day and deadline away.
The list asks it once at drag start and offers only the places a drop puts the row at, so the gap is always where the row will be drawn; `ListLayoutTests.testEveryGapIsWhereTheRowIsDrawnOnceDropped` drops every row at every place it offers, in Today and the Inbox, and finds it drawn where its gap was.

**The rows themselves are frozen for the gesture too.**
`sectionBlocks()` returns `drag.blocks` while a drag is running.
The store defers day rolls while `isInteracting` is true and the user cannot be typing, so the rows genuinely cannot change during the gesture; recomputing them every frame would burn the budget to arrive at the same array.

`List` was rejected because it owns its own row geometry, its own selection, its own separators and its own background, and the spec pins all four to exact values: a 34 pt row, a 5 pt selection rect in accent at 9 %, a hairline at 5.5 % inset 34 pt and suppressed around the selection.
Fighting `List` for those is more code than not using it, and every macOS release is free to change what you are fighting.

## What was measured

Apple M4 Pro, macOS 15.1, Swift 6.0, `swift test -c release`, 5,000 tasks spread across all six sections, 20 iterations each.
The harness was temporary and is not in the tree; these are its numbers.

| | per render pass |
|---|---|
| A. Six `store.tasks(in:)` calls, one per section | **309 ms** |
| B. One `Sectioning.group` + the filter | **52 ms** |
| C. `Sectioning.section(for:)` alone, 5,000 calls | **49 ms** |
| D. The same classification against day boundaries precomputed once | **0.21 ms** |
| E. Sorting 5,000 tasks by `sortKey` | **1.7 ms** |

Read C against D.
They produce identical answers, and D is 238x faster.
Sectioning cost about 9.9 µs per task, and essentially all of it was `Calendar.startOfDay` and `Calendar.dateComponents`.
The sort (E) and the filter (B minus C) are noise by comparison.

So the render pass was never slow because of the view layer.
It was slow because classifying one task into one section asked `Calendar` two questions, and a render pass asked that 5,000 times - or 30,000 times if it asked per section, which is what A does.

## What was done about it, and what it costs now

Both fixes landed at merge, in `TickCore` rather than in the view.

- `Sectioning.DayWindow` resolves the four day boundaries once and classifies a task with three `Date` comparisons. `Sectioning.group`, `Sectioning.section(for:)` and `TaskStore.rows(in:)` all go through it; no signature changed.
- `TaskStore.sectionedTasks()` is now the list's single read: one walk of the array, one `DayWindow`, one trim of the filter text, every visible section in display order. `TaskListView` calls it once per pass and no longer carries its own copy of the `Cmd-F` predicate - `TaskStore.matchesFilter(_:)` is the only definition.

Measured again after the merge, same machine and method, 5,000 tasks, `swift test -c release`, 20 iterations:

| | per render pass |
|---|---|
| The old six-pass read, reimplemented for comparison | **232 ms** |
| The old per-task classification, 5,000 calls | **38.5 ms** |
| `store.sectionedTasks()` - what the list does now | **1.03 ms** |
| `Sectioning.group` | **0.79 ms** |
| `DayWindow.section(for:)`, 5,000 calls | **0.23 ms** |

225x on the read the list actually performs, and 1.03 ms is comfortably inside the spec's 16 ms "Return to new row on screen" budget at a list size nobody will have.
Sorting is now the dominant term, as it should be.

That harness was temporary and is not in the tree.
What *is* in the tree is `Tests/TickCoreTests/DayWindowTests.swift`, which holds `DayWindow` against the day-arithmetic definition it replaced for every hour of a 40-day span, across both DST transitions and a half-hour-offset time zone.
The speed is worth nothing without that parity, so the parity is the thing that is tested and the speed is the thing that is merely measured.

### Measured in the running app

These were taken against the installed `Tick.app`, at 5,000 tasks, on the same machine.

| Budget | Spec | Observed |
|---|---|---|
| Cold launch to window-server visibility (proxy) | 250 ms | **207-219 ms** over three runs |
| Resident memory, 5,000 tasks | 60 MB | **35 MB** |
| Idle CPU, window open | 0.0 % | **0.0 %** over four 2-second samples |

This historical launch measurement runs from calling `open` to the window appearing in the window server's list, including LaunchServices dispatch, process spawn and dyld. Window-server visibility does not establish when the first frame was painted; see [performance-contract.md](performance-contract.md) for the current instrumentation limits.

The boundary notification contract is owned by [PLAN.md](PLAN.md#boundary-mechanics). The idle CPU samples above are historical observations, not a guarantee for every run.

### What is still not measured

- Frame time during a drag, and the 8 ms budget at 1,000 tasks.
- Scroll rate and the 120 fps budget at 5,000 tasks.
- Popover open, and the 60 ms budget.
- Edge autoscroll against a real `NSScrollView`, and whether `ScrollViewBridge` finds one inside SwiftUI's `ScrollView` on every macOS version in range. It degrades to no autoscroll if it does not, rather than failing.
- Dark mode. Light was checked against the visual spec in the running app; dark was not, because checking it means changing a system-wide setting.

Every one of those needs a pointer or the keyboard, and the remaining numbers above are the ones that do not.
Current test and instrumentation coverage, including unmeasured budgets, is owned by [performance-contract.md](performance-contract.md).

What *is* covered by tests, since the merge gave the app target one:
`DateColumn` (`Tests/TickAppTests/DateColumnTests.swift` - all-day against timed, the year rollover, the undated dash, the 7-day weekday cutoff, and two time zones) and `ListLayout` (`Tests/TickAppTests/ListLayoutTests.swift` - the drop place, the places the store's rule offers, the gap a drag opens and the rows it moves, the empty-Today placeholder's reserved row, collapsed sections, and the cost of a drag step at 5,000 rows), the drop rule itself (`Tests/TickCoreTests/DropRuleTests.swift`, every row dropped at every place of every list), and drags in a mounted window, judged by their pixels (`Tests/TickAppTests/DragGapTests.swift`), some with animations on and read frame by frame.
Both are pure and clock-injected, so neither needs a window.

## Geometry is duplicated, deliberately

`ListLayout` mirrors what `TaskListView` renders: header height, row height, subtask row height, the open add row, and the one-row placeholder an empty Today shows.
If the stack's structure changes, both change.

That is the price of not measuring, and it is paid knowingly.
The alternative is an anchor preference per row, which reintroduces a measurement pass on every frame of the drag - exactly what the fixed row height is there to avoid.
The duplication is small, it lives in one initialiser, and `Theme` is the single source for every number both sides use.

## Drag, drop and autoscroll

- The gesture reads in the content coordinate space (`Theme.listCoordinateSpace`), so a reading does not depend on how far the list has scrolled.
- Autoscroll drives the enclosing `NSScrollView`'s clip view directly, ramping linearly from nothing at `Theme.autoscrollEdgeInset` to `Theme.autoscrollMaxSpeed` at the edge. `ScrollViewProxy` can only scroll to a row identity, which steps rather than glides, and SwiftUI's programmatic scroll offset is macOS 15; the deployment target is macOS 14.
- After each autoscroll step the drop is re-targeted from the stored viewport y - the content moved under a stationary pointer, so the pointer is over a different row. The geometry is not recomputed, only the answer.
- Dropping under a different section header goes through `store.move`, which applies that section's date and the reorder as one composite undo entry. Dropping inside a section is a pure reorder and never touches the date.
- Reorder is disabled while `Cmd-F` is filtering. A filtered section shows a subset, so a drop index computed from it does not mean what `TaskStore.move(_:toIndex:in:)` means by an index. Disabled beats subtly wrong.
- The keyboard's `Cmd-Up` / `Cmd-Down` keeps working under a filter, because it does not compute an index here at all: `TaskStore.moveWithinSection(_:by:)` does the arithmetic on the unfiltered section. That matters most at the section edge, where reading the last *visible* row as the last row would re-date it into the next section - a `Reschedule` nobody asked for.
- A drag begun while an inline edit is open commits that edit **before** it snapshots the list and before it opens its own interaction guard, because committing re-runs the parser and can move a row into another section. The guard itself is a depth counter in the store, so the edit's close cannot release the drag's guard.
- A task is dragged with its subtasks: the stack hides the task's block and draws a lifted copy of it, task and subtasks, in an overlay above the whole stack, following the pointer.
  A `LazyVStack` draws its rows in order whatever their `zIndex`, so offsetting the row inside the stack slid it under every row below it; the evidence's window capture caught that.
  Subtask rows have no drag gesture of their own, and a drop lands between tasks' blocks, never among a task's subtasks.
- The rows part where the block would land, as native lists do.
  The dragged block keeps its place in the stack at zero height, so the view its gesture runs on is never taken away, and the gap is top padding on the row under it, or a zero-height view at the end of each group that is always there, so it opens rather than appears.
  Neither is an `if`, so nothing a gesture runs on is rebuilt as the gap moves, and the dragged row's opacity is kept out of the gap's animation, or a fading copy of it shows the task twice.
  A drop line was tried first, drawn across the carried title and then under the lifted block; under it, the place a one-row drag would land was almost always hidden.
- The place is the one whose gap would sit nearest the lifted block's top, of the places the store's rule says a drop lands at, in the list with the block taken out, so a tall block and a short one both move on once they cover half of the next row.
  The block's own place is always one, so the gap always has somewhere to open.
- Picking a block up moves no other row: its zero height and the gap at its own place come from the one change of `drag`, in one transaction, so the height above every row below is the same in every frame.
  Measured with animations on, frame by frame, a row under a block with subtasks moved 0 pt over the first 300 ms.
  `DragGapTests.testPickingUpABlockMovesNoRowBelowIt` holds it within 1 pt in every update the list draws, read on every turn of the main queue with animations off, so a gap that opens even one update after the block closes up shows as a whole block's jump and fails it, on a busy machine as on an idle one.
- On a drop the list after it is the list that was drawn under the block, so the store's move is drawn without animation and nothing moves; the lifted block glides the rest of the way onto its row, its shadow fading.
  It glides to where the row is in the list as the store has it after the move, not to where the gap was: where the two differ, as when a day of the Inbox the drop emptied folds away or the store refused a row that took a deadline mid-drag, the rows animate with the gap's animation while the block glides to its row.
  While it glides, its row is drawn at no opacity, so the row never shows beside or under it; the block is that row as the list draws it, its hairline included and coming in as its shadow goes, so taking it away changes no pixel.
  A block whose row is deleted or leaves the list mid-glide is let go at once, so it cannot hide its row if Undo brings it back.
  The glide is an implicit animation of an `Animatable` progress, so a window drawn without animation lands it at once, and the block is taken away when the progress arrives rather than on a completion callback that might never come.
- Nothing a drag may have begun on is rebuilt mid-gesture: a mask wrapped in an `if` around a row's title, toggled when the drag started and hid the `+`, rebuilt the title and the drag never ended.
  So the `+` comes and goes by its opacity in a slot every task's row keeps, and nothing is wrapped around a title in an `if`.
- `DragGesture` has no cancellation callback, and autoscroll can carry the dragged row out of the `LazyVStack`'s realised range, which destroys the view that owns the gesture. The row's `onDisappear` ends the drag for exactly that case; without it `drag` would stay non-nil, the list would freeze on its snapshot and the day roll would be deferred for the rest of the session.

## What would make me switch to `NSTableView`

Any one of these:

1. **The measured scroll rate misses 120 fps at 5,000 rows once there is a window to measure it in.** `NSTableView` reuses row views; `LazyVStack` builds and discards them. This is the most likely one to bite, and it is the first thing to check once the app runs.
2. **Rows stop being a fixed height.** A notes subtitle, a wrapping title, anything self-sizing. The moment heights have to be measured, the argument above collapses, and `NSTableView` with `usesAutomaticRowHeights` has spent a decade on that problem.
3. **Parting the rows misses the drag's frame budget.**
   The rows part around a drag by padding and a zero-height block, which moves every row below the gap as it moves; the 8 ms drag frame at 1,000 tasks is still unmeasured.
   `NSTableView`'s own drag session parts its rows natively.
4. **Resident memory stays over its [budget](performance-contract.md#resident-memory) at 5,000 rows.** SwiftUI keeps view values for the whole list; a table keeps a handful of row views.

What would *not* make me switch: wanting a different look.
Everything visual here is `Theme` plus four small view files, and none of it is easier inside a table.

## A ticked-off row fading away

A ticked-off row leaves `TaskStore.groupedEntries()` in the same update as the tick, and the list lets SwiftUI's removal transition draw its going: the task's block, or a subtask's row, carries `TickAway`, which fades it out, and sets an environment value its checkbox reads to fill itself when its task is ticked off in the store, so a row deleted or searched away fades with its circle empty.
The fade is the stack's implicit `.animation(Theme.tickAwayAnimation, value: store.tickedOffRevision)`, a counter the store bumps only when a row goes from open to ticked off, so nothing but a tick fades; an undone tick bumps `reopenedRevision`, which parts the rows at once.
The rows, headers and spacers that stay carry `WaitsForTheFade`, an inner `.animation(Theme.tickCloseAnimation, value:)` on the same counter, delayed 0.2 s, so they hold still while the leaving row fades whole and close up only once it is all but gone: a `LazyVStack` draws a removed row under the rows after it, whatever its `zIndex`, so moving them at once wiped it.
Giving the transition an animation of its own (`Transition.animation`) timed the fade right, but its content then never received the environment value, so its checkbox stayed empty; the inner animation on the rows that stay keeps the fade on the transaction.
Under Reduce Motion every one of these is `nil`, the roll's included.
No row is kept on screen after its tick and no timer waits on it, so the list never holds a row the store has let go, and a drag's snapshot or `Up` / `Down` never meets one.
`TickAway.body` is `nonisolated`: SwiftUI asks a transition for its body on its render thread while an animation runs, and a main-actor body traps there on Swift 6's isolation check.
The evidence run's two windows crashed on the first tick until it was; `TickAwayTests` holds it at compile time, since a test window never draws on that thread.
So are the bodies of the list's modifiers that can run under an animation, `LandingGlide` and `WaitsForTheFade`, the glide's callback typed `@MainActor` and called through `MainActor.assumeIsolated` from an action that runs on the main thread.
The custom `Layout`s and `Shape` (`CaptureLineLayout`, `StudyCalloutPlacement`, `StudyHatching`) need nothing: those protocols' requirements are `nonisolated`, so the compiler already holds them to it.
The header's count changes at once, as the footer's does, or the old number and the new are drawn over each other while the row fades.
`TickAwayTests` judges the fade frame by frame in a mounted window with animations on: the title's ink between full and gone over several frames, the checkbox in the accent while it fades, the rows below through the positions between, and none of that under Reduce Motion.
