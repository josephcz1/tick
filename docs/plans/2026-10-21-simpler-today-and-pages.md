# Simpler Today and Pages

Status: Built; awaiting Joseph's verdict on a fresh preview.
Revises [Today and Pages](2026-10-17-today-and-pages.md), which is built on `feat/today-and-pages` but not shipped, after Joseph tried its preview.

## Goal

Make Tick as simple as it can be while still solving the problem Today and Pages set out to solve: everything piling up in one list with a ticking badge.
Joseph's verdict on the preview (2026-10-21): the build spread the pile across tabs instead of fixing it, the Do | Due popover is confusing, Upcoming is unclear, "Return adds · Option-Return adds verbatim" means nothing to him, subtasks are hard to add, and goals and timeframes are extra.
In his words: "I want this app to be as simple and functional as possible."

Decisions Joseph made (2026-10-21), which this plan must not reopen:

- Dates come from the words he types, and only from them.
  No date words means no date: no deadline, no countdown, no badge.
  `today`, `tomorrow` or a day such as `thursday` names the day to do it; `by`, `due` and `before` name a deadline, and Tick works out the day from the words.
- A task with no date and no tag goes to a new Inbox list; one with a tag goes to its page.
- The sidebar is Today, Inbox, Scheduled, then the pages; Scheduled is Upcoming renamed.
- A task with a day that is not done carries to the next day with its badge, as now.
- Subtasks are small indented rows under their task, in every list, not checklist lines hidden in the notes box.
  A `+` appears on a task's row when the pointer is over it, and clicking it adds a subtask.
- Double-clicking a task or a subtask edits its title in place.
- Pages only group a tag's tasks: no notes, ideas pages, goals or timeframes.

## Non-goals

- Shipping: no PR, no merge to `main`, no `no-mistakes` run, no install over `/Applications/Tick.app`, no publish to the other Mac.
- Anything new beyond the decisions above; when in doubt, take it out.
- Subtasks of subtasks, or dates, notes or tags on a subtask.
- A keyboard shortcut to add a subtask (Joseph chose the hover `+`); the existing row keys work on subtask rows once they are selected.

## Proposed details

These follow from Joseph's decisions; he can change any of them at review.

What the words mean:

| Typed | Result |
|---|---|
| `call mom` | no date |
| `call mom today` | do today |
| `call mom tomorrow`, `call mom thursday`, `call mom next week` | do that day |
| `essay by friday`, `essay due friday` | deadline Friday |
| `essay by tomorrow` | deadline tomorrow |
| `essay before thursday` | deadline Wednesday, the last day before Thursday |

- **Deadlines and captures.** A deadline with no day to do it enters Today three days early with its countdown, as now.
  Typing a capture no longer gives a task today's date just because Today is on screen.
- **Inbox** holds every open task with no date, no deadline and no tag, in the order they were added, with no badge.
  Its sidebar count is how many it holds.
- **Scheduled** is every task with a day or a deadline after today, by day for the next week and by month after; Someday goes, since Inbox and the pages hold undated tasks.
- **Shortcuts.** `Cmd-1` Today, `Cmd-2` Inbox, `Cmd-3` Scheduled, and `Cmd-4` to `Cmd-9` the first six pages.
- **The date popover** loses the Do | Due switch.
  It shows what the task has in a sentence (`Do today`, `Due Fri`, `Do Mon · due Fri`), then Today, Tomorrow, This Weekend, Next Week, a field that reads the same words as capture (`by friday` sets a deadline), the month grid for a day to do it, and No Date, which clears both.
- **The capture field** loses its hint line; `Option-Return` stays, listed only in the shortcut sheet.
- **Subtask rows** sit under their task, indented one checkbox width, with a smaller checkbox and title.
  They are selectable rows: arrows move through them, `Space` ticks one, `Return` or a double-click edits it, Delete removes it, and dragging is not offered.
  Ticking the last open subtask ticks off its task in the same undo step, as now.
  A ticked-off subtask dims and strikes through like a task and stays under it.
  The `2/4` count and Today's `task › next step` go, since the subtasks are on screen.
- **Adding a subtask.** Over a task's row a `+` shows just left of its date; clicking it opens an empty subtask row in place under the last subtask, holding the keyboard.
  `Return` adds it and opens another, `Return` on an empty row or `Esc` closes, and each added subtask is one undo step.
- **The notes box** (`Cmd-I`) keeps a task's notes and loses its checklist.
- **Pages** keep New Page, Rename and Delete Page; the header shows the page's dot and name only.
  Turn into Page goes, since a big task now keeps its subtasks on screen.
- **Data.** Since format 2 has never shipped, the `page` table and the page sync fields shrink to what is left (`title`, `createdAt`, delete and undelete) by editing `v3_pages` and format 2 in place rather than adding a migration, and the preview is reseeded fresh.
  Steps keep their storage (`parent_id`) and sync; only how they look and are added changes.

## Done means

