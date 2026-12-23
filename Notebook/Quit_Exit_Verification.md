# Quit exit verification

Merged in [PR #332](https://github.com/arcusis/shaar/pull/332), issue #321.

Quit must end the browser process and every Chromium helper. Two engine behaviors could leave a windowless process running:

- Chromium background mode. Extensions with the `background` permission may keep Chromium alive after its windows close. Chromium 155 had no switch for it, so the runtime sets `background_mode.enabled` to false in the profile directory's `Local State` before every launch. An unreadable `Local State` is left for Chromium to recover.
- A lost event-loop stop. After every browser closes, Chromium posts `NSApplicationWillTerminateNotification`, releases its keep-alives and stops the AppKit loop when idle. That stop can be lost, leaving the process idle in `-[NSApplication run]` with an empty keep-alive registry. `ARCEngineShutdownGuard` once repeated the stop and exited with `EX_SOFTWARE` after a deadline, but nothing has created it since #558, and its probe flag always reported `NO`. The class, the flag and the `quitEventLoopStopped` report field were deleted in #3849. The runner's 15 s exit bound and the process-group check are now the only detection of a lost stop; a recovery would need a new guard created by the bridge.

The host's quit fail-safe is separate. `-[ARCShaarRuntime quit]` arms an `_exit(0)` timer in non-test builds, 3.5 s and longer while pages are still asked. The timer captures a quit generation, so a quit cancelled and repeated within 3.5 s cannot be killed by the first attempt's timer. It does nothing while a page's beforeunload prompt waits for an answer, and Leave arms it again; see [[BeforeUnload_Quit]].

```sh
bash scripts/test-engine.sh --quit-exit
```

The probe loads the MV3 fixture into two disposable profiles, restores hidden host windows, then sends the host's Quit menu action. The runner times the browser exit (15 s bound) and the absence of its process group (10 s bound) from the probe's checkpoint and writes `<phase>-quit-exit.json`. `<phase>-quit-keepalive.log` samples Chromium's keep-alive registry until the loop ends.

The post-loop audit also reloads `workspace.json` after draining pending writes
and compares every window ID and complete session against the pre-Quit snapshot.
An exit with `windows: []`, missing ordinary tabs, changed selection or new
closed-tab records fails. The November 6 shaar.13 hidden run passed both initial
and restart phases with six checks each; the browser exited in 0.17/0.18 seconds
and its helpers disappeared 0.01 seconds later. This covers the authored host
menu route, not a physical Cmd-Q or an external process kill.

The bridge publishes confirmed window closure synchronously, before the engine loop can return. Native teardown remains queued, retaining native state until the close callback unwinds. Previously the host notification was inside that queue too: a fast clean exit could leave a host context registered at the probe's post-loop audit. [[Private_Fixture_Readiness]] documents the prerequisite correction and repeated hosted verification boundary.

One helper is meant to outlive the browser. At quit the engine starts `--type=code-sign-clone-cleanup`, which waits for the browser to exit and then deletes the engine's temporary copy of the app. Until patch `0197` it also set up a data folder it never uses: the default one, because it is started without `--user-data-dir`. That left an empty `Chromium` folder in Application Support and stopped the helper with a crash report when the folder could not be created (#3953). Patch `0197` skips that step for this helper only. Its crash handler, logging and feature start-up do not need the folder. The App Store series applies on top of `0197` and changes the same file, so the added include stands apart from the lines `0179` expects.

Known engine crash: quitting while a tab navigation is pending crashes the pinned engine during teardown in about five of six runs (SIGSEGV on freed memory). The committing navigation has a non-network response and reaches `ReadyToCommitNavigation` observers after its window is gone; stopping loading tabs before Quit does not prevent it. The probe therefore quits with no navigation pending. The fix needs the engine sources.

The original PR reports six successful probe runs after the fix. `BackgroundModeLocalStateTests` and `QuitExitRunnerTests` cover preference preservation and runner exit accounting. Identifier isolation in [[Verification_Harness]] and JSON persistence in [[Session_Durability]] do not fix the pending-navigation crash. Fixture results do not establish external extension compatibility or physical menu/keyboard behavior.

Related: [[Verification_Harness]], [[Session_Durability]], [[Engine_Source_Build]], [[Managed_Host_Verification]], [[Source_And_Native_Verification]].
