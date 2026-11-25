# Tick - implementation spec

This is the authoritative spec.
Where this file and any other document disagree, this file wins.
The reviewable design rationale lives in `.lavish/todo-mac-app-plan-20260922.html`, but no agent needs to read it.

Tick is a native macOS todo list.
One window with a sidebar: Inbox, Today, Study, then pages.
The Inbox is everything still to do; Today is only what is for today.
Today is a lens, not a box: it shows only what needs you today, wherever the task lives.
You type a sentence like `ship the deck by friday 3pm` and it becomes a task with a deadline on it.
Dates come only from the words you type or a date you pick for them from the capture chip, and from Today: a task typed into Today with neither is for today.
Anywhere else a task with neither has none, and waits under the Inbox's No date, and in its page as well when it carries a tag.

## Non-goals

No calendar view, no recurrence, no iPhone app, no settings window, and no notifications but the one a study timer posts when it reaches zero.
Pages only group a tag's tasks: no notes, headings, tables, images or blocks of their own, no reordering pages by hand, and no changing a page's tag once it exists.
Subtasks are one level deep and have no dates, notes or tags of their own.
No history of what was done: a ticked-off task leaves every list, and only `Cmd-Z` brings it back.
No sync with anything but your own other Mac, and that only through files in iCloud Drive (see [the sync plan](plans/2026-10-08-mac-sync.md)): the `Tick Sync` folder in iCloud Drive, one folder per Mac, merged field by field.
No network code is linked into the binary at all: Tick only reads and writes files, and macOS's own iCloud daemon moves them.

## Platform and layout

Swift 6, Xcode 16, macOS 14 deployment target, Apple Silicon.
Swift Package Manager, not an Xcode project.
Exactly one third-party dependency: GRDB.swift (SQLite toolkit).

```
Package.swift
Sources/TickCore/          pure logic, no SwiftUI, fully unit tested
Sources/Tick/              the SwiftUI app, thin
Tests/TickCoreTests/
Tests/TickAppTests/
Scripts/make-app.sh        assembles Tick.app around the SPM binary
Scripts/make-icon.swift    draws the app icon into Resources/AppIcon.icns
Resources/Info.plist
Resources/AppIcon.icns
docs/
```

`TickCore` must not import SwiftUI or AppKit.
Core rules are tested in `TickCoreTests`; keyboard routing, focus, and view helpers are tested in `TickAppTests`.

SwiftUI `@main App` types misbehave when run as a bare SPM executable (activation policy, menu bar).
`Scripts/make-app.sh` therefore builds a universal binary (`swift build -c release` once per architecture, joined with `lipo`) and assembles a real `Tick.app` bundle around it with `Resources/Info.plist`, ad-hoc signs it with `codesign -s -`, and installs to `/Applications/Tick.app`, removing any copy an older version of the script left in `~/Applications`.
The app icon is drawn in code by `Scripts/make-icon.swift`, which writes `Resources/AppIcon.icns`.

### Tick Preview

`Scripts/make-app.sh --preview` builds `Tick Preview.app`, for trying a branch beside the real Tick on the same Mac.
It installs to `~/Applications`, never `/Applications`, and is never publishable.
Its bundle id is `com.josephchen.tick.preview`, its name and executable are "Tick Preview", and its Info.plist carries `TickFlavor = preview`.
`AppFlavor` reads that key, and everything that could let the two Ticks touch each other comes from it:

- The database lives in `~/Library/Application Support/Tick Preview/`; the preview never creates or opens the standard `Tick` folder.
- Sync never starts and self-update never runs, so nothing reaches the `Tick Sync` folder or the other Mac.
- Quick Capture is `Control-Option-Y`, and the File menu and the shortcut sheet show that chord, read from the flavor.
- The window title says "Tick Preview".
- The study timer's menu bar item calls itself "Tick Preview study timer" in its tooltip and to VoiceOver, its menu begins with "Tick Preview", and its marks are its own, so the two items tell apart at a glance (see [The menu bar](#the-menu-bar)).

`--seed` (with `--preview`) copies the real database into the preview's folder through SQLite's backup API on a read-only connection, then deletes every row of `sync_record`, `sync_outbox` and `sync_position` and every `sync_meta` key except `tagColors`.
It also clears `study_session.timed_here` on every session, where the table exists, so a session the real Tick's timer is running is never the preview's own running timer, and keeps every other column of every row.
It copies the `tick.tagColors` default from the real Tick's domain, and refuses to replace an existing preview database without `--fresh`.
`Scripts/seed-preview.swift` does the copying.

## Data model

Tasks live in one table of thirteen columns, `tasks`, which holds exactly what the list shows.
Beside the ten columns every task had before, `deadline_at` and `deadline_has_time` hold a deadline separate from the day the task is planned for, and `parent_id` is set on a step to the task it belongs to (see [Today and Pages](plans/2026-10-17-today-and-pages.md)).

