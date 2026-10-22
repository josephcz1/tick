# Simpler Today and Pages

Status: draft for Joseph's review, not yet built.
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

## Learnings
