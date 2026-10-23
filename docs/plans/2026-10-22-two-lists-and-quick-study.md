# Two Lists and Quick Study

Status: Built; awaiting Joseph's verdict on the preview.
Revises [Simpler Today and Pages](2026-10-21-simpler-today-and-pages.md) and [Study Timer](2026-10-21-study-timer.md), both built and unshipped, after Joseph tried the integrated preview (build 80).

## Goal

Joseph found Today, Inbox, Scheduled and Study "a couple different layers of abstraction".
Make Tick two task lists and a study clock:

- **Inbox is everything.**
  It is what opens when Tick starts, the capture field ready, and it shows every open task in one list ordered by day: today, tomorrow, each day after, and the tasks with no date at the bottom.
- **Today is only today.**
- **A ticked task fades away.**
  In his words: "realistically if I made a mistake I will just go in and type a task again so we don't need the whole animation ... it can just disappear very smoothly."
- **Study is a classic stopwatch, with an optional countdown timer,** that starts in two or three seconds: pick the class, Homework or Study, stopwatch or a timer length, go.

Decisions Joseph made (2026-10-22), which this plan must not reopen:

- The sidebar is Inbox, Today, Study, then the pages; Scheduled goes.
- Inbox holds every open task, tagged or not, dated or not.
- Tags, pages (one per tag), subtasks as indented rows, and the hover `+` stay as they are.
- A ticked task disappears smoothly; nothing slides down and no Done section piles up.
- Study offers a stopwatch and a countdown timer, quick to start, with a classic timer look.

Choices he was offered with a recommendation and said "Go" to, so they hold:

1. A deadline shows in Today only on its day (or once missed), not three days early; the Inbox already shows it coming.
2. Typing a task with no date words while Today is on screen puts it on today; in the Inbox it has no date; in a page it carries the page's tag and no date.
3. A countdown timer stops and logs at zero; it does not count overtime.

## Non-goals

- Shipping: no PR, no merge to `main`, no install over `/Applications/Tick.app`, no publish to the other Mac.
- A history of done tasks, a Done list, a Clear Done command, or a way to browse what was ticked off.
  `Cmd-Z` still undoes a tick, as any command; nothing on screen advertises it.
- Any sync format change: the countdown is this Mac's alone, and sessions stay exactly as format 3 writes them.
- Any change to how dates are read from words, the date popover, tags, pages, subtasks or the session editor.
- New statistics on the Study view.

## Proposed details

These follow from Joseph's decisions; he can change any of them at review.

### The sidebar and the keys

