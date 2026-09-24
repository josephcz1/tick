# Performance contract coverage

The spec asks that each budget in its performance table "becomes an XCTest with a recorded baseline plus an `os_signpost`".
This file records the asserting tests and signposts actually present in Sources and Tests, including their measurement limits.

Two things in the spec's sentence cannot be taken literally here.
A recorded baseline is an Xcode project feature: it lives in an `.xcbaseline` bundle next to a scheme, and this is a Swift Package with no project and no scheme, so `swift test` has nowhere to record one.
And a budget whose end is "on screen" cannot be decided by a unit test at all, because there is no window in the test bundle.
Four budget rows have asserting tests for model or parser work; the midnight row also tests undo. Six rows have real `os_signpost` intervals in Sources. These sets overlap: launch, capture commit, and popover opening have signposts but no asserting test; scrolling has only a partial model-read test. Drag frame time, resident memory, and idle CPU have neither asserting tests nor signposts. The six rows without asserting tests are therefore not all “signpost only.”

No budget has a recorded XCTest baseline. Historical manual observations in `renderer-notes.md` are not automated coverage, and timing model work does not assert a painted-frame budget.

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
| Scroll through 5,000 tasks | 120 fps | `PerformanceBudgetTests.testTheWholeListReadAtFiveThousandTasksFitsInAFrame` (partial) | - | Test asserts a 25 ms model-read bound, not 120 fps (8.3 ms/frame). No scroll signpost is implemented. |
| Resident memory, 5,000 tasks | 60 MB | - | - | Neither an asserting test nor a signpost is implemented. Historical manual observation: 35 MB. |
| Idle CPU, window open and focused | 0.0 % | - | - | Neither an asserting test nor a signpost is implemented. Historical manual observation: 0.0 %. |

## How the timing tests are written

They time work on a monotonic `ContinuousClock` while the store's own clock stays pinned, so no test reads the wall clock for its logic and none sleeps.
They run unoptimised, which is the pessimistic case: the shipped binary is built with `swift build -c release`.

One of them, the 5,000-task read, is deliberately given a looser bound than its spec row.
Debug measures about 4.6 ms against roughly 1 ms in release, so asserting 8.3 ms would be asserting the machine's mood rather than the code's shape.
What it does assert is the shape - one pass over the array, not one pass per section, which is the difference between about 1 ms and the 232 ms the naive read cost.

## Reading the signposts

```
xcrun xctrace record --template 'os_signpost' --launch -- ~/Applications/Tick.app
```

All intervals are on the subsystem `com.josephchen.tick`, category `signposts`.