A subtask (a step, in the code) is stored as a task row with `parent_id` set, so it reuses completion, ordering (`sort_key` among its siblings), undo and sync.
It has no day, deadline or notes, shows only as a row under its task (see [Subtasks](#subtasks)), is never in any count, tag index or badge, and the parser never runs on its title.
Every path that deletes a task deletes its steps in the same undo step: Delete, Delete Page, and a delete from the other Mac, whose cascade this Mac sends back as its own deletes, so a step added on one Mac while the other deleted its task is deleted on both.
Ticking off a task's last open step ticks off the task in the same undo step.
A step whose task is missing is an orphan and shows as a loose task.
The `page` table holds what a page has of its own beyond the tasks its tag files into it: its display name and when it was made (`tag`, `title`, `created_at`, `updated_at`).
A page is its tag, so its row is keyed by the tag, lowercased; a tag with no row is still a page.
A page row exists once the page has a name of its own or was made with New Page, and its first rename makes one.
Page changes are `Command`s with undo like task changes, and a command that changes a page and tasks saves them in one transaction with their sync bookkeeping.

The `study_session` table holds every stretch of timed study (see [Study Timer](plans/2026-10-21-study-timer.md)): its id, its class as a page's tag or none, when it started and when it ended, with no end while it runs, `created_at`, `updated_at`, and `timed_here`, which says this Mac's timer started it.
A session is a class, a start and an end, and nothing more: "a timer for length of time spent on a class" ([One Clock](plans/2026-10-22-one-clock.md)).
A database whose `study_session` table still has the `kind` column an earlier, unreleased build gave it is refused when it is opened, before anything is written to it, and the window says storage is unavailable, since this build could save no session there.
The running session is a row like any other, so a quit, a crash or a relaunch keeps it running from the same start.
At most one session runs on a Mac: starting one first ends the one this Mac is running, in the same undo step, and a session shorter than 30 seconds is discarded when it ends, so a mis-click leaves no trace.
A session the other Mac is timing runs beside it, since each Mac times its own work, and both count; `timed_here` is never synced, so only the Mac that timed a session ends it with its timer, while giving a session an end in its editor reaches the Mac timing it (see [Fixing the record](#fixing-the-record)).
A session's class is its page's tag, so renaming the page keeps its time, and Delete Page leaves its sessions as they are: unfiled time while no page has that tag.
A session's start and end sync as one unit, its interval: every change to either sends both under one stamp, so where the two Macs change one session's times at once the later change's whole interval wins, and the merge never puts one Mac's start with the other's end, which could end a session before it starts though each Mac's own edit was valid; its class still merges on its own.
The two go to the other Mac in one append, since a publish never ends between two ops that share a stamp.
That holds within one append: should iCloud deliver only part of the file, a pull can read the start's line without the end's after it and show one Mac's start with the other Mac's end for a moment, marked `times conflict` when that end comes first (see [Fixing the record](#fixing-the-record)), until the next pull reads the rest and both Macs converge.
Starting, ending, editing, adding and deleting a session are `Command`s with undo, like page changes; the rules an edit keeps are under [Fixing the record](#fixing-the-record).
The timer and the totals are under [The study timer](#the-study-timer).

The `v3_pages` migration added those columns and the `page` table, and renamed the table from `task` to `tasks`.
The rename is what makes a Tick from before it refuse the migrated database: its first read, `SELECT * FROM task`, fails, so it loads nothing, disables editing and writes nothing, rather than rewriting rows without the new columns.
The `v4_sessions` migration added the `study_session` table and changes nothing an older Tick reads, so a Tick from before it still opens the database and never sees the sessions, and its sync refuses the session rows of the sync tables rather than sending anything without them.
Before either migration runs on an existing database, `VACUUM INTO` copies it whole beside it, unless that file already exists: to `tasks-backup-pre-v3-<yyyy-MM-dd>.sqlite` when `v3_pages` runs, or to `tasks-backup-pre-v4-<yyyy-MM-dd>.sqlite` when `v4_sessions` is the first to run.
That copy is the way back to an older Tick.

Four more tables hold sync's bookkeeping, and stay empty on a Mac that does not sync (see [the sync plan](plans/2026-10-08-mac-sync.md)):
`sync_record` keeps each task's, page's and study session's merged sync state, every synced field with the stamp it was written under plus its newest delete or undelete, deleted ones included;
`sync_outbox` queues the changes this Mac made that the other Mac has not been sent yet;
both say which subject each row is about (`task` with the task's id, `page` with its tag, or `session` with the session's id);
`sync_meta` keeps this Mac's sync device id, the hardware UUID it was made on, its clock, and every tag colour choice either Mac has made, with its stamp;
`sync_position` keeps how far this Mac has read each other device's changes.
Every change to `tasks`, `page` or `study_session` is written in the same transaction as its sync bookkeeping, so one is never saved without the other.
Study sessions sync as the third subject, from sync format 3 on; the sync plan's format history says what each format carries.
`updated_at` is never synced: undo moves it backwards, so it stays each Mac's own.

The schema and indexes are owned by [Migrations.swift](../Sources/TickCore/Store/Migrations.swift); storage encoding and connection pragmas are owned by [Database.swift](../Sources/TickCore/Store/Database.swift).
Dates are stored as Unix seconds; a `NULL` due date means the task has no day to do it.

The database file lives at `~/Library/Application Support/Tick/tasks.sqlite`.

`due_has_time` distinguishes an all-day task from a timed one.
It picks the date column text, decides whether the red past-time treatment can apply at all, and places new all-day tasks above timed ones on the same day. Manual ordering takes precedence after insertion.

`planned_for` is the day the user last chose, carrying its original time of day.
The midnight roll never touches it.
Every reschedule path sets it to the new date.
This is what makes the carry counter a derived value.

## Architecture

Once saved tasks are loaded, edits update memory without waiting on disk.
Memory is the read path; SQLite is a durable log written behind the user.

- `TaskStore` is `@Observable` and `@MainActor` and holds `[Task]` entirely in memory.
- A mutation changes the in-memory array synchronously, so the view re-renders in the same frame.
- Writes are coalesced with a 200 ms debounce and dispatched to a serial background queue.
- The whole table is loaded with one unordered `SELECT *` at launch. There is no pagination, no cursors, no fetch windows.
- GRDB `ValueObservation` is deliberately NOT used. One process, one window, one writer, so data flows one way: memory to disk.
- Sync is the one way in from outside, and it goes through memory too: changes from the other Mac are merged into `TaskStore` as one change to `tasks`, then written behind the user like any edit. `SyncRunner` publishes the outbox 2 s after the last local change and pulls when the `Tick Sync` folder changes, the Mac wakes or Tick comes forward; see [the sync plan](plans/2026-10-08-mac-sync.md).
- Every task mutation is a `Command` value type with `apply` and `revert`. Undo, the write queue and the tests all consume the same type.
- `Command` instances are registered with the app-owned `UndoManager`, which drives Cmd-Z and the Edit menu.

Editing is disabled while saved tasks load and if storage cannot be opened or loaded; the status message asks the user to restart to retry. If saving fails during Quit, Tick stays open with the unsaved changes and asks the user to retry Quit.

## Sections

Sections are a pure function of a task's date and the current clock.
Nothing about section membership is ever stored.
They are no longer lists of their own: the Inbox and Today below are drawn from them and from a task's deadline and tags.

| Section | Rule |
|---|---|
| Today | Due today, plus everything carried forward from any earlier day. |
| Tomorrow | Due tomorrow. |
| Next 7 days | After tomorrow, through seven days from today. A rolling window, NOT the calendar week. |
| Later | Any date beyond seven days out. Collapses to a single header past 15 rows. |
| No date | `due_at IS NULL`; the date column shows nothing and is still clickable. |

There is no Overdue section.
This is the design, not an omission.

Within a section, tasks sort by `sort_key` only; a ticked-off task is in no section's rows, as it is in no list.
A new task gets a `sort_key` placing it chronologically among its peers, and after that any manual drag is authoritative forever.

## The Inbox, Today and the sidebar

The window has a sidebar on the left, 200 pt wide: Inbox (a tray) with its open count, Today (a star) with its open count, Study (a timer) with today's study time, a "Pages" group listing every page alphabetically with its colour dot and open count, a "New Page" row, and the sync status line at the bottom.
Tick always opens on the Inbox with the capture field holding the keyboard, whatever list was on screen at the last quit.
Whether the sidebar is hidden is remembered between launches in `UserDefaults`.
View ▸ Show/Hide Sidebar and `Control-Command-S` toggle it; with the sidebar hidden the window keeps its 420 x 640 minimum, and with it shown the minimum width grows by the sidebar's width, a narrower window growing to it.
The sidebar takes the keyboard only for the name field New Page and Rename open.
`Cmd-1`, `Cmd-2` and `Cmd-3` show the Inbox, Today and Study, and the View menu lists the three.
`Cmd-4` through `Cmd-9` open the first six pages that have a record of their own, in sidebar order, so a new `#tag` never moves a shortcut; while `Command` is held each of them shows its key, `⌘4`, at its trailing edge in place of its count, and the Inbox, Today and Study show `⌘1` to `⌘3` the same way, while a page with no digit shows nothing there.

### Pages

A page is its tag: every task carrying `#school` is in the school page, and a task with two tags is in both.
Clicking a page shows it: a header with the page's dot and its name, then the page's study this week and its timer button (see [The study timer in the window](#the-study-timer-in-the-window)), then its open tasks by `sort_key`, dated ones showing their date.
The sidebar counts what is open, so the header does not.
Its rows leave out the page's own tag label, since the header names it, and keep any other.
The header sits above the list at a fixed height, so rows stay 34 pt.
A page with nothing in it says `Nothing here yet`, or `Nothing left to do` once every task in it is ticked off.

New Page (the sidebar's New Page row, File ▸ New Page or `Shift-Cmd-N`) opens a name field in place of the row, which holds the keyboard as the capture field does.
`Return` makes the page and shows it, `Esc` makes nothing.
The page's tag is made from the name: lowercased, spaces as `-`, anything a tag cannot hold left out, `p-` in front when it does not start with a letter, and `-2`, `-3` and on when a page has it already; the name as typed is the name it shows.
A name with nothing a tag can hold is refused under the field: "A page name needs a letter or a number."
A new page gets its own colour straight away, by the same rule as a new tag.

A page with no name of its own is called its tag as the tasks write it, `-` and `_` shown as spaces, and never capitalised for it: `#hw` is "hw" and `#SBP` is "SBP".
When tasks write a tag differently, the newest task's way wins, so writing `#SBP` once renames the page `#sbp` made.
The capture chip already names it as the field writes it.

Rename (the page row's right-click menu, or Page ▸ Rename Page) opens the same field on the page's row and changes only the name the page shows, never its tag.
Color (the same menu) lists the seven tag colours by name, each with its swatch and the page's own checked; choosing one gives the page's tag that colour, and a tag already wearing it takes the page's old one, so two tags never come to share a colour by a choice, in one undo step that syncs like any other.
Delete Page (the same menu, or Page ▸ Delete Page) asks first, naming how many tasks go and how many keep their other pages, then, as one undo step, deletes the page's record, every task only it holds, done ones included, and just its tag from tasks in another page as well.

Typing into the capture field inside a page adds the page's tag when the text does not name it, and an undated capture stays undated there, as it would in the Inbox; a dated one lands on its day as well.
The placeholder says `Add to school…` and the chip names where the task goes: `school`, `school · Fri` or `school · due Fri`.
Quick Capture shows the Inbox first (see [Keyboard](#keyboard)).

### The Today lens

The Today view shows what needs you today, classified against the store's section date, not the wall clock, so it agrees with the Dock badge while a day roll is deferred (`Lens` in `TickCore`):

- Open tasks with a deadline today, or missed: `Lens.deadlineLeadDays` is 0, so a deadline later on waits under its day in the Inbox until the day comes.
- Open tasks planned for today, and tasks carried from an earlier day.
- Never a ticked-off task, never a subtask on its own, and never an undated task with no deadline; a subtask shows under its task.

Its header reads `TODAY` with the date and how many rows are left to do.

Top to bottom, Today orders:

1. Deadline rows, due today or missed, by deadline then creation.
   They are never dragged.
2. Rows carried from earlier days, by the day they were planned for, then by `sort_key`.
   A carried row's key was set among the rows planned for its own day, so a day coming round never interleaves keys from different days.
3. Rows planned for today, by `sort_key`.

A drag reorders within the carried rows, among those planned for the same day, or within today's rows.
A carried row dropped among today's rows is rescheduled to today, as `T` does, which resets its carry, as one undo step with the move.
A row planned for today dropped above today's rows lands at the top of its own group.
A carried row alone on its day has nothing among the carried rows to be ordered against, so dropped there it stays where it was; it moves only by joining today's.
`Cmd-Up` / `Cmd-Down` step within the group; a carried row from the latest carried day stepping down past its day's rows joins the top of today's, rescheduled; nothing steps up into the carried rows or out of Today.
The midnight carry is `.local` and changes no `sort_key`, so both Macs order carried rows the same way.

### The Inbox

The Inbox holds every open task that is not a subtask, each in exactly one group (`TaskStore.inboxGroups`), top to bottom:

1. `TODAY`, with the date and how many rows are left to do: exactly the rows the Today view shows, in its order.
2. `Tomorrow` with its date, then one group per day through seven days out (`Mon 28` style), each by `sort_key`.
3. One group per month after that (`October`, with the year when it is not this one), by the day they are due, then by `sort_key`; a month collapses to its header past 15 rows, as Later did.
4. `No date`: every open task with no day and no deadline, tagged or not, by `sort_key`, so captures land at its bottom in the order they were added.

A task with a day sits under its day, whatever its deadline; a task with only a deadline sits under the deadline's day or month, with its `due` date, whatever its tags.
A task Today shows is under Today alone.
A tagged task shows its tag label, as in every list, and is in its pages as well.
Empty groups are left out, and the Inbox says `Nothing in the Inbox` when it has nothing.
The sidebar counts every open task in it.
The capture field's placeholder is `Add a task…`.

A drop within a group only reorders and never touches a date, and a month's rows reorder only among the rows due the same day.
A row dropped under another day or month takes that group's date, all-day, as one undo step with the move: a day's day; a month's first day, or, for the month the week's days reach into, its first day past them, so the row stays in the group it was dropped on.
A row dropped under Today is rescheduled to today among today's rows, as a carried row dropped there is (see [The Today lens](#the-today-lens)), and Today's deadline rows are never dragged, as in Today.
A row dropped under No date loses its day and its deadline, as No Date does, in one undo step with the move.
`TaskStore.dropRule(for:into:)` is the one rule for every drop in every list, so the gap a drag opens is where the row lands.
`Cmd-Up` / `Cmd-Down` step Today's rows as in Today, and No date's among themselves, never giving a date.
A day's or a month's rows step within the group and past its edge into the next day or month, whether or not it has rows yet, with the same dates: stepping up lands below that group's rows, stepping down above them; nothing is above tomorrow, and down from a month is always the next month.
Nothing steps between Today, the days and No date: a date key or a drag gives a row another group's date.

### Ticking off

Ticking a task off, by its checkbox, `Space`, its menu's Complete, or ticking off its last open subtask, takes it out of every list at once: the Inbox, Today, its pages and a search.
Its subtasks go with it, and a ticked-off subtask leaves its task's rows the same way.
On screen the row fades out where it is, whole, over 0.25 s (`easeOut`, `Theme.tickAwayAnimation`), its checkbox filled, and only then do the rows below close up over its place (`Theme.tickCloseAnimation`); with Reduce Motion on it goes at once (see [Visual spec](#visual-spec)).
Only a row ticked off shows its checkbox filled as it goes: a row deleted, or left out by a search, fades with its circle as it was.
The fade follows ticks alone (`TaskStore.tickedOffRevision`), so a capture, an add, a delete or an edit animates as it did before.
The selection never stays on a row that has left the list on screen, whatever took it away: a tick, a date key, an undo, a redo, the day roll or the other Mac's change (`TaskStore.keepingSelectionOnScreen`).
It moves to the row that takes its place, the next one below, else the last one above, as after `Cmd-Delete`, so `Space` twice ticks off two neighbours and no key acts on a row that is not shown.
A change that shows another list, as when the page on screen goes away, selects that list's first row unless it shows the selected one, as showing any list does.
The rule reads no list of its own: the list before the change is the one the window last drew, and after it only the selected row, and the rows next to it when it left, are asked whether they are on screen.
The selection moves at once: `Space` tints the row below as the ticked row starts to fade, where that row still is, and only one row is ever tinted.
From the moment of a tick or its undo, for as long as the rows fade and close up or part, about 0.45 s (`Theme.tickMotionDuration`, from the fade's and the close's own lengths), the other Mac's changes wait (`TaskStore.rowMotionDuration`), so a row arriving then never lands over a row that has not moved yet; with Reduce Motion on nothing waits.
`Cmd-Z` puts the row back where it was, because ticking off never touches its `sort_key`; nothing on screen offers to reopen a task.
The row stays in the database and keeps syncing, and the day boundary's hiding of old completed rows is unchanged (see [Carry-forward](#carry-forward)).

## Carry-forward

The centrepiece behaviour. At the day boundary, for every open task whose due date is before today:

1. `due_at` is set to today.
2. `due_has_time` is cleared to 0. A carried task becomes all-day, because the 9:30 appointment did not happen and keeping the hour would show a red row the user could not have avoided.
3. `planned_for` is NOT touched.

A completed task was carried until the day it was ticked off, so at the boundary one still due before that day is settled on that day, all-day.
`Away N days · M carried` counts only the open tasks carried into today.
A task that comes back open, by undoing its tick or from the other Mac, and is due before today is carried to today at once, all-day, rather than waiting for the next boundary; redoing the tick puts back the exact date it had.
`DayBoundary.carryDay(of:now:calendar:)` owns the rule.

The carry counter is derived, never stored:

```
carriedDays = max(0, calendarDays(from: startOfDay(planned_for), to: startOfDay(due_at)))
```

It cannot drift if the app misses a midnight or sleeps for a week, because there is nothing to catch up.
`max(0, ...)` clamps a westward timezone hop rather than going negative.

Display: nothing at 0, otherwise just the number, in a box that is pale yellow at 1 day and turns a step warmer each day, through orange, until it is red at 7 days or more.
There is no glyph: an arrow such as `↻` reads as "repeats", which a carried task does not.

The counter resets to zero whenever the user makes a fresh decision, because every reschedule path assigns `planned_for = the new date`.

Completed work is never automatically deleted.
A ticked-off task is in no list, and its row stays in the database (see [Ticking off](#ticking-off)).
Untagged entries more than 7 calendar days old are hidden from memory while their SQLite records are retained; a tagged task is never hidden, so a page keeps its whole history, and a step is hidden exactly while its task is.
Undo restores their visibility.
For explicit deletion, see [Keyboard](#keyboard).

### Boundary mechanics

Driven by notifications without an idle polling timer:

- `.NSCalendarDayChanged`
- `.NSSystemClockDidChange`
- `.NSSystemTimeZoneDidChange`
- `NSLocale.currentLocaleDidChangeNotification`
- `NSWorkspace.didWakeNotification`

The whole boundary is a single `RollDayForward` command, animated with `.snappy(duration: 0.22)`, so one Cmd-Z reverses an entire day.
If a drag or an inline edit is in progress the transaction is deferred until the interaction ends; rows are never yanked out from under the cursor.
The section date and calendar context change with the boundary command and are restored by undo, including across timezone changes.
Scroll position anchors on the selected row.
After a long absence the footer shows `Away N days · M carried` until the first interaction. Never a modal, never a notification.

All date arithmetic goes through `Calendar`, never arithmetic on seconds.

## Ordering

`sort_key` is a `Double`, not an integer position, so a drag rewrites exactly one row.

```
gap        = 1024
minimumGap = 1e-4

between(nil, b)  = b - gap        // dropped at the top
between(a, nil)  = a + gap        // dropped at the bottom
between(nil, nil)= 0              // first task in an empty list
between(a, b)    = (b - a) > minimumGap ? a + (b - a)/2 : nil   // nil means rebalance
```

Rebalance renumbers the rows a key is placed among at `index * gap`.
It is expected to run approximately never.

## The parser

A hand-written scanner over the trailing tokens of the input, and failing them the leading ones.
No `NSRegularExpression` anywhere.
It runs on every keystroke and must parse a 300-character worst case in under 4 ms.

Used in three places: the capture bar, the date popover's text field, and inline title editing.

Dates come only from the words: input with no date phrase has no day and no deadline, wherever it is typed.
A phrase introduced by `by`, `due` or `before` names a deadline and leaves the day to do it unset; any other phrase names the day to do it.
`by` and `due` name the day the phrase says; `before` names the last day before it, so `before thursday` is due Wednesday and `before oct 15` is due 14 October.
That day is never earlier than today, so `before today` and `before tomorrow` are both due today.
A `before` phrase with a time keeps the time as the deadline's: `before 5pm` is due at 5 PM today, and `before friday 3pm` at 3 PM on Friday.
A capture that names only a deadline has no day of its own, and the chip says `due Fri` (`school · due Fri` inside a page).
An inline edit that names a deadline sets it and leaves the day to do it as it was.

| Typed | Result, with `now` on Tuesday 22 September 2026 |
|---|---|
| `call mom` | no date: the Inbox |
| `call mom today`, `today call mom` | do today |
| `call mom tomorrow`, `call mom thursday`, `call mom next week` | do Wed 23, Thu 24, Mon 28 September |
| `essay by friday`, `essay due friday` | deadline Fri 25 September |
| `essay by tomorrow` | deadline Wed 23 September |
| `essay before thursday` | deadline Wed 23 September, the last day before Thursday |

```
PHRASE   := PREP? ( RELDAY | WEEKDAY | MONTHDAY | OFFSET ) PREP? TIME?
          | PREP? TIME

PREP     := "by" | "on" | "at" | "due" | "before" | "@"
RELDAY   := "today" | "tod" | "tonight" | "tomorrow" | "tmr" | "tom"
WEEKDAY  := ("next" | "this")? ( "mon".."sun", 3-letter or full )
MONTHDAY := MONTH INT | INT MONTH | INT "/" INT
OFFSET   := "in" INT UNIT
UNIT     := "min"|"h"|"hr"|"hour"|"d"|"day"|"w"|"week"|"mo"|"month"
TIME     := INT (":" INT)? MERIDIEM? | "noon" | "midnight" | "morning" | "afternoon" | "evening"
MERIDIEM := "am" | "pm" | "a" | "p"
```

Capture accepts scanner matches within the last 6 tokens, with bounded extra lookback to reject a truncated date phrase rather than leaving its prefix in the title. See `DueDateParser.parse(_:now:)` and `Tokenizer.trailingTokens(in:limit:)` for the bounds; a bounded token count does not bound token length or the detector fallback cost.

If the scanner finds nothing, `NSDataDetector` gets exactly one pass at the trailing half of the string.
It is looser and far slower, so it never goes first. Only a trailing match containing an explicit four-digit year is accepted, keeping relative dates independent of the detector's wall clock.

When the end of the line names nothing, the same phrase may open it instead: `today call mom` is `call mom` today, as `call mom today` is, and `tomorrow at 6 call mom` is `call mom` at 6 PM tomorrow.
The longest phrase from the first word wins, and the title is what follows it.
A title opens with ordinary words far more often than it ends with them, so the start is held to more.
It must open with a preposition, `today`, `tonight`, `tomorrow`, `tmr`, `tmrw`, a weekday spelled out, `next`, `this`, a month, `in`, or a number that a month, an ordinal, `am`, `pm`, or a colon and two digits follow.
A number right after an opening preposition is held to the same, though a slash may follow it there (`on 23/9 dentist`).
So `tom will call`, `sat exam prep`, `midnight snack`, `1/2 cup flour`, `5 a day`, `1:1 with sam` and `before 5 things` stay whole.
The phrase must stand apart from the title, by a space or by `,` `;` `:` `-` and a space, so `today's list` and `10:30-11 standup` stay whole, and a phrase followed by `night` is a name, as in `friday night lights`.
The end of the line wins when both ends name a day, and a line that is one phrase from end to end is still a title.

The bias is always toward NOT matching.
A task landing on the wrong day is a five-second fix; a silently butchered title is a lost thought.
The parser returns `nil` when nothing matches; capture scheduling is defined under [Keyboard](#keyboard).
A bare integer becomes a time only when a preposition introduced it.
This single rule is what keeps `read chapter 5` and `buy 2 tickets` intact.
A bare hour in 1...7 with no meridiem means the evening, because nobody schedules "at 6" for 6am.

Named times: noon 12:00, midnight 00:00, morning 09:00, afternoon 14:00, evening 19:00, tonight 20:00.

### Required test cases

With `now` pinned to Tuesday 22 September 2026, 10:00 local:

| Input | Title | Due | hasTime |
|---|---|---|---|
| `ship the deck by friday 3pm` | ship the deck | none; deadline Fri 25 Sep 15:00 | true (the deadline's) |
| `call mom tomorrow at 6` | call mom | Wed 23 Sep 18:00 | true |
| `taxes oct 15` | taxes | 15 Oct | false |
| `standup in 2 days` | standup | Thu 24 Sep | false |
| `water the plants tonight` | water the plants | Tue 22 Sep 20:00 | true |
| `renew passport next thu` | renew passport | Thu 1 Oct | false |
| `dentist on 23/9` | dentist | Wed 23 Sep | false |
| `review at noon` | review | Tue 22 Sep 12:00 | true |
| `read chapter 5` | read chapter 5 | nil | false |
| `buy 2 tickets` | buy 2 tickets | nil | false |
| `section 3 review` | section 3 review | nil | false |
| `pay invoice 5` | pay invoice 5 | nil | false |

The four non-matches are as important as the eight matches and must be locked in tests.

## Rescheduling

Five paths, all funnelling into one `Reschedule` command so all five share one undo, one counter reset, and one test.

1. Single letters on the selected row: `T` today, `M` tomorrow, `W` this weekend (the coming Saturday), `N` next week (the coming Monday), `X` No Date, which takes away the day and the deadline (see [Deadlines](#deadlines)).
2. `Cmd-Right` / `Cmd-Left` nudge one day, `Cmd-Shift-Right` / `Cmd-Shift-Left` nudge one week.
3. `D` or a click on the date cell opens the date popover.
4. Dragging a row under a different group's header applies that group's date, or under No date takes the day and the deadline away (see [The Inbox](#the-inbox)).
   Dropping within a group is a pure reorder and never touches the date.
5. Editing a title inline re-runs the parser on commit.

A reschedule into a day the task was not already planned for, by any path but a drag, gives it a `sort_key` one gap below the last open row planned for that day, so it lands at the bottom of the day's rows; a drag places it where it was dropped.
The key is worked out on the Mac that made the change and sent with the dates, so the other Mac stores the same key.
A reschedule to a day the task is already planned for, or one that takes its day away, keeps its key, and a day coming round by itself (tomorrow becoming today, a carry) changes no key.

The date cell is a real control at a fixed position on every row, the row's full height, including rows with no date, where it shows nothing, no dash and no badge, and is just as clickable.

### Deadlines

A task can have a deadline as well as a day to do it.
The two are separate: the date keys, nudges and every reschedule path above change only the day to do it, except No Date, and the day boundary never moves a deadline.
The other exception is a day after the deadline's: giving a task such a day, by any of those paths, moves the deadline to that day too, keeping a timed deadline's time, in the same undo step.
A timed deadline whose time would already be past moves as an all-day deadline instead, so a 3 PM deadline moved to today at 5 PM reads `due today`, not missed.
Without this exception, a task that missed its deadline and was given a later day stayed at the top of Today reading `was due Mon` in red, as if the change had not taken.
A task with only a deadline has no day of its own, so it is never carried and never gets a carry badge.
A deadline brings its task into Today on its day (see [The Today lens](#the-today-lens)) and keeps it there once missed; before that the task waits under its deadline's day in the Inbox, its countdown showing from three days out.
An all-day deadline is missed once its day is over, a timed one once its time is, counted in calendar days as the carry rule counts (`DeadlineState`).
A deadline is set by typing `by`, `due` or `before`, in the capture field, an inline edit or the date popover's field (see [The parser](#the-parser)).
No Date means one thing everywhere: `X`, the row menu's and the Date menu's No Date, and the date popover's No date all take away both the day and the deadline.
Clear Deadline in the row menu and the Date menu is the one way to take away only a deadline and leave the day; there is no Set Deadline item, since the popover's field reads `by friday`.
Each is one undo step and sends only what changed, and No Date on a task with neither records nothing.

### The date popover

On top, a sentence says what the task has: `Do today`, `Due Fri`, `Do Mon · due Fri`, `Was due Sat`, or `No date`.
Then four presets showing their resolved dates so "next week" is never a guess: Today, Tomorrow, This weekend, Next week; each sets the day to do the task.
A preset whose day has its own name shows nothing after it, so Today and Tomorrow do not say their name twice, while This weekend reads `Sat` and, on a Friday, `Tomorrow`.
A text field reads the same words as capture: `friday` sets the day to do it and leaves the deadline unless Friday is past it (see [Deadlines](#deadlines)), and `by friday`, `due friday` or `before friday` set the deadline and leave the day; under it a line says what `Return` would set, in the sentence's words (`Do Fri`, `Due Fri`, or `Do Fri · due Fri` when the day moves the deadline).
A mini month grid with today outlined and the day to do it filled; a click sets that day.
`No date` at the bottom takes away both the day and the deadline.
Each choice is one undo step, sends only what changed, and closes the popover.
`D` and a click on the date cell open it with the keyboard on the day to do it in the grid when the task has one, else on Today.
A click on the capture chip opens it for the text being typed instead (see [Keyboard](#keyboard)).
Arrow keys walk all of it, `Tab` jumps to its next part and `Shift-Tab` to the one before (the presets, the field, the grid, No date, round in a loop), `Return` chooses and `Esc` closes.
It keeps its 268 pt width and its arrow on the row's date cell or the chip, and must open within 60 ms.

## Keyboard

Task mutations use undoable commands; navigation and text editing are routed by the focus machine. The menu bar exposes task actions and standard text-editing commands.

Capture: `Cmd-N` or a non-shortcut letter from the list focuses the field; `Return` adds and keeps focus; `Option-Return` adds verbatim with no parsing; `Esc` clears then hands focus to the list; `Cmd-F` searches every task (see [Search](#search)).
The field has no hint line under it; `Option-Return` is listed in the shortcut sheet.
Lists: `Cmd-1` shows the Inbox, `Cmd-2` Today and `Cmd-3` Study, `Cmd-4` through `Cmd-9` the numbered pages, from any focus, and the View menu lists the first three; `Shift-Cmd-N` makes a new page; `Control-Command-S` shows or hides the sidebar.
The study timer: `Shift-Cmd-T` shows the Study view's clock while it is idle, and stops the timer while it runs, from any focus (see [The study timer in the window](#the-study-timer-in-the-window)).
The clock: while the Study view shows it, `Return` and `Space` press its button, Start or Stop, `Cmd-K` opens its class picker, and `Left` and `Right` step its class (see [The clock](#the-clock)).
The Study view: while the list holds the keyboard, `Shift-Left` and `Shift-Right` step its weeks, and `Cmd-Delete` deletes the picked session; elsewhere the keys do nothing (see [The Study view](#the-study-view) and [Fixing the record](#fixing-the-record)).
Showing another list commits an open inline edit, saves an open notes box, ends a search and keeps a capture draft; the selection moves to the new list's first row when the list does not show it.
`Cmd-N`, `Cmd-F`, typing into the capture field after clicking it, and a click on a date cell or on a checkbox commit an open inline edit too, as a click on another row does, so typed work is never thrown away; a checkbox's tick is then an undo step of its own.
Showing the list already on screen keeps the search.

### Search

`Cmd-F` (Edit ▸ Search) opens the search field under the capture field and searches every task, whatever list is on screen: titles and notes, and the titles of subtasks, a matching subtask bringing in its task, which shows with all its subtasks under it, as everywhere.
A search that is exactly one tag, such as `#pset`, matches that tag and only that tag, so it does not also find `#psets`.
While the search holds text, the list shows the open matches grouped as the Inbox groups them: Today, the days and months ahead, then No date, so no row is on screen twice; empty groups are left out, and no match says `No matching tasks`.
A ticked-off task or subtask is never a match.
Nothing folds while searching, no group offers to fold, rows cannot be dragged and `Cmd-Up` / `Cmd-Down` do nothing, since the results are in no order of the user's.
The footer counts the open matches.
`Return` hands the results the keyboard, the first one selected, and keeps the search; `Esc` clears the text, which shows the list again, and a second `Esc` closes the field.
The field's clear button clears the text, as the first `Esc` does.

Quick Capture: `Control-Option-T` works from any app on the Mac.
It activates Tick, brings the window front (un-hiding, un-minimizing, or re-opening it as needed), shows the Inbox, and focuses the capture field with any half-typed draft intact.
A thought captured from another app with no date words lands under the Inbox's No date, on screen, never silently in a page chosen days ago; one that names a day goes to that day, and the chip says so.
An open inline edit is committed first, as `Return` would, because a global key must never discard typed work; an open date popover is dismissed without applying anything; an open notes box is closed and saved; a search is closed.
An open shortcut sheet is closed and capture takes the keyboard, whatever the sheet was opened from; the sheet closes even while saved tasks are still loading, when nothing else in the summon can run.
Pressing it again with capture already focused changes nothing.
The key is a Carbon hot key (`RegisterEventHotKey`), so it needs no Accessibility permission and the frontmost app never sees the press.
If another app already owns the chord, registration fails quietly with a log line and Tick launches normally.
File > Quick Capture shows the chord and runs the same summon; `AppController.summonCapture` owns the focus half.
`Control-Option-Space` was rejected because macOS binds it by default to "Select next source in Input menu", so it would collide with the input-source switch for anyone with more than one input source.

A capture gets a date only when its words name one, a date is picked for it from the chip (below), or it is typed into Today.
In Today one with no date words is for today, all-day, and one whose words name only a deadline keeps just the deadline, as anywhere.
Anywhere else one with no date words has no day and no deadline, and lands under the Inbox's No date, and in its page as well when it carries a tag or is typed into a page.
`Option-Return` reads no words, so a verbatim capture with no date picked is dated as one with no date words: today in Today, none anywhere else.
The new row is selected when the list on screen shows it; a capture that lands in another list leaves the selection where it was, so no key acts on a row out of sight.
Inline edits without a date keep the existing schedule.
The chip, at the field's trailing edge, shows where the task goes before `Return`: the day its words name (`Today`, `Fri`) or its deadline (`due Fri`), `Today` for words with no date typed into Today, and with neither the page its tag files it into (`school`), else `No date` in the Inbox, the group it lands in there, or `Inbox` from the Study view; inside a page, the page with any day or deadline (`school · Fri`).
It is hidden when the field is empty.
It takes at most 45 % of the line (`Theme.captureChipMaxFraction`), so the field always keeps the larger part to type in; past that a long page name ends in `…` and the day or deadline stays whole (`Introducti… · due Fri, 3:00 PM`).
A long title scrolls under the caret and is clipped at the field's edge.
A click on the chip opens the date popover for the text being typed, so a date can be picked instead of typed: its presets and grid pick the day, its field reads `by friday` as the deadline, and No date picks none, in Today as well.
The picked date stands in for the one the words name and the text stays exactly as typed; the chip then names the picked date, `Return` (or `Option-Return`, which keeps any date words in the title) adds the task with it, and emptying the field drops it.
A day picked past a deadline the words name moves the deadline to it, as a day given to a task does.
While the popover is open it holds the keyboard, and closing it gives the keyboard back to the field with the caret after the text.
The placeholder says `Add a task…` in the Inbox and `Add to school…` in a page, and `What needs doing?` in Today, and on the Study view while a search shows the bar there.
To take a task's day and deadline away, select its row and press `X`.

List: `Up`/`Down` move selection skipping headers, through subtask rows as well; `Space` ticks the row off (see [Ticking off](#ticking-off)); `Return` or a double-click on the title edits it inline; `Cmd-I` opens the notes box (see [Notes](#notes)); `Cmd-Up`/`Cmd-Down` move within the section and re-date when crossing an edge; `Cmd-Delete` or the row's right-click Delete removes the task from the database, recoverable with undo until the app quits; `Cmd-Z` / `Cmd-Shift-Z` undo and redo.
On a subtask's row the same keys work on the subtask (see [Subtasks](#subtasks)).
A subtask is added with the mouse, from the `+` on its task's row; the row that opens takes the keyboard as an inline edit does (see [Subtasks](#subtasks)).

A row's right-click menu is the full mouse path: Complete, Edit Title, Notes…, the four date presets, No Date (hidden on a row with neither a day nor a deadline), Clear Deadline (hidden on a row with no deadline), Choose Date… (opens the date popover on that row), and Delete last after a divider.
A subtask's menu has Complete and Edit Title, then Delete, since a subtask has no notes and no date.
Every right-click menu (a row's, a page's, a study session's) is its items' words alone, so it reads at a glance: no icons, no keys in the shortcut column, and no resolved days beside the date presets.
The keys are taught by the shortcut sheet and the menu bar, and the days by the date popover.
Delete, Delete Page… and Delete Session are red, the one colour in these menus, so the item that removes something stands apart; the Color menu's swatches are the other exception, since a colour is what it offers.
Every item goes through `AppController.perform(_:onRow:)`, which selects that row, commits any open inline edit, and dismisses capture focus without clearing the draft.
Committing is what clicking away from an edit does, so typed work is never thrown away.
The commit is its own undo entry, even under the app's group-by-event undo manager: the first `Cmd-Z` reverts the menu item and the second the title.
Edit Title on the row already being edited changes nothing, so the draft and caret stay put.
It then runs the same `AppAction` as the key, so menu and key share one code path and the menu item's command leaves one undo entry.

Dates: `T` `M` `W` `N` `X` `D` and the nudge arrows above.

Shortcut sheet: `?` while browsing, or `Help ▸ Keyboard Shortcuts` from any focus, shows every shortcut above over the window, grouped as Adding, Moving around, Dates, Editing and Study.
In the capture field or an inline edit `?` is typed as text.
`Esc`, `?` again, or a click outside the card closes it.
The Help menu item hands the keyboard to the list while the sheet is open, so `Esc` and `?` reach it: a capture draft is kept and an open inline edit is committed, as clicking away from it does.
Closing the sheet hands the keyboard back to where it was: opened from the capture or filter field, the caret returns to that field with its text intact, so the user can keep typing and the next letter is never a list command.
Opened from the list, or from an inline edit that opening it committed, the list keeps the keyboard.
Quick Capture closes the sheet and focuses capture instead.
The card keeps a 16 pt margin from every window edge and hugs its content when the window has room.
When the window is too short for every shortcut, as at the 420 x 640 minimum, the card fills the space inside its margins, the title and "Esc to close" stay pinned, and the list scrolls beneath a hairline.
While the sheet is open no other command runs, from a key or a menu, the same way an open date popover blocks them, so a letter cannot act on the row hidden behind it.
The sheet is drawn from one table, `ShortcutGuide`, whose key caps come from the same `KeyChord` values a test runs through `KeyRouter`; another test checks that every command the keyboard can reach is listed.
Key caps are small rounded rects in a neutral fill, and the sheet uses no colour.

The known limitation when typing from the list is tracked in [known-issues.md](known-issues.md#1-typing-from-the-list-loses-the-first-letter).

Single-letter shortcuts fire ONLY when the list has focus and no row is being edited.
This needs an explicit three-state focus machine (`capturing`, `browsing`, `editing`), not scattered `@FocusState` booleans.
Every single-letter command asserts the state before running.
Typing each single letter during an inline edit must change nothing, and that is a required test.

## Notes

Every task can keep notes: a link, an email address, a reference number, whatever the task needs to get done.
They live in the existing `notes` column, and `Cmd-F` already searches them.

The notes box is a popover anchored to the row's title, opened with `Cmd-I`, the row menu's Notes…, or Task ▸ Notes….
It holds the task's notes and nothing else.
A subtask has no notes, so `Cmd-I` on a subtask's row opens its task's box, and the subtask stays selected.
It takes the keyboard when it opens, with the caret after the last character.
It holds plain text: pasting always pastes plain text.
Web links, including bare ones such as `docs.google.com/...`, and email addresses become clickable links, found with `NSDataDetector` after every change so a pasted or reopened link is marked up as reliably as a typed one.
A click on a link opens it in the default browser or mail app, which is AppKit's `NSWorkspace`, not network code in Tick.

Closing the box saves it: `Esc`, a click outside, opening the date popover, Quick Capture and quitting all save what was typed.
Nothing is written while the box is open; closing writes the whole text as one `Edit Notes` undo step, and closing it unchanged records nothing.
Surrounding whitespace is trimmed, and a box left empty clears the notes.
While it is open it owns the keyboard like the date popover: no list command runs, so a letter typed into the notes never reschedules a row and `Cmd-Z` edits the text.

A row with notes shows a small tertiary `note.text` icon right after its title.
Hovering it shows the notes; clicking it opens the box, committing any open inline edit first as every row click does.

## Subtasks

A task can have subtasks: small rows under it, one level deep, each with its own checkbox and title and nothing else.
The open ones show under their task in every list that shows the task, the Inbox, Today, a page and a search, in their own order (`sort_key` among siblings), and never on their own: a subtask of a task that is not on screen is not on screen.
A search that matches an open subtask's title shows its task, with its open subtasks under it.

A subtask's row is a row like any other for the keyboard and the mouse.
`Up` and `Down` walk through it in order; a click selects it.
`Space` or a click on its checkbox ticks it off, and it fades away from under its task; ticking off a task's last open subtask ticks off the task too, which goes with all its subtasks, as one undo step.
`Return` or a double-click edits its title in place, and its words are kept as typed, never read as a date.
`Cmd-Delete` or the menu's Delete removes it, one undo step, and the row below takes the selection.
`Cmd-Up` and `Cmd-Down` move it past the subtask above or below it on screen, never past the first or the last, nor out of its task.
`Cmd-I` opens its task's notes box.
The date keys, the nudges, `D` and the Date menu do nothing on a subtask, which has no date and no date cell.
A subtask is never dragged on its own: dragging a task carries its subtasks with it, in order, and a drop lands between tasks, never among a task's subtasks.

A ticked-off task takes its subtasks out of the list with it, and `Cmd-Z` brings them back with it.
Ticking off a task leaves its subtasks as they are.

There is no step count on a task's row, and the Today view shows a task as itself: the subtasks are on screen under it.

### Adding a subtask

While the pointer is over an open task's row, a quiet `+` shows on it, in a slot of its own at the row's right edge, after the date, whether or not the row has a date; it says `Add a subtask` when hovered.
Every task's row keeps the slot, shown or not, so the `+` is at the same place on every row and the date column never moves when it appears.
Nothing covers or fades the title, its tags or its notes icon, which can be clicked as ever while the `+` shows.
It never shows on a subtask's row, which has no subtasks, nor while a row is being dragged, nor while its title is being edited, which has the row until the edit ends.
Only the row under the pointer shows one: leaving the row or the window takes it away, and so does a scroll, since the rows move under a still pointer, until the pointer moves again.

Clicking the `+` selects the task and opens an empty subtask row under its last subtask, or right under the task when it has none, holding the keyboard.
The row is an inline edit of a subtask not yet added, so the keyboard works there as in any inline edit:

- `Return` adds what was typed as a subtask, its words kept as typed and never read as a date, and opens another empty row under it, so a list of subtasks is typed one `Return` after another.
- `Return` on an empty row, or `Esc`, closes the row and adds nothing; `Esc` drops what was typed.
- Each subtask is one undo step and reaches the other Mac like any change.
  While the row is empty `Cmd-Z` takes back the subtask just added and the row stays open, and `Cmd-Shift-Z` brings it back; with text typed it edits the text, as in the capture field.
  The row reaches only the subtasks it added since it opened, and only while the last change made is one of them: anything older, such as a task ticked off just before the row opened, is out of its reach, and there `Cmd-Z` does nothing.
- Single letters, `Space` and `?` are typed into the row, and `Up` and `Down` move the caret, never the selection.
- Anything else the window is asked to do keeps a typed draft as a subtask and closes the row, as a click away from an inline edit keeps the title: a click on another row or on another task's `+`, a click on any checkbox, another list, the capture field, `Cmd-N`, `Cmd-F`, a row's menu, a date cell, the shortcut sheet and Quick Capture.
- So the row never stays open under a ticked-off task: a click on its task's checkbox, the Complete in its task's menu, or a click on the checkbox of the last open subtask keeps the draft first and closes the row, and only then ticks; a draft kept that way is still to do, so the last open subtask's tick then leaves the task open.
  `Space` and the Task menu's Complete wait while the row holds the keyboard.
- Changes from the other Mac wait while the row is open, as they wait for any edit, and arrive when it closes; a `+` clicked on a task the other Mac has deleted or ticked off by then opens nothing.

## Tags

A `#tag` typed anywhere in a title groups tasks that belong together: `math pset #pset`, `stats pset #pset`, `email Dieter #email`.
A tag is a `#` at the start of the title or right after whitespace, then a letter, then any letters, digits, `-` and `_`; `#1`, `C#` and a lone `#` are not tags.
Tags compare without regard to case.
They are part of the title, not a column of their own, so editing the title edits its tags, and storage, undo and search need nothing new. `Tags` in `TickCore` is the one definition.

A row shows its title without its tags and draws each tag as a label after it: `#tag` in the tag's own colour with no box.
Hovering a label tints a box in behind it, which says it can be clicked.
The title truncates before the labels do; while the title is being edited the labels step aside, because the tags are in the text field.
A tag gets its colour automatically the first time it appears and keeps it for good, across launches, unless the user picks another from its page's Color menu (see [Pages](#pages)).
A new tag takes the colour fewest current tags wear, so no two tags on the list share a colour until there are more tags than the palette's seven colours.
A tag that disappears keeps its colour in case it comes back, but frees it for the next new tag.
The palette avoids red, amber and blue, so a tag never reads as past due, carried or selected.
The colour memory lives in `UserDefaults` beside `lastSeenAt`, not in the task table; `TagColors` in `TickCore` is the rule.

Clicking a row's tag label opens that tag's page (see [Pages](#pages)), ending a search.
A click on a label commits an open inline edit and saves an open notes box first, as every row click does, and the list keeps the keyboard.
Every tag is a page in the sidebar (see [The Inbox, Today and the sidebar](#the-inbox-today-and-the-sidebar)).

The date parser steps over tags at the end of the input, so `math pset tomorrow #school` is due tomorrow and titled `math pset #school`.
A tag is never read as a date: `call mom #tomorrow` stays exactly that.

## The study timer

The timer times study as sessions (see [Data model](#data-model) and [Study Timer](plans/2026-10-21-study-timer.md)).
It is idle or running a session this Mac started, and `TaskStore.studyTimer` works that out from the session running here, never storing it as itself.
A session the other Mac is timing is that Mac's, and never makes this Mac's timer run.

- Start takes a class (a page's tag, or none) and starts a session now, as a stopwatch or a timer of a length (see [The clock](#the-clock)); a session running here ends first, as Stop ends it.
- Stop ends the running session, and the timer is idle.

Stop ends the run, and the next Start begins a new session, so a run is one session, and it records from when to when, and for how long.
Each is one undo step, named `Start Timer` and `Stop Timer`, and each does nothing where the timer cannot take it, such as Stop while idle, recording nothing, nor before the saved sessions have loaded.
Stop discards a session that ran less than 30 seconds, as does Start ending the one running here.
They are the only way a session starts running, and the only way the session this Mac is timing ends, apart from a timer reaching zero; time studied without the timer is added afterwards (see [Fixing the record](#fixing-the-record)).

The timer never stops by itself, unless it is a countdown reaching zero: not on sleep, idle, a new day, or after any time at all.
Its sessions keep the time that really passed when the Mac's clock is set.
`TickClock.uptime` reads `CLOCK_MONOTONIC`, which counts the time the Mac sleeps and which setting the time never moves, and the store compares it with the wall clock before every timer action, before the menu bar shows the time, and whenever the day roll is asked for, which the app does when the clock, the timezone or the day changes and when the Mac wakes.
`CLOCK_MONOTONIC` is the wall clock less the time the Mac started (`kern.boottime`, which setting the clock moves too), so it carries every correction made to the wall clock and the clock being kept in time never reads as it being set.
When the two disagree by 2 seconds or more, the clock was set, and the running session's start moves by as much as the clock did, so the length shown, and kept when it ends, is the time that passed.
The move is no undo step, and it is not sent on its own, since a clock being set is no decision of the user's: sent alone, it would carry the session's interval as this Mac last saw it, running, under a new stamp, and bring back running a session the other Mac had just given an end that this Mac had not heard of yet.
It is saved in the row, so a relaunch keeps it, and the session's next start and end this Mac sends, its Stop or an edit of its times, carry it; until then the other Mac shows the start it last heard.
A change of class from the other Mac meanwhile leaves the moved start alone, while a start or an end from the other Mac, such as its Set End, wins whole, as the later interval always does.
Undoing the delete of the running session brings it back from the moved start, while no start or end from the other Mac has come since.
Sessions already ended stay where they were recorded.
So a clock set back past a running session's start no longer has its end come before its start: Stop keeps it with the time that passed.
A clock set back past a running session's start while Tick was not running gives itself away at launch, as a start after now; how long the session ran while Tick was away cannot be known, so it keeps the time it had run when Tick was last seen running and counts on from the launch.
Tick was last seen at the later of `lastSeenAt`, which a quit writes, and the timer's own sighting of that session, which the menu bar writes once a minute while it runs (`tick.timerSeen`, through `SessionState`), so a crash keeps the time to within a minute.
`lastSeenAt` itself is not written while the timer runs, since it is also the day roll's record of the last roll, and writing it would have the roll after a long sleep count no days away.

### The menu bar

The timer lives in the menu bar as well as the window, so it starts and stops with Tick's window closed.
Closing the window therefore leaves Tick running, in the Dock and the menu bar, and a click on the Dock icon or Quick Capture opens the window again; Tick quits only when asked to.
`NSSupportsAutomaticTermination` is off, so macOS never quits a Tick with no window open as idle.

The item is an `NSStatusItem`, driven by `MenuBarTimer`, not SwiftUI's `MenuBarExtra`, which is documented as an app's primary scene that quits the app when its item is removed, and whose label Tick could not hold to a colour or to its own redraws.
Its label (`MenuBarLabel`) is:

- idle, a quiet clock symbol, a template the menu bar draws in its own colour;
- running, `● 0:42`, the dot in the accent colour, then the run's clock as the Study view's clock counts it: a stopwatch's time, or a timer's time left, counting down, whole seconds rounded up so it reads `0:01` in its last second and goes idle at zero.

The preview's item has marks Tick's never has, so the two tell apart at a glance side by side, and stays as quiet: a clock with a badge (`clock.badge`) while idle, and a ring in the accent colour where Tick has its dot while running.

A clock counts whole seconds, `0:42` and `42:05` under an hour and `1:05:42` from an hour on (`StudyTime.clock`), in the menu bar's font with monospaced digits, so it never jiggles as it ticks.

The label keeps to the study timer's one beat, `StudyTicker`, which the window's live times keep to as well: just past each whole second while a session runs, at once when the timer changes or the Mac's clock is set (`NSSystemClockDidChange`), and not at all while idle.
A beat writes the item's button and the beat itself, which only the window's running clocks read, and once a minute of the running session the ticker's minute, which the window's times to the minute read, such as the Study row's count; nothing else in the window redraws for it.
Before every beat the store follows a clock that was set, so no time shows that the follow has yet to put right, whether the beat or the clock-change notification comes first.
The ticker hears the timer change from anywhere, the menu, the window, an undo or a session from the other Mac, by observing `TaskStore.studyTimer` alone.
While a session runs, Tick holds a process activity, `userInitiatedAllowingIdleSystemSleep`, so with its window closed macOS neither naps it nor gathers its beat into a wake-up seconds later, while the Mac still sleeps when idle; a beat may come at most 50 ms late.
Idle, it holds nothing.
VoiceOver hears the item's state and its time to the minute, such as `Tick study timer, timing, 42 minutes`, or for a timer `timing, 27 minutes left`, and those words are written only when they change, never once a second.

Its menu is built afresh each time it opens and offers exactly the actions the timer's state allows:

- while idle, first `Start` and the clock's remembered setup, `Start Chemistry · 45 min`, `Start World History · Stopwatch`, or with no class `Start 1 hr 15 min` or `Start Stopwatch`, which starts it as `Return` on the clock does, asking to post notifications the first time a timer starts, and once a timer is done it is there again for the next;
  then `Start`, listing the three pages timed most recently, the other Mac's sessions included, then every other page in the sidebar's order, then No class (`TaskStore.studyClasses`), each starting a stopwatch;
- while running, the session's class and the clock's mode, `Organic Chemistry · 45 min timer` or `World History · Stopwatch`, then Stop, and no other class: switching is the window's;
- always, last, `Open Study…`, which brings the window forward, opening it again when it was closed, on the Study view with its clock ready.

Every choice runs the timer's own intent, as the window would, each one undo step, and nothing in the menu acts while Tick cannot take input, as while its saved sessions load.
A line wider than 280 pt, a page with a very long name, gives way in its middle, `Introduction to the His…pplications in Science`, so the menu never stretches across the screen, and its tooltip says it whole.
The preview's item is told apart by its name: its tooltip and VoiceOver call it `Tick Preview study timer`, and its menu begins with `Tick Preview`, while Tick's are `Tick study timer`.

### The study timer in the window

`Shift-Cmd-T` works from any focus, the capture field and an inline edit included.
Idle, it shows the Study view with its clock ready, the list holding the keyboard, so `Return` then starts the remembered setup; it starts nothing itself.
Running, it stops the timer.
The Study menu holds the same command, named for what it will do, Start Timer… or Stop Timer, then Start or Stop (Return), enabled while the Study view shows the clock, then Choose Class… (`Cmd-K`), Previous Class and Next Class (`Left` and `Right`), enabled while the clock takes choices.
They wait where every command waits: while saved tasks load, under the shortcut sheet and under a row's popover; a key they cannot take is not swallowed.
Running, they leave what the window was in the middle of as it was: a capture draft stays, and an open edit or the sidebar's name field stays open; idle, showing the clock moves on as showing any list does, a capture draft kept for the lists.
Tick has one window and offers no window tabs, `NSWindow.allowsAutomaticWindowTabbing` being off from launch, so View ▸ Show Tab Bar can never take the key.

A page's header shows, after its name, the page's study this week, `3h 20m this week` (`StudyTime.text`), in quiet secondary text on the name's baseline: the page's own sessions only, the other Mac's included, Monday to Sunday, a running one up to now.
A page with no study this week shows no total.
Then comes its timer button, a play glyph that starts a stopwatch on the page's class, even while another class runs, which Start ends first in the same undo step; the clock's timer length is kept for next time.
While this Mac times the page, the button is a capsule in the accent colour holding a stop glyph and the run's clock, as the menu bar shows it, `0:42`, and a click stops it; VoiceOver hears that clock, to the minute, as the button's value.
Option-click means nothing more than a click.
Its tooltip says what a click does, and VoiceOver hears it with the page's name.
The week's total and the clock redraw with the study timer's beat, which nothing else in the window reads, so the list never redraws for the clock.
The total counts on live while this Mac's timer runs; a session only the other Mac is timing is counted up to the header's last redraw.

### The Study view

The sidebar's Study row, under Today and before the pages, and `Cmd-3`, show the Study view in place of the list; its count is today's study time, `2h 30m`, nothing at zero.
It has no capture bar; the footer stays, and counts no tasks there.
Entering it hands the keyboard to the list, so `Return`, `Space`, `Cmd-K`, `Left` and `Right` reach the clock, and a capture draft waits for the lists.
A letter typed there is nobody's and goes through; `Cmd-N` shows the Inbox with its capture field ready, as Quick Capture does; `Cmd-F` shows the bar with its search field over the Study view, and the search's matches in its place, and closing the search hides the bar again.
The Study view lists no task, so a key that acts on a row finds none.

Top to bottom it shows, kept simple, since Joseph found the numbers "stuff the app very full":

- The clock (see [The clock](#the-clock)).
- The week: its header names it (`This Week`, `Last Week` or `Week of 5 Oct`) with its days, then its one total, written legibly (see [Study time](#study-time)), and arrows that step to earlier weeks and back, never past this one, with `This Week` between them.
  Under it, the week as a line per day, Monday to Sunday, each day's label on the left, today's bold, and its strip across an hour axis fixed at 6 AM to midnight.
  Each session is a rounded block on the strip of the day it starts, from its start to its end, solid in its class's tag colour, grey for no class, and the running one grows each minute; the day listed below has a slightly darker strip.
  A session that starts before 6 AM or runs past midnight is clipped at the strip's edge, its clipped end fading, so one late night or a stopwatch left running never squashes the week or moves its hours.
  No figures sit on the lines: hovering a block shows a callout with its class, its from and to, and its length, `5:10 – 6:30 PM · 1h 20m`, and hovering a day's strip its name and total; clicking a block picks its session and lists its day, and clicking a day's strip lists that day.
  Under the lines, a legend names the week's classes, each its colour's swatch, in the order their first block appears.
- The sessions of one day, newest first, under the day's name and date: today while the week shown is this one, a day picked from its strip, or the latest day of an earlier week with study.
  Each row is its from and to, `2:20 – 3:25 PM`, its meridiem said once when both share it, then its class's dot and name, then its length at the trailing edge, `1h 5m`.
  The session this Mac is timing reads `9:00 – now` and its length counts each minute, both in the accent colour.
  Clicking a row picks it, as the selection is drawn, and double-clicking it opens its editor.
  A session running with no Mac timing it carries a quiet `exclamationmark.circle` before its length (see [Fixing the record](#fixing-the-record)).
  So does a session whose end is not after its start, listed on the day of its start with `times conflict` in place of its length.
  Under the sessions, or under the line saying the day has none, a quiet `Add Time…` row, a plus in the dots' column, records time studied without the timer on the day listed.
- `Details`, closed at every launch until opened, for when Joseph wants "more stats": the totals in one line, `Today 2h 30m   This week 11h 25m   This month 72h 12m   All time 94h 37m`, wrapping where the window is narrow; the week as calendar columns; `Classes`, time by class for `Week`, `Month` or `All Time`, starting on Week, each its dot, its name, a bar as long as its share of the largest and its time; and every other session of the week shown, by day, newest first, each day's header with its total, the day listed above left out so no session shows twice.

A session sits on the day it starts and nowhere else, so one past midnight is drawn on that night's strip, clipped at midnight, and listed under that day with its whole times and length.
Sessions that share an hour, as when both Macs time at once, stack in rows on their day's strip, a cluster of overlapping sessions sharing it evenly, each taking the first row free when it starts, and a session that overlaps none has the whole strip, so no block ever hides another (`StudyWeek.rows(of:)`); a row is never under 7 pt tall, so a day with more rows than fit has a taller line.

The calendar columns in Details draw Monday to Sunday as seven columns, each labelled with its weekday and date, `Mon 21`, today's in bold over a faint column, over the same hours as the lines: every hour a hairline, labelled every hour, or every second when the axis is long.
Each session is a block in its day's column from its start to its end; sessions that share an hour sit side by side, as on the lines; hovering a block shows the same callout, above the block, or below it when there is no room, always over the columns, and clicking it picks its session; a week with no study says so in one quiet line instead of the grid.
Joseph asked for them in Details: "yes I want that".

The Study view opens on today and this week with nothing picked.
The Study menu steps its weeks, Earlier Week and Later Week, and Show Details or Hide Details opens and closes Details; to VoiceOver the Details header is one button that opens and closes them, saying whether they are expanded, the week's total is heard as a length, and each day's strip is a button that lists its day.

Only its live times redraw with the clock: the clock's digits once a second, and the week's total, the lines, the totals, the classes, the days' totals in Details, the Study row's count and the running session's length once a minute, as the ticker's minute changes; the day list, the week's sessions, the columns' grid and every ended block in them never.
Nothing redraws with the clock while the timer is idle.

### The clock

The top of the Study view is one clock, centred and alone above a hairline, that starts in two or three seconds: pick what, pick how, go ([One Clock](plans/2026-10-22-one-clock.md)).

1. **The class**: a title naming the class, `Organic Chemistry`, on a row of its own above the switch, its name giving way at its end past 230 pt, then a small chevron pointing down; No class is quieter than a page's name.
   A click on it, `Cmd-K` on the Study view, or Study ▸ Choose Class… opens the class picker in a popover under it.
2. **Stopwatch | Timer**: the system's segmented control; with Timer, its length beside it, a stepper whose `-` and `+` move it to the 5 minutes before or after (`50` to 45 and 55, `52` to 50 and 55), never under 5 minutes or over a day.
   A click on the length makes it a field that reads `50` or `50m` for minutes, `1h`, `1h 15m` and `1:15`, up to a day (`StudyLength`); `Return` in it starts that timer, `Esc` keeps the length there was, and a length it cannot read keeps it open and says what it reads.
   While it is typed in, the focus machine is capturing, as for the sidebar's name field, so no letter acts on the window.
3. **The digits**: large, light, every digit the same width, hours, minutes and seconds, `0:00:00`, counting up for a stopwatch and down for a timer.
4. **Start or Stop**: one round button, accent with `Start` while idle and red with `Stop` while running.
   `Return` or `Space` on the Study view presses it, and Study ▸ Start or Stop does too.
   Under it, one quiet line: `Return starts · ⌘K picks a class` while idle, `Return or Space stops` while running.

Where the window is too narrow for the class, the switch and the length on one row, the class takes a row of its own above the other two; the decision counts the length's room while the stopwatch is picked, so switching between them never moves the clock.
While a run goes on the controls give way to one line of text, `Organic Chemistry · 45 min timer` or `Organic Chemistry · Stopwatch`, where their last row was, so the digits and the button never move between idle and running.

The class picker has a `Find a class` field that holds the keyboard as it opens, then, under no header, every class with its page's dot in its tag's colour, grey for No class, so a class is found by its colour as in the sidebar, and this week's time on it: the pages timed most recently first, the other Mac's sessions included, then every other page in the sidebar's order, then No class (`AppController.studyClassChoices`).
The class picked now is ticked and highlighted as the picker opens.
Typing filters by any part of a name, or of a page's tag, ignoring case, and highlights the first match; `Up` and `Down` move the highlight, stopping at either end; `Return` picks the highlighted class and closes the picker; `Esc` or a click outside closes it and changes nothing; a click on a row picks it, and the pointer over a row highlights it, as a menu's.
A long name gives way at its end in a row, its time kept, and the list scrolls past ten rows.
While the picker is open no command runs on the window but `Cmd-K`, which closes it; showing another list, or a timer starting from the menu bar, closes it, and the window's list takes the keyboard back, so `Return` then starts.
With the picker closed and no session picked in the list, `Left` and `Right` on the Study view, and Study ▸ Previous Class and Next Class, step to the class before or after the one picked in the sidebar's order, then No class, stopping at either end, where the key goes through; the sidebar's order, not the picker's, since a start moves a class to the top of the picker and `Right` from a class should mean the same class tomorrow.

The setup, the class, mode and length, is remembered on this Mac (`tick.studySetup`, through `SessionState`) and never synced, so opening Study and pressing `Return` starts it again.
Every start records it: the clock's, and a page's play button or the menu bar's Start, which start a stopwatch and keep the timer's length for next time.
A remembered class whose page has gone shows and starts as No class.
Nothing about the setup changes while a run goes on.

A run is a start to its Stop, and it is one session (see [The study timer](#the-study-timer)).
The run is this Mac's alone (`tick.studyRun`, through `SessionState`) and never synced: it holds the timer's length and the id of its session, so its time is always that session's length as it now is, and an edit, a delete or an undo of it counts at once.
Start changes it in the same undo step as the session, and Stop ends it.
A running session the run does not hold, such as one started before runs were kept, or with a run an earlier build wrote, counts as a stopwatch of its own.

- **Ready:** the controls, and the digits at `0:00:00` for the stopwatch, or the timer's length, `0:45:00`, in the text's colour.
- **Running:** the setup as one line of text, which cannot change until the run ends; the digits in the accent colour, the stopwatch's counting up its session and the timer's counting down the time it has left, whole seconds rounded up, so it reads `0:00:00` only at zero; then Stop.
- **Done:** when a timer reaches zero, the digits read `0:00:00` in secondary and the line under the button begins with `Done`, until the next start or a change of the setup, which shows what the clock will start; a choice that changes nothing, such as the class already picked, keeps `Done`.

It reaches zero at its session's start plus its length, and its session ends at exactly that instant, however late it is noticed: the study clock's beat, any timer action and the launch each end a countdown whose zero has passed first, so a Mac asleep through it, or a Tick not running, records the length and not the night.
A finished timer is a record: the end is no undo step, since the user did not make it, and it takes every study timer step off both undo stacks, this run's Start and Stop, every earlier run's, and every edit, Set End or delete of a session made while it ran, which are all filed under one target of their own (`TaskStore.timerUndo`), so no `Cmd-Z` deletes time a run recorded and no undo or redo brings a session back running past zero; `Cmd-Z` then reaches the last task edit, or fix to a session already ended, before it, which keep their undo.
Its session is kept at zero however short, so the run records the whole length the notification names, where a session under 30 seconds that Stop ends is discarded.
The sound and the notification come at most once a run.
Then Tick plays the system's `Glass` and posts a notification naming the length and the class, `45 min of Organic Chemistry done`, or `45 min of study done` with no class, shown as a banner even while Tick is in front, when the user allowed notifications; Tick asks the first time a timer starts in a launch, and the system asks the user only once.
A clock set while a timer runs moves its start, as for any running session, so its zero stays its length after the real start.

The beat comes just past each whole second of the running session, which a timer's whole minutes keep in step with its zero; only the digits redraw with it.
The countdown is this Mac's alone: what reaches the other Mac is the session, exactly as a stopwatch stopped at the same instant sends it, and the sync format is unchanged.

### Fixing the record

A session is changed or deleted from the Study view, and time studied without the timer is added there, each one undo step sent to the other Mac (`TaskStore` `+FixingTheRecord`).

- A session's right-click menu, on its row or on its block, offers Edit Session… and Delete Session; each picks the session first, as a click would, and runs the Study menu's own action.
- `Cmd-Delete` deletes the picked session while the Study view shows it, as it deletes a selected task; a bare `Delete` destroys nothing, here as in the list.
  Deleting the session this Mac's timer is running leaves the timer idle and lets its process activity go; undo brings it back running from the same start.
- The Study menu holds Add Time…, Edit Session… and Delete Session; Add Time… works from any list, the others while the Study view shows a picked session.
- Edit Session… and Add Time… open the session editor, a sheet on the window: Class, Day, the day's track across the sheet, and Time, the start and the end, then a line with the session's length, or why it cannot be saved, then Delete Session (editing only), Cancel and Save or Add.
  Its controls are the Study view's own rather than the system's pop-up and date fields, as Joseph asked for them "less default".
  Class is a control with the class's dot and name that opens the clock's class picker (`StudyClassList`): `Find a class`, then every class with its dot and this week's time, recent first, No class last, and first a class whose page is gone while it is the session's.
  Day reads `‹ Today  Thu, Sep 24 ›`, as the day list's header steps days, never past today; the day itself opens a month to pick from.
- The track, which Joseph asked for as "a slide bar" while keeping "the way to accurately put in the right times", then "a little bit more zoomed in", is a window onto the start's day (`SessionTrack`): six hours around the session, an hour across about 75 points, wider for a session over five hours so it fits whole with half an hour either side, anywhere from the day's midnight to 6 AM the next day.
  The window is placed around the session as it opens, then stays where it is put while the session's times do, and moves as little as it must to show them when a field moves them; on another day it starts again around the session.
  When the times change and the window is not the width they now need, six hours or the session with its margins up to the hour, it fits itself to that width around the session, so a mistyped time put right leaves the track as zoomed in as before, and a session grown past five hours still fits whole.
  A drag holds the window under the pointer and does this as it ends, also showing the session whole if it is left partly out of view.
  A drag that sets no time, a wobble in a press or a press on nothing, leaves the window where it was put.
  An arrow over either end of the axis moves it half its width, a scroll over the strip moves it as a timeline scrolls, and a drag past its edge takes it along, as far as the time dragged, and brings it back as the pointer comes back.
  The session is a block on it in its class's colour, its class and length on it where they fit, with a grip inside either end; every other session with time anywhere the window can reach is grey under it, the next morning's too, the strip past now is hatched, and a line in the accent colour marks now.
  Every block lies on its own ground, which looks as the empty strip does, so no hour or half-hour line, hatching or other session shows through the grey of a session with no class or of another session, and a line beside a grip cannot read as a second grip.
  The half hour before the window's first whole hour has its line too, when the window starts ahead of it.
  An hour the clocks skip has no label.
  Dragging an end moves that time, dragging the block moves the session and keeps its length, and dragging across the strip outside it gives it the times swept; the cursor says which, and while a drag runs its time shows over the axis and the fields follow.
  Each time lands on the nearest five minutes, or minute while `Option` is held, or edge of another session on the strip, so time added can meet the session beside it; a moved block keeps its minute.
  A press becomes a drag only once the pointer has moved 3 points, so a sloppy click sets nothing.
  A dragged end moves as far as the pointer does, not to the pointer, as its grip is drawn inside the block's edge, and the time it had is a place to land too, so a drag that comes back leaves a time typed to the minute as it was.
  A drag keeps a session five minutes long, or a minute with `Option`, never goes past now or off the day, and keeps the start on its day; the store's rules still decide whether Save can keep it.
  A sweep that runs up against now keeps that length by moving its start earlier, either way it is swept, as far as the day's midnight.
  Where that length and now still cannot both hold, now wins: the end stops at now's minute, in a drag, a sweep or a step, and a session then too short says so in the line under the fields.
  A running session's start alone drags, as only the timer ends it, and a session whose times conflict has no block, so a sweep gives it times that fit.
  VoiceOver hears the start and the end as two adjustable values, each a step of five minutes.
- Each time sits between `-` and `+`, 5 minutes a step, as the timer's length does, limited only by now, a minute's length and the start staying on its day, so an end typed past 6 AM the next day steps from where it is; the time itself is a field that takes `2:30`, `230`, `14:30`, `2:30p`, `2p`, `noon` or `midnight` (`SessionTimeText`), where an hour from 1 to 12 with no AM or PM is whichever of the two comes nearer the time it replaces.
  `Up` and `Down` move it a minute and `Shift-Up` and `Shift-Down` a quarter of an hour; what is typed is kept at `Tab`, which goes on to the other time, at `Return`, which then saves, at a click on Save or on another day, at a step, or as the field gives up the keyboard; `Esc` drops what is typed, and with nothing typed closes the editor.
  A time it cannot read beeps and stays to be put right, and what asked for it to be kept does not happen: nothing saves, the day and the time stay, and `Tab` stays in the field.
  A field left empty goes back to its time.
  Save waits while the draft cannot be saved, unless a time is being typed, which may change that.
- A typed end is a time of day: before the start's it is the next day's, and the line says `1h 10m · ends the next day`, so a session past midnight is written as it is said.
  Moving the start keeps the end's time of day after the new start; a field left alone keeps its instant to the second, so changing only the class never moves a session.
  A start left as the editor opened on it is no change, so a start the clock follow moved while the editor was open is kept (see [The study timer](#the-study-timer)).
  The times are in the store's calendar, timezone and locale, so they follow the Mac's own 12 or 24 hour setting, as the list's times do.
  Add Time… opens on the hour before now on the day listed, or before the start of the session this Mac is timing, so it overlaps nothing at first.
  While the editor is open no command runs and changes from the other Mac wait, as under a row's popover; Save picks the session, showing its day when the list no longer holds it.
  It opens with the keyboard in its Start field, the time a correction most often moves.
  On the night the clocks go back, an end's time of day that happens twice is the first of the two not before the start, so a session inside the repeated hour ends that night.
- The running session's end reads `Running`, `Stop ends it.`; a session running that this Mac is not timing reads `Running on another Mac`, or `Not running on any Mac`, with Set End, which gives it an end at now, or where this Mac's own running session began if that is later than its start.

The rules, which `TaskStore` keeps however the change is asked for, refusing with a reason (`SessionRefusal`) and changing nothing:

- an end never comes before its start, and a session with an end is at least 30 seconds long, as the timer keeps one;
- only time that has passed is recorded: an end is never after now, nor a running session's start;
- a session never comes to overlap the session this Mac's timer is running, or overlap it more than it already did, and the running session's start never moves onto another session, so no time counts twice on this Mac; sessions that already overlap, as when both Macs timed at once, keep doing so, and an edit may make the overlap smaller;
- only the timer ends the session this Mac is timing, and no edit gives an ended session its running back.

The time rules look only at a start or an end that changes, so a session's class can always be changed.
The editor says why it cannot save as the fields change, such as `Overlaps the session the timer is running, since 9:00 PM.`, and its Save waits; it never moves a time by itself to fit.
VoiceOver hears that line the moment the reason changes, and nothing while it can save.

A session whose end is not after its start is one no edit makes, since a session's start and end sync as one unit (see [Data model](#data-model)).
It can still be found in a database written before they did, where two Macs' edits once merged into one, or from a damaged line, and it is never hidden: it counts for no time, has no block, and is listed on the day of its start, marked, with `times conflict` for its length.
It can be picked, given a class as it is, and deleted; its editor says `The times conflict: the end is not after the start. Set its end, or delete it.`, and setting its end, or its start, gives it times that fit.

A session left running with no Mac timing it happens when the other Mac deletes the session this Mac is timing, which stops this Mac's timer, and then undoes the delete after this Mac has moved on: the session comes back running, and no timer will ever end it.
The Mac whose timer made it knows, since it stamped the session's `createdAt` and is not timing it (`TaskStore.isTimedByNoMac`), and without sync every session was made here, so any running session this Mac is not timing is such a one, as after a database is put back from a copy.
That Mac marks it in its day's list and its editor says `Not running on any Mac`; the other Mac cannot tell it from a session the first is timing.
Either Mac ends it by giving it an end in its editor, which reaches the other; the same gives a timer left running on the other Mac an end, and stops that Mac's timer.
The other Mac's later interval can bring back running a session this Mac's timer timed and has since ended, such as an edit of its start made there before it heard of the Stop, or the undo of an end it gave.
While this Mac's timer runs no other session it takes the session back, so the menu bar shows it running and Stop ends it; once the timer has moved on to another, the session runs with no Mac timing it, marked so it is given an end, and no Mac ever runs two sessions of its own.
Should one batch from the other Mac bring back several, the timer takes the one that started last.
Undoing the Stop of such a session, once the timer is free again, gives it back to the timer.
No other undo or redo does: undoing or redoing a change of its class leaves a session running with no Mac timing it as it is, marked so it is given an end.
An undo or a redo never ends a session before it starts: when the other Mac has moved the other end meanwhile, as when it moved the start of a session whose Stop is then redone here past that start, the interval the command saw goes back whole.

### Study time

Every total is worked out from the sessions in memory on read, with the injected clock and calendar, as the sidebar's counts are; nothing about it is stored.
A session's length is its end less its start, and a running session's is now less its start, so it grows with the clock; it is never less than zero, so a session whose end is not after its start counts for no time.
The time a session gives a period is the part of it inside the period, so a session across midnight counts on both days, and a period's study time is the sum over every session, the other Mac's included.
Days are calendar days in the Mac's current timezone, so the day DST starts is 23 hours, the day it ends is 25, and a timezone hop moves midnight and with it which day a late session counts on.
A week runs Monday to Sunday, whatever the calendar's first weekday, and a month is a calendar month.

`StudyTime` in `TickCore` holds the rules, and `TaskStore` reads them over its sessions:

- `studyTime(in:)` for a day, a week, a month or all time, and `studyTotals()` for today, this week, this month and all time at once.
- `studyTime(ofPage:in:)`, a page's own sessions only: what its header shows for its week.
- `studyTimeByClass(in:)`, largest first, equal times by tag with unfiled time last, and classes with no time left out.
- `studySessions(on:)`, the sessions with time in a day, and one running that started in it this very second, newest start first.
- `studyWeek(containing:)`, the week's lines and calendar columns.

`StudyWeek` has the seven days, Monday first, each with a strip from 6 AM to midnight (`StudyWeek.hours`, `6...24`), the same every week, and a block for every session that starts on the day.
A block names its whole session and places its start and end, clipped to the strip, at hours on the clock from its day's midnight, so 9 AM is at 9 on the days DST starts and ends; it says whether the session starts before the strip or ends after it, and holds the session's whole length.
A session wholly before 6 AM is a block of no length at the strip's start, marked as starting earlier, and a block never ends before it starts.
A session started this very second is already a block, with no length yet, and grows with the clock.
A day's total is the whole length of the sessions that start on it, clipped or not, and the week's one total is its days', so a Sunday session past midnight counts in the week it began; Details' `This week` is the calendar week's, the overlap with Monday to Sunday, which only such a session can make differ.
The store keeps each week it works out until a session or the calendar changes, or, for a week with a session running, until the running session's length reaches its next whole second, so every part of the Study view reads one week per pass.
A session whose times conflict has no block.

A time is written `1h 25m`, `2h` on the hour, `25m` under an hour, and `<1m` under a minute, so a session kept for being 30 seconds or more never reads `0m`; only no time at all reads `0m` (`StudyTime.text`).
Whole minutes are counted down, as a running clock counts, so a time never claims study that has not happened yet.

## Visual spec

Native macOS, light and dark, following the system accent colour.
Soft geometry with one deliberate exception: the date is a fixed-width right-aligned column so the eye finds it in the same place on every row.

- Window 420 x 640 minimum, restoring its frame; with the sidebar shown, 200 pt wider plus its 1 pt rule.
- Sidebar: the system sidebar material, 28 pt rows with a 6 pt radius and 8 pt insets, a 15 pt accent icon or an 8 pt page dot, 13 pt titles, counts in 11.5 pt tertiary tabular figures.
  The selected row is a neutral fill, not the accent, which stays the list's selection.
- Page header: on the list's background, 14 pt above and 10 pt below; a 10 pt dot in the page's colour centred on the rows' checkboxes, and the name in 20 pt bold starting where row titles do.
  10 pt after the name, the page's study this week in 12 pt secondary text with tabular figures on the name's baseline; 6 pt after that, the timer button, 20 pt high and centred on the week's figures, so the header's height never changes with it.
  Idle, the button is a 9 pt bold play glyph in secondary in a 20 pt circle that tints primary at 7 % when hovered; running, a capsule in accent at 9 % (15 % hovered), 7 pt either side of a 9 pt stop glyph and the clock in 12 pt medium tabular figures, both in accent.
  The name gives way before them, so they stay whole at the narrowest window.
- Study view: on the list's background, its text starting where row titles do and its dots centred on the rows' checkboxes.
  A figure, a duration or a time, is written legibly (`StudyFigure`): its digits, and the colons between them, in the text's size with tabular figures, its units and meridiems, `h`, `m`, `PM`, at 80 % of it and quieter, `1h 5m` read as `1` `h` `5` `m`.
  Headers are the list's section headers, with their controls at the trailing edge: the week's total in 13 pt, then 18 pt arrows and `This Week` that tint primary at 7 % when hovered and go tertiary when they cannot step, or a small segmented picker.
  The week's lines: a 16 pt axis of 10 pt secondary hour labels, every third hour from 6 AM where an hour has 13 pt or more and every sixth where not; then seven 20 pt lines 4 pt apart, each a 52 pt day label in 10.5 pt and its strip with 5 pt corners in primary at 5 %, the day listed at 9 %, a 0.5 pt hairline at each labelled hour; a block inset 4 pt top and bottom with 3 pt corners, at least 3 pt wide, rows of a shared hour at least 7 pt tall and 1 pt apart, a line growing to fit them; a clipped end fades to 20 % of the block's colour over its last 12 pt, and a clipped block is at least 10 pt long, 10 pt tall in the calendar columns; the legend 10 pt under them, 14 x 6 pt swatches and 12 pt secondary names, 16 pt apart.
  Session rows are 30 pt: a 132 pt column of from and to in 13 pt, then the class's 7 pt dot and its 13 pt name, then its length at the trailing edge, a picked row drawn as the selection is.
  In Details, the totals' line has 12 pt secondary labels before 15 pt medium figures, 22 pt between pairs; class rows are 26 pt with an 8 pt dot, a 13 pt name, a 96 pt by 5 pt bar in the class's colour at 85 % over a track at 5 %, and a 64 pt column for its time.
  The calendar columns have a 38 pt hour gutter of 10 pt tertiary labels, 20 pt of day labels in 10.5 pt, and about 240 pt of hours, 12 to 40 pt an hour; its hour lines are one device pixel in primary at 9 %, today's column primary at 4 %.
  A block is inset 2 pt from its column with 3 pt corners and at least 3 pt tall, and blocks side by side are 3 pt apart; a hovered block is drawn at 75 %, a picked one ringed 1.5 pt in primary, and the callout is the control background with a 6 pt radius, a hairline border and a soft shadow.
  The `Add Time…` row is a session row's 30 pt, an 11 pt medium plus centred on the checkboxes' column and its words in 13 pt, both secondary, primary while hovered.
- Clock: 22 pt above and below, centred, over a hairline at the separator's 5.5 % inset as the rows' are; 16 pt between the controls, the digits and the button, and 14 pt before the line of keys.
  The class is a 26 pt title centred on a row of its own: its name in 15 pt semibold, primary, or secondary for No class, then 5 pt on a 9 pt semibold `chevron.down` in secondary, 8 pt either side, with no bezel, only primary at 6 % in a 6 pt radius while hovered or while its picker is open, 11 % while pressed.
  8 pt under it, centred, the segmented switch and, for a timer, the length stepper, 10 pt apart and both 22 pt high; the stepper has a bezel with a 6 pt radius, white over a hairline at 16 % black in light and #3a3a3d over 13 % white in dark, and the faintest shadow, a 10 pt semibold `-` and `+` in secondary, primary when hovered, 24 pt wide either side of an 86 pt value in 13 pt, its border the accent while it is typed in.
  The digits are 64 pt light with every digit the same width, primary when ready, accent while running, secondary at `Done`.
  The button is a 76 pt circle, accent with a white 15 pt semibold `Start`, or system red with `Stop`, ringed 1.5 pt in its own colour 4 pt out from its edge; a 14 pt line of 11 pt secondary keys under it, its `Done` semibold primary.
  While a run goes on, the controls give way to one 22 pt line, the class's name in 13 pt semibold and its mode in secondary.
- Class picker: a popover 260 pt wide with 6 pt of padding; a 26 pt find field on the text background with a 6 pt radius and an accent border, 6 pt above the rows; rows 26 pt high, a 12 pt column for an accent tick, the class's 8 pt dot 8 pt before its name, ringed by a white hairline on the highlight, the name in 13 pt and this week's time in 11.5 pt secondary tabular figures at the trailing edge, the highlighted row filled with the accent in a 5 pt radius with white words.
- Session editor: a sheet 500 pt wide with 20 pt of padding, its title in 13 pt semibold, then trailing-aligned secondary labels 10 pt before a 404 pt column, rows 12 pt apart.
  Its controls are 28 pt high with text in 13 pt: the class a 240 pt control on the length stepper's bezel, with its 8 pt dot, its name and a `chevron.down`; the day the day header's 18 pt arrows either side of its title in medium and date in secondary, with no bezel; and each time the length stepper's bezel, `-` and `+` around a 76 pt value, its border the accent while it holds the keyboard, with a secondary `to` 8 pt either side between the two.
  The track runs the sheet's whole width, an 18 pt axis of hours in 10 pt secondary, between its arrows, over a 48 pt strip of primary at 5 % with an 8 pt radius.
  Hours have a 0.5 pt line at primary 9 %, and half hours the middle third of one where an hour has 56 pt; past now the strip is the list's background at 60 % under 1 pt hatching 5 pt apart at primary 7 %, and now is a 1 pt line in the accent.
  The session's block is inset 5 pt with a 6 pt radius, its words in 11 pt semibold in the list's background, with a 2.5 x 16 pt grip of that colour at 80 %, full while hovered or held, 5 pt inside either end; hovered, moved whole or swept, it is ringed 1.5 pt in primary.
  Another session is 3 pt further inset, grey at primary 16 %.
  While a drag runs its time replaces the arrows and the nearby hours in 10 pt semibold.
  Under the fields, two lines of room for the length, a note, or why it cannot save, which shows in primary after a secondary `exclamationmark.circle`; the sheet's only colours are the class's, on its dot and block, and the accent.
- Row height 34 pt.
  Selection is a 5 pt rounded rect in accent at 9 % opacity, shown and hidden at once, never faded, while it moves with its row.
- A subtask's row is 28 pt, indented by one checkbox and its gap (22 pt) so its 12 pt checkbox starts where its task's title does, with its title in 12 pt; no date, badge, tags or notes icon.
  Its selection starts at its indent, 6 pt before its checkbox, as a task's starts 6 pt before its own.
  A task with subtasks has no hairline under its own row; the hairline goes under its last subtask, at the usual inset, so the task and its subtasks read as one block.
- The `+` that adds a subtask is an 11 pt medium `plus` in secondary colour, centred in an 18 pt box that is the last thing in every task's row: 6 pt after the date column, as a badge is 6 pt before it, and ending 22 pt from the row's right edge, the 12 pt gutter and 10 pt more, so it and its hover tint clear the overlay scroller a scroll shows, drawn 2 to 9 pt from the edge and wider while hovered.
  Every task's row keeps that 24 pt slot whether or not the `+` shows, so the date column ends 46 pt from the row's edge on every row, hovered or not, dated or not.
  It never shows while its title is being edited.
  Hovering the `+` itself tints its box in primary at 7 %, as a key cap is filled.
- The add row is a subtask row: 28 pt, indented as a subtask, its 12 pt ring at half strength, and a field with the placeholder `New subtask` whose text starts where a subtask's title does.
  It shows no selection; its task stays selected above it, and the block's hairline moves under it while it is open.
- Checkbox is a 15 pt circle, 1.25 pt stroke.
  It fills with the accent and a white check while its row fades away after the tick.
- Separator is a 1 pt hairline at 5.5 % opacity, inset 34 pt from the left so it starts after the checkbox. Suppressed above and below a selected row.
- Date column is 76 pt wide, right-aligned, 11.5 pt, tabular figures. Never monospace.
  It ends 46 pt from the row's right edge, before the `+`'s slot (`Theme.dateColumnTrailingInset`).
- Carry badge sits immediately left of the date column: the day count alone, 10.5 pt semibold, in a 4 pt rounded box at least 17 pt wide.
  Pale yellow at 1 day, blending through orange to red at 7 or more; the number is a deeper shade of the box colour in light mode and a lighter one in dark.
- A deadline's box takes the carry badge's place, same size: within three days the days left in an accent outline with accent text; once missed the days since, white on past-due red; none on the day itself.
- A row speaks of its deadline when it has no day to do it, or the deadline is within three days or missed: the date column reads `due Fri`, `due today` or `due 3 PM` on the day (in primary text, the loudest a date gets short of red), and `was due Sat` in red once missed.
  Otherwise it shows its day to do it, and the carry badge if it has one.
- Section headers float with 16 pt of air above and 6 pt below.
  They are 11 pt, bold, uppercase, 0.1 em tracking, secondary colour, with the resolved date and how many rows are left to do, which changes at once, as the footer's count does.
  The count ends where the rows' dates do, 46 pt from the edge.
- Capture field has a 7 pt radius and a 1 pt border that turns accent when focused, with no glow.
  The parse preview is a 5 pt rounded chip in accent at 9 %, inside the field at its trailing edge, so the capture bar is the field alone, 8 pt above and below it.
- Footer is a 1 pt top rule over the bar background, 11 pt, in the system's secondary label colour.
  Its left side is empty while all is well.
  After a long absence it shows `Away N days · M carried` until the first interaction.
  Otherwise, when the other Mac has published a newer Tick, it shows "A new Tick is ready. Click to update.", and clicking that line installs it and relaunches.
  Otherwise, while sync is in trouble and the sidebar is hidden, it shows the one line the [sync plan](plans/2026-10-08-mac-sync.md)'s Status line names, such as "iCloud Drive is off. Not syncing.", until it is fixed; with the sidebar shown, that line sits at the sidebar's foot instead.
  Its right side counts the open tasks in the list on screen.
- Colour is used for exactly four things: the system accent (which also outlines a deadline's countdown, marks the running timer, in the menu bar, in a page's header, in the Study view's running session and in the clock's digits while they run, and fills the clock's Start and the picker's highlighted row), red for a time that has already passed today or a missed deadline and for the clock's Stop, the yellow-to-red carry badge, and `#tag`s (row labels, the page dots in the sidebar and the page header, in the Study view each class's dot, its swatch and its blocks, and each class's dot in the clock's class picker).
  The clock itself carries no tag colour.
  Time with no class, and time whose page is gone, is grey, the secondary colour, since the tag's colour may already be another's.
  Nothing else is ever coloured.

A ticked-off row fades out where it is over 0.25 s, `easeOut`, whole, its hairline with it, while the rows below wait; once it is drawn at about 4 % they close up over its place in 0.2 s, so nothing is ever seen sliding over it and nothing piles up below; a ticked-off subtask's row does the same under its task (see [Ticking off](#ticking-off)).
With Reduce Motion on, the row is gone and the rows below in its place at once, and the list's other motion, a day roll's included, is drawn at once too.
`Cmd-Z` brings it back, fading in as the rows part for it, its circle empty at once.
A dragged task lifts with its subtasks, opaque, with a soft shadow, above every other row, and follows the pointer.
The rows part to show where it will land: its own place closes up and a gap its height opens at the place it would drop, moving as it moves, so nothing is ever drawn across the words being carried.
The gap opens only where a drop there puts the row, by the one rule the drop itself follows (`TaskStore.dropRule(for:into:)`), in every list.
So a row planned for today carried over the carried rows or the deadlines keeps its gap at the top of today's rows, a carried row's gap stays among its own day's rows or today's, and a row carried into a month of the Inbox opens its gap only among the rows due the day the drop gives it.
It lands at the place whose gap is nearest its top, of those, and moves on to the next once its top passes the middle of the row between them, whatever its own height.
Picking a task up moves no other row: its place closes as its gap opens there, in one motion.
Let go, it glides onto its row while the rows stay where they are, its shadow fading and the hairline under it coming in, so it turns into its row with nothing popping in.
A day of the Inbox whose only row was dropped elsewhere folds away as the row glides to its new place.
Should the drop not land where the gap was, as when the task took a deadline while it was carried, the row glides to where it is and the rows close back around it.

## Dock badge

The Dock icon badge shows how many open rows are left in the Today view: deadlines due today or missed, everything carried forward, and everything planned for today.
A ticked-off task is not in Today and does not count.
There is no badge at all when the count is 0, and counts of 1,000 or more show as `999+`.
The badge is the system's own; it is not a notification and has no setting.
Its red is system chrome drawn by the Dock, not one of the app's colours above.

The count is `TaskStore.openTodayCount`, a pure rule in `TickCore`.
It ignores a search, because the badge is about the day, not the search.
It classifies against the store's section date, not the wall clock, so it agrees with the Today header even while a day roll is deferred.
`DockBadge` in the app target observes that one property with `withObservationTracking`, so it recounts only when the tasks or the section context change, never on a keystroke.
Writing an unchanged label is a no-op.

## Performance contract

These are the target budgets. [performance-contract.md](performance-contract.md) owns the implemented test and signpost coverage, measurement limits, and the Swift Package baseline constraint.

| Interaction | Budget |
|---|---|
| Cold launch to first painted frame | 250 ms |
| Keystroke to updated parse chip | 4 ms |
| Return to new row on screen | 16 ms |
| Date key to row settled in its new section | 180 ms |
| Popover open | 60 ms |
| Midnight transition, 500 carried tasks | 220 ms |
| Drag frame time, 1,000 tasks | 8 ms |
| Scroll through 5,000 tasks | 120 fps |
| Resident memory, 5,000 tasks | 70 MB |
| Idle CPU, window open and focused | 0.0 % |

## Engineering standards

These are not optional and apply to every agent touching this repo.

- `swift build` and `swift test` must both be green before any slice is considered done. Never report success without having run them.
- Zero warnings under Swift 6 strict concurrency.
- Every rule in this spec that can be expressed as a test has one.
- Tests inject the clock. No test may read the real wall clock, and none may sleep.
- Date tests pin a timezone and cover both DST transitions plus a westward timezone hop.
- No force unwraps outside tests.
- No `print`. Use `os.Logger` if anything needs logging.
