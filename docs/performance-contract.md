# Performance contract coverage

The target budgets are owned by [PLAN.md](PLAN.md#performance-contract).
This file records the asserting tests and signposts actually present in Sources and Tests, including their measurement limits.

The Swift Package test setup limits what can be measured automatically.
This repository uses a Swift Package without an Xcode project, scheme, or `.xcbaseline` store. Its timing tests do not drive a painted window, so they cannot assert budgets ending "on screen".
Four budget rows have asserting tests for model or parser work; the midnight row also tests undo. Six rows have real `os_signpost` intervals in Sources. These sets overlap: launch, capture commit, and popover opening have signposts but no asserting test; scrolling has only a partial model-read test. Drag frame time, resident memory, and idle CPU have neither asserting tests nor signposts. The six rows without asserting tests are therefore not all “signpost only.”

No budget has a recorded XCTest baseline. Historical manual observations in [renderer-notes.md](renderer-notes.md) are not automated coverage, and timing model work does not assert a painted-frame budget.

## The table

| Budget | Spec | Asserting test | Signpost | Notes |
|---|---|---|---|---|
| Cold launch to first painted frame | 250 ms | - | `launch.firstFrame` | Opened in `AppEnvironment.init`, closed by `RootView.onAppear`; view appearance is a proxy, not confirmation of a painted frame. |
| Keystroke to updated parse chip | 4 ms | `DueDateParserTests.testWorstCaseParseIsUnderFourMilliseconds` | `capture.parse` | Test times parsing only; `capture.parse` times `AppController.capturePreview`, not keystroke delivery or chip painting. |
| Return to new row on screen | 16 ms | - | `capture.commit` | `capture.commit` ends when the synchronous controller commit returns, before the painted row. |
| Date key to row settled in its new section | 180 ms | `PerformanceBudgetTests.testADateKeyToTheRowSettledInItsNewSectionIsWithinBudget` | `date.reschedule` | The test times `Reschedule` plus the list read at 1,000 tasks. `date.reschedule` ends on return from the controller action, before animation settles. |
| Popover open | 60 ms | - | `popover.open` | Closed by `AppController.didPresentDatePopover()` from view appearance; no painted-frame assertion. |
| Midnight transition, 500 carried tasks | 220 ms | `PerformanceBudgetTests.testTheMidnightTransitionAtFiveHundredCarriedTasksIsWithinBudget` | `boundary.roll` | Tests assert apply and undo model work; `boundary.roll` instruments command apply only, not undo or animation. |
| Drag frame time, 1,000 tasks | 8 ms | - | - | Neither an asserting test nor a signpost is implemented. Needs pointer/frame measurement. |
| Scroll through 5,000 tasks | 120 fps | `PerformanceBudgetTests.testTheWholeListReadAtFiveThousandTasksFitsInAFrame`, `testTheTodayLensAtFiveThousandTasksFitsInAFrame`, `testUpcomingsGroupingAtFiveThousandTasksFitsInAFrame`, `testTheSidebarsPagesAtFiveThousandTasksFitInAFrame` (partial) | - | Tests bound the model read relative to a sort of the same rows, not 120 fps (8.3 ms/frame): the day sections, the Today view with its open count, Upcoming, and the sidebar's pages. No scroll signpost is implemented. |
| Resident memory, 5,000 tasks | 60 MB | - | - | Neither an asserting test nor a signpost is implemented. Historical manual observation: 35 MB. |
| Idle CPU, window open and focused | 0.0 % | - | - | Neither an asserting test nor a signpost is implemented. Historical manual observation: 0.0 %. |
| Importing 1,000 changes from the other Mac into 5,000 tasks (sync plan, check 10) | one change to `tasks`, a few sorts | `PerformanceBudgetTests.testImportingAThousandRemoteChangesIntoFiveThousandTasksIsOneChangeAndAFewSorts` | - | Counts the changes the list observes (exactly one) and bounds the cost relative to a sort of the same rows: about 5.7, held under 9. Sync's file work is checked off the main thread by `SyncSafetyTests.testFileWorkIsOffTheMainActor`. |

## How the timing tests are written

They time work on a monotonic `ContinuousClock` while the store's own clock stays pinned, so no test reads the wall clock for its logic and none sleeps.
They run unoptimised, which is the pessimistic case: the shipped binary is built with `swift build -c release`.

Two of them, the 5,000-task reads, are not bounded in milliseconds at all.
Debug measures about 5 ms against roughly 1 ms in release, so asserting 8.3 ms would be asserting the machine's mood rather than the code's shape.
Worse, the CI runner is a shared Mac: when its performance cores are busy the whole test process can run several times slower for its entire life, which pushed the day layout's read from 5 ms to 35 ms with no change to the code.
So each read is timed against a full sort of the same 5,000 rows, alternately in the same process, and bounded in sorts: the fastest of nine rounds of each, so a preempted round drops out.
What it asserts is the shape - one pass over the array, not one pass per section, which is the difference between about 1 ms and the 232 ms the naive read cost.
The day sections' read costs about 1.2 sorts and is held under 3.
The Today view's read with its open count costs about 1.6 and is held under 3: the lens classifies every task with a few date comparisons, and only the rows it shows are sorted, the carried ones bucketed by the day they were planned for with one `Calendar` call per distinct day.
Building its Done group from every section's sorted rows instead cost about 2.4.
Upcoming's read costs about 1.2 and is held under 3.
The sidebar's pages cost about half a sort and are held under 2; their tags come from the store's tag index, read once per change, as the old tag bar's did.

## Reading the signposts

```
xcrun xctrace record --template 'os_signpost' --launch -- /Applications/Tick.app
```

All intervals are on the subsystem `com.josephchen.tick`, category `signposts`.
