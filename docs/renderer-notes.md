# Renderer notes

Why the list is a `ScrollView` + `LazyVStack` and not a SwiftUI `List` or an `NSTableView`, what was measured, and what would change the answer.

Owned by the list slice.
`Sources/Tick/Views/TaskListView.swift`, `TaskRowView.swift`, `SectionHeaderView.swift`, `FooterView.swift`, `Sources/Tick/Theme.swift`.

## The choice

`ScrollView` + `LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders])`.

Every row is exactly `Theme.rowHeight` (34 pt) and every section header is exactly `Theme.sectionHeaderHeight` (16 + 18 + 6 = 40 pt).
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
Hit-testing a drop is then a comparison against numbers that cannot move under the pointer mid-gesture.
No `GeometryReader` per row, no anchor preferences, no layout pass per frame.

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
| B. One `Sectioning.group` + the filter (what the list does now) | **52 ms** |
| C. `Sectioning.section(for:)` alone, 5,000 calls | **49 ms** |
| D. The same classification against day boundaries precomputed once | **0.21 ms** |
| E. Sorting 5,000 tasks by `sortKey` | **1.7 ms** |

Read C against D.
They produce identical answers - the harness asserted parity - and D is 238x faster.
Sectioning costs about 9.9 µs per task, and essentially all of it is `Calendar.startOfDay` and `Calendar.dateComponents`.
The sort (E) and the filter (B minus C) are noise by comparison.

So the render pass is not slow because of the view layer.
It is slow because classifying one task into one section asks `Calendar` two questions, and a render pass asks that 5,000 times - or 30,000 times if it asks per section, which is what A does.

Two things came out of that:

- The list now groups once with `Sectioning.group` instead of six times with `store.tasks(in:)`. 309 ms to 52 ms, a 6x win, using only `TickCore`'s own public grouping so no rule is duplicated in the view. The cost is that the `Cmd-F` filter is applied in `TaskListView.matches(_:needle:)`, because `TaskStore`'s own predicate is private. An equivalence check across five filter strings, six sections and 1,200 tasks confirmed the two paths return identical ids in identical order before that harness was deleted.
- The remaining 52 ms is `Sectioning`'s to fix and is reported up as an API change. Hoisting the four day boundaries out of the per-task loop is an internal change to `Sectioning.group` and `Sectioning.section(for:)` with no signature change, and D says it lands the render pass at well under a millisecond.

Until that lands, a render pass at 5,000 tasks costs 52 ms, which misses the spec's 16 ms "Return to new row on screen" budget.
At a realistic few hundred tasks it is about 5 ms and fine.
Drag frames are unaffected either way, because the drag freezes its data.

### What was not measured

There is no window here, so none of this was observed running:

- Frame time during a drag, and the 8 ms budget at 1,000 tasks.
- Scroll rate and the 120 fps budget at 5,000 tasks.
- Resident memory and the 60 MB budget at 5,000 tasks.
- Cold launch to first painted frame, popover open, idle CPU.
- Edge autoscroll against a real `NSScrollView`, and whether `ScrollViewBridge` finds one inside SwiftUI's `ScrollView` on every macOS version in range. It degrades to no autoscroll if it does not, rather than failing.
- Anything about how it actually looks: light and dark, the accent colour, the amber, the 76 pt date column against a long localized date.

Every number above is a `TickCore`-level measurement of the data the view consumes, not a rendering measurement.
Treat the view-level budgets as untested.

## Geometry is duplicated, deliberately

`ListLayout` mirrors what `TaskListView` renders: header height, row height, and the one-row placeholder an empty Today shows.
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

## What would make me switch to `NSTableView`

Any one of these:

1. **The measured scroll rate misses 120 fps at 5,000 rows once there is a window to measure it in.** `NSTableView` reuses row views; `LazyVStack` builds and discards them. This is the most likely one to bite, and it is the first thing to check once the app runs.
2. **Rows stop being a fixed height.** A notes subtitle, a wrapping title, anything self-sizing. The moment heights have to be measured, the argument above collapses, and `NSTableView` with `usesAutomaticRowHeights` has spent a decade on that problem.
3. **The drag needs live gaps.** Right now a 2 pt indicator marks the drop and the other rows stay put. If the design wants rows to part and close around the dragged row, `NSTableView`'s own drag session does that natively and animating it by hand in a `LazyVStack` means moving every row below the drop.
4. **Resident memory misses 60 MB at 5,000 rows.** SwiftUI keeps view values for the whole list; a table keeps a handful of row views.

What would *not* make me switch: wanting a different look.
Everything visual here is `Theme` plus four small view files, and none of it is easier inside a table.
