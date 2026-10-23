# Study Timer

Status: Built; awaiting Joseph's verdict on a fresh preview.
Builds on [Today and Pages](2026-10-17-today-and-pages.md), on a branch cut from it while Joseph tests its preview, and since 2026-10-22 on [Simpler Today and Pages](2026-10-21-simpler-today-and-pages.md), which revised it.

## Goal

Give Tick a study timer Joseph starts every time he works, so he can see how long he studied each day, for which class, and whether it was homework or study.
In his words: "track how long I've studied each day", "hit stop to take breaks", "the goal is to hit it every time I work", categorise time by class and by homework or study, see total study time, time per class and homework against study.
Asked about a studied-days calendar he said: "I don't need studied days, I'm not interested in the streaks metric"; instead he wants "a cool graphic, if I wish, of the times that I did work throughout the week", and sessions he can remove that record "time and also length".

Decisions Joseph made (2026-10-21), which this plan must not reopen:

- A class is a Tick page: time logged to `#history` belongs to the History page and shows there beside its tasks.
- The timer lives in the menu bar and in the window: the menu bar shows the running time and starts, pauses and stops it with the window closed, and the window shows it too.
- Study time syncs to the other Mac through the same iCloud Drive sync as tasks.
- Build now, on a branch cut from Today and Pages, while Joseph tests that preview.
- Every stretch of timed work is one session with a class (or none), a kind (Homework or Study), a start and an end; a session shows its start time and its length, `2:10 PM · 45m`.
- Pause is a break: it ends the session and keeps the class and kind ready, so Resume starts a new session with the same ones and the time on break counts for nothing.
  Stop ends the session and clears the timer.
- Joseph stops the timer himself; the timer does not pause when the Mac sleeps, and a session that ran too long is deleted or edited.
- A day's study time is the time its sessions spent inside that day, so a session running past midnight counts on both days.
- The Study view shows totals for today, this week, this month and all time, time by class, Homework against Study, and, when Joseph opens it, a week graphic of when he worked.
- No studied days, streaks or calendar of days.

## Non-goals

- Shipping: no PR, no merge to `main`, no `no-mistakes` run, no install over `/Applications/Tick.app`, no publish to the other Mac.
  Shipping is a separate request after Joseph's test.
- A Pomodoro cycle, automatic breaks, sounds or notifications.
- A daily study target, streaks, or a calendar of studied and unstudied days.
- Pausing or stopping the timer by itself, on sleep, idle or after a time limit.
- Timing a single task: a session belongs to a class and a kind, not to a task row.
- Kinds beyond Homework and Study, or kinds Joseph names himself.
- Charts beyond the week graphic and the totals listed here, and any export.
- Two timers at once on one Mac.

## Done means

Every check names its command or its judge.