1. **Gates green**: the gates of [Today and Pages](2026-10-17-today-and-pages.md#done-means) item 1.
2. **Evidence screenshots** (judge: verifier, then Joseph): light and dark captures of each slice's Evidence, opened and judged by the verifier.
3. **Behaviour tests** (judge: verifier): every rule under "Rules to lock in tests" has a test that fails when the rule is broken; the verifier breaks at least five from different slices.
4. **Nothing left behind** (judge: verifier): no code, test, string, menu item, sync field, column or doc line for page notes, ideas pages, goals, timeframes, Turn into Page, Someday or the steps checklist remains; `grep` receipts for each.
5. **Sync** (judge: verifier): format 1 input still reads, format 2 as now written is pinned by fixtures, and convergence tests cover the shrunk page subject and subtasks.
6. **Spec updated** (judge: reviewer and verifier): `docs/PLAN.md` describes exactly what ships, and the Today and Pages plan records this revision in its Amendments; Markdown keeps one sentence per line with no em dash.
7. **Joseph's verdict** (judge: Joseph), on a fresh preview.

## Project gate facts

As in [Today and Pages](2026-10-17-today-and-pages.md#project-gate-facts), on the branch `feat/today-and-pages`, committing once per slice, plus:

- Joseph may be using `Tick Preview.app`: never run `./Scripts/make-app.sh --preview` or `--seed`, never quit or relaunch it, and never touch `~/Library/Application Support/Tick Preview`, until the hand-off slice asks him.
- The study timer is being built on `feat/study-timer`, cut from this branch; it is rebased onto the result once this lands, and its plan's page-header details are amended then.

## Slices

### Slice 1: Pages only group tags

- Remove page notes, ideas pages, goals, timeframes, the header's `…` menu, their Page menu items, Turn into Page, and everything beneath them (models, parsers, store APIs, commands, page columns, sync fields, tests, docs).

Rules to lock in tests: a page record holds only its name; format 2 page lines carry only `title`, `createdAt`, delete and undelete; New Page, Rename and Delete Page work as before.
Evidence: a page, light and dark.

### Slice 2: Dates only from words, Inbox and Scheduled

- Capture gives a task a date only when its words name one, in every list.
- `before <day>` sets the deadline to the day before.
- The Inbox list; Upcoming renamed Scheduled without Someday; the new `Cmd-1` to `Cmd-9`.

Rules to lock in tests: the table under "What the words mean"; an undated untagged capture is in Inbox and not in Today; an undated tagged one is only in its page; Scheduled holds exactly the tasks dated after today; the carry badge is unchanged.
Evidence: Today, Inbox and Scheduled with the same tasks, light and dark.

### Slice 3: The date popover and the capture field

- The popover without Do | Due, as under "Proposed details"; the capture hint line removed.

Rules to lock in tests: each preset sets a day to do it; the field's `by friday` sets a deadline and `friday` a day; No Date clears both; one undo step each.
Evidence: the popover on an undated task, on a task with a day, and on one with a deadline, light and dark; the capture field.

### Slice 4: Subtasks as rows

- Subtask rows under their task in every list, selectable, tickable, editable by `Return` or a double-click, deletable; the notes box without its checklist; the `2/4` count and `›` next step removed.

Rules to lock in tests: a task's subtasks follow it in every list and never appear alone; arrows move through subtask rows; ticking the last subtask ticks the task in one undo step; a double-click edits a task's or a subtask's title in place, proven in a mounted window, not only through the controller.
Evidence: Today and a page with tasks that have subtasks, some ticked, light and dark.

### Slice 5: Adding subtasks

- The hover `+` and the in-place subtask row.

Rules to lock in tests: the `+` shows only on a hovered task row, never on a subtask; `Return` adds and opens the next row; an empty `Return` or `Esc` closes; each subtask is one undo step and syncs.
Evidence: a hovered task with its `+`, and the open subtask row, light and dark.

### Slice 6: Hand-off

- Every gate and the full evidence suite fresh; the verifier judges every "Done means" check.
- Ask Joseph before rebuilding `Tick Preview.app` and reseeding it with `--seed --fresh`, since he may be using it.
  The reseed must replace the preview's database outright: a preview database written by an earlier build of this branch holds page sync keys and outbox rows this build no longer reads, so the new build must never open it.
- A short "what to try" list.

## Execution protocol

As in [Today and Pages](2026-10-17-today-and-pages.md#execution-protocol): one slice at a time, a fresh-context reviewer per slice, the two-failure rule, every gate, and a fresh verifier that judges Done means.

## Amendments

- 2026-10-21, slice 1, decisions the plan left open:
  the page header drops its `4 open · 2 done` line as well, keeping only the dot and the name, since the sidebar already counts what is open and the list shows the rest;
  a format 2 page line naming a field the page no longer has (`notes`, `kind`, the goal and timeframe fields) stops the reader like any unknown field, as strict reading requires, rather than being skipped, since no Tick that wrote them ever shipped;
  the notes text view's wait-to-be-clicked mode existed only for the page's notes box and went with it, while the capture field's wait for another text view's keyboard hand-over stays, since a click from a checklist line into a task's notes box rests on it until slice 4 removes the checklist;
  a ticked-off task that carries a tag is still never hidden after seven days, since a page's Done and Delete Page still need its whole history;
  the page evidence now also shows Rename's field and the renamed header, so New Page, Rename and Delete Page all have frames.
- 2026-10-21, slice 1 review: the preview database an earlier build of this branch wrote holds page sync keys and outbox rows this build no longer reads, so Slice 6's reseed must replace it outright and the new build must never open it; the notes text view's `onMoveUpFromTop` is now always given, so Slice 4, which rewrites the notes box, makes it non-optional.
- 2026-10-21, slice 2, decisions the plan left open:
  `before` names the last day before the day it says for every form a day takes (a weekday, `this` or `next` with one, `tomorrow`, `next week`, the weekends, a month and day, a slash date, `in 3 days`, and a detector date with a year), so `before oct 1` is due 30 September, and never earlier than today, so `before today` and `before tomorrow` are both due today rather than missed at once;
  a `before` phrase with a time keeps that time as the deadline (`before 5pm` is due at 5 PM today, `before friday 3pm` at 3 PM Friday, `before in 2 hours` two hours from now), since the time already says when;
  the date popover's field reads `before` the same way;
  Quick Capture shows the Inbox instead of Today, since a thought with no date words lands there and should land on screen, never in a page chosen days ago;
  the chip says `Inbox` for undated text with no tag, the page's name for undated text with a tag (`School`), and the day or deadline as before otherwise, so it always names where the task goes;
  the placeholder says `Add to Inbox…` in the Inbox and keeps `What needs doing?` in Today and Scheduled, where the words decide;
  a capture that lands in a list other than the one on screen is not selected, so no key acts on a row out of sight;
  the Inbox orders its open rows by `sort_key`, so captures land at the bottom in the order added and a drag or `Cmd-Up` / `Cmd-Down` reorders them, as a page's do;
  its Done shows its tasks ticked off on an earlier day, which Today's Done still holds too, so Clear stays on Today's alone and clears them from both;
  the Inbox has an `INBOX` header with its open count, as Today has, and says `Nothing in the Inbox` when empty; Scheduled says `Nothing scheduled`;
  Scheduled holds exactly the tasks with a day after today, or with no day and a deadline after today, so a task Today shows for a deadline close by is under its day in Scheduled too, while a task planned for today with a deadline next week is Today's alone; a search shows a task in both once, under Today;
  Scheduled keeps no count in the sidebar, as Upcoming had none;
  with Someday gone, no drop gives a row no date, and `Cmd-Down` from a month always steps to the next month, so nothing dragged or stepped in Scheduled leaves it without intent;
  `Destination` is stored as `inbox` and `scheduled`, and a remembered `upcoming`, which only a preview of this branch wrote, restores to Scheduled;
  the six date buckets keep their sixth for a task with no day, renamed from `someday` to `undated` (`No Date`), and `Task.isSomeday` became `isUndated`, true with neither a day nor a deadline, which is what the dim dash means;
  the View menu lists Today, Inbox and Scheduled with `Cmd-1` to `Cmd-3`; the numbered pages have no menu items, as before;
  while `Command` is held, Today, Inbox and Scheduled show `⌘1` to `⌘3` in place of their counts, as the numbered pages show theirs, so every key the sidebar answers to is on screen;
  resident memory was not measured again with the Inbox drawn, so the 67 MB in `docs/performance-contract.md` covers Today, Scheduled and a page only.
- 2026-10-21, slice 3, decisions the plan left open:
  the sentence on top reads `Was due Sat` for a missed deadline and names a time after its day (`Do Fri at 3 PM`), and is secondary text when the task has no date;
  under the field a line says what `Return` would set in the sentence's words (`Do Fri`, `Due Fri`), where it said `due Fri` or `Fri` before;
  `Tab` and `Shift-Tab`, which flipped Do and Due, now jump between the popover's four parts (the presets, the field, the grid, No date) in a loop, so every part is a key away; arrows, `Return` and `Esc` are as before;
  the grid fills only the day to do it, and opens on its month, or on today's when the task has none, since a click there sets the day;
  Set Deadline… goes from the row menu and the Date menu, since the popover's field reads `by friday` and Set Deadline… only opened the popover; Clear Deadline stays in both, hidden or disabled without a deadline, as the mouse path that takes away a deadline and leaves the day, and in the row menu it moves beside No Date;
  `X` and the menus' No Date still take away only the day, as `docs/PLAN.md` says the date keys do; only the popover's No date takes both;
  the capture chip moves inside the field at its trailing edge, so the bar is the field alone and nothing waits under it while it is empty;
  an undated task with no tag ticked off on an earlier day is in the Inbox's Done only, a task with a day or a deadline and no tag in Today's only, and Clear Done (its header button and Task ▸ Clear Done) clears the Done on screen, Today's or the Inbox's, never the other's; a search keeps one Done for all untagged history;
  Today's and the Inbox's Done share one fold, since the list keeps one per kind of group;
  `Cmd` with a digit opens a page only for an ASCII digit, so `Cmd-٤` does nothing.
- 2026-10-21, slice 3, a bug found by the evidence: SwiftUI reported the date popover on one row dismissed after it had opened on another, through the binding it built while the first was open, and that closed the popover just opened; the evidence frames of a deadline came out empty after the popover moved from a visible row to another.
  A popover's dismissal now names its row, and the controller closes it only while it is still open on that row (`dismissDatePopover(on:)`, `closeNotes(on:)`), for the notes box as well.
- 2026-10-21, slice 3 review, a change Joseph should confirm: No Date now means one thing everywhere.
  `X`, the row menu's No Date and the Date menu's No Date take away both the day and the deadline, as the popover's No date does, through `clearDayAndDeadline`, as one undo step that sends only what changed and records nothing when there is nothing to clear; this replaces the slice 3 amendment that kept them to the day.
  Clear Deadline stays as the one way to take away only a deadline and leave the day, and the row menu now offers No Date on a deadline-only task too.
  `TaskStore.clearDate`, which took only the day, is gone, so no path can mean the old thing.
- 2026-10-21, slice 3 review, the rest:
  the capture chip takes at most 45 % of the line (`Theme.captureChipMaxFraction`) through `CaptureLineLayout`, and the field always takes the rest, so at the 420 pt minimum window the field keeps 207 of 380 pt; the chip keeps the place and the day apart (`CaptureChip`), so a long page name ends in `…` and the day or deadline stays whole; the field now clips its text, since a long title scrolled under the caret drew its first letters past the field's edge toward the border, found by the new evidence;
  `hasClearableDoneRows` and `clearableDoneRows()` now ask each row one shared predicate (`isClearableDone`), built from the ones Today's Done and the Inbox's are drawn with, and the flag stops at the first match without copying or sorting;
  the popover's `Tab` loop is `PopoverFocus.tabbed(backward:gridCell:)`, a pure function with plain unit tests;
  the line under the popover's field that says what `Return` would set now lines up with the typed text and the rows' titles rather than the field's box.
- 2026-10-21, slice 4, decisions the plan left open:
  a subtask's row is 28 pt, a task's stays 34 pt; it is indented 22 pt, one checkbox and its gap, so its 12 pt checkbox starts where its task's title does, with a 12 pt title; two fixed heights keep the list's geometry arithmetic, so the list stays a `LazyVStack` and a task's block is 34 pt plus 28 pt per subtask;
  a task and its subtasks read as one block: no hairline under a task that has subtasks or between them, and one under its last subtask at the usual 34 pt inset;
  a subtask's selection starts 6 pt before its checkbox, as a task's does before its own, so it hugs the indented row;
  a ticked-off subtask keeps its place among its siblings rather than sinking, since a short list that reorders itself under the pointer is harder to work through; under a ticked-off task every subtask dims, and ticking off a task leaves its subtasks as they are;
  `Space` and the checkbox on a task's row tick the task itself in Today as everywhere, since its subtasks are on screen under it and the row is the task; the old next-step behaviour is gone;
  `Cmd-I` on a subtask opens its task's notes box and the subtask stays selected;
  the date keys, the nudges, `D` and the Date menu are refused on a subtask, as on any row a command cannot act on, so the key does nothing and the menu items are disabled;
  `Cmd-Up` and `Cmd-Down` on a subtask move it one place among its task's subtasks, ticked off or not, never past the ends, since the store already moved steps;
  a subtask's row menu is Complete or Reopen, Edit Title and Delete;
  a dragged task is drawn as a lifted, opaque copy of its block above the whole list, its subtasks with it, which also fixes a row dragged downward sliding under the rows below it (a `LazyVStack` ignores `zIndex` for drawing order); the lifted row lost its 95 % opacity, which let the rows it passed over show through;
  the notes box lost its checklist, and with it `NotesTextView`'s `onMoveUpFromTop`, `keyboardRequest` and `onEditingChanged`, removed rather than made non-optional since nothing in the box moves the keyboard any more, and the capture field's wait for another text view's keyboard hand-over, kept until now for the page notes and the checklist, both of which lived in the main window: the notes box is a popover with a window of its own, and a mounted test proves it keeps the keyboard when opened while the capture field holds a draft;
  until slice 5 adds the `+`, nothing in the window adds a subtask; the subtasks a task already has show and work.
- 2026-10-21, slice 5, decisions the plan left open:
  the `+` shows on an open task's row only: never on a subtask's, which has no subtasks, nor on a ticked-off task's, since adding to-dos to something done is reopening it, which `Space` does first; nor on the task whose add row is already open;
  it sits in an 18 pt box drawn over the row at one x on every task's row, 4 pt left of the 29 pt a three-digit badge takes beside the date column (`Theme.addSubtaskTrailingInset`), so no badge ever reaches it and it never moves between a row with a badge and one without; it takes no width from the row, so nothing moves when it appears and a title keeps the whole row while it is hidden; while it shows, the title, its tags and its notes icon fade out over 16 pt that end 4 pt before its box, so the last faded letters never crowd the glyph, and are gone under it and past it, through a mask on the title's region, so the selection and the `+`'s own tint show through unchanged (this replaces an 18 + 8 pt place every row kept for it, which cut every title 26 pt short for a control one row shows at a time, and moved the `+` about 24 pt between rows with and without a badge);
  the pointer's row is one state for the whole list, forgotten when the list scrolls and when a drag starts and found again by the pointer's next move, so a `+` is never left on a row the pointer has left;
  clicking the `+` selects its task, which stays selected while the row is open, so `Esc` hands the list back on the task the user was adding to; the add row itself shows no selection;
  the add row is an inline edit of a subtask not yet added: the focus machine's `editing` state with an id no task has (`AppController.SubtaskDraft`), and the one inline-edit draft, so every route that commits or ends an edit reaches it with no new state or keys; the row keeps its identity from one subtask to the next, so its field keeps the keyboard rather than handing it to a new one;
  `Return` adds and leaves the row open, empty, under the subtask just added; anything else the window moves on to (a click on a row, another `+` or a checkbox, a list, the capture field, `Cmd-N`, `Cmd-F`, a row's menu, a date cell, the shortcut sheet, Quick Capture) keeps a typed draft as a subtask and closes the row, as a click away from an inline edit keeps a title (`AppController.finishInlineEdit`), while `Esc` drops it;
  the same moving on now commits an inline edit of a title too: `Cmd-N`, `Cmd-F` and typing into the capture field after clicking it threw the edit away, and a click on a date cell left it open under the popover;
  `Up` and `Down` stay in the row and move the caret, as they do in an inline edit;
  `Cmd-Z` in the empty row takes back the last subtask added and keeps the row open, and `Cmd-Shift-Z` brings it back, but only for subtasks this opening of the row added and only while the last step on the history is one of theirs (`AppController.AddRowHistory`, checked against `TaskStore.undoRevision`); anything older, such as a task ticked off just before the row opened, is out of its reach, and there the key does nothing; with text typed it is the field's; so the focus machine no longer refuses undo during an edit, and `AppController.canPerform`, which can see the text, refuses it mid inline edit of a title as before; since the row's `Cmd-Z` never reaches past its own subtasks, no undo can take away the row's task;
  the add row's ring is at half strength and its field says `New subtask`, so the open row reads as one not yet added; the row opening, and moving down under each subtask added, is scrolled into view;
  the subtask undo step is named `Add Subtask`, where it was `Add Step`, as the window calls them subtasks.
- 2026-10-21, slice 5, the slice 4 review folded in:
  a checkbox names its row for VoiceOver (`Mark draft as done`, `Mark draft as not done`);
  an open subtask under a ticked-off task keeps its ring at full strength and turns its title secondary without dimming it, so it reads as still to do, less dim than a ticked-off subtask;
  selecting a subtask whose block is outside what the `LazyVStack` has drawn (the day boundary, `Cmd-I`, the arrows) scrolls to its task's block first and then to the subtask, since the stack knows no row inside a block it has not drawn; one already on screen, by the list's own layout, is scrolled to directly, so the list never jumps to its task and back;
  `TaskRowView`'s comment names the undated row's dim dash in words.
- 2026-10-21, slice 5 review:
  the `+` moved from a place every row kept for it to one fixed x over the row with the title fading under it, as the slice 5 decisions above now say;
  a click on a checkbox, a task's or a subtask's, now moves on from an open edit first, as a click on a row does, so the add row never stays open under a task that is ticked off: a typed draft is kept as a subtask before the tick lands, consistent with every other way of moving on, rather than dropped, since dropping typed words on a click is the one thing moving on never does; the draft kept is still to do, so ticking the last open subtask with a draft typed leaves the task open, and with the row empty it ticks the task off as always; the tick is an undo step of its own; `Space` and the Task menu's Complete already wait while the row holds the keyboard, and the row menu already moved on first;
  a click on a checkbox commits an inline edit of a title the same way, where the title used to stay open beside the tick;
  `Cmd-Z` in the empty row reaches only the row's own subtasks, as the slice 5 decisions above now say; it once undid whatever came last, such as a task ticked off just before the row opened;
  changes from the other Mac already wait while the add row is open, as for any edit (`TaskStore.isInteracting`), so they never delete or tick off its task under it; the one way in was a click on a `+` that settles another open edit or popover, which lets the waiting changes in just before the row opens, and the row then opened under a task they had deleted, leaving the focus machine in an edit with no field; `beginAddingSubtask` now asks again, once what was open has settled, whether the task can take a subtask, the same question the `+` is offered by, and opens nothing when it cannot, so no hook after remote changes is needed;
  a checkbox's VoiceOver name for a title made only of tags was already the title whole (`Mark #school as done`), since `Tags.strippingTags` keeps a title that is nothing but tags; the row now takes its shown title and its checkbox's name from one function, `TaskRowView.shownTitle(of:)`, and a test pins both.
- 2026-10-22, hand-off polish:
  a click on a checkbox goes through `AppController.toggleComplete(_:shownDone:)` with what the checkbox showed; it moves on from an open edit, which lets in the changes from the other Mac that waited for it, and then does nothing when they already did what the click meant (the other Mac ticked the task off) or deleted the row, so a click that meant "done" never reopens a task, and the two-Mac test `SyncAppWiringTests.testAClickThatMeantDoneNeverReopensATaskTheOtherMacTickedOff` proves it;
  the row menu's Complete and Reopen check the same after settling an edit, and any row menu item on a row those changes deleted does nothing rather than select a row that is gone;
  while the `+` shows, a tag or the notes icon that reaches into the title's fade can be neither clicked nor read by VoiceOver, so a click on a faded `#school` selects the row instead of opening a page the user cannot see, while a tag still fully drawn stays a link;
  the fade is no longer a mask on every row's title: it is drawn only while the `+` shows, as the row's own background (the list's colour, and the selection's tint on a selected row) laid over the end of the title from clear to whole, so no other row pays for an offscreen pass and nothing under it is rebuilt when it comes and goes; a mask applied only while the `+` showed was tried first and broke drags, as the Learnings say;
  the `+` no longer shows over a title being edited, whose caret would sit under the fade;
  a drag's drop line is drawn under the lifted block rather than across its words, so where the block covers the place it will land the block itself shows it, and the line shows where the block leaves that place clear; Joseph should judge in the preview whether that is enough to aim a drop by;
  the date popover's Today and Tomorrow no longer repeat their own name after it, while This Weekend and Next Week still name their day, and a preset whose day has another name says so (This Weekend on a Friday reads `Tomorrow`);
  the add row's `New subtask` was measured against the same words typed into it and against the subtask title above it, and starts on the same pixel column as both; the caret touching its first letter is AppKit's insertion point, about 2 pt wide and straddling the text origin, as it touches any first letter typed, so nothing was moved, and a test now pins the alignment;
  the resident-memory harness draws the Inbox too, its seed leaves one open task in six with no date and no tag so the Inbox holds 167, and `docs/performance-contract.md` and `docs/known-issues.md` carry the new figures: 68.8 to 75.3 MB in two rounds, about 67 to 78 MB counting earlier runs, with up to 6 MB between runs of one case, still over the 60 MB budget and open for Joseph;
  `TaskDatabaseError.malformedPage`'s comment no longer mentions a page's kind;
  `PageSyncTests.testPageLinesNoTickWroteAreSkipped` is now `testPageLinesNoTickWritesDecodeAsMalformed`, which is what it asserts: the log reader skips a malformed line and holds its place before it, where an unsupported one stops the reader.
- 2026-10-22, drag feedback, from the review of the hand-off polish:
  the drop line drawn under the lifted block left a one-row drag with no sign of where it would land, since that place is almost always under the block, and before that the line ran across the carried title.
  The rows now part instead, as native lists do: the dragged block takes no room, and a gap its height, a task with its subtasks, opens where it would land and moves with it, animated (`Theme.dragGapAnimation`, snappy over 0.18 s), so the landing place is always in sight and nothing is drawn across the words being carried.
  The place is the one whose gap would sit nearest the lifted block's top, aimed against the list with the block taken out (`ListLayout.dropPlan(liftedMinY:)`), so it never depends on where the gap was and cannot flicker between two; a tall block moves on once it covers half the next row, as a short one does.
  Over Done, which takes no drop, the gap goes back to the block's own place and the list stands as it did, a drop there doing nothing as before; Done counts as a place where its header is drawn while that gap is at home.
  `DropPlan.index` is now a place among the group's rows with the dragged one taken out, which is what `TaskStore.move` takes, and `DropPlan.indicatorY` and the line's `Theme` constants are gone.
  On a drop the store's move is drawn without animation, since the list after it is the list that was drawn under the block, and the lifted block glides the rest of the way onto its row (`Theme.dropAnimation`, 0.16 s) with its shadow fading, then goes.
  The rows on either side of the gap draw no hairline into it, as around the selected block at rest, and the lifted block draws none of its own.
  The lifted block's shadow is 60 % black in dark mode, where the 18 % it keeps in light mode left its edges lost against the list.
  Autoscroll, the escape hatch that ends a drag whose row is scrolled away, drops into another day of Scheduled and the day roll held back by a drag are unchanged; mounted tests in `DragGapTests` now prove the last three, and the gap and the carried title by their pixels.
  `AddSubtaskRowTests.testNoPlusWhileARowIsDragged` drags upward, since its 60 pt drag downward now rightly carries the essay past `call mom`.
- 2026-10-22, the hand-off polish review's minor findings:
  `testNoPlusOverATitleBeingEdited` proves the `+` stays off a title being edited while the other rows keep theirs;
  `SyncAppWiringTests.testARowMenuItemOnARowTheOtherMacDeletedDoesNothing` runs every row menu item on a row the other Mac deleted while an edit was open, and each does nothing;
  `AppController.toggleComplete(_:shownDone:)` says, and `testACheckboxClickDoesNothingWhileTickTakesNoInput` proves, that a click does nothing at all while Tick takes no input, not even move on from an open edit;
  whether a tag reaches the `+`'s fade does not go stale: `onGeometryChange` measures it again when a resize moves the fade though the tag stays put, and when a rename moves the tag with the `+` showing, which `testWhatTheFadeTakesFollowsAResizeAndATitleEdit` proves by clicks, so nothing was changed there.
- 2026-10-22, drag review, from the review of the drag feedback:
  where a dropped row lands has one source of truth, `TaskStore.dropRule(for:into:)`, which `TaskStore.move(_:toIndex:in:)` performs and the list asks once when a drag begins;
  the list offers only the places a drop puts the row at, so the gap is always where the row will be drawn: in Today a row planned for today carried over the carried rows or the deadlines keeps its gap at the top of today's rows, a carried row's gap stays among its own day's rows or today's, and a carried row alone on its day has only its own place and today's;
  Scheduled's days and months, the Inbox and pages go through the same rule, so a row carried into a month opens its gap only among the rows due the day the drop gives it;
  `moveInToday(_:toIndex:)`, `moveInScheduled(_:toIndex:in:)` and `moveAcross` became the rule, `Cmd-Down` across a group edge in Scheduled is a drop at the next group's top, and `DropPlan` moved into `TickCore` with it;
  the rule refuses a row that is not a list row, a subtask, in every list, so no drop moves or re-dates one, where the old Scheduled path took a subtask dropped under another day or month and gave it that group's date;
  the landing block glides to where its row is in the list after the move, and where that is not where the gap was, as when a day of Scheduled the drop emptied folds away or the store refused a row ticked off while it was carried, the rows animate back while it glides, where the rows used to jump and the row pop back after the glide;
  the suspected hop at drag start was measured with animations on, frame by frame, over the first 300 to 400 ms for a one-row block, a block with two subtasks and the last row above Done: the rows below moved 0 pt in every frame, since the block's zero height and the gap at its own place come from one change of `drag` in one transaction, so nothing was changed there and `DragGapTests.testPickingUpABlockMovesNoRowBelowIt` now holds it within 1 pt;
  while a block glides onto its row the row is drawn at no opacity, and the block draws the row's own hairline, coming in as its shadow goes, so nothing pops in when the block is taken away, where the hairline under its last subtask did;
  the places are found once per drag (`ListLayout.dropPlaces(honouring:)`) and each pointer event is a binary search among them, and the drag keeps the block's height rather than looking it up in the layout for every row drawn;
  a block whose task is deleted or leaves the list while it glides is let go, where it used to stay and hide its row once Undo brought the task back.
  For Joseph to judge: a carried row carried among today's rows keeps its carry badge until it is let go, when the reschedule takes the badge away.
- 2026-10-22, the drag review's minor findings:
  `ListLayoutTests.testADragStepAtFiveThousandRowsIsABinarySearch` bounds a drag step only against a walk of the places, the two timed alternately, the fastest of nine rounds each, as `PerformanceBudgetTests` times the reads, and no longer against 50 µs of the clock; a step costs about a nine-hundredth of a walk, bounded under a twentieth;
  `DragGapTests.testPickingUpABlockMovesNoRowBelowIt` no longer samples frames every 4 ms against the clock, which failed 4 of 30 runs beside a `swift build` for too few frames: with animations off it reads the window on every turn of the main queue from the events that start the drag, so a hop is a whole block's jump in the update that draws it, and it passed 30 of 30 beside the build;
  `ListLayoutTests.testADragsStartAtFiveThousandTasksCostsAFewSorts` bounds a drag's start at 5,000 tasks in Today and Scheduled, the block's frame, the store's rule and the places, against a sort of the same tasks: about 1.1 sorts and 3, under 5, where Scheduled cost 3.8 until the rule asked the calendar for a day once rather than for every row of a month;
  `DropRuleTests.testACarriedRowDroppedAmongTodaysLosesItsCarryBadgeInOneUndoStep` proves a carried row dropped among today's has no carry badge after the drop and gets it back with one undo.
- 2026-10-22, revised by [Two Lists and Quick Study](2026-10-22-two-lists-and-quick-study.md), built after Joseph tried the integrated preview, which wins wherever the two differ.
  Scheduled is gone: the sidebar is Inbox, Today, Study, then the pages, on `Cmd-1` to `Cmd-3`, and Tick always opens on the Inbox with the capture field ready rather than on the list remembered at the last quit.
  The Inbox holds every open task by day, Today's rows first, then the week, the months and No date, tagged or not, rather than only the undated untagged ones; search groups its matches the same way.
  A deadline joins Today only on its day or once missed, not three days ahead, and text with no date words typed into Today lands on today.
  A ticked-off task fades out of every list: the completed-today group, the Done sections, their Clear buttons and Clear Done are gone, and only `Cmd-Z` brings a task back.
  A row with no date shows nothing in its date column, where it showed a dim dash.
- 2026-10-22, superseded by [One Clock](2026-10-22-one-clock.md): the `+` at one fixed x over the row with the title fading under it is gone; the `+` now sits in a slot of its own after the date column on every task's row, nothing covering or fading the title, and since build 98 that slot ends 22 pt in from the row's edge, clear of the overlay scroller.

## Learnings

- Slice 3, popover bindings: a row's `isPresented` binding can be called with `false` after the popover has moved to another row, from the render that built it; a dismissal must name its row and be checked against the live state, never against a target captured when the binding was made.
  A popover evidence frame that draws a second row right after the first catches it, since the main window's list presents the real popover on visible rows too; assert the controller still holds the row before taking the frame.
- Slice 4, drags: a `LazyVStack` draws its rows in order whatever their `zIndex`, so a row offset downward during a drag slides under every row below it; draw the lifted row in an overlay above the stack instead.
  A view snapshot (`cacheDisplay`) misdrew the offset rows altogether; judge anything that moves with a capture of the window (`screencapture -l`), which shows what the window server draws.
- Slice 4, clicks in a mounted window: mouse events with `clickCount` 1 then 2, sent to the view under the point, reach SwiftUI's double-tap gesture even though the test's window is never key, while a single tap beside a double tap waits out the double-click interval, so only the double-click can be tested without sleeping.
  SwiftUI's `@FocusState` hands a text field no keyboard in a window that is not key; `window.makeFirstResponder` stands in, after the clicks have opened the edit.
- Slice 5, hover in a mounted window: a synthesised `mouseMoved` alone moves no SwiftUI hover, and the test's window gets no tracking events of its own.
  SwiftUI's hover runs from the hosting view's own tracking area (always active, in the visible rect); a `mouseEntered` built with `NSEvent.enterExitEvent` whose `trackingNumber` is that area's address carries the area, and after it `mouseMoved` sent to the hosting view moves the hover as a real pointer does.
  A move to the point the pointer is already at is no move: step it to a new point.
  The `+` is then judged by its pixels, as slice 12's bullets were.
- Slice 5, keys in a mounted window: a `keyDown` sent through `window.sendEvent` reaches the root view's `onKeyPress` before the focused field, so `Return` in an inline edit or the add row is routed by `KeyRouter`, and the field's `onSubmit` runs only for an `insertNewline:` sent to its field editor; both must reach the same commit, and neither may run twice for one key.
- Slice 5, the caret in evidence: a window subclass whose `isKeyWindow` is `true` makes the field editor draw its caret in a capture; SwiftUI's `@FocusState` still hands the field nothing there, so `makeFirstResponder` still stands in.
- Slice 5, drags in a mounted window: synthesised drag steps of 3 or 8 pt never started SwiftUI's drag, whose minimum distance is 4 pt; steps of 20 pt do.
- Slice 5 review, VoiceOver in a mounted window: SwiftUI builds no accessibility elements in a test process with no assistive client, so a hosting view's `accessibilityChildren()` is empty; a checkbox's name is tested through the function the row names it with.
- Slice 5 review, a mask placed from the row's edge: the title's region ends wherever the row's badge begins, so a fade at a fixed distance from the row's trailing edge is placed with `GeometryProxy.bounds(of:)` on a coordinate space named on the row, and a `LinearGradient` whose unit points run past 0 and 1 carries its end colours on, so one gradient covers a region that ends before the fade or starts after it.
- Slice 5, probing rows by pixels: check a probed row is on screen first; a ticked-off task sank below two dozen open rows, and the first check that it shows no `+` probed a point outside the window and passed for nothing, until a mutation of the rule survived it.
- Hand-off polish, a mask that comes and goes: wrapping `.mask` in an `if` rebuilds every view under it each time it toggles, so a drag begun on a title lost its gesture when the `+` hid at the drag's start, the drag never ended and its interaction stayed open, which would hold back the day roll for good.
  `testNoPlusWhileARowIsDragged` caught it by asserting the drag is over after the mouse-up.
  An effect that must come and go over views a gesture, a field or a popover may be using is laid over them, never wrapped around them.
- Hand-off polish, pixels of a selection: the selection's 9 % accent differs from white by 23 in its brightest channel, under the band comparison's default threshold of 24, so a fade that ignored the selection passed the old pixel test; compare against a background at a threshold of about 6.
- Hand-off polish, probing what cannot be clicked: a notes icon's clickable box ends a few points short of the title's region, by an amount that moves with truncation, so a probe placed at the region's edge missed it and "cannot be clicked" would have passed for nothing.
  Click the same point with the control in reach first and assert it acts, then assert it does not.
  `onGeometryChange` reports its first value on the first layout, so a part already in the fade is out of reach at once.
- Hand-off polish, the caret: AppKit's insertion point is about 2 pt wide and straddles the text origin, so it touches the first letter of any field, typed or placeholder; measure the placeholder against the same words typed before moving it.
- Hand-off polish, memory: one case's peak moved by up to 6 MB between rounds in fresh processes at one commit, so record two rounds and a range, never one figure.
- Hand-off polish, mutation checks restored with `git checkout -- <file>` need the work committed first, or the restore takes the fix with it; a temporary commit, squashed into the one commit afterwards, keeps both.
- Drag feedback, a gap in a `LazyVStack`: padding on the row under the gap and a zero height on the dragged block, never an `if`, so the view the gesture runs on is never rebuilt or taken away.
  The dragged row's opacity must be kept out of the gap's animation with `.animation(nil, value:)`, or a fading copy of the row shows the task twice; the window capture of a scratch build with the animations slowed tenfold found that.
- Drag feedback, synthesised drags: SwiftUI recognises the drag on a varying event, so where a lifted block is drawn varies from run to run; a test reads it off the window, by the top of its selection tint, and settles again until the drag is drawn, since a gesture's change is now and then drawn a pass late.
- Drag feedback, `withAnimation` is not stopped by a test surface's `disablesAnimations`, so a mounted test caught a landing block mid-flight; an implicit animation of an `Animatable` progress lands at once without animation, and its arrival is a completion that always comes.
- Drag feedback, `cacheDisplay` drew the parted rows and the lifted overlay just as `screencapture -l` did, unlike slice 4's rows offset in the stack, so gate-run pixel tests can judge a drag; read the bitmap's bytes through an sRGB `CGContext`, since `colorAt` per pixel took seconds.
- Drag feedback, a title typed into an inline edit is parsed again on commit, so a word such as `today` in a test's new title is taken as a date and vanishes from it.
- Drag review, one rule for a drop: a list that offers places by its own geometry and a store that resolves them by its own rules disagree somewhere.
  Make the store's rule a value the list asks once and the move performs, and a sweep that drops every row at every place finds every disagreement.
- Drag review, frames with animations on: in a mounted window with animations on, `cacheDisplay` between 4 ms sleeps sees animation frames mid-flight, so a test can read positions frame by frame.
  Have the same probe see motion where motion is expected, or "nothing moved" can pass for nothing.
- Drag review, layout animation: rows below one view that collapses while another opens cannot hop when both changes come from one state change, since the layout animates from one result to the next.
  A hop needs the two changes in separate updates; that is the mutation the drag-start test was checked against, and a mutation that only strips the collapse's animation left the rows still.
- Drag review, a day group that a drop empties goes with its header, so the list after a drop can differ from the list drawn under the block by that header: land the block on the row's frame after the move, not on the gap.
- Drag review findings, reading every update: a hosting view draws a state change a gesture made on a later turn of the main queue, never on `layoutSubtreeIfNeeded` or `displayIfNeeded` called straight after the event, and a reading queued on the main queue before that turn runs after the drawing and before any timer the drawing starts.
  So with animations off, a reading after every turn sees each update the list draws, in full, whatever the machine's load, where 4 ms samples against the clock came too few on a busy machine and failed.
- Drag review findings, what makes a hop: a second change sent from the gesture or an `onChange` with `DispatchQueue.main.async` or a `Task` is drawn with the first, and no row moves; only one that waits on a timer, even one frame, is drawn apart.
  Animated, a one-frame hop moved the rows under 1 pt and the frame sampling passed it; drawn without animation it is a whole block's jump, and the update-by-update test fails on it.
