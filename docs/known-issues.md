# Known issues

## Unverified against the spec

- Performance coverage and its measurement limits are tracked in [performance-contract.md](performance-contract.md).
- Dark mode has not been checked against the visual spec by a human, though `NativeEvidenceTests` does capture a dark snapshot.
- Drag-to-reorder, edge autoscroll, the date popover's placement, and the filtered state have not been exercised interactively.
- Resident memory at 5,000 tasks is about 69 to 78 MB once Today, the Inbox, Scheduled and a page have all been drawn, varying by up to 6 MB from run to run, over the 60 MB budget and open for Joseph; almost all of it is SwiftUI drawing each list the first time, not pages keeping their history.
  See [Resident memory](performance-contract.md#resident-memory).
- The Today view, pages, subtasks and deadlines are covered by tests and by `NativeEvidenceTests` snapshots, but no one has used them by hand yet; that is `Tick Preview.app`'s job before they ship.

## Fixed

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
