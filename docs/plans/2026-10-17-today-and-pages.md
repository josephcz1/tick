# Today and Pages

Status: built, then revised by [Simpler Today and Pages](2026-10-21-simpler-today-and-pages.md), which is built too; both await Joseph's verdict on a fresh preview.
Design reference: `.lavish/tick-beyond-todo-20261017.html` (direction S1, subtasks B + C) and `.lavish/tick-deadlines-and-goals-20261017.html` (deadline countdown D1).
Neither file is required reading; every decision they settled is restated here.

## Goal

Turn Tick from one list into "Today + Pages": a window with a sidebar where Today is a lens, not a box.
Things live where they fit (a page such as School, Reading or Japan trip, or loose), and the Today view shows only what needs Joseph today.
In his words: keep "all the benefits of our current todo-list" while deadlines ("by Friday"), long-term goals ("read 12 books"), collections, ideas and subtasks each get a home that suits them.

Decisions Joseph made (2026-10-17), which this plan must not reopen:

- One window with a sidebar: Today, Upcoming, then Pages.
- The Today view shows only today: tasks planned for today, tasks carried from earlier days, deadlines within 3 days or missed, plus the collapsed Done section.
- Upcoming shows tomorrow onward grouped by day, then Someday at the bottom.
- The tag bar and the Day | Tag switch are removed; Cmd-1 is Today and Cmd-2 is Upcoming.
- Existing `#tags` become pages; typing `#school` still files a task into School.
- A page holds a checklist of its tasks, plain-text notes, an optional count goal and an optional rough timeframe; a page can instead be an ideas page.
- "by" / "due" / "before" set a deadline separate from the do-day; a deadline task enters Today 3 days early with an outlined countdown box and turns solid red when missed.
- Today floats due-soon and missed deadline rows to the top automatically; the rest of Today keeps manual drag order.
- Fix the bug where a task that changes section keeps a meaningless position.
- Subtasks are checklist steps inside the Cmd-I notes box; the row shows `2/4`; the Today view shows the next unfinished step (`history essay › draft`); ticking the last step completes the task too, as one undo step.
- "Turn into page" makes a big task into a page.
- A goal counts ticked-off items in its page, with a pace line, and shows in Today only as one quiet footer line.
- Page notes stay plain text with links; no Notion-style blocks.
- Build all slices, then Joseph tests a preview build himself.
  Nothing is merged to `main`, pushed for review, or installed to `/Applications` until he says so.

## Non-goals

- Shipping: no PR, no merge to `main`, no `no-mistakes` run, no install over `/Applications/Tick.app`, no publish to the other Mac.
  Shipping is a separate request after Joseph's test.
- Rich page content: headings, toggles, tables, images, drag-around blocks.
- Steps with their own dates, nested steps, or notes on steps.
- Changing a page's tag after it exists.
  Rename changes the page's display name only; the tag that files tasks into it stays the same.
- Recurrence, notifications, an iPhone app, a settings window, sharing with other people.
- Manual reordering of pages in the sidebar (alphabetical in this build).
- Keyboard focus inside the sidebar itself (pages are reached with the mouse and with Cmd-number shortcuts).
- Timeframes that move tasks by themselves; a timeframe is a label with an end date in this build.
- New single-letter shortcuts.
  Every single letter keeps today's meaning, including type-to-capture.
- Downgrading.
  After this build's migration, an older Tick must not open the database; restoring means using the pre-migration backup.
- A "Due soon" strip, a start-date-plus-due-date syntax, a Goals view, a home dashboard (all rejected in the mockups).

## Done means

Every check names its command or its judge.

1. **Gates green** (judge: verifier, from command output):
   - `swift build 2>&1 | tee build.log` succeeds and `grep -E 'warning:' build.log | grep -vE '\.build/(checkouts|artifacts)/'` prints nothing.
   - `swift test` passes with zero failures and no new skips other than the opt-in `NativeEvidenceTests`.
   - `swift build -c release` succeeds.
   - `./Scripts/make-app.sh --no-install` succeeds and the CI bundle checks from `.github/workflows/ci.yml` pass on `.build/bundle/Tick.app`.
2. **Evidence screenshots** (judge: verifier, then Joseph): `TICK_UI_EVIDENCE_DIR=<fresh empty dir> caffeinate -d -u swift test --filter NativeEvidenceTests` passes, and the directory holds light and dark captures of each surface listed under "Evidence" in every slice.
   The verifier opens every PNG and checks it against the slice's acceptance text, listing anything that looks off (clipping, overlap, misalignment, colour used outside the colour rule).
3. **Behaviour tests** (judge: verifier, by naming the tests and showing them pass): each rule listed under "Rules to lock in tests" in each slice has at least one test in `TickCoreTests` or `TickAppTests` that fails if the rule is broken.
   The verifier spot-checks at least five of them, chosen from different slices, by temporarily breaking the rule, showing the test fail, and restoring it.
4. **Sync compatibility** (judge: verifier, from tests and receipts):
   - (a) The new Tick reads format-1 lines, snapshots, `device.json`, `sync_record` rows and outbox rows written by today's Tick, using fixture files captured from today's encoder and committed under `Tests/`.
   - (b) A task created by a format-1 Mac, lacking every new field, appears on the new Mac.
   - (c) Today's Tick stops reading anything the new Tick writes: cite `SyncWire.decode`'s version check on `main` (`Sources/TickCore/Sync/SyncWire.swift`, the `probe.v <= version` guard) and the existing `SyncSafetyTests`, and additionally build `main` at `c65e0ef` in a temporary worktree and show its decoder returns `.unsupported` on format-2 fixture lines and snapshots produced by the new code.
     The new Tick shows "Update Tick on <Mac> to sync." when the other device reads only format 1 (existing `reads < writesFormat` path), proven by a test.
   - (d) `MergeConvergenceTests` and `SyncConvergenceTests` cover the new task fields, the page subject, and the new intents (set and clear deadline, add, edit, tick and delete steps, delete a parent with steps, Turn into Page, create, rename and delete pages, edit page notes, set a goal), and scenario tests cover: a step added on one Mac while its parent is deleted on the other; page notes edited on both Macs; a page deleted on one Mac while a task is added to it on the other.
5. **Migration safety** (judge: verifier, from tests): opening a format-1 database runs `v3_pages` after writing a `VACUUM INTO` backup beside the database, loses no task, sync record or outbox row, and needs no resync; a test opens a copy of a real-shaped fixture database to prove it.
6. **Performance** (judge: verifier, from tests): the existing `PerformanceBudgetTests` and 5,000-task read tests still pass, and new tests bound the Today lens, the Upcoming grouping, the sidebar page list and goal counts at 5,000 tasks in multiples of a sort, as `docs/performance-contract.md` does today.
7. **Spec updated** (judge: reviewer and verifier): `docs/PLAN.md` describes the shipped behaviour of every slice, its Non-goals no longer forbid projects and subtasks, its data model and colour rule match the code.
   `docs/performance-contract.md`, `docs/known-issues.md` and the sync plan's format history are updated where touched.
   Markdown keeps one sentence per line and contains no em dash.
