# Known issues

## Decided by Joseph

On 2026-10-22 Joseph kept three defaults that had been open for him ("Keep all three"):

- No Date, from `X`, the menus or the date popover, takes away both the day and the deadline.
- `Cmd-W` and the close button hide Tick's window and leave it running, so the study timer keeps going in the menu bar; only `Cmd-Q` quits.
- `Cmd-Delete` deletes the picked study session, as it deletes a selected task.

## Unverified against the spec

- Performance coverage and its measurement limits are tracked in [performance-contract.md](performance-contract.md).
- Dark mode has not been checked against the visual spec by a human, though `NativeEvidenceTests` does capture a dark snapshot.
- Drag-to-reorder, edge autoscroll, the date popover's placement, and the filtered state have not been exercised interactively.
- Resident memory at 5,000 tasks is about 59 to 68 MB once the Inbox, Today and a page have all been drawn, varying by up to 9 MB from run to run, within the 70 MB budget Joseph set on 2026-10-22 but by less than that noise; almost all of it is SwiftUI drawing each list the first time, not pages keeping their history.
  See [Resident memory](performance-contract.md#resident-memory).
- The Today view, pages, subtasks and deadlines are covered by tests and by `NativeEvidenceTests` snapshots, but no one has used them by hand yet; that is `Tick Preview.app`'s job before they ship.

## Ticked-off tasks fade away, open before it ships

A ticked-off task now fades out of every list and nothing on screen offers it back, only `Cmd-Z` ([Two Lists and Quick Study](plans/2026-10-22-two-lists-and-quick-study.md), slice 1).
It is covered by tests, frame by frame in a mounted window, and by `NativeEvidenceTests` frames, but no one has ticked off a task by hand in this build yet; that is Joseph's verdict on `Tick Preview.app`.

- A tick now takes about 0.4 s in all: the row fades whole in 0.25 s, then the rows below close up in 0.2 s; Joseph should say whether the pause before they move reads as smooth or slow.
- A date key or a nudge that takes the selected row out of the list on screen now moves the selection to the row that takes its place, so a second press acts on that row rather than on the one that left; before, it acted on a row no longer shown.
- A page whose tasks are all ticked off stays in the sidebar, saying `Nothing left to do`, until Delete Page: tagged completed rows are never hidden from memory, so their tag keeps the page, as before.
- Reduce Motion is read from SwiftUI's environment; the tests set it through the environment's underscored `_accessibilityReduceMotion`, since the public value is read-only, and no one has watched a tick with the system setting on.
- SwiftUI asks the fading row's transition for its body on its render thread only in some windows: the evidence run's two windows do and crashed until it was `nonisolated`, while the regular tests' windows never do, so the regular suite holds the `nonisolated` at compile time rather than by drawing.

## Two lists, open before it ships

The sidebar's lists are now the Inbox, everything still to do by day, and Today, only what is for today; Scheduled is gone ([Two Lists and Quick Study](plans/2026-10-22-two-lists-and-quick-study.md), slice 2).
It is covered by tests and `NativeEvidenceTests` snapshots, light and dark, but no one has used it by hand in this build yet; that is Joseph's verdict on `Tick Preview.app`.

- Tick now opens on the Inbox whatever list was on screen at the last quit, and `Cmd-1` is the Inbox, `Cmd-2` Today and `Cmd-3` Study, so fingers used to `Cmd-1` for Today will land in the Inbox.
- A deadline joins Today only on its day; before that its row waits under the deadline's day in the Inbox with its countdown box from three days out, and Joseph should say whether that is warning enough.
- Text with no date words typed into Today lands on today; typed into the Inbox or a page it has no date and goes under the Inbox's No date, and the Study view has no capture bar.
- A drag's start in the Inbox at 5,000 tasks costs about 3.4 sorts against a bound of 5, more than in Today because the Inbox shows every task; see [performance-contract.md](performance-contract.md).

## The subtask `+` at the right edge, open before it ships

The `+` that adds a subtask now sits in a slot of its own after the date column on every task's row, and the title's fade under it is gone ([One Clock](plans/2026-10-22-one-clock.md), slice 1).
It is covered by tests in a mounted window and by `NativeEvidenceTests` frames of every kind of row hovered, light and dark, but no one has hovered a row by hand in this build yet; that is Joseph's verdict on `Tick Preview.app`.

- Every task's row keeps the `+`'s 24 pt slot whether or not it shows, and since build 98 that slot ends 10 pt further in, so at the 420 pt minimum width a title has 34 pt less room before it truncates than in build 90.
  There the most crowded row, a long title with two tags, notes and a three-digit badge, keeps about 90 pt of title, `write up the c…` in the evidence, and a test holds it to at least 80 pt with nothing touching; a third tag would take that down further, and Joseph should say whether tags should give way first.
- While a list scrolls, macOS draws its overlay scroller 2 to 9 pt from the window's right edge; since build 98 the `+`'s box ends 22 pt from it, clear of the scroller's whole frame, which a test holds, and the slot costs a title 10 pt more room than before at the narrowest window.

## The study timer, open before it ships

The [Study Timer](plans/2026-10-21-study-timer.md) is built and covered by tests and `NativeEvidenceTests` snapshots, but no one has timed real study with it yet; that is Joseph's verdict on `Tick Preview.app`.

- Closing the window leaves Tick running in the Dock and the menu bar, and a Dock click opens it again through `applicationShouldHandleReopen`, but neither has been seen in a real Tick bundle.
  It rests on a throwaway SwiftUI app with the same delegate, on macOS 15.1, since no Tick may be launched while it is built, and the reopen has no unit test, as its only path opens the real environment's window.
- While a session runs, Tick holds a `userInitiatedAllowingIdleSystemSleep` process activity so macOS neither naps it nor gathers its beat with its window closed.
  Tests hold that the activity is taken and let go exactly when it should be, through an injected `TimerActivity`, but App Nap itself has not been watched in a real bundle with the window closed.
- A session's start and end reach the other Mac as two lines in one append, so a pull reads them together; should iCloud deliver only part of the file, a pull can show one Mac's start with the other Mac's end for a moment, marked `times conflict` when that end comes first, until the next pull reads the rest and both Macs converge.
  No test reads a session's start without its end from a half-delivered file: `SyncSafetyTests` holds back a half-written line until it is complete, and `SessionSyncTests` lists and fixes a session whose times conflict arriving from sync, but the two have not been seen together.
- When the Mac's clock is set while a session runs, the timer moves the session's start here and sends it with the session's next Stop or edit of its times; until then the other Mac shows the start it last heard, and its totals for that session are off by as much as the clock moved.
- An undo or a redo kept from before the Mac's clock was set puts back the start it saw, so undoing a Stop made before the clock was set, or redoing a Start, can bring back a start off by as much as the clock moved; the session editor fixes the record.
- A session left running with no Mac timing it, as when the other Mac undoes the delete of a session after this Mac's timer has moved on, is never ended by itself: it is marked in its day's list, and Set End in its editor gives it an end.
  The other Mac cannot tell such a session from one the first Mac is timing, and shows it as `Running on another Mac`.
- The clock's class picker, a popover, takes its keys in a test window with real key events, but has not been opened in a real bundle, where Joseph should check that `Cmd-K` and a click both hand its find field the keyboard at once.
- The preview's menu bar item idles as `clock.badge`, which reads a little like a notification dot; Joseph should say whether it is the mark he wants.
- A timer's `Glass` sound and its notification at zero have not been heard or seen in a real bundle.
  Tests hold when they come and what the notification says through an injected notifier and sound, and never post a real one; the system's notifications exist only for a Tick running from its bundle, so a build run any other way says nothing.
- A timer reaching zero takes every study timer step off the undo stacks, its own run's and every earlier run's Start and Stop, and every edit, Set End or delete of a session made while it ran, so none of them can be undone or redone after it; task edits and fixes to sessions already ended keep their undo.
- The menu bar's `Open Study…` asks the scene to open Tick's window again when it is closed, and a test holds that, its environment's window closed, it asks and shows the Study view, but SwiftUI's `openWindow` itself runs only in a running app, so the window coming back is for Joseph to see in `Tick Preview.app`.
- Format 3 stops a Mac still on format 2: once this ships, Joseph's MacBook Air says "Update Tick on this Mac to sync." until it updates, as it did for format 2.
- Format 3 and the `study_session` table lost a session's kind in place, since neither has shipped, so a preview database an earlier build of this branch wrote still has a `kind` column this build cannot fill.
  This build refuses such a database at launch and writes nothing to it: the window says `Task storage is unavailable` and why, and editing is disabled.
  `Tick Preview.app` must therefore be reseeded with `--seed --fresh` before this build opens it, as [One Clock](plans/2026-10-22-one-clock.md) slice 5 does, and an earlier preview's format 3 lines naming `kind` stop this build reading them.

## Console warnings left alone

Found by the stress test of `Tick Preview.app` on 2026-10-27, and left alone on purpose.

- The first time the class picker opens, AppKit logs one warning that `layoutSubtreeIfNeeded` was called while its popover was resizing to fit its list.
  It comes from AppKit's own sizing of the popover, not from Tick's code, and the picker draws and takes its keys correctly, so it is harmless.
- A synthetic burst of 80 keys logs CoreFoundation's warning that notifications are being posted too fast.
  Each key posts about 190 AppKit notifications, the same however long the list is, so the warning measures the burst's speed rather than Tick doing more work per key, and real typing is far slower.

## Fixed

### Return on a row opened its title with nothing holding the keyboard

Found by driving `Tick Preview.app` with real key presses on 2026-10-25.
`Return` on a selected row showed its title for editing, but the field never took the keyboard: typing, `Return` and `Esc` all went nowhere until a click or a menu key moved the focus.
The list wrote `false` to its `@FocusState` as the edit began, and SwiftUI carried that out after the title field had taken the keyboard, taking it back off the field.
Fixed in `RootView.swift`: the list only ever claims the keyboard, and a field that comes up takes it by itself, as the subtask add row already did.
Covered by `RootKeyboardTests.testReturnOnARowHandsTheKeyboardToItsTitle`, which presses the keys in the window's real contents and fails without the fix.

### The class picker drew `Find a class` behind what was typed

The find field took the keyboard as it joined the popover's window, before the popover was presented; presenting it ended that edit without removing its field editor, and the next claim added a second editor over the first, which kept drawing the placeholder.
Fixed in `CaptureField.swift`: a field in a window not yet on screen claims the keyboard on the next turn, whether it joined the window or was updated in it.
Covered by `StudyClockTests.testThePickersFindFieldDrawsOnlyWhatIsTyped`, which fails without the fix.

### Every tick in a scrolled list logged "Modifying state during view update"

When a tick shortened a list scrolled to its end, AppKit moved the clip view inside SwiftUI's layout, and the scroll observer cleared the hovered row from there; SwiftUI logged a runtime fault on every such tick.
Fixed in `TaskListView.swift`: the list hears of a scroll on the next turn, once per burst (`ListScrollControllerTests`).

### Undoing ticks could push the selected row out of view

Rows coming back above the selected row pushed it below the visible part of the list, where `Space` would tick off a row nobody could see.
The list now keeps the selection in view when ticked rows come back, if it was in view before (`TickAwayTests.testRowsComingBackAboveTheSelectionKeepItInView`).
A list scrolled away from its selection stays where it is, as when the other Mac undoes its ticks (`testRowsComingBackLeaveTheListWhereItWasScrolledTo`).

### A long title being edited ran up to the checkbox and the badge

A title too long for its row scrolls as it is edited, and the text field scrolled it in a box 4 pt wider than the title's place at each end, so the text came within 3 pt of the checkbox and 2 pt of the badge.
Fixed in `TaskRowView.swift` and `SubtaskRowView.swift`: the field ends 4 pt short of the title's place and is clipped to it, so the text scrolls only where the title is drawn and the caret at its end stays in view.
The clip reaches half a caret (1 pt) past the place each way, since macOS draws the caret 2 pt wide centred on the gap between letters; measured on screen, a caret before the first letter was otherwise cut to half its width.
Covered by `DoubleClickEditTests.testATitleBeingEditedStaysInTheTitlesPlace`, which fails without the fix.

### Every key after closing the date popover or the notes box went nowhere

Found by driving `Tick Preview.app` with real key presses on 2026-10-27.
After `Esc` closed the date popover (`D`) or the notes box (`Cmd-I`), the arrows, `D` and every other list key did nothing, and switching lists did not bring them back; only a click did.
The popover had the keyboard while open and nothing gave it back, since the focus machine never left browsing.
Fixed in `AppCommands.swift` and `RootView.swift`: closing either asks the list to take the keyboard back, as the class picker already did, and the list lets go and takes it again on the next turn, because the notes box takes the keyboard without SwiftUI hearing of it.
Covered by `RootKeyboardTests.testEscInTheDatePopoverGivesTheListTheKeyboard` and `testEscInTheNotesBoxGivesTheListTheKeyboard`, which fail without the fix.

### The arrows did nothing in the date popover

Found by driving `Tick Preview.app` with real key presses on 2026-11-25.
In the date popover every arrow key was ignored, so `Return` chose whatever the popover had opened on.
A real arrow press carries the numeric-pad and function flags, and the popover took them for held modifiers.
Fixed in `DatePopover.swift`: it reads the modifiers through `KeyChord`, as the list does.
Covered by `RootKeyboardTests.testTheArrowsWalkARowsDatePopover`, whose `press` sends arrows with those flags.

### A long line typed fast into the capture bar hid its own end

Found by driving `Tick Preview.app` with real key presses on 2026-10-27.
A fast burst of keys changes the capture chip over and over, and each change narrows the field; AppKit cut the text being typed back to the field's width at every change and let it out again only at the next key.
After the last key the end of the line and the caret were hidden behind the chip, though nothing typed was lost.
Fixed in `CaptureField.swift`: the field refits its text and scrolls to the caret whenever it changes width while being typed in.
Covered by `CaptureFocusHandoffTests.testALongLineKeepsItsEndInViewAsTheFieldNarrows`, which fails without the fix.

### Typing from the list lost the first letter

Typing a task while the list had focus swallowed the first letter, so `zebra task tomorrow` was committed as `ebra task`.
Typing with the capture field already focused was unaffected.

Fixed in `CaptureField.swift` by collapsing the field editor's selection to the end of the text when the field is handed the keyboard.
Covered by `Tests/TickAppTests/CaptureFocusHandoffTests.swift`, which mounts the real view tree in a real `NSWindow` and fails without the fix.

**The cause was not what this file previously recorded, and the correction is worth keeping.**

The earlier entry claimed the field never received the seeded letter and never held the keyboard, and blamed a race between SwiftUI's `@FocusState` and AppKit's first responder.
Two assertions in the new test disprove that: after the handoff the field does hold the keyboard, and its `stringValue` is already `z`.

The real cause was one step further on.
`makeFirstResponder` installs the field editor with the whole string **selected**.
That is correct when a user tabs into a field and wrong when the field has just been seeded programmatically, because the next keystroke replaces the selection instead of extending it.
So the letter arrived, and was then typed over.

Two things made the wrong diagnosis look right at the time.
A stale `Tick.app` left behind in a `.claude/worktrees/` directory was being resolved by LaunchServices ahead of the installed bundle, so the first two attempted fixes were never actually under test.
`log` is also a zsh builtin, which silently swallowed the first attempts to read the app's own diagnostics.

The lesson worth keeping: confirm which binary is running before concluding a fix does not work, and reach for a mounted-view test before a third hypothesis.
`NativeEvidenceTests` could not catch this because its surface omitted the window's `.focused` and `.onKeyPress` wiring (now in `RootContent`) and calls `makeFirstResponder` by hand, skipping the transition under test.
