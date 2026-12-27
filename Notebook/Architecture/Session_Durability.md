# Session durability

BrowserCore’s `SnapshotFile` implements atomic persistence for both `SessionFile` and `WorkspaceFile`. A save validates the model, creates an owner-only temporary file, writes and flushes it with `F_FULLFSYNC` (falling back to `fsync`), hard-links the previous primary into `.backup`, atomically renames the new primary and flushes the directory. The next save removes temporary files left by an interrupted writer.

Loading validates the primary before using it. If it is damaged and a valid backup exists, the primary moves to `.damaged` and the backup supplies the model; startup then saves the recovered workspace before engine restoration. With no valid backup, damaged bytes stay untouched and temporary windows cannot overwrite them. A missing primary can also load the backup. Invalid managed files never fall back to a stale legacy session.

`SnapshotSaveScheduler` serializes ordinary saves on a background queue without a delay; rapid Space switches coalesce for 250 ms. Tab URL/title, Favorite navigation, selection, profile/catalog edits, window focus, geometry and window lifecycle changes schedule saves. Launch, restoration and quit can write synchronously and drain pending work. A crash before a queued save completes can lose the latest change. A scheduled write runs at most once even if a flush races it, preserving the previous backup.

Preference changes update the live store immediately. A separate serial scheduler encodes and replaces the preferences file. Quit and update relaunch drain that scheduler. Onboarding, history retention and profile deletion also wait for the write result before proceeding.

Changes that never pause, such as many pages loading together, do not postpone a coalesced save without end: the save of the oldest unsaved change is due after 2 seconds at the latest. A save that is due keeps its place in the queue. Until it starts, a new change only replaces what it writes, so a busy Mac cannot put it off again and again. A change during a write leads to one more save.

A tab showing a `blob:` page that a http or https page made with `URL.createObjectURL` stays in the live session, because the page exists only while its document is open. The source of a website at `view-source:` counts as such a temporary page too (`NavigationInput.isTemporaryPageURL`), because only the page menu can open it. `SessionFile` and `WorkspaceFile` remove those tabs when they write, and a closed window is remembered without them. For the same reason such a tab cannot be pinned, reopened, moved to another window, put to sleep or restarted in a new renderer.

## Crash recovery

Besides `workspace.json` and its `.backup`, `WorkspaceFile` keeps a ring of up to 20 rolling backups in `workspace-backups/`, named with their time, window count and tab count. Ordinary saves add one every two minutes, sooner when the tab count changes; closing a window and quitting force one, and forced backups with the same counts less than half a second apart are written once. Backups older than 24 hours are deleted because they are never offered. Pruning keeps the richest recent backup so a burst of saves after an unexpected shrink cannot evict the pre-crash session.

The snapshot queue checks for a recoverable backup at launch and after the ring or the set of open tabs changes. Menu validation reads the last published result. The command can remain unavailable until the initial check finishes. A forced capture keeps its pre-close state even if an ordinary save with the same tab count was already queued.

The `.session-active` marker is written at launch and removed only after the run loop returns and the last save lands, or when an update relaunches the app. A cancelled quit keeps it. When the marker survives to the next launch, or the workspace opens with no tabs, the recent backup from the last 24 hours with more open tabs than the current workspace and at least one unrestored tab is offered in a banner (showing how many tabs would be restored) and under History > Restore Previous Session.

Restoring reopens only the backed-up tabs that no window holds (open, recently closed or a Favorite page), so tabs that survived the crash are not duplicated; windows with nothing missing are skipped. `last-closed-window.json` keeps the most recently closed window for Reopen Last Closed Window across launches.

`SnapshotFileTests`, `SnapshotSaveSchedulerTests` and `BrowserWorkspaceStoreTests` cover round trips, fallback, malformed-data preservation, scheduling and retry. `bash scripts/test-engine.sh --session-recovery` interrupts the production writer with SIGKILL against an exact printed disposable PID and restores in a fresh process. That proves authored process-crash recovery; it does not simulate physical power loss or make Chromium's cookie writes synchronous. See [[Abrupt_Restart_Durability]].

Related: [[Managed_Workspace_Persistence]], [[Verification_Harness]].