8. **Preview isolation** (judge: verifier, with receipts): a test constructs the app environment under the preview flavor and asserts the database path, sync and update wiring, the global hotkey, and the chord shown in the File menu and the shortcut sheet all come from the flavor.
   The verifier also records the modification times and listings of `~/Library/Application Support/Tick`, the iCloud `Tick Sync` folder and `/Applications/Tick.app` before and after launching `Tick Preview.app` and quitting it, and shows they are unchanged.
9. **Joseph's verdict** (judge: Joseph): he uses `Tick Preview.app` and says whether it is right.
   Nothing ships before that.

## Project gate facts

There is no `CLAUDE.md`, `AGENTS.md` or `docs/INVARIANTS.md` in the repository.
The gates and hazards below are copied from `docs/PLAN.md` ("Engineering standards"), `.github/workflows/ci.yml`, `docs/ci.md`, Joseph's global instructions, and his saved feedback about Tick.

CI (`.github/workflows/ci.yml`, self-hosted runner, the same Mac):

```
caffeinate -ims -t 3600 &
swift --version; xcodebuild -version
set -o pipefail; swift build 2>&1 | tee build.log
grep -E 'warning:' build.log | grep -vE '\.build/(checkouts|artifacts)/'   # any match fails
swift test
swift build -c release
./Scripts/make-app.sh --no-install
# bundle checks: binary, Info.plist, AppIcon.icns exist; codesign --verify --deep --strict;
# CFBundleIdentifier present; lipo -verify_arch arm64 x86_64; numeric CFBundleVersion;
# on pull requests TickPublishable == false
```

There is no lint or format step and no SwiftLint or SwiftFormat config.

Engineering standards, verbatim from `docs/PLAN.md`:

- `swift build` and `swift test` must both be green before any slice is considered done.
  Never report success without having run them.
- Zero warnings under Swift 6 strict concurrency.
- Every rule in this spec that can be expressed as a test has one.
- Tests inject the clock.
  No test may read the real wall clock, and none may sleep.
- Date tests pin a timezone and cover both DST transitions plus a westward timezone hop.
- No force unwraps outside tests.
- No `print`.
  Use `os.Logger` if anything needs logging.
- `TickCore` must not import SwiftUI or AppKit.

Hazards:

- Never drive GUI tests against Joseph's running Tick or his real database at `~/Library/Application Support/Tick/tasks.sqlite`, and never write to his iCloud Drive `Tick Sync` folder.
  Both his app and a debug build are named "Tick", and keystrokes once landed in his real list.
  Use the in-process `NativeEvidenceTests` harness with a fresh `TICK_UI_EVIDENCE_DIR` instead.
- `NativeEvidenceTests` need an awake, unlocked display (ScreenCaptureKit).
  Run them under `caffeinate -d -u`; they skip after 10 s rather than hang if the display sleeps.
- `NativeEvidenceTests.EvidenceSurface` is a hand copy of `RootContent`'s layout.
  Every change to the window's composition must update it in the same slice, or the evidence shows a window that does not exist.
- A stale `Tick.app` in `.claude/worktrees/` was once launched by LaunchServices instead of the build under test.
  Confirm which binary runs before concluding a fix does not work.
- `log` is a zsh builtin; read app logs with `/usr/bin/log`.
- Do not run `./Scripts/make-app.sh` without `--no-install` or `--preview` in this build: the default installs over `/Applications/Tick.app`.
- Remote changes reach the store through `TaskStore.settle` / `applyRows`, not through commands.
  Any index or rule a command maintains must also be maintained there.
- Completed rows more than 7 days old are hidden from memory by `DayBoundary.isHidden` and the roll, while staying on disk.
  Any feature that needs completed history must account for that.