- Top to bottom: Inbox (a tray) with its open count, Today (a star or the calendar's day) with its open count, Study (a timer) with today's study time, then "Pages" and the pages, then New Page, then the sync line.
- `Cmd-1` Inbox, `Cmd-2` Today, `Cmd-3` Study, `Cmd-4` to `Cmd-9` the first six pages, as now.
- Tick always opens on the Inbox with the capture field holding the keyboard, whatever was on screen at the last quit.
  Quick Capture shows the Inbox, as now.

### The Inbox

One list, every open task that is not a subtask, grouped top to bottom:

1. **Today**: exactly the rows the Today view shows, in its order.
2. **Tomorrow**, then one group per day through seven days out, each by hand, as Scheduled's day groups are now.
3. One group per month after that, as Scheduled's months are now, folding past 15 rows.
4. **No date**: every open task with no day and no deadline, tagged or not, in the order they were added (newest last), as the Inbox's rows are now.

A task with a deadline and no day sits under its deadline's day, with its `due` badge, as in Scheduled now.
Empty groups are left out.
A tagged task shows its coloured tag as everywhere.
The capture field's placeholder is `Add a task…`.

Dragging in the Inbox:

- Within a group reorders, as now.
- Under another day's or month's header gives it that group's date, by the rule Scheduled's drops follow now (`TaskStore.dropRule`), and under Today's header the rule Today's drops follow now.
- Under No date's header clears its day and its deadline, as the date popover's No Date does, in one undo step with the move.
- `DropRule` stays the single source of truth for every drop, and its sweep test covers every Inbox group.

### Today

- Open tasks that are not subtasks and that are planned for today, carried from an earlier day (with the carry badge), or have a deadline today or missed.
- Ordered as now: deadline rows, carried rows, today's rows.
  `Lens.deadlineLeadDays` becomes 0.
- The Dock badge keeps counting what Today shows.
- A capture with no date words lands on today.

### Ticking off

- Ticking a task, by its circle, `Space`, or ticking its last open subtask, fades its row out over about 0.25 s (`easeOut`), and the rows below close the gap with the same animation; then it is gone from every list.
  Its subtasks go with it.
- Ticking a subtask fades that subtask's row out the same way.
- No list shows a ticked task or subtask: the completed-today group, the Done sections, their `Clear` buttons, `Task ▸ Clear Done`, the struck-through ticked row, and the search's Done group all go.
- Unticking stays reachable only through undo: `Cmd-Z` puts the row back where it was.
- Completed rows stay on disk and keep syncing as now; `DayBoundary`'s hiding of old completed rows is unchanged.
- With Reduce Motion on, the row goes at once.

### Study: the quick start card

The Study view's top becomes one card with a classic clock, and the totals, classes, kind bar, week graphic and day list sit below it, unchanged.
The capture bar is hidden on the Study view; the footer stays.

```
   #chem   #history   #bio   No class        ← the pages, last used picked
   ( Homework )  Study
   ( Stopwatch )  Timer   25m  45m  1h  2h  [   ]   ← lengths only for Timer
                 0:00:00                      ← large, monospaced digits
                [ Start ]
```

- **Ready in two seconds.**
  The card remembers the last class, kind, mode and length on this Mac (`SessionState`), so opening Study and pressing `Return` starts.
  Each choice is one click; the custom length field reads `50`, `50m`, `1h 15m` and `1:15`.
- **Running.**
  The digits count up for a stopwatch and down for a timer, with Pause (or `Space`) and Stop.
  Pause and Resume work as the timer's Pause and Resume do now (a session per stretch, the break kept on this Mac), and the stopwatch's digits show the run's total, holding still on a break.
  A timer's length counts only time worked, so a break does not use it up.
  While a run is going its class, kind and length show as text, not chips, and cannot change.
- **Zero.**
  When a timer reaches zero its session ends at the exact instant it reached zero, even if the Mac slept through it, then Tick plays the system's `Glass` sound and posts a notification, `45 min of Chem homework done`, when notifications are allowed, asking the first time a timer starts.
  The card then shows `Done` with its digits at `0:00:00` until the next start.
- **Keys.**
  `Shift-Cmd-T` from anywhere: when nothing runs, shows the Study view with the card ready (`Return` then starts); when a run is going, pauses or resumes it, as now.
- **Elsewhere.**
  A page's play button starts a stopwatch on that class with the last kind, as now.
  The menu bar's clock counts down for a timer and up for a stopwatch.
  The menu bar's idle menu offers first `Start <last setup>` (for example `Start Chem Homework · 45 min`), then the existing Start Study and Start Homework class menus, which start a stopwatch, then `Open Study…`.
- **The countdown is this Mac's alone**: its length and the run's total are kept in `SessionState` beside the break, never synced; the other Mac sees the sessions as now and shows `Running on another Mac`.

## Done means

1. **Gates green**: `bash .build/scratch/gates.sh` (build with no warnings, tests, the release build, `make-app.sh --no-install` and the bundle checks), as in [Today and Pages](2026-10-17-today-and-pages.md#project-gate-facts).
2. **Evidence screenshots** (judge: verifier, then Joseph): light and dark `NativeEvidenceTests` captures of the Inbox with every kind of group, Today, a row mid-fade, the Study card idle, running as a stopwatch, running as a timer, on a break and at `Done`, and the sidebar; opened and judged by the verifier for layout faults.
3. **Behaviour tests** (judge: verifier): every rule under each slice's "Rules to lock in tests" has a test that fails when the rule is broken; the verifier breaks at least six from different slices and shows each failing.
4. **Nothing left behind** (judge: verifier): no code, test, string, menu item or doc line for Scheduled, the Done sections, Clear Done, the completed-today group, or the Study view's capture bar; `grep` receipts.
5. **Sync unchanged** (judge: verifier): the format 1, 2 and 3 fixtures still read, `SyncWire.version` is unchanged, and nothing about the countdown reaches the wire.
6. **Spec updated** (judge: reviewer and verifier): `docs/PLAN.md` and `docs/known-issues.md` describe exactly what ships, and both earlier plans record this revision in their Amendments; Markdown keeps one sentence per line with no em dash.
7. **Joseph's verdict** (judge: Joseph), on the preview.

## Project gate facts

As in [Today and Pages](2026-10-17-today-and-pages.md#project-gate-facts), with these changes:

- The lists track (slices 1 and 2) works on `feat/two-lists` in the main checkout.
- The study track (slices 3 and 4) works on `feat/two-lists-study`, cut from the same commit, in the worktree `.build/worktrees/two-lists-study`, and is merged into `feat/two-lists` before slice 5.
  The study track leaves `Destination`, the sidebar, `Cmd-1` to `Cmd-9` and the list views to the lists track; the lists track leaves `StudyView`, `StudyBoard`, `MenuBarTimer`, `StudyTimer` and the session code to the study track.
  Hiding the capture bar on the Study view is the study track's.
- Run `swift build` and `swift test` from your own checkout only; two tracks share the machine, so expect test runs to take longer, and never treat a timeout as a pass.
- Joseph is using `Tick Preview.app`: never run `./Scripts/make-app.sh --preview`, never quit, relaunch or reseed it, and never touch `~/Library/Application Support/Tick Preview`, until slice 5, for which he has said yes.
- Never run `swift package clean`: it wipes `.build/scratch`, where the gate script lives.
- `NativeEvidenceTests` need `caffeinate -d -u` and `TICK_UI_EVIDENCE_DIR`; read the earlier plans' Learnings before writing a mounted-window or pixel test.
- Commit once per slice, without any co-author line; do not push.

## Slices

### Slice 1: Ticked tasks fade away (lists track)

- A tick fades the row out and it leaves every list, as under "Ticking off", for tasks and subtasks.
- Remove the completed-today group, the Done sections, `Clear`, `Task ▸ Clear Done`, the ticked row's strike-through look, and the search's Done group, with their code, tests and docs.

Rules to lock in tests: no list or search holds a ticked task or subtask; ticking the last open subtask removes the task and its subtasks from every list in one undo step; `Cmd-Z` after a tick puts the row back at its place; the row's fade runs in a mounted window (judged frame by frame, as the drag tests are) and is skipped under Reduce Motion; nothing deletes completed rows from disk.
Evidence: a row mid-fade, and the list after it, light and dark.

### Slice 2: Inbox is everything, Today is today (lists track)

- The Inbox's groups, Today's narrower rule, Scheduled removed, the sidebar order, `Cmd-1` to `Cmd-3`, opening on the Inbox, capture by list, and drops in the Inbox, as under "Proposed details".
- `Destination`'s stored `scheduled` and `upcoming` read as the Inbox.

Rules to lock in tests: every open non-subtask task is in exactly one Inbox group; the Inbox's Today group equals the Today view; a deadline-only task is under its deadline's day in the Inbox and in Today only on that day or once missed; a dateless capture lands on today from Today, with no date from the Inbox, and with the page's tag from a page; launch shows the Inbox with the capture field focused whatever was remembered; the drop sweep over every Inbox group agrees with the store; dropping under No date clears day and deadline in one undo step; `Cmd-1` to `Cmd-3` show Inbox, Today and Study.
Evidence: the Inbox with Today, Tomorrow, a later day, a month and No date, tagged and untagged rows and a subtask; Today; the sidebar; light and dark.

### Slice 3: The quick start card (study track)

- The card, the stopwatch and timer modes, the remembered setup, the run's total, the countdown that ends at exactly zero, the sound and the notification, `Shift-Cmd-T`, and the Study view without its capture bar.

Rules to lock in tests: `Return` on the card starts the remembered setup; a timer's session ends at start plus its remaining length, including when the zero passed while the Mac slept or Tick was not running; a break uses none of a timer's length; the stopwatch's digits hold still on a break and show the run's total; the setup cannot change while a run is going; nothing about the countdown is written to the sync outbox; `Shift-Cmd-T` shows the card when idle and pauses when running; the notification is asked for once and its text names the length, class and kind.
Evidence: the card idle, a running stopwatch, a running timer, a break and `Done`, light and dark.

### Slice 4: The menu bar and the page button (study track)

- The menu bar clock counting down for a timer, `Start <last setup>`, `Open Study…`, and the page play button starting a stopwatch.

Rules to lock in tests: the idle menu's first item starts the remembered setup and names it; the clock shows the remaining time for a timer and the run's total for a stopwatch; a timer reaching zero with the window closed ends its session at zero.
Evidence: the menu, idle and running a timer.

### Slice 5: Hand-off

- Merge the study track into `feat/two-lists`, resolve conflicts, run every gate and the full evidence suite fresh; the verifier judges every "Done means" check.
- Update `docs/PLAN.md`, `docs/known-issues.md`, and both earlier plans' Amendments.
- Install the result as `Tick Preview.app` (Joseph said yes on 2026-10-22): quit Tick Preview, then `./Scripts/make-app.sh --preview`, adding `--seed --fresh` only if this build cannot open the preview's current database, and open it.
- A short "what to try" list.

## Execution protocol

As in [Today and Pages](2026-10-17-today-and-pages.md#execution-protocol): one slice at a time per track, a fresh-context reviewer per slice, the two-failure rule, every gate, and a fresh verifier that judges Done means.

## Amendments

- 2026-10-22, slice 1, the selection: a ticked-off row leaves the list, so when it was the selected row, or held the selected subtask, the selection moves to the row that takes its place, as after `Cmd-Delete`.
  Left where it was, `Space` again would have reopened a row no longer on screen.
- 2026-10-22, slice 1, the checkbox while the row fades: the plan said only that the row fades, and a row fading with an empty circle read as vanishing unticked, so its checkbox fills with the accent and the check for the fade.
- 2026-10-22, slice 1, the header's count: it changes at once, as the footer's does; under the list's animation it cross-faded, drawing the old number and the new over each other mid-fade.
- 2026-10-22, slice 1, sections: `Section.done` is gone with the Done groups, and the store's older sectioned reads (`sectionedTasks()`, `tasks(in:)`) hold only open rows too, so no read anywhere holds a ticked-off task.
- 2026-10-22, slice 1, words: `Task ▸ Toggle Complete` is `Task ▸ Complete`, the row menu always says Complete, and the shortcut guide's `Complete or reopen` says Complete, since nothing on screen reopens a task.
- 2026-10-22, slice 1, subtasks: `Cmd-Up` and `Cmd-Down` on a subtask step past the open subtask above or below it, over any ticked-off one hidden between, since a step among hidden rows looked like nothing happening.
- 2026-10-22, slice 1, the date column: its looks for a ticked-off row (no badge, tertiary date, no red) went with the strike-through, since no row shows one.
- 2026-10-22, slice 1, tests: the drag test of a drop the store refuses now sets a deadline mid-drag, since a row ticked off mid-drag has no row left to glide home to.
- 2026-10-22, slice 1 review, the selection: it moves off a row that leaves the list on screen whatever takes it away, not only a tick here: a date key, an undo, a redo, the day roll and the other Mac's change too, in one rule in the store (`keepingSelectionOnScreen`), which replaced the app's hook for the other Mac's deletes.
  A second date key or nudge therefore acts on the row that took the first one's place.
- 2026-10-22, slice 1 review, the filled checkbox: only a row that leaves because it was ticked off shows it; a row deleted, or left out by a search, fades with its circle as it was.
- 2026-10-22, slice 1 review, what fades: the fade is keyed on ticks alone, so a capture, an add, a subtask added, a delete and an edit animate as they did before slice 1.
- 2026-10-22, slice 1 review, the timing: the ticked-off row fades whole where it is in 0.25 s while the rows below wait, then they close up over its place in 0.2 s, about 0.4 s in all, rather than the plan's "the rows below close the gap with the same animation", since sliding them over it at once read as a wipe; an undone tick parts the rows at once as the row fades in.
- 2026-10-22, slice 1 review, Reduce Motion: with it on, the list's other motion is drawn at once as well, the day roll's included, not only a tick's, since Reduce Motion asks for less motion everywhere.
- 2026-10-22, slice 1 review, a checkbox only ticks off: `AppController.toggleComplete(_:shownDone:)` became `tickOff(_:)`, since a list shows no ticked-off row to reopen.
- 2026-10-22, slice 2, the Inbox's Today group: its header is the Today view's, `TODAY` with the date and how many rows are left, so the two read alike.
- 2026-10-22, slice 2, the deadline countdown: Today takes a deadline only on its day, but a row's countdown box still shows the days left from three days out (`DateColumn.deadlineCountdownDays`), now under its day in the Inbox, so a deadline coming up still stands out before it reaches Today.
- 2026-10-22, slice 2, capture in Today: text with no date words lands on today, all-day, and the chip says `Today`; text naming only a deadline keeps just the deadline, as it would anywhere, since its words named a date; the placeholder in Today and the Study view stays `What needs doing?`.
- 2026-10-22, slice 2, capture from the Study view: it lands where its words say, as from the Inbox, so a dateless thought goes under No date rather than onto today.
- 2026-10-22, slice 2, drops in the Inbox: a row from a day, a month or No date dropped under Today joins today's rows, rescheduled to today, by the rule Today already gave a carried row dropped there; Today's deadline rows are never dragged, as in Today, so they take no other group's date by a drag.
- 2026-10-22, slice 2, `Cmd-Up` and `Cmd-Down` in the Inbox: Today's rows step as in Today, the days and months as Scheduled's did, and No date's among themselves; nothing steps between Today, the days and No date, since a step that changed a row's date there would be a reschedule the date keys already make.
- 2026-10-22, slice 2, search: the results are grouped as the Inbox groups them, Today, the days and months, then No date, so an undated tagged task is under No date rather than under a group of its first tag.
- 2026-10-22, slice 2, the list on screen: it is still written to `SessionState` when it changes but no longer read at launch, so nothing else changes in the session's format; stored `scheduled` and `upcoming` read as the Inbox all the same.
- 2026-10-22, slice 2, the sidebar: Today's icon is a star, and while `Command` is held the Study row shows `⌘3`, as the Inbox and Today show theirs.
- 2026-10-22, slice 2 review, the list on screen: `SessionState` no longer keeps it at all, and `Destination` no longer has a stored form, since Tick always opens on the Inbox; an earlier build's stored `tick.destination` is left in `UserDefaults` and never read.
- 2026-10-22, slice 2 review, a list that changes under the selection: when a change shows another list, as when the page on screen goes away, the new list's first row is selected unless it shows the selected one, as showing any list does (`TaskStore.showList`), rather than the row the old list had next.
- 2026-10-22, slice 2 review, the selection while rows fade: it is shown and hidden at once and moves with its row, and a row fading after its tick shows none, so `Space` tints the row below at once and only one row is ever tinted; the hairlines that follow the selection do the same, and a row put back by `Cmd-Z` shows its empty circle at once.
- 2026-10-22, slice 2 review, the other Mac mid-fade: its changes wait while a ticked row fades and the rows close up, or an undone tick parts them, about 0.45 s, so a row arriving then never lands over a row that has not moved yet; a hold of its own, so a drag or an edit is not mistaken for one meanwhile.
- 2026-10-22, slice 2 review, no date: a row with no date shows nothing in its date column, in every list, where it showed a dim dash; the column keeps its place and opens the date popover as before.
  A dateless capture's chip says `No date` in the Inbox, the group it lands in there, and `Inbox` from the Study view.
- 2026-10-22, slice 3, decisions the plan left open:
  a run is kept as the timer's length and the ids of the sessions it started (`StudyRun`, `tick.studyRun`), never as a time of its own, so its total is always its sessions as they now are, and an edit, a delete or an undo of one counts at once;
  the run changes in the same undo step as Start, Resume and Stop (`SetStudyRun`), as the break does, so undo can never leave the run and the sessions apart;
  a stretch shorter than 30 seconds that Pause or Stop ends is discarded as before, so it counts toward neither the stopwatch's total nor the timer's time worked;
  the end at zero is no undo step, since the user did not make it;
  every timer action, every beat and the launch end a countdown whose zero has passed before anything else, so a Pause or Stop after a sleep through zero records the length, never the night;
  every start records the setup, the card's and a page's play button or the menu bar's alike, which start a stopwatch and keep the timer's length, so the card always starts what was used last;
  a remembered class whose page has gone is shown and started as No class;
  the class chips follow the sidebar's order, so a chip never moves under the pointer, where the menu bar lists recent classes first;
  the lengths show only for the timer, as the plan's sketch has them, and the card's rows are centred under the clock, the lengths wrapping to their own row, with their field, at the narrowest window;
  the custom field's `Return` starts that timer at once, so `50` `Return` is a 50 minute timer, and while it is typed in the focus machine is capturing, as for the sidebar's name field;
  `Return` on the card starts only while nothing runs, and `Space` is the card's own button, Start, Pause or Resume; both reach the card the way `Cmd-Delete` reaches a picked session, as row keys with no task selected, which the Study view never has, and the shortcut sheet lists them on one line;
  idle `Shift-Cmd-T` starts nothing, as the plan says, and no longer starts the page on screen; Study ▸ Start Timer… opens the card, and Study ▸ Start (Return) is enabled on the card while nothing runs;
  with the capture bar hidden, entering the Study view hands the keyboard to the list, keeping a capture draft for the lists; a letter typed there goes through untouched; `Cmd-N` shows the Inbox with its field ready, as Quick Capture does; and `Cmd-F` shows the bar with its search field, its matches standing in for the Study view as before, the bar hiding again when the search closes;
  the notification is asked for the first time a timer starts in each launch, the system asking the user only once ever, and it shows as a banner even while Tick is in front, since its window may be on another list;
  the running digits are in the accent colour, the mark the colour rule already gives a running timer, and the chips are picked by a neutral fill, as the sidebar's selection is.
- 2026-10-22, slice 3 review, its points fixed:
  a finished timer is a record, so `Cmd-Z` after zero must never delete the time it recorded, and its sound and notification come at most once a run; before the fix, `Cmd-Z` undid the run's Start or Resume, deleting the finished stretch, and redo brought it back running past zero, to end and ring again;
  each run's timer steps, its Start, Pauses, Resumes and Stop, were filed on the undo stacks under a target of the run's own, and reaching zero took every one of them off both stacks (`removeAllActions(withTarget:)`), so `Cmd-Z` after zero reached whatever came before the run, a task's edit for one, and no redo existed to bring the run back (the second review below replaced the per-run targets with one);
  rejected: clearing the whole undo history at zero, which would lose a task edit made while the timer ran, and leaving the steps on the stacks as no-ops, which would make `Cmd-Z` silently do nothing;
  a run stopped by hand keeps its steps, so its Stop is undone as before;
  the last stretch is kept at zero however short, so a timer paused with ten seconds left and resumed records the whole length its notification names; a stretch of no length at all is still discarded, so no session ends where it starts.
  Receipts: leaving the steps on the stacks failed `StudyRunTests.testAFinishedTimerIsARecordNoUndoOrRedoTouches` (6 failures, the recorded stretch deleted and redo offered) and `StudyCardTests.testTheNotificationIsAskedForOnceAndNamesTheLengthClassAndKind` (the sound played and the notification posted again); discarding the short last stretch failed `testTheLastStretchIsKeptAtZeroHoweverShort`.
- 2026-10-22, slice 4, decisions the plan left open:
  the menu bar's clock and a page header's running capsule show one time, the run's clock as the card counts it (`MenuBarLabel.running(in:)`): a stopwatch's total across breaks, or a timer's time left rounded up to the whole second, with VoiceOver hearing `27 minutes left` for a timer;
  the idle menu's first item names the setup as `Start Chemistry Homework · 45 min`, `Start World History Study · Stopwatch`, or with no class `Start Homework · 1 hr 15 min`, and it is offered again once a timer is done;
  `Open Study…` is offered in every state, not only idle, since the window may be closed whatever the timer does, and it brings the window back as Quick Capture's summon does, then shows the Study view with the list holding the keyboard;
  every start, the card's, the menu bar's `Start <setup>`, its Start Study and Start Homework, and a page's play button, goes through one controller path (`AppController.startStudy(_:)`), so the notification is asked for the first time any timer starts in a launch;
  a page's play button starts a stopwatch with the kind last started, as the plan says, and Option-click starts the other kind, where it was always Homework; on the page's own break Option-click starts the kind the break does not have, so it is never a plain Resume; VoiceOver's action is named for the kind it starts;
  a start from the menu bar's Start Study or Start Homework, or the play button, keeps the card's timer length, so the next timer is the length last chosen.
  Receipts: breaking each rule failed its tests: the idle menu without its setup line, or naming only `Stopwatch`, or starting the setup without the controller's ask, failed `MenuBarTimerTests.testTheIdleMenusFirstItemStartsTheRememberedSetupAndNamesIt`; the label counting the session alone failed `testTheClockShowsTheTimeLeftForATimerAndTheRunTotalForAStopwatch`; the beat not ending a countdown failed `testATimerReachingZeroWithTheWindowClosedEndsItsSessionAtZero`; the play button always starting Study, or starting the card's mode, failed `StudyTimerWindowTests.testThePlayButtonStartsOnThatPage`.
- 2026-10-22, slices 3 and 4 second review, its points fixed:
  filing each run's timer steps under a target of the run's own still broke across two runs: the Start that ended run A and set run B was filed under B's target, so B's zero took it away and left A's own Start on the stack, and `Cmd-Z` after B's zero deleted A's session and B's `Done`, as it did after A was stopped by hand or left on a break;
  every study timer step, every run's Start, Pause, Resume and Stop, the ending of a run a Start replaced included, is now filed under one target the store owns for its life (`TaskStore.timerUndo`), and any timer reaching zero takes all of them off both stacks, so `Cmd-Z` after zero reaches the last task edit or fix to the record before it, which are filed under the store and keep their undo; this also ends the per-run targets, and with them a target that could be let go while its steps were still on the stacks;
  the cost is that a run stopped before a timer's zero can no longer have its Stop undone once that timer is done;
  a page's running capsule says `27 minutes left` to VoiceOver for a timer, as the menu bar does;
  the menu bar's `Open Study…` is `AppEnvironment.openStudy()`, so a test drives the app's own path with the window closed; SwiftUI's `openWindow`, which it asks, runs only in a running app, so the window coming back is checked in the preview.
  Receipts: `StudyRunTests.testCmdZAfterZeroTouchesNoRunBeforeIt` (replaced, stopped by hand, on a break) failed all three ways on the per-run targets, 14 failures, and `MenuBarTimerTests.testCmdZAfterAMenuTimersZeroKeepsTheRunBeforeIt` 4; filing the replaced run's ending, a Stop or a Pause under the store failed the first; forgetting every undo step at zero, task edits included, failed it and `testZeroUnderAGroupingByEventUndoManagerKeepsTaskEdits`, which shares an event's group between a task edit and a Start, and settles zero inside an open group; dropping `left` from the capsule failed `testVoiceOverHearsTheClockOnTheButtonAndCanStartHomework`; `openStudy()` without bringing the window back failed `testTheAppsOpenStudyOpensAClosedWindowOnTheStudyView`.
- 2026-10-22, third review, its points fixed:
  two undo steps filed under the store could still reopen time after a zero: an edit of the running timer session's start, whose undo after zero put the old start back after the end zero gave it, so the edit's rule that a conflicting interval goes back whole gave the session its old `nil` end, running again; and the delete of a running session, whose undo after a later timer's zero brought it back running with its own timer steps gone;
  every change to a session made while it runs, an edit, Set End or a delete, this Mac's timer's session or any other, is now filed under `timerUndo` with the timer's own steps, so any zero takes it off the stacks; changes to sessions already ended stay with the store and keep their undo;
  rejected: a guard refusing any revert that gives an ended session no end, since undoing a Stop must do exactly that, and the guard would need to tell the timer's reverts from every other, where filing them together needs no exception;
  a page header hands its button what `PageStudyTime.timerReading(for:in:)` reads, so a test holds the capsule to `27 minutes left` for a timer;
  `Open Study…` looks for the window among the windows it is handed, the app's own by default, so its test is that environment's, whatever windows other tests leave open.
  Receipts: on e365250 the three new `StudyRunTests` (`testAfterZeroUndoingAnEditOfTheRunningSessionReopensNothing`, `…TheDeleteOfARunningSessionRevivesNothing`, `…ASetEndReopensNothing`) failed with 10 failures, the session reopened, revived or left with no end; filing such changes with the store again failed all three; the header dropping `countsDown` failed `testVoiceOverHearsTheClockOnTheButtonAndCanStartHomework`; `openStudy` not bringing the window back failed `testOpenStudyWithTheWindowClosedAsksTheSceneToOpenItOnTheStudyView`.
- 2026-10-22, slice 5, the merge of the two tracks: the Study view has the study track's rules, no capture bar, `Return` and `Space` for the card, `Cmd-N` showing the Inbox with its field; it keeps the lists track's `Cmd-3` and its `⌘3` while Command is held; and the lists track's slice 2 note on capturing from the Study view now holds only while a search shows the bar there.
  The study track's remote-delete hook went with slice 1's selection rule, which covers the other Mac's changes, and its tests that walk every list walk the Inbox, Today, a page and Study.
- 2026-10-22, superseded by [One Clock](2026-10-22-one-clock.md): Homework and Study, Pause, Resume and the break, the quick start card, the Study view's four total boxes and the calendar grid as its main graphic are gone.
  A session is now a class, a start and an end; the Study view's top is one clock with a class picker, a Stopwatch | Timer switch, large digits and one round Start or Stop; the week is a line per day from 6 AM to midnight under one total, and the totals, the calendar columns and time by class wait in Details.

## Learnings

- Slice 1, a transition on SwiftUI's render thread: SwiftUI asks a custom `Transition` for its `body(content:phase:)` from `NSHostingView`'s asynchronous rendering while an animation runs, off the main thread, and Swift 6's isolation check traps a main-actor body there.
  The evidence run's two windows crashed on the first tick, with `_dispatch_assert_queue_fail` under `TickAway.body` in the report; a regular test window never rendered on that thread, even with a display link and ticks in quick succession, so a `nonisolated` test function calling the body holds it at compile time.
  SwiftUI's own modifiers (`opacity`, `environment`) are `nonisolated`, so such a body can use them.
- Slice 1, a removed row's last look: the content a removal transition fades is the row as last drawn, but an `.environment` value the transition sets from its phase still reaches the views inside it, which is how the fading row's checkbox fills.
- Slice 1, keying the fade: an implicit `.animation(_:value:)` applies only when its own value changes, so the fade is keyed on how many tasks and subtasks are open, which a tick or its undo changes and a day roll never does, while the roll keeps its own animation keyed on the list's shape; the completed count, which the roll's key used to hold, changes when the roll hides old rows too.
- Slice 1, a `Text` under a list animation cross-fades when its string changes, so a count drew two numbers on top of each other mid-fade; `.animation(nil, value:)` on it changes it at once.
- Slice 1, removal in a `LazyVStack`: a removed row fades where it was while the rows below, opaque, slide up over it, so its lower part is covered before it has faded; `cacheDisplay` draws those frames just as the window does.
- Slice 1, tooling: the project-boundary hook refuses writes to the session scratchpad and Bash commands holding a backslash sequence or `$VARIABLE`, so edit scripts live in `.build/scratch` and are written with the Write tool; a mutation run commits first and amends that commit before each later batch, or the restore takes new work with it.
- Slice 1 review, a transition with an animation of its own: `TickAway().animation(...)` timed the removal apart from the list, but the environment value the transition set from its phase then never reached the frozen row's checkbox; keeping the fade on the transaction and giving the rows that stay an inner `.animation(_:value:)` with a delay held them still while it faded, and the checkbox filled as before.
- Slice 1 review, a removed row's live state: the checkbox of a row leaving the list can ask the store whether its task is ticked off, as the environment value re-renders it, so one transition serves a tick, a delete and a search, filling only for the tick.
- Slice 1 review, closures on a main-actor modifier with a `nonisolated` body: a stored `() -> Void` cannot be read there, not even as `nonisolated(unsafe)`, while a `@MainActor () -> Void` is `Sendable` and can, called through `MainActor.assumeIsolated` from an `onChange` action, which runs on the main thread.
- Slice 1 review, the selection after a change: computing the rows on screen before and after every command, undo, redo and batch from the other Mac, only while a row is selected, is what lets one rule cover every way a row leaves; a flag keeps a change made inside another, such as the winners an edit settles, from being judged twice.
- Slice 1 review, fixtures made at one instant: tasks added at one fixed clock tie on `createdAt` and are ordered by their random ids, so a test that assumed the order they were added in failed now and then; read the order, or move the clock between them.
- Slice 2, tests that leaned on a default: dozens of tests built a store and read "the list on screen", which was Today when the store opened on it; the fixtures now say which list they show, so each test still reads what it was written to read.
- Slice 2, deadline fixtures: tests that put a deadline two days out to land it in Today now put it on today, since a deadline joins Today only on its day.
- Slice 2, the drag rule's cost: asking the store for Today's rows, then the Inbox's days and months, then No date walked and sorted the Inbox three times and cost a drag's start 3.85 sorts at 5,000 tasks; one pass that keeps Today's groups apart for the rule costs 3.4, most of it the places the list walks, which grows with the rows it shows.
- Slice 2, a flaky frame test: the check that the rows below wait for the fade read the frame before they were first seen moving, and on a busy machine that frame came one level of ink short of the line; the ink where the move is first seen is what the rule is about, and a close with no delay or half of it still fails it.
- Slice 2 review, the selection's cost: reading the list before and after every change to keep the selection on screen cost two reads of every list per command once the Inbox showed every task; the list the window last drew is kept until anything it is drawn from changes (`shownCache`), and after a change only the selected row, then its neighbours when it left, are looked up, which costs about 0.4 sorts at 5,000 tasks where flattening the list into ids alone cost about the same again.
- Slice 2 review, a view inserted mid-animation: a tint or hairline inserted while its row is still sliding has no place to start from, so it is drawn where the row is going; one that is always there and only changes its opacity, through `animation(nil) { $0.opacity(...) }`, moves with the row and changes at once.
  Turning the animation off for the whole view instead made its position jump too.
- Slice 2 review, judging frames: a test that recorded frames before the ones it measured made the selection look stuck; the measured frames began after the rows had closed up.
- Slice 3, a field that moves the focus machine when clicked: `controlTextDidBeginEditing` comes with the first keystroke, not the click, so the card's length field reports taking the keyboard from `becomeFirstResponder` (`CaptureTextField.onTakeKeyboard`); otherwise the state set on the first keystroke clobbered what was typed.
- Slice 3, the ticker in a synchronous test: it hears the timer change on the next turn of the main queue, so a test that starts a run and then reads the scheduler's next beat must await a turn first, or it finds no beat scheduled.
- Slice 3, OCR and the middle dot: Vision reads `·` inconsistently, as `.` or not at all, so an evidence check on `Study · Stopwatch` looks for its words apart.
- Slice 3 review, undo targets: `UndoManager` does not retain the target a step is registered with, so a target let go while its steps are on the stacks crashes the next undo with a bad access; a test that dropped a run's target without forgetting its steps ended the test process with signal 11, so the store now files every timer step under one target it holds for its life.
- Slice 3, prominent buttons in evidence: the test process is never the active app, and AppKit draws `.borderedProminent` buttons as an inactive app's, grey, even in a window that says it is key.
- Slice 5, a frame split in two: giving the date cell the row's full height as a second frame left the fixed-width frame's alignment at its default, centre, so every date sat short of the column's edge; the merged evidence showed it, and a pixel check now holds a date to the column's right edge.
- Slice 5 review, where a hold starts: holding the other Mac's changes from the list's `onChange` let in a batch received between a tick and the next redraw, mid-fade; the store now holds from the revision bump itself, for as long as the list says its rows move, and a test releases the hold by hand rather than sleeping.
- Slice 5 review, one place filters: No date's open rows were filtered twice, once in the Inbox's pass and again in a helper of their own, so dropping either filter showed nothing; they now come from the pass alone, and `Cmd-Down` on the last open row, with a ticked-off row hidden below it, holds the filter: unfiltered, it moved the row below the hidden one, a change nobody could see, with an undo step.
