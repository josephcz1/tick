# Known issues

## 1. Typing from the list loses the first letter

**Severity: high.** It hits the app's single most important interaction.

### What happens

Press `Esc` to put focus on the list, then start typing a task.
The first letter is swallowed.

```
you type:  bravo task tomorrow    ->  task created: "ravo task"
you type:  zebra task tomorrow    ->  task created: "ebra task"
```

Typing with the capture field already focused is unaffected: `alpha task tomorrow` produces `alpha task` correctly.

### How it was found

Not by reading the code.
Both review agents read this path and passed it, and all 334 unit tests pass.
It only appeared when the app was driven for real, which neither review agent could do because the machine's screen was locked for their whole session.

### Reproduction

1. Launch `~/Applications/Tick.app`.
2. Press `Esc` so the list has focus.
3. Type `zebra task tomorrow` and press Return.
4. Read the title back: `sqlite3 ~/Library/Application\ Support/Tick/tasks.sqlite "select title from task;"`

Drive it by hand, or with AppleScript via `tell application "Tick" to activate`.
Do not use `set frontmost of process "Tick" to true`; keystrokes are not reliably delivered that way.

### Root cause

Confirmed from `os_log` output of the running app, not inferred.

`KeyRouter.browsing` correctly maps any non-shortcut letter to `.typeIntoCapture(letter)`, and `AppController` correctly appends it:

```
DIAG typeIntoCapture captureText=[z]
DIAG update text=[z] field=[] wantsFocus=true window=true
```

So `captureText` receives the letter.
The `NSTextField` does not, because `CaptureTextField.updateNSView` assigns `field.stringValue`, and assigning `stringValue` to a field whose field editor is already live does not update that editor.
The letter is therefore invisible, and the user's next keystroke makes `controlTextDidChange` write the field's own contents back over `captureText`, destroying the seed.

A single letter typed alone does commit correctly (`q` produces a task named `q`), because nothing overwrites `captureText` before Return reads it.
That asymmetry is the signature of this bug.

### Why it is not fixed yet

An attempted fix is recorded here so the next attempt does not repeat it.

Writing the seed through the live field editor and placing the caret after it does make the letter appear.
But the field then does not keep the keyboard: `RootView` drives SwiftUI's own focus from `store.focus` through `.focused($listHasKeyboard)`, and that update settles *after* `updateNSView` returns, taking the first responder straight back off the field.
Every keystroke after the seed is then dropped:

```
you type:  zebra task tomorrow    ->  task created: "z"
```

That is worse than the original defect, which at least kept the rest of the sentence, so the change was reverted.
Re-asserting first responder on the next run loop turn did not resolve it either.

The real fix has to settle the fight between SwiftUI's `@FocusState` and AppKit's first responder, rather than race it.
The most promising direction is to stop `RootView` from driving focus declaratively while the capture field is meant to own the keyboard, so there is exactly one owner of first-responder state instead of two.

`docs/PLAN.md` already flagged this class of problem as a top risk, and it is the one that landed.

### Verification for whoever fixes it

The fix is only done when all three of these hold on the installed app:

1. `zebra task tomorrow` typed from the list creates `zebra task`, not `ebra task` and not `z`.
2. `ship the deck by friday 3pm` typed with the field already focused still creates `ship the deck` due Friday 15:00.
3. Every single letter that is a date shortcut (`t`, `m`, `w`, `n`, `x`, `d`) still reschedules the selected row instead of starting a capture.

Add the regression test at the AppKit layer, with a real offscreen `NSWindow`.
A test of `KeyRouter` alone will pass while the bug is present, which is exactly why this survived review.

## 2. Unverified against the spec

Carried over from the build, and still true:

- Six of the ten performance budgets have an `os_signpost` but no asserting test, because they end at a painted frame or need a pointer. `docs/performance-contract.md` names each one.
- Dark mode has not been checked against the visual spec.
- Drag-to-reorder, edge autoscroll, the date popover's placement, and the filtered state have not been exercised interactively.