- Markdown: never use the em dash; put each full sentence on its own line.
- Commits: never add an agent co-author line (Joseph's global instruction overrides any attribution reminder).
- Never hand-edit `CHANGELOG.md` or files marked as generated.
- Work on the branch `feat/today-and-pages`, committing once per slice.
  Do not push, open a PR, or merge.

## Architecture decisions

These hold across slices; each slice says which parts it builds.

### Today is a lens

A task's home is derived, never stored, exactly as sections are today, and classified against the store's section date (as `openTodayCount` is), not the wall clock, so the Today view and the Dock badge agree while a day roll is deferred.

- **Today**: open, not a step, and any of: `dueAt` on or before today (planned or carried), or a deadline whose day is within `deadlineLeadDays = 3` of today or already passed.
  Plus tasks completed today that would otherwise be there.
- **Upcoming**: open, not a step, not in Today, and either dated (`dueAt` or deadline after today), or undated with no tag (Someday).
- **A page**: every task whose title carries the page's tag, dated or not, open or done, steps excluded.
- An undated task that carries a tag lives only in its pages, never in Someday.
  That is what keeps a reading list out of Someday.
- A step never appears as its own row anywhere except inside its parent's notes box.
  A step whose parent is missing or deleted is an orphan and shows as a loose undated task (so in Someday), never as an invisible row.
- **Done** (inside the Today view): untagged, non-step tasks completed on an earlier day, as today.
  A tagged task's completed history lives in its pages' Done groups instead, so `Clear Done` never deletes page history.

### Order in Today and Upcoming

Order is derived from stored keys plus the lens, so both Macs compute the same order and the midnight carry stays `.local` with no stored position change.

- Today, top to bottom:
  1. The automatic block: due-soon and missed deadline rows, by deadline then `createdAt`.
     Not draggable.
  2. The carried group: rows whose `plannedFor` day is before today, by `plannedFor` day, then `sortKey`.
  3. The today group: rows planned for today, by `sortKey`.
  4. Rows completed today, in completion order.
- Dragging reorders within the carried group or within the today group.
  Dropping a carried row into the today group reschedules it to today, as `T` does, which resets its carry.
  A today row cannot be dropped into the carried group; it lands at the group's edge.
- Upcoming: each day's rows by `sortKey`; Someday by `sortKey`.
- A user reschedule into a day (the date keys, nudges, the date popover, inline-edit re-parse, a drag under a day header) gives the task a `sortKey` one gap below the last open row of its destination group, computed on the Mac that made the change, and sends `sortKey` with the date fields, so the other Mac stores the same key.
- A task that arrives passively (tomorrow becoming today at midnight, a deadline coming into range) keeps its key; because each group only ever compares keys that were set among the same day's peers, its order stays meaningful.

### Pages are tags

A page is identified by its tag name, lowercased (`school`, `japan-trip`).
Membership stays in task titles, so search, undo and title editing need nothing new, and two Macs creating "reading" at once get one page.
Every tag on a task in memory shows as a page in the sidebar whether or not it has a stored record; a stored `page` record exists once the page has something of its own (a display name, notes, a goal, a timeframe, the ideas kind) or was made with New Page.
A page's colour is its tag's existing colour slot (`TagColors`).
Display name: the stored `title` if set, otherwise the tag with `-` and `_` shown as spaces and the first letter capitalised (`japan-trip` shows as "Japan trip").
A task with two tags is in both pages.
Rename sets only the page's `title` field, a single synced field, so it is safe against concurrent edits on the other Mac.
Delete Page asks for confirmation naming how many tasks it holds, then, as one undo step: deletes the page record; deletes every task whose only tag is this one, including completed ones; and removes just this tag token from tasks that also carry another tag.
Deletes win over concurrent edits on the other Mac, as the sync plan's merge rule already says; the tag-token removal is a title edit like any other.
Completed tasks that carry a tag, and all steps, are exempt from the 7-day memory hiding, so pages, goals and Delete Page see their whole history; untagged completed tasks keep today's rule.

### Data model

One new migration, `v3_pages`, run only after `VACUUM INTO` writes `tasks-backup-pre-v3-<yyyy-MM-dd>.sqlite` beside the database (skipped if that file exists), adds:

- `task.deadline_at REAL` (Unix seconds, NULL for none), `task.deadline_has_time INTEGER NOT NULL DEFAULT 0`, `task.parent_id TEXT` (NULL unless the task is a step).
- `page(tag TEXT PRIMARY KEY, title TEXT, notes TEXT, kind TEXT NOT NULL DEFAULT 'list', goal_target INTEGER, goal_start REAL, goal_end REAL, timeframe_label TEXT, timeframe_end REAL, created_at REAL NOT NULL, updated_at REAL NOT NULL)`, STRICT like `task`.
- A marker that makes an older Tick refuse the database rather than silently rewriting rows without the new columns (for example `PRAGMA user_version`, checked by a guard the old build already honours, or, if no such guard exists, documented as unsupported and covered only by the backup).
  The builder must state which, with a receipt.

Steps are rows in `task` with `parent_id` set: they reuse completion, ordering (`sort_key` among siblings), undo and sync.
A step has no `dueAt`, deadline or notes in this build.
Every path that deletes a task (Delete, `Clear Done`, Delete Page, sync deletes applied locally) deletes its steps in the same undo step; undo restores them.
`Sectioning`, `openTodayCount`, the tag index, `Clear Done`, search results and the Dock badge all exclude steps through one predicate at the store boundary.

`Task` gains `deadlineAt`, `deadlineHasTime`, `parentID`; a new `Page` struct mirrors the `page` table.
A page change and a task change made by one command land in one SQLite transaction with their sync bookkeeping, as task changes do today.

### Sync format 2

`SyncWire.version` goes from 1 to 2 in slice 1.
Nothing on this branch is installed or published before Joseph's verdict, so intermediate commits never put a half-finished format on a Mac.

- New task fields `deadlineAt`, `deadlineHasTime`, `parent` join `SyncField`.
- A record is complete when it has every **format-1** field.
  The new fields are optional and default to none.
  This closes the hole where a task created by a format-1 Mac would never appear on a format-2 Mac (`SyncIncoming.swift`, `isComplete`).
- Pages become a second sync subject.
  A wire line, snapshot entry, outbox row and `sync_record` row says which subject it is about; a line with no subject is about a task, so format-1 input still reads as today.
  Page fields: `title`, `notes`, `kind`, `goalTarget`, `goalStart`, `goalEnd`, `timeframeLabel`, `timeframeEnd`, `createdAt`, plus delete and undelete.
  Merge is field by field, highest stamp wins, as for tasks.
  Code keyed by task `UUID` today (records, outbox, write-queue coalescing, `settle`) gains a subject-aware key rather than forcing tags into UUIDs.
- `device.json` advertises `reads: 2`.
- Reading stays strict: an unknown subject, field or op still stops reading that device, as the sync plan requires.

### Window and navigation

- A sidebar on the left (about 200 pt): Today with its open count, Upcoming, a "Pages" group listing pages alphabetically with their colour dot and open count (or goal count), a "New Page" row, and the sync status line at the bottom.
- View ▸ Show/Hide Sidebar, `Control-Command-S`, toggles it.
  With the sidebar hidden the window keeps today's 420 x 640 minimum; with it shown the minimum width grows by the sidebar's width.
- `Cmd-1` Today, `Cmd-2` Upcoming, from any focus.
  `Cmd-3` through `Cmd-9` open the first seven pages that have a stored record, in sidebar order, and the sidebar shows each such page's number at its trailing edge while `Command` is held, so a new `#tag` never silently moves a shortcut.
- The capture field, the footer, the focus machine, single-letter shortcuts, popovers, the shortcut sheet and Quick Capture keep working in every view.
- Quick Capture always switches to the Today view before focusing capture, so a thought captured from another app lands in Today, never silently in a page selected days ago.
- The selected view is remembered between launches in `UserDefaults`, like the old grouping choice.
- Rows stay exactly 34 pt and headers exactly 40 pt (`docs/renderer-notes.md`).
  A page's header (name, meta line, goal bar, notes box) sits above the list's scroll view at a fixed height, with the notes box scrolling inside itself.
  If any design needs variable-height rows, stop and raise it with Joseph, since `docs/renderer-notes.md` says that means moving to `NSTableView`.

### Capture

- Today and Upcoming: an undated capture lands in Today, as now.
- A page: the page's tag is added if the text does not name it (today's shown-tag behaviour), and an undated capture stays undated; a dated one also lands on its day.
- The chip names the destination: `Today`, `School`, `School · due Fri`, `Fri`, and so on.

### Colour

The colour rule in `docs/PLAN.md` grows by exactly these uses, and nothing else:

- The countdown box is an accent outline with accent text.
- A missed deadline uses the existing past-due red for its box fill and date text.
- A goal's progress bar fill is the accent.
- Page dots and page headers use the page's tag colour.
- "Behind pace" is secondary text, not a colour.

## Slices

Every slice ends with: all four gate commands green; its own tests; its evidence screenshots where listed; `EvidenceSurface` updated if the window's composition changed; a `docs/PLAN.md` update; a commit on `feat/today-and-pages`; a fresh-context review.

### Slice 0: Preview app

