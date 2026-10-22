# Two Lists and Quick Study

Status: Planned 2026-10-22; building.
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

## Learnings
