# Performance contract coverage

The spec asks that each budget in its performance table "becomes an XCTest with a recorded baseline plus an `os_signpost`".
This file says, honestly, which half of that each row has and why.

Two things in the spec's sentence cannot be taken literally here.
A recorded baseline is an Xcode project feature: it lives in an `.xcbaseline` bundle next to a scheme, and this is a Swift Package with no project and no scheme, so `swift test` has nowhere to record one.
And a budget whose end is "on screen" cannot be decided by a unit test at all, because there is no window in the test bundle.
Where a budget is decidable without a pointer it is an asserting `XCTest`; where it is not, it is an `os_signpost` interval that Instruments can measure against the running app, and the numbers that have actually been taken are in `renderer-notes.md`.

## The table

| Budget | Spec | Asserting test | Signpost | Notes |
|---|---|---|---|---|
| Cold launch to first painted frame | 250 ms | - | `launch.firstFrame` | Opened in `AppEnvironment.init`, closed by `RootView.onAppear`. Observed 207-219 ms. |
| Keystroke to updated parse chip | 4 ms | `DueDateParserTests.testWorstCaseParseIsUnderFourMilliseconds` | `capture.parse` | The worst case is the 300-character input that matches nothing, because only then does the `NSDataDetector` pass run. |
| Return to new row on screen | 16 ms | - | `capture.commit` | The commit is timed; the frame it lands in needs a window. |
| Date key to row settled in its new section | 180 ms | `PerformanceBudgetTests.testADateKeyToTheRowSettledInItsNewSectionIsWithinBudget` | `date.reschedule` | The test times the `Reschedule` plus the list's whole read, at 1,000 tasks. |
| Popover open | 60 ms | - | `popover.open` | Closed by `AppController.didPresentDatePopover()`. |
| Midnight transition, 500 carried tasks | 220 ms | `PerformanceBudgetTests.testTheMidnightTransitionAtFiveHundredCarriedTasksIsWithinBudget` | `boundary.roll` | The undo of the same command is held to the same budget. |
| Drag frame time, 1,000 tasks | 8 ms | - | - | Needs a pointer. See `renderer-notes.md`. |
| Scroll through 5,000 tasks | 120 fps | `PerformanceBudgetTests.testTheWholeListReadAtFiveThousandTasksFitsInAFrame` (partial) | - | The frame needs a window; the read each frame is built from does not, and that is what the test holds. |
| Resident memory, 5,000 tasks | 60 MB | - | - | Measured in the running app: 35 MB. |
| Idle CPU, window open and focused | 0.0 % | - | - | Measured in the running app: 0.0 %. Three notifications and no timer is the mechanism. |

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