- `./Scripts/make-app.sh --preview` builds `Tick Preview.app` into `.build/bundle/` and copies it to `~/Applications/Tick Preview.app` (never `/Applications`), with bundle id `com.josephchen.tick.preview`, display name "Tick Preview", `TickPublishable` false, and a `TickFlavor` Info.plist key of `preview`.
- Under the preview flavor: the database lives in `~/Library/Application Support/Tick Preview/` and nothing ever creates or opens `~/Library/Application Support/Tick`; sync never starts; update checks never run; the Quick Capture hotkey is `Control-Option-Y`, and the File menu item and the shortcut sheet show that chord (they read it from the flavor, not a constant); the window title says "Tick Preview".
- `--seed` copies Joseph's real database into the preview folder with SQLite's backup API on a read-only connection (`file:...?mode=ro`), deletes every row of `sync_record`, `sync_outbox`, `sync_position` and every `sync_meta` key except `tagColors`, and copies the `tick.tagColors` and `tick.listGrouping` keys from the `com.josephchen.tick` defaults domain into `com.josephchen.tick.preview`.
  It refuses to overwrite an existing preview database without `--fresh`.

Rules to lock in tests: the flavor selects the data folder, disables sync and updates, and selects the hotkey and every place its chord is shown; the default flavor is unchanged; constructing the app environment under the preview flavor never resolves the real data folder.
End-to-end check: build with `--preview` and with `--no-install`; show with `plutil -p` that the bundles differ only in identifier, name and flavor, and that `codesign --verify --deep --strict` passes on both.
Do not run `--seed` until slice 13, with Joseph's go-ahead.

### Slice 1: Task fields and sync format 2

- Migration `v3_pages` (task columns and the `page` table, created empty), the pre-migration backup, and the downgrade marker decision.
- `Task.deadlineAt`, `deadlineHasTime`, `parentID` through `Database` (columns, upsert, read), `TaskChange`, sync fields, completeness, wire, snapshot, `device.json` `reads: 2`.
- No UI.

Rules to lock in tests: Done means 4(a), 4(b), 4(c) and 5; convergence suites extended to the new task fields.

### Slice 2: Page subject

- `Page`, store APIs to create, edit (title, notes, kind, goal, timeframe) and delete pages through `Command`s with undo; page changes in the same write-queue transaction as task changes.
- The page sync subject end to end: wire, snapshot, outbox, `sync_record`, `settle`.
- No UI.

Rules to lock in tests: page convergence and scenario tests from Done means 4(d); a page edit and a task edit from one command are one transaction; undo and redo of page commands.

### Slice 3: Sidebar shell and the Today view

- The sidebar, navigation, keys, window sizing and Quick Capture rule from "Window and navigation".
  The Pages group lists pages but opening one waits for slice 6 (show the rows disabled).
- Until slice 4 lands, the Upcoming row opens today's full day-sectioned list minus Today, so nothing is unreachable mid-branch.
- The Today view with the lens and the order from "Order in Today and Upcoming", including the drag rules, and Done as defined in the lens.
- Remove the tag bar, the Day | Tag switch, `ListGrouping.tag`, grouping keys and menu items; update `ShortcutGuide`, the shortcut sheet, `TickCommands`, `KeyRouter` and their tests.
- The Dock badge counts the Today view's open rows.

Rules to lock in tests: lens membership (including the tagged-undated rule and section-date classification), Today's group order and drag rules, carried rows ordering identically on two replicas after a roll, the removed keys, Quick Capture switching to Today, the badge.
Evidence: Today view with carried and planned rows, light and dark, sidebar shown and hidden, at the minimum window size.

### Slice 4: Upcoming

- One header per day for tomorrow through 7 days out (`Tomorrow`, then `Mon 19` style), one header per month after that, then Someday.
  A month header collapses past 15 rows as Later does today.
- Drop dates: under a day header, that day; under a month header, the first day of that month, or tomorrow's date if that month is the current one; under Someday, no date.
  Within a group, a drop only reorders.
  `Cmd-Up` and `Cmd-Down` cross group edges with the same dates.
- The reschedule key rule from "Order in Today and Upcoming".
- Replace the code that depends on the fixed `Section` enum for moves and layout (`move(toIndex:in:)`, `moveWithinSection`, `ListLayout`) with group-aware equivalents.

Rules to lock in tests: grouping at month and year edges, drop dates for every group kind, `Cmd-Up`/`Cmd-Down` across groups, reschedule keys matching on two replicas, the Someday rule.
Evidence: Upcoming with several days, a month header and Someday, light and dark.

### Slice 5: Search