1. **Gates green** (judge: verifier, from command output): the gates of [Today and Pages](2026-10-17-today-and-pages.md#done-means) item 1, unchanged.
2. **Evidence screenshots** (judge: verifier, then Joseph): `TICK_UI_EVIDENCE_DIR=<fresh empty dir> caffeinate -d -u swift test --filter NativeEvidenceTests` passes, and the directory holds light and dark captures of each surface listed under "Evidence" in every slice.
   The verifier opens every PNG and checks it against the slice's acceptance text, listing anything that looks off.
3. **Behaviour tests** (judge: verifier): each rule under "Rules to lock in tests" has a test in `TickCoreTests` or `TickAppTests` that fails if the rule is broken; the verifier breaks at least five, from different slices, and shows each test fail.
4. **Sync** (judge: verifier, from tests and receipts):
   - (a) Today and Pages' format 2 lines, snapshots and `device.json` still read, from committed fixtures.
   - (b) A Tick still on format 2 stops reading a format 3 Mac and says "Update Tick on this Mac to sync.", proven by building the format 2 commit in a temporary checkout and decoding format 3 fixtures with it.
   - (c) `MergeConvergenceTests` and `SyncConvergenceTests` cover the session subject and its intents (start, pause, resume, stop, edit, delete), and a scenario test covers a session started on one Mac while the other Mac deletes its page.
5. **Migration safety** (judge: verifier, from tests): opening a format 2 database runs the new migration after a `VACUUM INTO` backup and loses no task, page, sync record or outbox row.
6. **Clock safety** (judge: verifier, from tests): every rule about time is tested with an injected clock across midnight, both DST transitions and a westward timezone hop, and a running session survives a relaunch with its start unchanged.
7. **Performance** (judge: verifier, from tests): the Study view's totals and week graphic over 5,000 sessions are bounded in multiples of a sort, as `docs/performance-contract.md` does for lists, and the menu bar's once-a-second tick redraws only the menu bar item.
8. **Spec updated** (judge: reviewer and verifier): `docs/PLAN.md` describes the timer, the Study view and the session data, its data model matches the code, the sync plan's format history gains format 3, and Markdown keeps one sentence per line with no em dash.
9. **Preview isolation** (judge: verifier): as in Today and Pages, with the preview's menu bar item named `Tick Preview` so the two never look alike.
10. **Joseph's verdict** (judge: Joseph): he times a few days of real study in `Tick Preview.app` and says whether it is right.

## Project gate facts

The gates, standards and hazards are those of [Today and Pages](2026-10-17-today-and-pages.md#project-gate-facts), unchanged, except:

- Work on the branch `feat/study-timer`, cut from `feat/today-and-pages` at `8cec3b3`, rebased on 2026-10-22 onto its simpler tip, `22f397a`, and again that day onto its finished tip, `98cc11b`, committing once per slice.
  If Today and Pages changes again after Joseph's test, rebase onto it.
- Joseph is using `Tick Preview.app` while this is built: never run `./Scripts/make-app.sh --preview` or `--seed`, never quit or relaunch `Tick Preview`, and never touch `~/Library/Application Support/Tick Preview` until he says he is done with it.
  `./Scripts/make-app.sh --no-install` is still the bundle gate.
  Do not push, open a PR, or merge.
- The timer's tick is driven by an injected clock in `TickCore`; no test may wait for real seconds to pass.

## Architecture decisions

### Sessions

A session is a row in a new `study_session` table: `id` (UUID), `page_tag` (a page's tag, or none), `kind` (`homework` or `study`), `started_at`, `ended_at` (none while it runs), `created_at`, `updated_at`, STRICT like `task`.
At most one session on a Mac runs at a time; starting one while another runs ends the other first, as one undo step.
The running session is a row like any other, so a quit, a crash or a relaunch keeps it running from the same start.
A session's class is its page's tag, so renaming a page keeps its time, and deleting a page leaves its sessions as unfiled time rather than deleting study that happened.

### The timer

`TickCore` holds a `StudyTimer` state: idle, running (the session), or on break (the class and kind to resume with, and when the break began).
Start takes a class and a kind; Pause ends the running session and goes on break; Resume starts a new session with the break's class and kind; Stop ends any running session and goes idle.
A session shorter than 30 seconds is discarded when it ends, so a mis-click leaves no trace.

### Days and totals

A day's study time is the sum, over sessions, of each session's overlap with that calendar day in the Mac's current timezone.
Totals are computed from the sessions in memory on read, as the sidebar's counts are, and bounded by a performance test; sessions are never hidden from memory, since they are small.
Time shows as `1h 25m`, or `25m` under an hour; the running session counts toward every total, which moves on each minute.

### The week graphic

The Study view's `This Week` section is collapsed until Joseph opens it, and stays as he left it.
It draws the week Monday to Sunday as seven columns over the hours of the day, with each session a rounded block from its start to its end in its page's tag colour (secondary grey for no class), Homework blocks hatched so the two kinds read apart, and the running session growing each minute.
The hour axis spans the earliest start to the latest end of the week, rounded out to whole hours, so a week of evening study is not squeezed into the bottom of a 24-hour column.
Hovering a block names its class, kind, start time and length; clicking it selects that session in the list.
Arrows step to earlier weeks.

### Sync format 3

Sessions become a third sync subject, `"subject":"session"`, with fields `page`, `kind`, `startedAt`, `endedAt`, `createdAt`, plus delete and undelete, merged field by field like a task.
Every line, snapshot and `device.json` says `"v":3`; format 2 input still reads.
A session running on both Macs at once is allowed, since each Mac times its own work; both count.

### Window and menu bar

A `MenuBarExtra` shows a quiet clock symbol while idle, `● 0:42` in the accent while running, and `Break 5:10` while on break.
Its menu: the running class and kind, Pause or Resume, Stop, then Start with a class (recent pages first, then all, then No class) and a kind.
The window's sidebar gains a Study row under Scheduled, after Today, Inbox and Scheduled and before the pages, with today's study time as its count; it takes no `Cmd` digit, so `Cmd-4` to `Cmd-9` still open the first six pages.
`Shift-Cmd-T` starts, pauses and resumes the timer from anywhere in the window, and Study ▸ Stop stops it.
A page's header is only its dot and its name; after the name it shows `3h 20m this week` and a play button that starts the timer on that page as Study, Option-click as Homework.

## Slices

Smallest first; each slice ends with its own end-to-end check, a fresh-context review, and a commit.

### Slice 0: Sessions and sync format 3

- The `study_session` table and its migration with the pre-migration backup; `Session`, store APIs to start, end, edit and delete sessions through `Command`s with undo.
- Sessions as a sync subject in format 3, with format 2 fixtures committed first.

Rules to lock in tests: one running session per Mac; a short session is discarded; a session survives a relaunch running; format 2 still reads; a format 2 Tick refuses format 3; convergence with the new intents.
Evidence: none (no UI).

### Slice 1: The timer and the day maths

- `StudyTimer` with Start, Pause, Resume and Stop.
- Day totals, week, month and all-time totals, totals by class and by kind, and each session's length.

Rules to lock in tests: Pause ends the session and Resume starts a new one with the same class and kind; a break counts for nothing; a session across midnight counts on both days; DST and timezone hops; a session's length is its end minus its start, and a running one's grows with the clock.
Evidence: none (no UI).

### Slice 2: The menu bar timer

- The `MenuBarExtra` with its idle, running and break states and its menu; the preview's item says `Tick Preview`.

Rules to lock in tests: the menu offers exactly the actions the state allows; the label updates once a second without redrawing the window.
Evidence: the menu bar item idle, running and on break, and its open menu, light and dark.

### Slice 3: The timer in the window

- `Shift-Cmd-T` and the Study menu; the page header's week total and play button.

Rules to lock in tests: the shortcut starts, pauses and resumes; the play button starts on that page; a page's week total counts only its sessions; no single-letter shortcut changes.
Evidence: a page header with its week total, running and idle; light and dark.

### Slice 4: The Study view

- The Study row in the sidebar with today's time, which shows the Study view.
- Totals for today, this week, this month and all time; time by class, largest first; Homework against Study as a split bar with both times.
- The sessions of the selected day, newest first, each with its class, kind, start time and length; days step with arrows.
- The week graphic described under Architecture decisions.

Rules to lock in tests: every total matches the day maths; the week graphic places each session in its day's column from its start to its end, splits one that crosses midnight, and fits its hour axis to the week; its colours stay within the colour rule (tag colours for classes); the Study row counts today and takes no `Cmd` digit.
Evidence: the Study view with a month of varied study, light and dark, at the narrowest and a wide window, with the week graphic closed and open; the sidebar's Study row.

### Slice 5: Fixing the record

- A session in the day's list or the week graphic can be deleted (`Cmd-Delete`, or its right-click menu), or change its class, kind, start and end, each one undo step and synced; `Add Time…` records a session after the fact.

Rules to lock in tests: an edit never makes a session end before it starts or overlap the running one; each edit is one undo step; edits converge on both Macs.
Evidence: a day's session list and the edit sheet, light and dark.

### Slice 6: Hand-off

- Run every gate and the full evidence suite fresh; the verifier judges every "Done means" check.
- Update `docs/PLAN.md`, `docs/performance-contract.md`, `docs/known-issues.md` and the sync plan's format history.
- Build `./Scripts/make-app.sh --preview` and ask Joseph whether to seed it.
- Hand Joseph a short "what to try" list, and tell him that shipping means his MacBook Air will say "Update Tick on this Mac to sync." until it updates, as it did for format 2.

## Risks and open questions

- **Forgotten timers.** A timer left running inflates a day; Joseph has said he will stop it himself, and Slice 5 lets him delete or trim a session that ran on.
- **Another format bump.** Format 3 again stops the Air until it updates; shipping Today and Pages and the timer together would make that one bump, if Joseph prefers.
- **What counts as a class.** Every page can take time, including pages that are not classes (Reading, Japan trip); the class picker lists recent pages first so this stays quick.
- **Menu bar clutter.** A second menu bar item beside Tick's Quick Capture hotkey; the idle symbol is quiet, and hiding it while idle is an option.

## Execution protocol

- Work one slice at a time; run the slice's end-to-end check before moving on.
- After each slice, spawn a fresh-context `reviewer` agent that sees only this plan file and the diff, and reviews first for plan compliance, then for quality.
- Two-failure rule: if the same check fails twice after a fix, stop patching, state the root cause in one sentence, and decide whether the plan or the code is wrong.
- Run every gate named in Project gate facts, and check what each gate actually runs.
- The builder never declares done; a fresh-context `verifier` agent judges the "Done means" checks and shows receipts.

## Amendments

- 2026-10-21, before Slice 0, Joseph's review: no studied days or streaks; no pause on sleep, since he stops the timer himself and deletes a session that ran on; sessions show start time and length; a week graphic of when he worked, opened on demand; build now on a branch cut from Today and Pages.
- 2026-10-21, slice 0, decisions the plan left open:
  the model is `StudySession`, since `Session` reads as the existing `SessionState`;
  `study_session` gains a column the plan did not list, `timed_here`, never synced, which marks the session this Mac's timer started, because "one running session per Mac" needs to tell this Mac's running session from the other Mac's, which runs beside it;
  only the Mac that timed a session ends it, and an edit can neither start nor end a session nor put its end before its start (slice 5 adds the rest of its rules);
  a session is whole once it holds all five synced fields, since one Mac makes it whole and nothing about it has a default;
  a session of exactly 30 seconds is kept, and the discard also applies when Start ends the previous session, its undo bringing the discarded one back running;
  Start does nothing until the saved sessions have loaded, since the session running since the last launch would otherwise run on beside the new one;
  Delete Page changes no session: a session keeps its tag and is unfiled while no page has that tag, so one arriving from the other Mac after its page was deleted needs no cascade, and a page made again with that tag takes its time back;
  `v4_sessions` changes nothing a format 2 Tick reads, so a format 2 Tick still opens the database and its sync refuses the session rows (receipt: the c9ee402 build on a v4 database loaded its task and page and threw `sync_record for session … is not a record` and `sync_outbox row 14 is not an op`), and its backup is `tasks-backup-pre-v4-<date>.sqlite`, while a format 1 database, which runs both migrations, takes only the pre-v3 copy;
  the format 2 log, snapshot and `device.json` fixtures, which the Today and Pages build held to its own bytes, are now frozen input like format 1's, joined by a format 2 database captured from c9ee402, and `Tests/Fixtures/format3` is held to this build's bytes instead;
  receipt for 4(b): the c9ee402 build, in a temporary checkout, read all 41 lines, the snapshot and the `device.json` of `Tests/Fixtures/format3` as `unsupported("format version 3")`, and a format 2 Mac pulling them said "Update Tick on this Mac to sync." and read nothing;
  older tests that wrote the next format as a literal 3 now say `SyncWire.version + 1`, so the next format bump leaves them alone.
  Left for slice 5: a session left running with no Mac timing it, such as one whose delete the other Mac undid after this Mac had started another, runs on until it is deleted, and slice 5 decides whether an edit may end it.
- 2026-10-21, slice 0 review: the running session is kept as an index of the sessions running here, which every change to a session keeps in step, rather than found by a scan of every session, since the menu bar reads it once a second and the Study view holds up to 5,000 sessions.
  An overruled session edit, one a newer stamp already merged beats, has its own two-Mac test that the losing Mac shows the winner in memory and on disk.
  Left for Slice 5, which must settle it: a session left running with no Mac timing it, because another Mac undid its delete or the database was rebuilt, and whether an edit may end such a session.
  Left for Slice 1's clock tests, which must decide it: a session whose end comes before its start because the Mac's clock was set back is discarded today as shorter than 30 seconds.
- 2026-10-22, rebased onto the simpler Today and Pages:
  the branch now sits on `feat/today-and-pages` at `22f397a`, whose slices removed page notes, ideas pages, goals, timeframes and Turn into Page, renamed Upcoming to Scheduled beside a new Inbox, and shrank the `page` table and the format 2 page fields in place to `title`, `createdAt`, delete and undelete;
  Joseph's decisions here are unchanged, and only what described the old app moved: a class's time shows on its page beside its tasks, as there are no notes or goal; the Study row sits in the sidebar under Scheduled, not Upcoming, and takes no `Cmd` digit, so the pages keep `Cmd-4` to `Cmd-9`; a page's header is only its dot and name, so its week total and play button sit after the name; totals are computed on read as the sidebar's counts are, since goal progress is gone;
  `Shift-Cmd-T` is still free: neither the focus machine's table, the shortcut sheet nor the menus the simpler app added use it (they add `Cmd-1` to `Cmd-3` for Today, Inbox and Scheduled, and `Shift-Cmd-N` for New Page), and the single letter `T`, Today's date key, needs no `Command`;
  the migration chain is `v3_pages`, now the shrunk table, then `v4_sessions`, with the backups slice 0 chose: a format 2 database takes only `tasks-backup-pre-v4-<date>.sqlite`, a format 1 database only the pre-v3 copy;
  `Tests/Fixtures/format2/tasks.sqlite` was captured again from a build of `22f397a` in a temporary checkout, with the same coverage as before (a task with a day, a deadline and two steps, a page's task, a ticked-off one with notes, a deleted one, two pages, eight records with the tombstone, three unsent task and page outbox rows, a read position, its identity, clock and tag colours), the page's goal it held before being gone with goals; the format 2 log, snapshot and `device.json` are Today and Pages' own, and `Tests/Fixtures/format3` was written again by this build, now 34 lines;
  receipt for 4(b), again: the `22f397a` build, in a temporary checkout, read all 34 lines, the snapshot and the `device.json` of `Tests/Fixtures/format3` as `unsupported("format version 3")`, a format 2 Mac pulling them said "Update Tick on this Mac to sync." and showed no task or page, and on a v4 database it loaded its 5 tasks and 2 pages and threw `sync_record for session … is not a record` and `sync_outbox row 77 is not an op`;
  the convergence suites lost the notes box, goal and Turn into Page intents with the app, and keep the subtask row keys beside the session intents.

- 2026-10-22, slice 1, decisions the plan left open:
  the timer's four intents, `startTimer(page:kind:)`, `pauseTimer()`, `resumeTimer()` and `stopTimer()`, replace slice 0's `startSession` and `endRunningSession`, so the timer is the only way a session starts or ends, and no start can leave a break behind to come back after the next Stop;
  `StudyTimer` is never stored: `TaskStore.studyTimer` works it out from the session running here and the break, so it cannot disagree with the sessions, and a running session wins over a break a crash left beside it;
  the break lives in `UserDefaults` through `SessionState` (`tick.studyBreak`), beside the list the window shows, rather than in the database or worked out from the last session, because it is this Mac's alone and never synced, because the last session cannot tell a Pause from a Stop, and because `sync_meta` is sync's bookkeeping, which the preview's seed empties;
  the break holds no session id, so a session deleted on either Mac leaves it whole, and it is never ended by itself;
  Pause on a session under 30 seconds discards the session, as Stop would, and still begins its break;
  each intent does nothing, recording nothing, where the timer cannot take it, such as Pause while idle or Resume while running.
  The slice 0 review's question, a session whose end comes before its start because the clock was set back, is settled by keeping the time that really passed:
  `TickClock` gains `uptime`, `CLOCK_MONOTONIC` in the app, and before every timer action and every request for the day roll (which the app makes on clock, timezone and day changes and on wake) the store compares it with the wall clock, and when they disagree by 2 seconds or more moves the running session's start and the break's start by as much as the clock moved, as no undo step, sending the new start to the other Mac;
  receipt that `CLOCK_MONOTONIC` counts sleep on this Mac, which is what keeps sleep from ever reading as the clock being set: it read 447.44 hours against 447.44 hours of wall time since boot, while `CLOCK_UPTIME_RAW` read 293.82, the difference being the time the Mac slept;
  rejected: discarding it (loses real study), keeping it at zero length or ending it at its start plus `max(0, now - start)` (zero again, and the length is lost), and following only clocks set back (a clock set back a day by mistake and then forward again would add the day);
  a clock set back while Tick was quit is seen at launch only when it passes a running session's start, and then the session keeps the time it had run when Tick was last seen running (`lastSeenAt`) and counts on from the launch, since the time it ran while Tick was away cannot be known;
  `FixedClock` gains `timeSetting` and `settingTime(by:)`, and moving its `now` is time passing, so the clocks every older test moves keep both readings together.
  The day maths is `StudyTime`, `StudyPeriod` and `StudyWeek` in `TickCore`, read through `TaskStore`:
  a week runs Monday to Sunday whatever the calendar's first weekday, since Joseph's locale may start weeks on Sunday and the week graphic is Monday first;
  time by class and Homework against Study take a period, since the plan leaves which period the Study view shows them for to slice 4;
  equal times by class go by tag with unfiled time last, and a day's sessions are newest start first, then by id, so neither order ever shuffles;
  the week graphic places a block at hours of the day on the clock, so 3 AM sits at 3 on both DST days, and on the night the clocks go back the repeated hour is drawn once, a block inside it clamped so it never ends before it starts;
  an empty week has no hours, and slice 4 decides what it draws.
  A time reads `1h 25m`, `2h` on the hour rather than `2h 0m`, `25m` under an hour, and `<1m` under a minute, so a kept session of 30 to 59 seconds never reads `0m`; whole minutes are counted down, as a running clock counts.
  The Study view's reads at 5,000 sessions cost about 0.4 sorts of the sessions, held under 1.5, and the week graphic about 0.04, held under 0.5; `docs/performance-contract.md` gained their row ahead of slice 6.
  The slice 1 review found no blocker; after it, Pause and Stop also wait for the saved sessions to load, as Start and Resume do, so a Stop at launch cannot clear a break while the session running since the last launch is out of sight; a session started this very second is listed in its day and drawn as a block of no length yet, rather than missing until the clock moves; and a test holds that DST and a timezone hop never read as the clock being set.
  Known and accepted: an undo or redo kept from before the clock was set puts back the start it saw, so undoing a Stop made before a clock was set, or redoing a Start, can bring back a start off by as much as the clock moved; it needs the clock set between a timer action and its undo, and slice 5's edit fixes the record.
  Left for slice 2: how the menu bar writes its running and break clocks, `● 0:42` and `Break 5:10`, which count seconds where totals count minutes.

- 2026-10-22, slice 2, decisions the plan left open:
  the menu bar item is an `NSStatusItem` driven by `MenuBarTimer`, not the `MenuBarExtra` the Architecture names, because SwiftUI documents a `MenuBarExtra` as an app's primary scene that quits the app when its item is removed and says it should not sit beside other scenes, and because its label is a SwiftUI view whose accent colour and redraws Tick cannot hold, where the status item's button is plain AppKit, written once a second and nowhere else, and its menu is plain values (`MenuBarMenu`) a test reads;
  closing the window no longer quits Tick, since the timer must start, pause and stop with the window closed: `applicationShouldTerminateAfterLastWindowClosed` is now `false`, a click on the Dock icon opens the window again through `applicationShouldHandleReopen`, as Quick Capture already could, and `NSSupportsAutomaticTermination` is off so macOS never quits a windowless Tick as idle;
  receipt for the window, since no Tick may be launched here: a throwaway SwiftUI app with one `Window` scene and the same delegate (not Tick), on this Mac's macOS 15.1, stayed running after its window closed, and a reopen Apple event, which is what a Dock click sends, reached the delegate, which opened the window again;
  Joseph should confirm he is happy that `Cmd-W` and the close button now leave Tick in the Dock and the menu bar, and that only `Cmd-Q` quits it;
  the clocks read `0:42` and `42:05` under an hour and `1:05:42` from an hour on, whole seconds counted down (`StudyTime.clock`), in the menu bar's font with monospaced digits, and the label ticks just past each whole second, so none is ever skipped, and not at all while idle;
  the running dot is a 7 pt circle in the accent colour beside the time, an image rather than a `●` glyph so its size and centring are its own;
  the menu chooses the kind first, as two submenus, Start Study and Start Homework, each listing the classes, so a start is two clicks deep rather than three, with Study first since the page header's play button starts Study;
  recent pages are the three with the newest session starts, either Mac's, and the other pages follow without repeating them, in the sidebar's order, then No class; a tag with sessions but no page is not offered;
  Start stays offered while running and on a break, since the intent takes it there, ending the running session or the break as one step;
  the class line shows the page's name, or the tag's name made readable when the page has since been deleted, and slice 4 decides how unfiled time shows;
  nothing in the menu acts while the window would not take input, as while saved sessions load or after storage failed, and the menu still shows what would be there, greyed;
  the preview's item is told apart by its name, `Tick Preview study timer` in its tooltip and to VoiceOver, and a first line `Tick Preview` in its menu, which this slice takes as Done means 9's "named `Tick Preview`", while its label's marks are Tick's own, so two idle items side by side look alike until hovered or opened; Joseph should say whether he wants the preview's to look different in the menu bar too;
  the tick and the label's observation both run the follow before reading the timer, so the order of a tick and the clock-change notification no longer matters;
  the slice 1 review asked for `lastSeenAt` to be written while a session runs; it is a separate sighting instead, `TimerSeen`, naming its session, written at most once a minute as the label ticks and kept in `UserDefaults` as `tick.timerSeen`, because `lastSeenAt` is also the day roll's record of the last roll, and writing it once a minute would let a tick that runs before the wake notification after a long sleep, or during a deferred roll, count no days away and lose `Away N days`; the launch's settle takes the later of the two;
  `CLOCK_MONOTONIC` keeps the wall clock's NTP-corrected rate, reading 6 s ahead of `mach_continuous_time` after 18 days on this Mac, which is what keeps the follow from mistaking the clock being kept in time for a setting, so the uptime test allows ten parts per million;
  the slice 1 review's other minor points have tests: the 2 s tolerance (`testAClockWobbleOfASecondLeavesTheStartAndTwoSecondsMoveIt`), a session the other Mac is timing left alone by the follow (`testTheFollowLeavesASessionTheOtherMacIsTimingAlone`), and `SystemClock.uptime` (`testTheSystemClocksUptimeCountsSleepAndNeverGoesBack`);
  the Dock reopen has no unit test, since its only path opens the real environment's window, and rests on the throwaway app's receipt above; the item cannot be dragged off the menu bar, as it allows no removal;
  `docs/PLAN.md`'s study timer sections were written in slice 1, ahead of slice 6, and slice 2 adds the menu bar to them, as it adds the menu bar's row to `docs/performance-contract.md`.

- 2026-10-22, slice 3, decisions the plan left open:
  the Study row is not added in this slice but in slice 4, with the Study view it opens, since a row that opens nothing, or an empty placeholder, would promise what the window cannot do yet; slice 4 adds it under Scheduled with today's study time as its count (`StudyTime.text`), nothing at zero as with every zero count, and no `Cmd` digit, and the row's evidence moves there with it;
  `Shift-Cmd-T` clashes with nothing Tick or this Mac binds: no menu item, line of the shortcut sheet or row of the focus machine's table, and no service (receipt: no `NSServices` key equivalent under `/System/Library/Services`, `/System/Library/CoreServices`, `/Applications` or `/System/Applications` is a capital `T`, and `pbs` sets none);
  where windows tab, AppKit's View ▸ Show Tab Bar takes `Shift-Cmd-T`, but a throwaway SwiftUI app with one `Window` scene (not Tick) showed that scene's window has `tabbingMode` `.disallowed`, so it is offered no tabs; Tick also turns `NSWindow.allowsAutomaticWindowTabbing` off in `applicationWillFinishLaunching`, so that holds whatever SwiftUI does with its window, and a test holds the switch;
  the probe could not press the key itself, since an app launched from here is never made active and so takes no key equivalents, so the clash check rests on the menus and services it read;
  the Study menu sits after Date and holds one item for `Shift-Cmd-T`, named for what it will do, Start Timer, Pause Timer or Resume Timer, as the undo steps are, then Stop Timer, which has no key and is enabled only while a session or a break runs; both are `AppAction`s, `toggleTimer` and `stopTimer`, so the menu and the key share one path, and both wait where every command waits, while saved tasks load, under the shortcut sheet and under a row's popover;
  the shortcut and Stop Timer leave a capture draft, an open inline edit and the sidebar's name field as they are, since they change nothing in the window, and the shortcut sheet gains a fifth group, Study timer, with its one line;
  a page's week total shows only once the page has study this week, so a page that is no class, such as Japan Trip, shows only its button;
  the button is a quiet play glyph, as quiet as the subtask `+`, and while this Mac times the page a capsule in accent at 9 % holding a pause glyph and the running clock, the menu bar's `0:42`, so the window and the menu bar show one time; on the page's own break a click resumes it with the break's kind, Option-click always starts Homework, and a click while another class runs starts this page, Start ending the other in the same undo step;
  the button reads Option from the event being handled (`NSApp.currentEvent`), not the keyboard's state, so the evidence's synthesised Option-click is read as one;
  both looks of the button are centred on the week's figures by one alignment guide, so a page header is the same height to the pixel idle, running, on a break and with no total (receipt: the list's pixels in the idle and running frames are identical; before the shared guide the running capsule lifted the rows by half a point);
  the study timer's clock is one `StudyTicker`, held by `AppController`, which the menu bar and the window keep to: it owns the schedule, the follow, the once-a-minute sighting, the clock-change notification and the process activity, and `MenuBarTimer` is now its label and its menu alone; a view showing a live time reads the ticker's `beat`, which nothing else in the window reads (`testTheLiveTimeRedrawsItselfAndNeverTheList`, two windows on one store, one keeping to a ticker that never beats);
  it beats only while this Mac's timer runs or is on a break, so a session only the other Mac is timing counts toward a page's total up to the header's last redraw, rather than ticking.
  The slice 2 review's points: the process activity is `userInitiatedAllowingIdleSystemSleep`, held exactly while running or on a break behind an injected `TimerActivity` (`testTheActivityIsHeldExactlyWhileRunningOrOnABreak`), and `DelayScheduler` gains a tolerance, 50 ms for the beat; `NSSystemClockDidChange` runs the follow and shows the label at once (`testAClockSetIsFollowedAndShownAtOnce`); VoiceOver hears the state and the time to the minute, in the Mac's language through `DateComponentsFormatter`, written only when the words change (`testWhatVoiceOverHearsIsWrittenOnlyWhenTheStateOrTheMinuteChanges`); a menu line wider than 280 pt gives way in its middle with its whole name as its tooltip (`testAVeryLongClassNameGivesWayInItsMiddle`).
  Done means 9 is now met by marks as well as names: the preview's idle symbol is `clock.badge`, its running mark a ring in accent where Tick has its dot, and on a break a quiet ring where Tick has no mark (`testThePreviewsItemLooksUnlikeTicksInEveryState`), and the menu bar evidence draws the two items side by side in every state; Joseph should say whether the badge, which reads a little like a notification dot, is the mark he wants.

- 2026-10-22, slice 4, decisions the plan left open:
  the Study row and its evidence moved here from slice 3, as that slice's amendment said, and the Slice 3 and Slice 4 texts above now say so;
  the Study view is a fifth `Destination`, `study`, remembered as the others are, and it stands in for the list alone: the capture bar and the footer stay, a capture lands where its words say as it would from Today, with `What needs doing?` and the chip saying where, and a search shows its matches in its place, because hiding or disabling the capture field would need its own exception in every path that reaches it (a typed letter, `Cmd-N`, `Cmd-F`, Quick Capture's return) and would change the window's shape between lists;
  it lists no task, so the selection is let go on entering it and every row key finds nothing, and the footer counts no tasks there;
  View ▸ Study shows it too, with no key; the Study row shows nothing while `Command` is held, as a page with no digit does;
  the period picker, `This Week`, `This Month` or `All Time`, starting on This Week and not remembered, covers both time by class and Homework against Study, which the plan left to this slice; Today is left out of it since the totals already say it;
  the day list and the graphic open on today and this week with nothing picked whenever the Study view is shown from another list, and their arrows never step past today or this week, which have nothing after them;
  a session that began on an earlier day than the one listed shows its start with its weekday, `Tue 11:30 PM · 1h 10m`, and its whole length, so the part after midnight is not read as starting at midnight;
  the session this Mac is timing shows its running clock, `9:00 PM · 40:00`, in the accent colour, the timer's mark, so the list, the menu bar and the page header show one time; a session only the other Mac is timing shows its length to the last redraw;
  time whose page is gone, unfiled by the data model, keeps its tag's readable name, as the menu bar names it, but is grey like `No class`, since a freed tag colour may already be another tag's; its time is not merged into `No class`, so it stays recognisable;
  Homework is hatched, here and in the bar, and never coloured apart, so the colour rule needs only its tag colours extended to the Study view's dots and blocks; the bar of Homework against Study is grey;
  the week graphic's hour axis is drawn about 240 pt tall whatever it spans, 12 to 40 pt an hour, labelled every hour while an hour is 18 pt or more and every second otherwise, so a week of evenings and a week with a session past midnight both read;
  an empty week says `No study this week yet`, or `No study that week` for an earlier one, in one quiet line instead of a grid;
  the hovered block's callout is drawn by Tick, not a system tooltip, so it shows at once, is placed above the block or below it when there is no room and kept inside the graphic, and can be captured as evidence;
  clicking a block picks its session and shows its day in the list, both blocks of a session across midnight ringed and its row drawn as the selection; clicking a row picks it too, ready for slice 5's Delete and edits;
  live times are split by how fast they change: `StudyTicker` gains `minute`, the minutes of this Mac's running session begun, written only when it changes, which every time to the minute reads (the totals, the classes and the bar, the headers' totals, the running block and the Study row's count), while only a running clock reads the per-second `beat`; so the Study view redraws its clock once a second and the rest once a minute, and nothing on a break;
  the sidebar's Study row is the one live time in the window outside a page, so `MenuBarTimerTests.testTheLabelTicksOnceASecondWithoutRedrawingTheWindow` now holds the window to redrawing exactly when that count's words change, as its first second shows `<1m` and as its first minute shows `1m`, where it held the window to never redrawing before;
  the graphic's grid and ended blocks are one `Canvas` behind an `Equatable` view, so a beat that only grows the running block, drawn by a second `Canvas`, never redraws them; `RedrawProbe`, `nil` in the app, counts the bodies the tests hold to that;
  the slice 3 review's minor points: a page header on its own break rings its play button, drawn inside its circle so the header keeps its height to the pixel (`testABreakIsRingedAndTheHeaderKeepsItsSize`); VoiceOver hears the running clock as the button's value and has a `Start Homework` action for Option-click; and the activity is let go on a Stop from a break, on the other Mac deleting the running session, and after a break recovered at launch is stopped (`MenuBarTimerTests`).
  The builder's own fresh-context reviewer of slice 4 found one drift, fixed: a new day did not redraw the graphic, the classes or the Study row's count while the timer was idle, since they read the clock, which no view observes, and not the day the window is on; every part that names a day is now handed the store's section date, or reads it, so the roll redraws them (`testANewDayRedrawsWhatNamesTheDay`).
  Its minor points: the Study view's formatters are cached by calendar as well as timezone and locale; a day or week picked before the clock was set back past it is today, or this week, again, with the forward arrow off (`testAPickedDayAfterTheClockIsSetBackIsTodayAgain`).

- 2026-10-22, rebased onto the finished Today and Pages:
  `feat/today-and-pages` gained four commits after `22f397a`, which part the rows where a dragged task will land and land every drop by one rule, `TaskStore.dropRule(for:into:)`, in place of `moveInToday(_:toIndex:)`, `moveInScheduled(_:toIndex:in:)` and `moveAcross`, and the branch now sits on its tip, `98cc11b`;
  the rebase met no conflict, since no timer commit touched the drag or called the moves the rule replaced, and every timer commit still builds with its tests (`git rebase -x 'swift build --build-tests'`);
  the Study view lists no task, so a drag has nothing to pick up there and the rule offers it no place (`testTheStudyViewOffersNoDragAndTakesNoDrop`), and a search shown in its place is a filtered list, where no drag begins;
  `Tests/Fixtures/format3` still holds this build's bytes unchanged, and the format 2 fixtures, captured from `22f397a`, still stand, since those four commits changed neither the database nor the sync format.

- 2026-10-22, slice 4 review, its points fixed:
  sessions that share an hour, as when both Macs time at once, which the plan allows and counts, were drawn full width over each other, so one inside another was hidden and could be neither hovered nor clicked; now they sit side by side in their day's column as a calendar's events do, by `StudyWeek.lanes(of:)` in `TickCore`, pure and tested over two sessions, one inside another, three at once, a chain of three in two lanes and the running block: each block takes the first lane whose last block ended by its start, a cluster of blocks each overlapping one before it splits the column evenly, 3 pt apart, and a block that overlaps none keeps the whole column;
  two blocks overlap when each starts before the other ends, so a Pause and a Resume, one session ending as the next begins, stay full width, and two starting at the same instant always do, so a session started this very second, a block of no length yet, never sits on another;
  a point finds the block drawn under it before one a hair away, so every block in a lane is hovered and clicked by its own place (`testOverlappingBlocksSitSideBySideAndEachCanBePicked`);
  the stepper's arrows and `Today` or `This Week` go tertiary rather than quaternary when they cannot step, legible in light and dark;
  the keyboard reaches the Study view: while the list holds the keyboard and the Study view is on screen, `Left` and `Right` step its days and, while the graphic is open, `Shift-Left` and `Shift-Right` its weeks, never past today or this week, and elsewhere the keys go through untouched, as before; the Study menu gains Show Week or Hide Week, Earlier Day, Later Day, Earlier Week and Later Week, enabled only while the Study view shows, so Help's menu search reaches them too; the shortcut sheet's last group, now `Study`, lists the arrows; no letter is taken, and neither `Left` nor `Right` meant anything bare before, the dates' nudge being `Cmd-Left` and `Cmd-Right`;
  to VoiceOver the week's header, its chevron, name and dates, is one button whose action opens and closes the graphic and whose value says `Expanded` or `Collapsed` (`testVoiceOverTogglesTheWeekFromItsHeader`, pressing it through the accessibility elements SwiftUI builds once the app's enhanced user interface is on, as an assistive app turns it on);
  the graphic's doc comment and this plan said it grows live; it grows each minute, with every other time to the minute, and the plan says so;
  the axis still grows by an hour as the running block passes into a new hour, which rescales the hours once the axis is over six hours long: rounding the axis end up past now while running, or keeping an hour of room below it, only moves that step to another minute, and fixing the scale would squeeze a short week or cut the running block, so the step is kept as the honest picture of a week that just grew;
  the running session's row redraws once a minute, so what VoiceOver hears of its length keeps up with its clock (`testARunningRowsSpokenLengthKeepsUpWithTheMinute`), while the day list itself still never redraws for the clock;
  the hovered block's callout is placed over the columns alone, so over Monday's column it reaches away from the axis rather than over the hour labels (`testTheCalloutNeverCoversTheHourLabels`);
  the period picker says `Week`, `Month` and `All Time`, so it no longer reads `This Week` right above the `THIS WEEK` section.
  Receipts: breaking each fix in turn failed its tests, the lanes never splitting (four core tests and the layout test), the frame ignoring the lane, the arrows not routed (with the shortcut sheet's own test), the arrows acting outside the Study view, the header with no VoiceOver action, the running row's label not refreshed, and the callout allowed over the axis.
  The evidence gains a frame of the week with sessions from both Macs overlapping, three at once on Wednesday and the running block beside the other Mac's on Thursday, and a callout over Monday's column, light and dark.

- 2026-10-22, slice 5, decisions the plan left open:
  the session editor is a native sheet on the window, the one form for Edit Session… and Add Time…, rather than a popover, since it opens from a row, from a block in the graphic and from the Study menu alike, holds the keyboard for its time fields without the window's key router reading their keys, and is captured whole as evidence; its fields are Class, Kind, Day, Start and End, the system's stepper fields in the store's calendar, timezone and locale, then a line with the length or why it cannot save, then Delete Session, Cancel and Save or Add;
  the end is a time of day, landing on the start's day or, when it comes before the start, the next day, which the line says (`1h 10m · ends the next day`), so a session past midnight is written as it is said and an end before its start cannot be typed; moving the start keeps the end's time of day after it, and a field left alone keeps its instant to the second, so changing only a class never moves a session;
  the plan's Delete is `Cmd-Delete`, the key that deletes a task, since the keyboard table holds that a bare `Delete` never destroys anything (`KeyRouterTests.testDeleteKey`); the router turns `Cmd-Delete` with no task selected, as in the Study view, which lists none, to the picked session, and the shortcut sheet's line reads `Delete task, or picked session`;
  the right-click menu is Edit Session… and Delete Session, on a row and on the block under the pointer, each picking the session first and then running the Study menu's own action, which gains Add Time…, Edit Session… and Delete Session; Add Time… also has a quiet row under the day's sessions, and opens on the hour before now on the day listed, or before the running session's start;
  the rules live in `TaskStore` (`+FixingTheRecord`), refusing with a `SessionRefusal` and changing nothing, and the editor reads them live, so it says why as the fields change and its Save waits, never moving a time by itself:
  an end never before its start;
  a session with an end at least 30 seconds long, as the timer keeps one, refused under that (`Too short to keep: a session lasts 30 seconds or more.`) rather than discarded, since an edit that silently deleted a session would lose the study it recorded;
  only time that has passed: no end after now, nor a running session's start;
  no overlap with the session this Mac's timer is running, refused (`Overlaps the session the timer is running, since 9:00 PM.`) rather than clamped, and the running session's start never moved onto another session, since either counts time twice on this Mac; the rule is that an edit never makes the overlap larger than it was, so sessions that already overlap, as when both Macs timed at once, keep doing so, take a new class, and may overlap less;
  the time rules look only at a start or an end that changes, so a class or kind can always be changed, even on a session the other Mac recorded with its clock ahead;
  only the timer ends the session this Mac is timing, and no edit gives an ended session its running back;
  deleting the running session leaves the timer idle and lets the process activity go, and undo brings both back;
  time added is a whole session sent like a start, `timed_here` false since no Mac's timer timed it, `Add Time` its undo step;
  while the editor is open no command runs and changes from the other Mac wait, as under a row's popover; Save picks the session, showing its day when the list no longer holds it.
  The slice 0 review's open item is settled so: a session left running with no Mac timing it, as when the other Mac deletes the session this Mac is timing and undoes the delete after this Mac has started another, comes back running on both Macs and would count for ever; the Mac whose timer made it knows, since it stamped the session's `createdAt` and is not timing it (`TaskStore.isTimedByNoMac`), and without sync every session was made here, so any running session this Mac is not timing is one, as after a database is put back from a copy;
  that Mac marks its row with a quiet `exclamationmark.circle` and its editor says `Not running on any Mac`, with Set End, which ends it at now, or where this Mac's own running session began if later than its start, which is where the timer left it in the case above;
  an edit may give an end to any running session this Mac is not timing, so either Mac ends such a session, and the same ends a timer left running on the other Mac, whose timer goes idle when the end arrives, which slice 0's "only the Mac that timed a session ends it" keeps for the timer;
  the other Mac cannot tell such a session from one the first is timing, since no Mac says what it is timing, and saying so would be another format bump, so it shows `Running on another Mac` there with the same Set End;
  a database rebuilt from the sync folder takes a new device id, so a session the old database was timing reads as another Mac's there, and is ended the same way;
  rejected: ending such a session by itself, since no Mac knows when its timing stopped, and a heartbeat in `device.json`, a format change for a rare case.
  The performance contract's intro now counts its thirteen rows as they are, one sentence per line.
  The Study fixtures' tasks are made a second apart, since two tags first seen at one instant took their colours in the order of their tasks' random ids, so World History and Calculus swapped teal and green between test runs.
  Receipts: breaking each rule in turn failed its tests, the end before the start, the overlap check gone, any overlap refused, the running session's end allowed, a short session kept, an edit made as two undo steps, no orphan found, the end never past midnight, `Cmd-Delete` not routed, and no edit allowed to end a session running elsewhere.
  The evidence is `fixing-the-record`, light and dark: the day list with a session picked by a real click and its real right-click menu, the editor on an ended session, refusing an overlap, on the running session, adding time and adding time past midnight, which Return in the sheet then adds, the list after it, a block's right-click menu in the week graphic, a session no Mac is timing in the list and its editor before and after Set End, and the list after `Cmd-Delete`.
  The editor's time fields show `14:20` beside the list's `2:20 PM` there, since the system's fields follow this Mac's 24 hour setting whatever locale they are given, and the fixtures pin `en_US_POSIX`; in the app both follow the Mac.

- 2026-10-22, slice 5 review, its points fixed:
  sync merged a session field by field, so two valid edits made at once on the two Macs could merge into a session that ends before it starts: A moved the start from 10:00 to 10:40 while B moved the end from 11:00 to 10:20, and the merge kept 10:40 to 10:20, a session of no length that left the day list and the week graphic and could be neither picked, edited nor deleted, for ever;
  the root fix is that a session's start and end are one unit, its interval (`SessionField.interval`): `SyncReplica.export`, the one place every change becomes ops, sends both whenever a change touches either, under one stamp, so every intent that moves either, an edit, Stop, Pause, the clock follow, Set End and Add Time, sends one Mac's whole interval, and the merge, which keeps each field's highest stamp, takes both from the same Mac; seeding a session for sync gives the two one stamp too;
  the class and the kind are not part of it, so a time edit racing a class edit still merges field by field and keeps both;
  the wire stays format 3: no field, op or key is new, only that two `set` lines share a stamp, which every format 3 reader already folds field by field, and a format 2 Tick refuses format 3 as before;
  the format 3 fixtures were not written again: the encoder's bytes did not change, and the fixture log is built from hand-made ops rather than by the replica, so it still holds this build's bytes, and the receipt for Done means 4(b) stands;
  the two lines land together: the outbox takes both in the transaction that saves the row and never coalesces ops, a publish writes the whole outbox in one append to one file, and a pull folds a whole batch in before any row is settled; a pull that catches iCloud mid-delivery, between the two lines, can show one Mac's start with the other's end until the next pull, and the conflict mark below covers that moment;
  the cost of the unit is that two Macs changing one session's times at once no longer keep both changes: the later interval wins whole, as the later of two edits to one field always has;
  a Stop on one Mac racing an edit of the start on the other, which sees it running, is such a race, and when the edit is later it brings the session back running; the Mac whose timer had stopped it takes it back while its timer runs nothing else, so its menu bar shows it running and Stop ends it, rather than leaving it counting with no timer, but once its timer has moved on to another session it does not, since it would run two sessions of its own (`settleSessions` keeps `timed_here` on a session brought back running only while no other session runs here); it then runs with no Mac timing it, marked, and Set End gives it an end; the same holds for the undo of an end given from the other Mac, which before this restarted the stopped timer even beside the session it had started since (`testAStartEditRacingStopNeverGivesATimerTwoSessions`);
  in depth, a session whose end is not after its start, from a database written before the fix, a merge caught mid-delivery or a damaged line, is never hidden: `StudySession.hasConflictingTimes` marks it, the day of its start lists it with the row's quiet `exclamationmark.circle` and `times conflict` in place of its length, it counts for no time and has no block in the week graphic, and it can be picked, given a class or a kind as it is, given times that fit, or deleted, each one undo step; its editor says `The times conflict: the end is not after the start. Set its end, or delete it.`;
  the convergence fuzz gains a race, one Mac moving an ended session's start later while the other moves its end earlier, each by two fifths to nine tenths of its length so the two often pass each other, and asserts that no merged session ends before it starts; its histories changed with it, and all 600 still converge;
  the preview's seed clears `study_session.timed_here` for every session in the copy, so a session running on the real Mac is not the preview's own running timer, and keeps every other column; `SeedPreviewTests` runs the script as `make-app.sh` does, through `xcrun swift`, on a fixture database with sessions and sync rows and on the format 2 fixture, which has no `study_session` table, in a temporary folder with defaults domains of its own;
  on the night the clocks go back, the end's time of day is the first of its two passes not before the start (`SessionDraft.end(at:after:)` looks at both passes, by `Calendar.RepeatedTimePolicy`, on the start's day and the next), so 1:10 to 1:40 AM in the second pass is `30m`, where it read `24h 30m · ends the next day`;
  the editor opens with the keyboard in its Start field (`@FocusState` with `defaultFocus`), the time a correction most often moves and the first field that takes typing, and Return and Esc still save and cancel from it, tested by real key events through the window; VoiceOver hears the refusal line the moment the reason changes, through `AppController.announce`, an `AccessibilityNotification.Announcement` in the app, and nothing while it can save;
  `StudyTimeTests.testTheRunningBlockTakesALane` failed now and then, since two blocks starting at one instant take their lanes in the order of their random ids; it now holds that they sit side by side in either order.
  Receipts: sending only the changed field again failed the two-Mac scenarios both ways round (`testAStartMovedOnOneMacAndAnEndOnTheOtherNeverMergeIntoASessionEndingBeforeItStarts` and its mirror), the outbox test and the fuzz (34 failures across both runs, sessions ending before they start); always keeping `timed_here` on a session brought back running failed the Stop race, A running two sessions of its own, and never keeping it failed it too, A's idle timer leaving the session counting with no timer; dropping the conflict rule from the day list failed both conflict tests; the old end rule failed the fall-back test; the editor without its focus or its announcement failed theirs; the seed without its `UPDATE` failed its test.
  The evidence `fixing-the-record` gains `14-a-session-whose-times-conflict` and `15-its-editor-says-the-times-conflict`, light and dark, and asserts the real sheet opens with its Start field holding the keyboard.

- 2026-10-22, interval sync review, its points fixed:
  the clock follow sent the running session's interval, its start and no end, under a fresh stamp, so a follow made before this Mac heard the other Mac's Set End could bring that session back running over a deliberate end, whenever this Mac's clock was set forward far enough for its stamp to be the later;
  a clock being set is no decision of the user's, so the follow no longer speaks for the session on the wire: it moves the start in memory and in the row as a local change (`.upsertSession(_, .local)`), which sends nothing, and the session's next interval sent from here, its Pause, its Stop or an edit of its times, carries the moved start, since each of them sends the row's whole interval;
  until then the other Mac shows the start it last heard, so its totals for the session running here are off by as much as the clock moved, which is accepted: it lasts only while the session runs, and the Stop puts it right on both Macs;
  the moved start is in the row, so a relaunch keeps it, still unsent, and the next Stop sends it;
  settling a change from the other Mac keeps the moved start of the session this Mac's timer runs while the merged state still has it running and no newer interval for it came with the change (`settleSessions(_:newIntervals:)`, told by `SyncReplica.receive`, which now says which sessions' intervals changed, by a line or a snapshot, and by `SyncWrite.overruledIntervals` for this Mac's own edits that lost), so the other Mac's change of class or kind leaves it alone, while its start or end, such as Set End, wins whole and the row settles to it;
  undoing the delete of the running session keeps the moved start too, while the merged interval is still this Mac's own last one;
  the merged states never differ, since the moved start never enters them, so convergence holds: a session the other Mac ends while the move is unsent settles here to the other Mac's interval, and one this Mac stops sends it;
  rejected: sending only the start under a fresh stamp, which would split the interval the slice 5 review made one unit, and a receiving rule that refuses to bring back running a session the other Mac ended, which would refuse a deliberate undo of a Stop too.
  An editor opened on the running session before the clock was set held the start it opened on, so saving a new class put the start back over the moved one, or was refused as starting after now when the clock went back; a start left as the editor opened on it is no change now (`SessionDraft.openedStart`), and `editSession`, which runs the follow first, treats a start equal to the row's before the follow as unchanged.
  An undo or a redo could end a session before it starts when the other Mac had moved the other end meanwhile, as a Stop redone after the other Mac moved the start past the Stop's end, since a command put back only the fields it touched; when the result would end before it starts, `EditSession` now puts back the whole interval it saw, so the later interval wins whole here too.
  Undoing the Stop of a session brought back running after the timer moved on, once undoing that Start has freed the timer, gives the session back to the timer, rather than leave it running with no Mac timing it beside an idle timer.
  Several sessions brought back running in one batch while the timer is free: the timer takes the one that started last, then by id, rather than whichever id sorted first, each sort key worked out once.
  A publish given a limit could end between a session's start and end; the app always publishes the whole outbox, which `SyncEngine.publish(limit:)` and `TaskDatabase.loadOutbox(limit:)` now say, and a limited read takes the few ops more it needs never to end between two ops sharing a stamp, looking ahead twice a session's field count, since one export writes a start and its end with at most the session's other fields between.
  `SeedPreviewTests` ran `xcrun swift` with no bound: it now runs under 120 s, then `SIGTERM` and, 5 s later, `SIGKILL`, failing with the command, the bound and what the script had said, with standard error read on a thread of its own so a full pipe never blocks the script; its defaults domains are removed by teardown blocks registered before anything can fail, and files a killed run left behind are removed by the next run, only these tests' own and only older than twenty minutes.
  The convergence fuzz gains the clock being set, by 2 s to 3 h either way, and Stop racing an edit of the start on the other Mac, which sees the session running; while timers may run it lets only the start of a session a Mac's timer runs differ from the merged state, then stops both timers, delivers again and holds every session to the merged state to the second; its histories changed, and all 600 converge.
  New tests: the follow racing Set End both ways round and with the clock set either way, the follow going out with Stop, Pause or an edit of the start across a change of class from the other Mac, across a relaunch, across an overruled edit, under a start from the other Mac by a line, a snapshot or an overruling stamp, across an editor left open and across an undone delete; a Stop undone and redone around the other Mac's edit of the start, before and after hearing it, with the start moved earlier or past the Stop's end; the undone Stop given back to the freed timer; two sessions brought back in one batch, run until their ids have fallen both ways round; the bytes of two lines sharing one stamp, read from another Mac's log in a real folder, folding in as one interval, both winning or neither; every limit on a read of the outbox; and the script bound.
  Receipts, each breaking a rule and naming the test that failed: the follow sending its interval again failed the Set End race (14 failures, A's session running again over B's end); no whole interval on a conflicting undo or redo failed the undo and redo test, the session ending before it starts; settling reopened sessions by id failed the two-session test; no hand-back failed the undone-Stop test; settle dropping the kept start failed the class-change test; ignoring overruled or heard intervals each failed the remote-start test; a limited read cutting anywhere failed the outbox test at limits 14 and 17; the fuzz comparing every start while timers run failed 24 times in one run, so its histories do leave starts unsent; the editor or `editSession` sending the start they saw failed their tests, refused as starting after now; a reader dropping a line that repeats a stamp failed the byte-level test; an undone delete taking the merged start failed its test; a script run with no bound failed the bound's test after waiting the child's full 60 s.

- 2026-10-22, slice 6, the interval sync review's second round fixed, and the hand-off docs:
  the convergence fuzz, while timers may run, let the start of any session a Mac's timer runs differ from the merged start, so a settle that ignored the other Mac's newer start passed it, the Stop at the end then sending the stale start under a newer stamp; it now allows the difference only while the merged start's stamp is that Mac's own, so once the other Mac's start or end has won, the row must show it;
  the hand-back of slice 5's review, an undo or redo giving a session running with no Mac timing it back to a free timer, fired on the undo or redo of any edit of a session the timer had run, such as a change of its class; it now fires only on the undone end of a session the timer ran, a command whose fields hold `endedAt` and whose session had no end, which is the undone Stop or Pause it was for (`testUndoingOrRedoingAClassEditLeavesASessionTimedByNoMacAsItIs`);
  `SyncEngine.publish(limit:)`, `docs/PLAN.md` and the sync plan said a pull never reads one Mac's start without its end; that holds within one append, and should iCloud deliver only part of a file, a pull can show a mixed interval, marked `times conflict` when its end comes first, until the next pull reads the rest and both Macs converge, which they now say;
  `SeedPreviewTests` stopped only the child it started on a timeout, while `xcrun swift` runs the script through `swift-frontend`, a grandchild that would outlive it; the child is now spawned with `posix_spawn` as the leader of a process group of its own, with no descriptor of the test process but its standard error, a timeout sends `SIGTERM` and then `SIGKILL` to the whole group, and the leader stays unreaped (`waitid` with `WNOWAIT`) until the group is gone, so the group's id can name no other process; the hang test now starts a grandchild that ignores `SIGTERM` and holds that it is gone.
  Receipts: settling with no newer intervals (`settleSessions(_, newIntervals: [])` in `receive`) failed both fuzz runs at seed 104, `mac-b shows other sessions`, while the fuzz as it was passed the same break in both runs; the hand-back on any undo or redo failed the new test 8 times, undo and redo each not handed to the timer, idle, marked and on disk; signalling only the child failed the hang test, the grandchild alive and the run 6 s long against a 4 s bound.
  The hand-off docs: `docs/known-issues.md` gains what is open before the timer ships, the Dock reopen and the window close unseen in a real bundle, App Nap unseen outside tests, the evidence's `14:20` beside `2:20 PM` being the test environment's, the transient `times conflict` of a half-delivered file, the clock follow's start unsent until the next Pause, Stop or edit, an undo across a clock setting, a session timed by no Mac ended only by Set End, the preview's `clock.badge`, and the format 3 bump; `docs/performance-contract.md` was checked against the tests, thirteen rows, nine with asserting tests, every test it names present.
- 2026-10-22, final verification:
  `testOnlyTheLiveTimesRedrawWithTheClock` failed run alone, and after `testHoveringAndClickingABlock` or `testARunningRowsSpokenLengthKeepsUpWithTheMinute`, with the week graphic's grid redrawn once as the session's 41st minute began, and passed after other tests and in the full suite.
  The redraw was SwiftUI's first comparison of two `StudyWeekGrid` values in the process, not the clock (see Learnings).
  In the app the grid redraws so once a launch, on its first update, whatever changed; it is the framework's, harmless, and reachable only through private API, so the product keeps its grid as it is and the test settles that comparison before it counts.
  It picks and lets go of the running session, which the grid does not draw, until a round passes with no redraw of the grid, a condition rather than a time waited out.
  Receipts: before the fix, 3 of 3 runs alone failed, and a run alone with `AG_ASYNC_LAYOUTS=0` passed, the grid's `==` called and returning `true`; after it, 20 of 20 runs alone, 5 of 5 after each of `testHoveringAndClickingABlock`, `testARunningRowsSpokenLengthKeepsUpWithTheMinute`, `testAClickOnAMountedBlockPicksItsSession` and `testANewDayRedrawsWhatNamesTheDay`, and the full suite in the gates and twice more.
  A grid that reads the beat fails the test with 60 redraws, and one that reads the minute with 1, so the settling hides neither.
  A picked session's row now draws the task list's own `RowSelection` rather than a copy of it, so the two cannot drift apart.
  Measured in fresh evidence, its tint spans 207 to 615 pt of a 621 pt window and 207 to 1,174 pt of a 1,180 pt one, light and dark, exactly as a selected task's does, 6 pt inside the column's edges and 1 pt inside the row's top and bottom; no overshoot past the task list's insets was found.
  The Study view's evidence gains `04-wide-week-closed`, light and dark, and the frames after it are renumbered.
- 2026-10-22, revised by [Two Lists and Quick Study](2026-10-22-two-lists-and-quick-study.md), built after Joseph tried the integrated preview, which wins wherever the two differ.
  The Study view gains a quick start card with a stopwatch or a countdown timer that stops and logs at zero, with a sound and a notification, and it has no capture bar.
  Idle `Shift-Cmd-T` shows that card rather than starting the timer on the page on screen, and `Return` and `Space` on the Study view start, pause and resume.
  Study takes `Cmd-3`, the sidebar is Inbox, Today, Study, then the pages, and Tick always opens on the Inbox rather than on a remembered Study view.
  A page's play button starts the kind last started, Option-click the other, where Option-click was always Homework; the menu bar's idle menu starts the card's remembered setup, and `Open Study…` opens the window on the Study view.
  Every timer step is taken off the undo stacks once any timer reaches zero, so a finished timer's time is never undone.

## Learnings

- Slice 2, the menu bar in evidence: the real status bar follows the system's appearance and wallpaper, so the label is drawn by the production `MenuBarLabel.apply(to:flavor:)` on a stand-in button over a strip the menu bar's height in its light and dark colours; one more frame captures a real status item in the real menu bar, which showed the accent dot is kept there.
  `NSStatusBar.system.thickness` reports 22 pt on a display whose menu bar is 37 pt beside the notch; the strip takes the screen's own menu bar height.
  A borderless button in a window that is never key draws a template image dimmed, where the menu bar draws it in its text colour; the stand-in sets `contentTintColor`.
  The menus are the real `NSMenu`s, popped up and captured by `MenuPeek`; popping up a menu that was another's submenu by itself hung the run, its capture never running, so its items are moved into a menu of their own, the capture listens for any menu beginning to track, and a watchdog timer in the event-tracking mode cancels a menu still open after 5 s, so no capture can hang the run again.
- Slice 2, counting the window's redraws: a hosting view that counts its `layout()` passes sees every redraw SwiftUI asks for, and stays still when nothing the window reads changes.
  Writing the store's `clock` redraws the window, which reads `now`, so a test that moves time while counting redraws moves a clock object it holds rather than assigning a new one.
- Slice 3, a click with Option held: a SwiftUI `Button` reads no modifiers, and `NSEvent.modifierFlags` is the hardware's state, so the button reads `NSApp.currentEvent`; a test sets it by posting the press and the release to the app's queue and taking each off with `nextEvent` before sending it, which also lets a control that tracks the mouse find its release on the queue instead of waiting for one forever, as a click that landed in the capture field once did.
- Slice 3, menu items in a test: `NSMenu.performActionForItem(at:)` sends its action through `NSApp`, so a test that has not created the application (`_ = NSApplication.shared`) sees the action silently never run; an earlier test in the same run had hidden this.
- Slice 3, OCR in a page: a page's name shows in the capture field's placeholder and the sidebar as well as the header, and `textBox` takes the topmost match, the placeholder; a click aimed at the header takes the tallest match instead.
- Slice 4, a hover in a mounted window: `onContinuousHover` moves with the hosting view's tracking area as `onHover` does, once a `mouseEntered` carrying that area is sent, and a `mouseMoved` to a new point follows.
- Slice 4, an `Equatable` view in a Swift 6 package: its `==` must be `nonisolated`, since `View` is main-actor isolated and `Equatable` is not.
- Slice 4, times in tests: the system formats `2:10 PM` with a narrow no-break space (U+202F) before `PM`, so an expected string written with a plain space fails while looking identical in the failure message.
- Slice 4, OCR and a multi-line message: `grep` of a failing test shows only the first line of a message that holds the recognised text, so a failure read that way looks like the screen held a single word; read the whole log line by line.
- Slice 4, a redraw counted by layout passes: a view that reads the beat is re-evaluated, and its window laid out, even when the text it draws is unchanged, so a time to the minute must read something that changes once a minute rather than the beat.
- Slice 4 review, VoiceOver in a test: SwiftUI builds no accessibility elements under a hosting view until an assistive app turns on the app's enhanced user interface, so a test sets `accessibilityEnhancedUserInterface` on `NSApp` by key, walks the elements through `AnyObject`, since SwiftUI's are plain objects answering the accessibility methods, and turns it off again; a header's own `This Week` button and the header both start `This Week`, so the header is found by its name and dates.
- Slice 5, a SwiftUI sheet in evidence: on macOS 15 a `.sheet` on a titled test window is a window of its own, `attachedSheet`, drawn over the dimmed window, and `screencapture -l` of it takes the window around it too; give it its appearance itself, and Return sent to it with `performKeyEquivalent` reaches the default button, so a test presses Add as a person does.
- Slice 5, time fields: `NSDatePicker` follows the Mac's 12 or 24 hour setting (`AppleICUForce24HourTime`) whatever locale SwiftUI hands it, while a `DateFormatter` given a fixed locale does not, so OCR of the editor looks for either form.
- Slice 5, a `Grid` column is as wide as its widest cell's ideal width: a cell with `maxWidth: .infinity` does not widen it, and a fixed width on one cell sets it.
- Slice 5, tag colours in fixtures: tags first seen together take their colours in the order of their tasks' `createdAt`, then their ids, so tasks made at one pinned instant with random ids colour their tags differently from run to run.
- Slice 5 review, the repeated hour: `Calendar.date(bySettingHour:minute:second:of:matchingPolicy:repeatedTimePolicy:direction:)` with `.last` gives a time's second pass on the night the clocks go back, and `.first`, the default, its first; asking for both and keeping the earliest not before a start finds the right one.
- Slice 5 review, keys in a sheet: with an `NSDatePicker` holding the keyboard, a Return or Esc key-down sent through `NSWindow.sendEvent` still reaches the sheet's default or cancel button, so a test can press them as a person does rather than calling `performKeyEquivalent`.
- Slice 6, an allowance in a convergence check: a check that lets a row differ from the merged state must name why it may, here a start the merged state took from this Mac itself, or a bug that leaves the row behind hides under it; breaking the code it guards, with the old allowance and the new, shows whether it does.
- Slice 6, stopping a child and what it started: `Process` cannot put its child in a process group of its own, so a timeout that signals the child leaves its grandchildren running and holding its pipes; `posix_spawn` with `POSIX_SPAWN_SETPGROUP` and a process group of 0 makes the child a group's leader, `kill(-pid, …)` signals the group, and `POSIX_SPAWN_CLOEXEC_DEFAULT` keeps every descriptor but those named from leaking into it.
- Slice 6, waiting for a child without reaping it: `waitid` with `WEXITED | WNOWAIT` says the child has exited and leaves it a zombie, so its pid and its group's id cannot be reused before the group is signalled and the child reaped with `waitpid`.
- Slice 6, a semaphore is one signal: a second `wait` for an event the first `wait` already took blocks for its whole timeout, so a stop that waits again after `SIGKILL` must first ask whether the `SIGTERM` wait already saw the exit.
- Final verification, the first comparison of a view type: AttributeGraph builds the layout it compares a view type's values with off the main thread, on first use, and until it is built it calls two values different without asking `==`.
  So an `Equatable` view redraws once on the first update of its type in a process, whatever changed, and a test that counts its redraws passes or fails by which tests ran before it.
  Running with `AG_ASYNC_LAYOUTS=0` builds the layouts at once, which names the cause; a counting test first drives updates that leave the view's input unchanged until one passes with no redraw, then counts.
