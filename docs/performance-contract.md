# Performance contract coverage

The target budgets are owned by [PLAN.md](PLAN.md#performance-contract).
This file records the asserting tests and signposts actually present in Sources and Tests, including their measurement limits.

The Swift Package test setup limits what can be measured automatically.
This repository uses a Swift Package without an Xcode project, scheme, or `.xcbaseline` store.
Its timing tests do not drive a painted window, so they cannot assert budgets ending "on screen".
The table has thirteen budget rows.
Nine have asserting tests for model, parser or view work: the parse, the date key, the popover, the midnight transition, drag frame time, scrolling, importing from the other Mac, the Study view and the study timer's beat.
Of those, drag frame time and scrolling are partial, the popover's test is opt-in, and the midnight row also tests undo.
Resident memory has an opt-in test that measures it but asserts only that the list draws what is on screen.
Six rows have real `os_signpost` intervals in Sources: launch, the parse, capture commit, the date key, the popover and the midnight transition.
These sets overlap: launch and capture commit have signposts but no asserting test, and four rows have both.
Idle CPU has neither an asserting test nor a signpost.

No budget has a recorded XCTest baseline.
Historical manual observations in [renderer-notes.md](renderer-notes.md) are not automated coverage, and timing model work does not assert a painted-frame budget.

## The table

| Budget | Spec | Asserting test | Signpost | Notes |
|---|---|---|---|---|
| Cold launch to first painted frame | 250 ms | - | `launch.firstFrame` | Opened in `AppEnvironment.init`, closed by `RootView.onAppear`; view appearance is a proxy, not confirmation of a painted frame. |
| Keystroke to updated parse chip | 4 ms | `DueDateParserTests.testWorstCaseParseIsUnderFourMilliseconds` | `capture.parse` | Test times parsing only; `capture.parse` times `AppController.capturePreview`, not keystroke delivery or chip painting. |
| Return to new row on screen | 16 ms | - | `capture.commit` | `capture.commit` ends when the synchronous controller commit returns, before the painted row. |
| Date key to row settled in its new section | 180 ms | `PerformanceBudgetTests.testADateKeyToTheRowSettledInItsNewSectionIsWithinBudget`, `testADateKeyOnTheSelectedRowAtFiveThousandTasksAddsNoReadOfTheList`, `testTickingTheSelectedRowAtFiveThousandTasksAddsNoReadOfTheList` | `date.reschedule` | The first times `Reschedule` plus the list read at 1,000 tasks. The other two bound what keeping the selection on screen adds to a date key, and to a tick and its undo, on the selected row at 5,000 tasks, each followed by the read the window draws: about 0.4 sorts, held under one, where reading the list again before and after each change, as the rule first did, cost several. `date.reschedule` ends on return from the controller action, before animation settles. |
| Popover open | 60 ms | `NativeEvidenceTests.testSubtaskRowsInTodayAndAPage` (notes box, opt-in) | `popover.open`, `notes.open` | The date popover's interval closes in `AppController.didPresentDatePopover()` from view appearance, with no asserting test; the notes box's closes in `AppController.didPresentNotes()`, and the evidence opens it with `Cmd-I` on a subtask, which opens its task's notes, and asserts under 60 ms; neither is a painted-frame assertion. |
| Midnight transition, 500 carried tasks | 220 ms | `PerformanceBudgetTests.testTheMidnightTransitionAtFiveHundredCarriedTasksIsWithinBudget` | `boundary.roll` | Tests assert apply and undo model work; `boundary.roll` instruments command apply only, not undo or animation. |
| Drag frame time, 1,000 tasks | 8 ms | `ListLayoutTests.testADragStepAtFiveThousandRowsIsABinarySearch`, `testADragsStartAtFiveThousandTasksCostsAFewSorts` (partial) | - | The first bounds the work one pointer event does to find where the block lands, at 5,000 rows: a binary search among places found once at drag start, about a nine-hundredth of one walk of them in a debug build, held under a twentieth. The second bounds that start at 5,000 tasks, the store's rule for where a drop lands and the places it offers, relative to a sort of the same tasks: about 1 sort in Today and 3.4 in the Inbox, which shows every task, held under 5. Neither times the frame the list then draws; no drag signpost is implemented. |
| Scroll through 5,000 tasks | 120 fps | `PerformanceBudgetTests.testTheWholeListReadAtFiveThousandTasksFitsInAFrame`, `testTheTodayLensAtFiveThousandTasksFitsInAFrame`, `testTheInboxAtFiveThousandTasksFitsInAFrame`, `testTheInboxsDaysAtFiveThousandTasksFitInAFrame`, `testTheSidebarsPagesAtFiveThousandTasksFitInAFrame`, `testAListWithManySubtasksAtFiveThousandTasksFitsInAFrame` (partial) | - | Tests bound the model read relative to a sort of the same rows, not 120 fps (8.3 ms/frame): the day sections, the Today view with its open count, the Inbox with its count, over undated tasks and over dated ones, the sidebar's pages, and a page of 1,250 tasks with three subtasks each under them, about 0.3 sorts, its subtasks found through the step index rather than a walk of every task; no scroll signpost is implemented. |
| Resident memory, 5,000 tasks | 70 MB | `NativeEvidenceTests.testResidentMemory*` (opt-in, measures; asserts only that the list draws what is on screen) | - | Measured in the test process, not the app: about 59 to 68 MB peak with every list drawn, the Inbox included, varying by up to 9 MB from run to run, within the budget Joseph raised from 60 MB on 2026-10-22; almost all of it is SwiftUI drawing each list the first time, and keeping a page's history costs at most a few MB (see [Resident memory](#resident-memory)); a manual observation of the app before the sidebar was 35 MB. |
| Idle CPU, window open and focused | 0.0 % | - | - | Neither an asserting test nor a signpost is implemented. Historical manual observation: 0.0 %. |
| Importing 1,000 changes from the other Mac into 5,000 tasks (sync plan, check 10) | one change to `tasks`, a few sorts | `PerformanceBudgetTests.testImportingAThousandRemoteChangesIntoFiveThousandTasksIsOneChangeAndAFewSorts` | - | Counts the changes the list observes (exactly one) and bounds the cost relative to a sort of the same rows: about 5.7, held under 9. Sync's file work is checked off the main thread by `SyncSafetyTests.testFileWorkIsOffTheMainActor`. |
| The Study view at 5,000 sessions ([Study Timer](plans/2026-10-21-study-timer.md), Done means 7) | a few sorts of the sessions | `PerformanceBudgetTests.testTheStudyViewsTotalsAtFiveThousandSessionsCostAFewSorts`, `testTheWeekGraphicAtFiveThousandSessionsCostsAFewSorts`, `testReadingTheRunningSessionAmongFiveThousandSessionsWalksNone`, `StudyViewTests.testTheStudyViewsReadsAtFiveThousandSessionsCostAFewSorts` | - | Bound relative to a sort of the sessions by start, as the task reads are: the four totals, time by class, a page's week and a day's sessions cost about 0.4 sorts, held under 1.5; the week graphic about 0.04, held under 0.5, since only the week's own sessions meet the calendar; ten reads of the running session cost less than one walk of the sessions. Everything the Study view reads to draw itself, a session running, with each class's name and colour and each block's, costs about 0.3 sorts, held under 2. |
| The study timer's once-a-second beat ([Study Timer](plans/2026-10-21-study-timer.md), Done means 7) | redraws only the menu bar item and the live times, the running clocks once a second and the times to the minute once a minute, never the list | `MenuBarTimerTests.testTheLabelTicksOnceASecondWithoutRedrawingTheWindow`, `StudyTimerWindowTests.testTheLiveTimeRedrawsItselfAndNeverTheList`, `StudyViewTests.testOnlyTheLiveTimesRedrawWithTheClock`, `testNothingRedrawsWithTheClockWhileIdle` | - | Over a simulated minute on an injected clock the label changes 60 times, once a second with none skipped, while the production window mounted beside it, on Today, takes a layout pass only on the two beats where the sidebar's Study row changes what it says, `<1m` and then `1m`, which is how SwiftUI redraws it. In the Study view over a minute of beats, `RedrawProbe` counts the running row's clock 60 times, the totals, the classes and the headers' totals once, and the day list and the week graphic's grid never; while the timer is idle nothing beats and nothing redraws. On a page whose session runs, a window keeping to the beat lays out with every beat, for its header's clock, while a second window on the same page and store, keeping to a ticker that never beats, takes no layout pass, so a beat writes nothing the list reads. Each test ends by showing a change the still window reads does lay it out. Nothing beats while the timer is idle. |

## How the timing tests are written

They time work on a monotonic `ContinuousClock` while the store's own clock stays pinned, so no test reads the wall clock for its logic and none sleeps.
They run unoptimised, which is the pessimistic case: the shipped binary is built with `swift build -c release`.

Two of them, the 5,000-task reads, are not bounded in milliseconds at all.
Debug measures about 5 ms against roughly 1 ms in release, so asserting 8.3 ms would be asserting the machine's mood rather than the code's shape.
Worse, the CI runner is a shared Mac: when its performance cores are busy the whole test process can run several times slower for its entire life, which pushed the day layout's read from 5 ms to 35 ms with no change to the code.
So each read is timed against a full sort of the same 5,000 rows, alternately in the same process, and bounded in sorts: the fastest of nine rounds of each, so a preempted round drops out.
What it asserts is the shape - one pass over the array, not one pass per section, which is the difference between about 1 ms and the 232 ms the naive read cost.
The day sections' read costs about 1.2 sorts and is held under 3.
The Today view's read with its open count costs about 1 and is held under 3: the lens classifies every task with a few date comparisons, and only the rows it shows are sorted, the carried ones bucketed by the day they were planned for with one `Calendar` call per distinct day.
The Inbox's read over 5,000 dated tasks, Today's rows by the lens and the rest by day and month, costs about 1.2 and is held under 3: one walk, then a sort of each group.
Its read with its sidebar count, over 2,500 undated tasks among the 5,000, a tenth of them ticked off, costs about 0.5 and is held under 3 as well.
The sidebar's pages cost about half a sort and are held under 2; their tags come from the store's tag index, read once per change, as the old tag bar's did.

## Resident memory

Pages keep every task ticked off in them, so a year and a half of use can hold all 5,000 tasks in memory where the seven-day rule used to hold about a thousand.
Measured on 2026-10-22 by `NativeEvidenceTests.testResidentMemory*`, which open a real database of 5,000 tasks, as the app does at launch, and draw the production window, sidebar shown, over the Inbox it opens on, Today, a page and a search matching every task.
Of the 1,000 open tasks, one in six has no date and no tag, so the Inbox holds 167 of them.
Each case runs twice in fresh processes: the first writes its database, the second measures, so writing 5,000 rows never inflates the reading.
The figure is `task_vm_info.phys_footprint`, what Activity Monitor shows as Memory, of the whole test process.
Each cell gives two rounds of seeding and measuring, at the same commit.

| Case | Tasks in memory | Store loaded | The Inbox drawn at launch | Peak, every list drawn |
|---|---|---|---|---|
| The window over no tasks | 0 | 10.3, 10.0 MB | 20.7, 20.5 MB | 22.6, 22.0 MB |
| 5,000 tasks, 4,000 ticked off with no tag (hidden after seven days, as before pages) | 1,056 | 15.1, 18.3 MB | 40.8, 43.1 MB | 58.8, 60.6 MB |
| 5,000 tasks, every one ticked off carrying a tag (all held) | 5,000 | 19.3, 16.8 MB | 45.4, 48.4 MB | 67.8, 64.8 MB |

Before [Two Lists](plans/2026-10-22-two-lists-and-quick-study.md) slice 2, with Scheduled drawn as well and Today at launch, the same cases peaked at 68.8 MB and at 70.0 to 75.3 MB.
A verifier's runs at 21c883d, before the Inbox was drawn, measured peaks of 68.9 MB and 78.5 MB for the last two cases.
The first measurement, on 2026-10-17, read about 67 MB for both.
So the peak is now anywhere from about 59 to 68 MB depending on the run, and no single figure should be read closer than that.

The same harness on `main` at c65e0ef, one list and no sidebar at 420 pt wide, over the 1,056-task case: 15.8 MB loaded, 37.7 MB drawn, 38.5 MB with a filter matching every task.

What this says:

- Holding a page's whole history costs at most a few MB at 5,000 tasks, less than the run-to-run noise of the peak, which reaches 6 MB on the same case.
- The list stays lazy: between about 270 and 350 views exist whatever the list's length.
- The first list drawn after the one at launch that differs in its rows costs SwiftUI about 11 to 12 MB (a page here; Today shares most of the Inbox's rows over these tasks and costs under 1 MB), and each list after it a few MB more; the footprint keeps its high-water mark: switching back and forth adds a MB or two a round and then levels off.
- So the peak of about 59 to 68 MB once the Inbox, Today and a page have all been drawn, with or without page history, is within the 70 MB budget, by about 2 MB at the worst run measured; with Scheduled gone there is one list fewer to draw.
  That is the cost of the sidebar's several lists, not of pages keeping their history.
- The budget was 60 MB, which these runs met or missed by up to about 8 MB; on 2026-10-22 Joseph chose to raise it to 70 MB ("Raise target to 70 MB") rather than spend a slice on cutting what SwiftUI keeps per list.
  The run-to-run noise, up to 9 MB, is wider than the margin, so a run over 70 MB is not by itself a regression; a peak that stays over it is.

The app's own footprint has not been measured on this branch: it can only be read from the app, and no build is installed before Joseph's verdict.

## Reading the signposts

```
xcrun xctrace record --template 'os_signpost' --launch -- /Applications/Tick.app
```

All intervals are on the subsystem `com.josephchen.tick`, category `signposts`.
