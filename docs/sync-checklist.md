# Tick on your second Mac

A five-minute checklist for putting Tick on the MacBook Air and checking that both Macs stay in step.
Tick the boxes as you go, and tell me about anything that does not happen as written.

## Before you start

- [ ] On the MacBook Air, Apple menu > About This Mac shows macOS 14 or later.
- [ ] iCloud Drive is on: System Settings > your name > iCloud > iCloud Drive.
- [ ] Tick is running on the MacBook Pro.

## 1. Install Tick on the Air (once)

- [ ] AirDrop `Tick.zip` from the Pro to the Air; I left it open in Finder for you.
- [ ] On the Air, double-click `Tick.zip` in Downloads to unpack it.
- [ ] Drag Tick into Applications before opening it.
  A Tick opened straight from Downloads runs from a read-only copy and can never update itself.
- [ ] Open Tick from Applications.
  macOS says it cannot check Tick for malicious software: click Done.
- [ ] Open System Settings > Privacy & Security, scroll down to "Tick was blocked", click Open Anyway, and confirm.
- [ ] If Tick asks to access files in iCloud Drive, click Allow.

## 2. The Air picks up your list

- [ ] Within about a minute, your whole list appears on the Air.
- [ ] Tag colours on the Air match the Pro's.
- [ ] The footer says nothing but how many tasks are open.

## 3. Edits travel both ways

Changes take up to about a minute to reach the other Mac.

- [ ] Add a task on the Air: it appears on the Pro.
- [ ] Add a task on the Pro: it appears on the Air.
- [ ] At about the same time, tick a task off on one Mac and rename it on the other: both end with it ticked off under the new name.
- [ ] Delete a task on one Mac while you edit its title on the other: it ends up deleted on both.
- [ ] Press Cmd-Z on the Mac that deleted it: it comes back on both.

## 4. A Mac that was away

- [ ] Quit Tick on the Air.
- [ ] Edit a few tasks on the Pro, then wait a few minutes.
- [ ] Open Tick on the Air: the edits are there.

## 5. iCloud Drive off and on (on the Air)

Your Tick list itself lives outside iCloud Drive, so it is safe throughout.

- [ ] Turn iCloud Drive off.
  If macOS asks what to do with your iCloud Drive files, Keep a Copy is the gentler choice; your files stay in iCloud either way.
- [ ] Click into Tick: the footer says "iCloud Drive is off. Not syncing."
- [ ] Edit a task on the Air while iCloud Drive is off.
- [ ] Turn iCloud Drive back on, wait a few minutes, and click into Tick: the footer line is gone, and the edit appears on the Pro.

## 6. Tick updates itself (after my next ship)

- [ ] After I next ship a change and reinstall Tick on the Pro, wait a few minutes: the Air's footer says "A new Tick is ready. Click to update."
- [ ] Click it: Tick quits and reopens as the new version, with no Open Anyway prompt.
- [ ] If it says "Couldn't update Tick. Click to try again." instead, tell me; AirDropping the new version is the fallback.

## Optional, whenever iCloud storage is next full

- [ ] Does the footer say "iCloud storage is full. Not syncing."?
  Tell me either way: this is the one message no test could check for real.

## What the footer may say

| Footer | What it means | What to do |
|---|---|---|
| Away N days · M carried | Tick was closed for N days and M tasks moved to today. | Nothing; it goes away at your first click or key press. |
| A new Tick is ready. Click to update. | The other Mac has a newer Tick. | Click it. |
| Updating Tick… | Tick is installing the update. | Wait; Tick reopens by itself. |
| Couldn't update Tick. Click to try again. | The update did not install; the running Tick is untouched. | Click to try again; tell me if it keeps failing. |
| Move Tick to Applications to update it. | This Tick was opened from Downloads. | Quit it, drag it into Applications, open it from there. |
| iCloud Drive is off. Not syncing. | iCloud Drive is turned off on this Mac. | Turn it on when you want sync back. |
| Can't write to iCloud Drive. Not syncing. | Tick cannot save into its iCloud Drive folder. | Tell me. |
| iCloud storage is full. Not syncing. | iCloud refuses new files. | Free some iCloud storage. |
| Update Tick on this Mac to sync. | The other Mac runs a newer Tick. | Wait for the update line, or tell me. |
| Update Tick on (Mac name) to sync. | That Mac runs an older Tick. | Update Tick on that Mac. |
| Haven't heard from (Mac name) in N days. | That Mac has not run Tick for over a week. | Nothing, if you knew; otherwise open Tick there. |

## If something goes wrong

Each Mac kept a copy of its list from just before sync first ran, in `~/Library/Application Support/Tick/` as `tasks-backup-presync-<date>.sqlite`.
Tell me what happened before changing anything, and I will put things right from there.