- `Cmd-F` searches every task, whatever the view, including step titles (shown as their parent).
  While a search is active, the main area lists matches grouped by where they live (Today, Upcoming's groups, then one group per page for undated tagged tasks); Esc returns to the view.

Rules to lock in tests: a task in any view is found; steps resolve to parents; Esc order (clear text, then leave search).
Evidence: search results spanning Today, Upcoming and a page, light and dark.

### Slice 6: Pages

- Clicking a page opens its view: header (colour dot, display name, meta line), a plain-text notes box (link detection and plain-text paste as in the Cmd-I box, saved on blur or view change as one undo step), the page's open tasks by `sortKey` (dated rows show their date), then a collapsed Done group of its completed tasks.
- Capture inside a page as in "Capture".
  Rows inside a page omit the page's own tag label.
- New Page (sidebar row, File ▸ New Page, `Shift-Command-N`): an inline name field in the sidebar; slug = lowercase, spaces to `-`, characters a tag cannot hold removed; if the result does not start with a letter, prefix `p-`; if empty, the field refuses the name and says why; if taken, add `-2`, `-3`, and so on.
  The record stores the typed name as `title`.
- Rename (display name only) and Delete Page from the sidebar row's right-click menu and from a Page menu, as in "Pages are tags".
- Completed tagged tasks are exempt from the 7-day memory hiding, and tagged completed tasks leave Today's Done.

Rules to lock in tests: slug rules (letters, digits first, empty, taken), rename touching only `title`, delete semantics including completed and multi-tag tasks and undo, notes saving once, capture adding the tag and staying undated, sidebar counts, Cmd-number binding, pruning exemption across a relaunch.
Evidence: a page with notes and tasks, the New Page field, the Delete Page confirmation, light and dark.

### Slice 7: Deadlines, model and parser

- Parser: a phrase introduced by `by`, `due` or `before` sets the deadline (and its time, if named) and leaves the do-day unset; any other phrase sets the do-day as today.
  This applies to capture, inline edits, and the date popover's text field, whichever mode it is in.
  Update the required test table in `docs/PLAN.md`: `ship the deck by friday 3pm` now has title "ship the deck", deadline Fri 25 Sep 15:00, no do-day.
  The four non-matches stay non-matches.
- A task may have a do-day and a deadline.
  The date keys, nudges and `X` change only the do-day.
  Deadlines are set and cleared in the date popover, which gains a `Do | Due` mode switch (Tab switches modes), with "No deadline" in Due mode, and from the row menu's "Set Deadline…" (opens the popover in Due mode) and "Clear Deadline".
  Every path is one undoable `Command` that syncs only the deadline fields.
- The day boundary never moves a deadline.
  A deadline-only task is never carried and never gets a carry badge.
- The lens and the Dock badge include deadline rows as defined.

Rules to lock in tests: parser cases for `by`/`due`/`before` with and without times and trailing tags; lead-day entry including both DST transitions and the westward hop; missed detection for all-day and timed deadlines; boundary never touching deadlines; badge counts.

### Slice 8: Deadlines, rows and views

- Row: the countdown box sits where the carry badge sits, showing whole days left (`2`), with the date column reading `due Fri`; on the day itself no box and the date column reads `due today` (or the time, for a timed deadline); once missed, the box shows whole days since in past-due red fill and the date reads `was due Fri` in red.
  A row with both a carry and a deadline shows the countdown, not the carry.
- Today's automatic block as in "Order in Today and Upcoming".
  Upcoming: a deadline-only task sits under its deadline's day.
- The popover's Due mode and the chip (`School · due Fri`).

Rules to lock in tests: badge and date text for every state, block ordering, rows entering and leaving the block at midnight.
Evidence: Today with a countdown row, a due-today row, a missed row and a carried row together; the popover in Due mode; Upcoming with a deadline day; light and dark.

### Slice 9: Steps, model

- Steps as `task` rows with `parentID`; store APIs to add, edit, reorder, tick and delete steps through `Command`s; the cascade on every delete path; the exclusion predicate; the orphan rule; steps exempt from memory hiding and visible exactly while their parent is.
- Ticking the last unfinished step completes the parent in the same undo step, wherever the tick happens.

Rules to lock in tests: steps never appear as rows or in counts; cascade on Delete, `Clear Done`, Delete Page and remote deletes, with undo; orphan display; last-step completion and its undo; step sync and the orphan scenario from Done means 4(d).

### Slice 10: Steps, UI

- The Cmd-I box gains a "Steps" checklist above the notes.
  Return in a step adds the next step below it; Backspace in an empty step deletes it; Up and Down move between steps; a click on a step's circle, or `Command-Return`, toggles it.
  Nothing is written while the box is open; closing writes every step change and the notes as one undo step, and if that leaves every step ticked, the parent completes in the same step.
  The box grows with its steps up to a cap, then scrolls, within the 60 ms open budget.
- A row with steps shows `done/total` in secondary text just left of the date column (or of the countdown box).
- In the Today view only, a row with an unfinished step shows `<task title> › <next step>` with the task title in secondary text; its checkbox and `Space` tick that step.
- "Turn into Page" (row menu and Task menu): creates a page named after the task's title (tags stripped, slug rules from slice 6) and moves the task's notes into the page's notes; each step becomes a task in that page (undated, same order, `parentID` cleared); the task itself gains the new tag and keeps its dates and deadline; one undo step.

Rules to lock in tests: keyboard behaviour in the box, the single undo step on close, next-step display and ticking, Turn into Page and its undo.
Evidence: the Cmd-I box with steps and notes, a Today row showing a next step, a page row showing `2/4`, light and dark.

### Slice 11: Goals

- A page can have a goal: a target count and a period, set from the page header ("Add goal") as a phrase such as `12 this year`, `10 by nov 15`, `4 this month`, parsed in `TickCore`; the default period is the current calendar year.
- Progress = the page's tasks completed within the period.
  Because completed tagged tasks stay in memory (slice 6), the count comes from the store, maintained on every write path: commands, `settle`/`applyRows`, the roll, and load.
- Pace: expected = target × elapsed fraction of the period.
  The header shows the bar with a pace mark, `7 of 12`, and either `on pace` or `N behind` (N = floor of expected minus progress, shown when at least 1) in secondary text.
- Footer, in the Today view only: when its left side would otherwise be empty, it shows the goal furthest behind pace (`Reading 7/12 · 2 behind`); clicking it opens that page.
  With no goal behind, nothing new shows.
- The sidebar count for a goal page is `done/target`.

Rules to lock in tests: goal phrase parsing, counting completions from the other Mac without a relaunch, periods across year ends, pace and floor rounding, the footer choice and its Today-only rule.
Evidence: a goal page header behind pace and on pace, the footer line, light and dark.

### Slice 12: Timeframes and ideas pages

- A page can have a timeframe: a phrase such as `next summer`, `this fall`, `by december`, `this year`, `spring 2027`, parsed in `TickCore` into a label and an end date, using northern-hemisphere seasons.
  It shows as a chip in the page header and in the sidebar row's tooltip.
  It moves nothing.
- A page can be an ideas page (page header menu: "Use as Ideas Page").
  Its undated items render as bullets without checkboxes; "Make it a Task" on a bullet (row menu) schedules it for today, after which it renders as a normal row.

Rules to lock in tests: timeframe parsing including seasons across year ends; ideas rendering; Make it a Task and its undo.
Evidence: an ideas page and a page with a timeframe chip, light and dark.

### Slice 13: Hand-off

- Run every gate and the full evidence suite fresh; the verifier judges every "Done means" check.
- Update `docs/PLAN.md`, `docs/performance-contract.md`, `docs/known-issues.md`, and the sync plan's format history.
- Build `./Scripts/make-app.sh --preview`.
  Ask Joseph whether to seed it from his real data (`--seed`); only then run it.
- Hand Joseph a short "what to try" list written plainly, one line per behaviour, and tell him that shipping later means his MacBook Air will say "Update Tick on this Mac to sync." until he clicks its update offer.

## Risks and open questions

- **The Air stops syncing until updated.**
  Format 2 means the other Mac, still on today's Tick, stops reading this Mac until it updates.
  That is the designed, lossless behaviour, and it arrives when this build ships, not during it.
- **Downgrade.**
  An older Tick opening the migrated database would rewrite rows without the new columns.
  Slice 1 must either make the old build refuse it or rely on the documented backup, with a receipt for which.
- **Memory.**
  Exempting tagged completed tasks and steps from hiding grows memory over time; re-measure against the 60 MB at 5,000 tasks budget in slice 6 and record it in `docs/performance-contract.md`.
- **Search across views.**
  Grouped results are new UI and need their own evidence.
- **Performance.**
  The lens, Upcoming's grouping, per-page counts and goal counts must use the store's indexes, not re-read every title per pass (the tag-bar lesson in `docs/performance-contract.md`).

## Execution protocol

- Work one slice at a time; run the slice's end-to-end check before moving on.
- After each slice, spawn a fresh-context `reviewer` agent that sees only this plan file and the diff, and reviews first for plan compliance, then for quality.
- Two-failure rule: if the same check fails twice after a fix, stop patching.
  State the root cause in one sentence and decide whether the plan or the code is wrong before touching anything else.
- Run every gate named in Project gate facts.
  If a gate auto-fixes code, review its fixes with fresh context.
  Check what each gate actually runs; a passing gate only proves what it executed.
- The builder never declares done.
  A fresh-context `verifier` agent judges the "Done means" checks and shows receipts.

## Amendments

- 2026-10-17, slice 1, the downgrade marker: GRDB's migrator opens a database holding migrations it does not know without complaint, and today's Tick checks no `user_version`, so no guard the old build honours existed.
  `v3_pages` therefore renames the task table from `task` to `tasks`, which today's Tick does honour: its `TaskStore.load` runs `SELECT * FROM task`, fails, and shows "Saved tasks could not be loaded. Editing is disabled.", so it writes nothing.
  Receipt: a test run in a worktree of main at c65e0ef, against a fixture database migrated by this branch, printed `today's TaskStore.load on a migrated database threw: SQLite error 1: no such table: task`.
  The pre-migration backup still runs, as the way back.
  The plan's "`task.deadline_at`" and similar names refer to the renamed table.
- 2026-10-17, slice 1, convergence: `MergeConvergenceTests` covers the new task fields from slice 1, with random values.
  The store-level `SyncConvergenceTests` drives real intents, and there is no intent that sets a deadline or a parent until slices 7 and 9, so each new intent joins its random history in the slice that adds it (pages in slice 2, deadlines in slice 7, steps in slice 9, Turn into Page in slice 10, goals in slice 11).
- 2026-10-17, slice 2: the sync tables' subject columns and the `sync_record` rebuild live inside `v3_pages` rather than a fourth migration, since nothing on this branch has been installed.
  A page is whole once it has `createdAt`; its other fields are optional.
  A page's first record sends only the fields the user set plus `createdAt`, never defaults for the rest, so a first edit on one Mac cannot wipe a concurrent rename on the other (slice 2 review); when the merged state then holds more than the row this Mac wrote, the row is rebuilt from it.
- 2026-10-17, slice 3, interim behaviour until later slices replace it:
  Today's Done still holds tagged tasks completed on earlier days (slice 6 moves them to their pages);
  a click on a row's `#tag` label narrows the list on screen as `Cmd-F #tag` does (slice 6 makes it open the page);
  `Cmd-F` filters the list on screen (slice 5 searches everything);
  Cmd-3 to Cmd-9 do nothing yet (slice 6).
- 2026-10-17, slice 3, decisions the plan left open:
  the header count and the footer count what is left to do in the list on screen, so the Today header, the sidebar and the badge always agree (the footer used to count every open task, which disagreed with Today);
  the sync status line sits at the sidebar's foot while the sidebar shows, and in the footer while it is hidden, so it is never shown twice or lost;
  the sidebar's hidden state is remembered between launches, like the selected list;
  `NativeEvidenceTests.EvidenceSurface` now wraps the production `RootContent` instead of copying its layout, which removes the hazard of the copy drifting from the window.
- 2026-10-17, slice 3 review: the sidebar's Today and Upcoming icons are the system accent, as Notes' and Mail's are; the colour rule already allows the accent, so this adds no colour use.
  The preview seed no longer copies `tick.listGrouping`, which slice 3 removed.
  A carried row steps down into today's rows with `Cmd-Down` only from the latest carried day, so it never jumps over another day's carried rows.
  Showing the list already on screen keeps a `Cmd-F` filter.
- 2026-10-17, slice 4: a month group drops a row on the month's first day, or, for the month the week's days reach into, on its first day past them, not on tomorrow as the plan said: tomorrow would move the row out of the group it was dropped on, and `Cmd-Down` from the week's last day would send it back to tomorrow.
  `Cmd-Up` / `Cmd-Down` step into the next day or month whether or not it has rows, as stepping across a section edge always did.
  A drag places the row where it was dropped, with its key sent with the dates; the other reschedule paths put it one gap below the day's last row.
  A reschedule to a day the task is already planned for, or to Someday, keeps its key.
  From this slice until slice 6 opens pages, an undated task that carries a tag is on no list (the Someday rule); nothing is installed in between.
  A month orders its rows by the day they are due, then by hand, with rows ticked off today sinking below the open ones; a drop or a `Cmd` arrow inside a month reorders only among the rows due the same day, so a month's edge is crossed from its first or last row; up from Someday is the last dated group on screen.
  The six date sections' reads (`sectionedTasks`, `visibleSections`, `tasks(in:)`) stay: Done and Clear Done read them, and the tests use them to check how tasks classify.
- 2026-10-17, slice 5: `Return` in the search field hands the results the keyboard with the first selected and keeps the search, rather than ending it as `Return` ended the old filter: a search is something to act on.
  A tag label click is a search for that tag until slice 6 makes it open the page.
  Search results are in no order of the user's, so they neither fold, drag nor move with `Cmd-Up` / `Cmd-Down`.
- 2026-10-17, slice 6, decisions the plan left open:
  a page's own list has no group header of its own, since the page header above it names it; its Done keeps the usual header;
  a page with nothing in it says `Nothing here yet`, or `Nothing left to do` once only done tasks remain, and hides its meta line;
  the page header's meta line counts every task in the page, `4 open · 2 done`, while its Done group counts only what was ticked off on an earlier day;
  the notes box takes the keyboard on a click and owns every key, `Cmd-Z` included, except going to another list, the capture field or the search, which save it first;
  Clear is offered only on Today's Done: a page's Done is its history, and a search's Done is only the matches;
  the footer counts the open matches during a search;
  a page gets its tag's colour the moment it is made, by the same rule as a new tag (page tags now count as live for the colour rule);
  Delete Page's question names both counts: the tasks only the page holds, done ones included, and the tasks that keep their other pages.
  A tag label click opens the page instead of searching for the tag.
- 2026-10-17, slice 5 review, folded into slice 6: no group offers to fold or to `Clear` during a search.
- 2026-10-17, slice 6 review:
  New Page's tag keeps `_` and treats a typed `-` like a space, closing up runs of `-`; letters beyond ASCII are kept, as tags allow them (`Café & Bakery` makes `café-bakery`).
  In a search, a task with several tags shows under its first, and a tagged task ticked off on an earlier day shows under its page rather than Today's Done, which no longer holds it.
  A page record keeps its tag's colour in use, like a task carrying it; a page deleted on the other Mac frees its colour.
  The Page menu (Rename Page, Delete Page) is new menu bar surface for the plan's "a Page menu".
  A page on screen that stops existing, its record and its last task gone here or on the other Mac, gives way to Today.
  Clear Done, menu item included, is offered only on Today.
  The sidebar's name field closes, keeping nothing, on any command, a click on a row, a list, the capture field or the page's notes box.
- 2026-10-17, slice 6, OPEN for Joseph: resident memory at 5,000 tasks measures about 67 MB in the test process with Today, Upcoming and a page all drawn, over the 60 MB budget, with or without page history (keeping it costs about 1 to 2 MB).
  Almost all of it is SwiftUI drawing each list the first time (about 14 MB for Upcoming), so it comes from the sidebar's several lists (slices 3 and 4), not from slice 6.
  Receipts and the method are in `docs/performance-contract.md` under "Resident memory".
  The budget is left at 60 MB, recorded as missed; Joseph decides whether to raise it or to spend a slice on cutting SwiftUI's per-list cost.
- 2026-10-17, slice 7, decisions the plan left open:
  in the popover's text field a phrase with `by`, `due` or `before` sets the deadline in either mode, and any other phrase sets what the mode says, so `fri` typed in Due mode is a deadline rather than a do-day;
  `D` and the date cell always open the popover in Do mode, Set Deadline… in Due mode;
  the capture chip names a deadline (`due Fri`, `School · due Fri`) from this slice rather than slice 8, since a deadline capture would otherwise preview as nothing;
  the `NSDataDetector` fallback takes the preposition before a detected date into the phrase, so `pay rent by 2026-10-01` names a deadline and `file the paperwork on 2026-10-15` no longer keeps `on` in its title;
  `DeadlineState` (ahead, due today, missed) is the one definition of missed for the rows slice 8 draws, counted in calendar days like the carry rule;
  Set Deadline… and Clear Deadline have no key, so no single letter changes meaning; besides the row menu they are in the Date menu, beside Choose Date…, so every row command is reachable from the menu bar as the others are.
- 2026-10-17, slice 7 review: `Tab` typed in the popover's field flips the mode and keeps the keyboard in the field; `Shift-Tab` flips it too; an inline edit naming the deadline a task already has records no deadline change.
- 2026-10-17, slice 8, decisions the plan left open:
  a row speaks of its deadline (box and `due` text) when it has no day to do it, or the deadline is within three days or missed; a task with a day and a far deadline shows its day and its carry, so Upcoming's day groups stay about days;
  the countdown box shows only inside the three lead days, so a deadline-only row further out reads `due Oct 30` with no box;
  a timed deadline missed earlier today shows no box (zero days since) and reads `was due 9 AM` in red;
  a ticked-off row shows no deadline box and no red;
  `due today` and `due 3 PM` are drawn in primary text, the loudest a date gets short of red, which adds no colour;
  a deadline-only row reordered within its own Upcoming day stays deadline-only; dropped under another day it takes that day to do it, as any drop does, and dropped on Someday it stays where it was, since it has no day to take away.
- 2026-10-17, slice 8 review: a row speaking of its deadline shows no carry even when it has no box (due today, missed earlier today); a ticked-off row with a day shows its day, not its deadline; a missed deadline more than six days back reads `was due Sep 1` with no year, since the red box counts the days; a day's rows and its deadline-only rows are ordered as one group; search shows a deadline-only tagged task once, under its deadline's day.
  Evidence now drives the popover with real key presses after leaving its field.
- 2026-10-17, slice 8: the date popover never sets its own focus to `false` when its field becomes active; SwiftUI carried that out after the field had taken the keyboard and resigned the field after its first keystroke.
  Found by the slice 8 evidence typing into the field, which no test had done before.
- 2026-10-17, slice 9, decisions the plan left open:
  a step is hidden from memory exactly while its task is (the plan's "exempt from memory hiding and visible exactly while their parent is"), so an old untagged task's steps never surface as orphans;
  a step that arrives for a task sync already holds as deleted is deleted on arrival, as this Mac's own delete, rather than shown as an orphan until the other Mac's cascade arrives;
  reopening a step leaves its task as it is, and ticking a step of a ticked-off task does not tick it again;
  the parser never runs on a step's title, since a step has no day;
  a step has no steps.
- 2026-10-17, slice 9 review: the cascade that follows a delete made on the other Mac is not undoable here, since the delete was not this Mac's; it goes out as this Mac's own deletes.
  Rather than every path building its own cascade, the store keeps one invariant: after any change it applies (a command, an undo or redo, a batch from the other Mac, the start of sync) no step lives on whose task sync holds as deleted, and undo never brings such a step back; the convergence check asserts it.
  A step takes no tag colour; the date intents, the date keys, nudges, a deadline and the parser refuse a step whose task is here, while a loose step, whose task is missing, is a task like any other.
  Steps are found through an index rebuilt once per change to the tasks, so a list's step counts never walk the array per row.
- 2026-10-17, slice 10, decisions the plan left open:
  the box ends its checklist with an Add a step line, where `Return` adds a step and stays, so a list can be typed without the mouse; what is typed there and not entered is kept on close, as notes are;
  the notes keep taking the keyboard when the box opens, as before steps;
  a ticked-off step's line is dimmed, not struck through, since it stays editable;
  Turn into Page shows the new page, and a ticked-off step stays ticked off as a task in it;
  only the Today view stands a row for its next step; a search shows rows as their tasks.
- 2026-10-17, slice 10: a line of the checklist taking the keyboard reports it from inside AppKit's hand-over; an unchanged write of the focus there re-rendered the box mid-way and sent the line to take the keyboard again, for ever.
  The focus is now written only on a real change.
  Found by the evidence driving real keys in the box.
- 2026-10-17, slice 10 review: closing the box deletes only steps it opened with, so a step the other Mac added while it was open stays, and one the other Mac deleted is not brought back; Turn into Page sets, sends and undoes only the fields it changes; it is offered only for a title that names a page; Add a step stays in sight below a capped list, which scrolls to the line with the keyboard; `Up` on the notes' first line goes to Add a step, and `Backspace` in an empty Add a step goes to the last step.
  The notes box's open is measured by a `notes.open` signpost and held to the 60 ms popover budget by the evidence, with eight steps (about 30 ms in a debug build).
  Turn into Page and the box's close join the convergence history.
- 2026-10-17, slice 11, decisions the plan left open:
  progress is counted from the tasks in memory on every read rather than kept as a running count, which is right after any write path by construction, since a page's history is never hidden; it is bounded at 5,000 tasks like the other reads;
  the goal phrases are a count, then nothing (this year), `this year`, `this month`, `this week`, `next month`, `next year`, `by <date>` or `by end of year` and `by end of month`; anything else is refused with examples;
  the goal field holds the keyboard as the sidebar's name field does, and closes keeping nothing on any command, list or click;
  the bar is 140 pt with a pace mark; right-click the goal to change or remove it;
  footer ties go to the page name that sorts first.
- 2026-10-17, slice 11 review: a goal whose period is over is behind no longer: the header reads `ended`, or `done` when it was met, with no pace mark, and the footer passes it over; a whole shortfall is not read as one less after floating point; Page ▸ Set Goal… and Remove Goal reach the goal from the menu bar; the goal field closes when the page's notes box takes the keyboard, and counts only while its page is on screen.
- 2026-10-17, slice 12, decisions the plan left open:
  `next` with a season names the first one not yet begun, so in late September `next summer` is Summer 2027, as people mean it, while `this summer` is the season of that name not yet over, the same one;
  the timeframe phrases are a season with `this`, `next`, a year or nothing, `this year`, `next year`, a year alone, `this month`, `next month`, and `by <month> [year]`; anything else is refused with examples;
  the header's goal and timeframe share one field, so at most one shows, and opening one closes the other keeping nothing;
  the header gains a `…` menu at its right with the goal, the timeframe and the page's kind, which Page ▸ also offers;
  an idea is an open task in an ideas page with no day and no deadline: a task ticked off before the page became an ideas page stays done and can be reopened, and `Space` cannot tick an idea off;
  ideas are counted apart from tasks: the header reads `3 ideas · 1 open`, and the sidebar and the footer count only the tasks;
  on a page with no tasks the header's count is left out rather than kept invisible, so "Add goal" starts its line.
- 2026-10-17, slice 12 review: an idea is reachable without the row menu, through Task ▸ Make it a Task and, for VoiceOver, a bullet read as `Idea` with Make it a Task as the row's action; a timeframe whose end has passed dims and says `ended`, as a goal does, so the stored end is used; the chip keeps its size beside a long name at the narrowest window, which the evidence now shows; a mounted-view test proves an ideas page draws bullets for its ideas and a checkbox for its task, by pixels, since SwiftUI builds no accessibility tree until an assistive client asks.
- 2026-10-17, slice 1 review: a whole task is sent with its optional format 2 fields first (`SyncField.sendOrder`), so a Mac reading part of the batch never shows a step as a loose row; backups are written under a temporary name and moved into place; a format 1 line carrying a format 2 field is malformed.
- 2026-10-21: slice 1 of [Simpler Today and Pages](2026-10-21-simpler-today-and-pages.md) removed page notes, ideas pages, goals, timeframes, the page header's `…` menu and Turn into Page, and cut the `page` table and format 2's page fields down to `title` and `createdAt`, in place; the decisions and amendments above about those features record what was built, not what ships.
- 2026-10-21: slice 2 of [Simpler Today and Pages](2026-10-21-simpler-today-and-pages.md) gives a task a date only when its words name one, makes `before` name the day before, adds the Inbox, renames Upcoming to Scheduled without Someday, and moves the numbered pages to `Cmd-4` to `Cmd-9`; the capture, Quick Capture, Upcoming and Someday decisions above record what was built, not what ships.
- 2026-10-21: slice 3 of [Simpler Today and Pages](2026-10-21-simpler-today-and-pages.md) takes the Do | Due switch and Set Deadline… out of the date popover and the menus, puts a sentence saying what the task has on top, makes No date take away the day and the deadline, and drops the capture field's hint line; the slice 7 and 8 decisions above about Due mode and `Tab` record what was built, not what ships.
- 2026-10-21: slice 4 of [Simpler Today and Pages](2026-10-21-simpler-today-and-pages.md) shows a task's steps as small subtask rows under it in every list, to select, tick, edit in place, reorder and delete, takes the checklist out of the notes box, and drops the `2/4` count and the Today view's `task › next step`; the slice 10 decisions and amendments above about the checklist, the count and the next step record what was built, not what ships.
- 2026-10-21: slice 5 of [Simpler Today and Pages](2026-10-21-simpler-today-and-pages.md) adds subtasks from a `+` that shows on a task's row under the pointer and opens an empty subtask row in place, where `Return` adds one after another; the checklist's `Add a step` line of slice 10 is gone with the checklist.

## Learnings


- Slice 6, keyboard hand-over: AppKit makes a clicked text view the window's first responder before it calls that view's `becomeFirstResponder`, and SwiftUI runs a synchronous update in between.
  `CaptureTextField` re-asserts the focus machine on every update, so it took the keyboard straight back from the page's notes box and the box was never told; the receipt was a stack trace of `takeKeyboard` inside `makeFirstResponder(notes)`.
  Any new text view outside the focus machine must either tell the machine before AppKit moves the keyboard or rely on the deferral now in `CaptureTextField.updateNSView`; a test that hands it the keyboard with only the list focused will not catch this, so start from the capture field holding it.
- Slice 6, evidence harness: the test process is never the active app, so its window is never key and a synthesised click moves no keyboard; `window.makeFirstResponder` stands in for a click into a text view.
  `NSTextView.mouseDown` tracks the mouse until a mouse-up arrives and hangs the run if called directly.
  No event loop runs, so posted `flagsChanged` events never reach a local monitor; state a monitor sets belongs on the controller, where a test can set it.
  Vision drops apostrophes and misreads ⌘ and small grey text; compare letters and digits only.
- Slice 6, memory: `phys_footprint` of a process that has just written 5,000 rows is inflated by that write; seed in one run and measure in a fresh process.
- Slices 8 and 10, more hand-over: a view must never write `false` to its own SwiftUI focus once its field is active, since SwiftUI carries the write out after the field has the keyboard and resigns it; only ever claim focus.
  A callback that reports "I took the keyboard" from inside AppKit's hand-over must not write state that is already true: the unchanged write re-renders mid hand-over and loops.
  A popover's text view is not its window's first key view; set `window.initialFirstResponder` to it, or AppKit gives the keyboard to the first control.
- Slice 10, the harness again: fetch `field.currentEditor()` afresh after each hand-over, since a held field editor goes stale; settle the popover's own window as well as the main one; log with `NSLog`, since buffered `print` output is lost when a hung test is killed.
- Slice 12: SwiftUI builds no accessibility tree in a test process until an assistive client asks, so a rendering rule (a bullet in place of a checkbox) is proved by diffing pixels of the same rows in two states, restricted to the column that should change.
  A test that sets up state through the controller must also set the focus mode the user would be in: a check of `Space` on an idea passed for the wrong reason because the focus was not browsing; a mutation of the guard caught it.
- Slice 12: write the parser test from what a person means, not from what the first implementation did; `next summer` in late September first shipped as the summer after next, and the test written beside it locked that in.
- Gates and tooling:
  `swift package clean` empties `.build`, so helper scripts kept under `.build/scratch` vanish when a verifier cleans; keep anything a later slice needs in the scratchpad or recreate it from the plan.
  `swift test --filter` on one test prints `Executed 1 test`, not `tests`, so a grep for `Executed .* tests` prints nothing and looks like a hang.
  In zsh `status` is read-only; the gate script runs under bash.
  The project-boundary hook refuses Bash commands containing backslash sequences it reads as Windows paths, writes outside the repo (a `git worktree add` into the scratchpad included) and `osascript -e`; write scripts with the Write tool, keep throwaway checkouts in the git-ignored `.build`, and quit an app with `pkill -TERM -x`.
  Scripts that edit docs must be idempotent: two early ones, re-run, duplicated a `PLAN.md` section and dropped an amendment; assert each anchor occurs exactly once and guard additions on their absence.
- Flake watch: one full evidence run took 96 seconds and failed once in slice 9; three later runs and every run since passed, and it was not reproduced.
  If it recurs, keep its output: the run time suggests a settle loop waiting on a display that slept.
