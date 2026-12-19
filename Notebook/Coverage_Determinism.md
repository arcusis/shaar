# Coverage determinism

Part of [#3851](https://github.com/arcusis/shaar/issues/3851). The coverage gate (`scripts/check-coverage.py`) compares the candidate with a base built and tested in the same run. A line covered only some of the time makes that comparison fail on unrelated changes. Merge queue run 50311545123 ejected #3927 with "BrowserCore: 7057/7187 to 7055/7187" although #3927 changed no BrowserCore file.

## Two causes

**Lost counter increments.** Plain profile counters are a non-atomic load, add and store. Since #3931 the main unit pass runs Swift Testing in parallel, so two tests that run the same hot code lose increments. llvm-cov derives some region counts by subtraction (an `else` is the parent count minus the `then` count). One lost increment then gives a small positive or negative count, and a line that never ran is reported as covered. In run 50311545123 the base had `BrowserImportSQLite.swift` lines 182-183 (the NULL text branch, never executed) at count 9223372036854775807 because its parent counter was 2 below its `then` counter. Locally, 8 runs of `BrowserCoreTests` with coverage gave two different BrowserCore totals (6985 and 6987 of 7187) and three different line sets.

`test_commands` in `scripts/ci-stage.py` now builds with `ATOMIC_COVERAGE_COUNTERS` (`-Xllvm -instrprof-atomic-counter-update-all` for Swift, `-fprofile-update=atomic` for C and Objective-C). The base and the candidate use the same flags. The binary then uses `ldadd` for every counter.

**Work that outlives its test.** Background tasks with real sleeps run their body only when the test process happens to keep the object alive long enough. Their lines flip between runs. Diffing base and candidate of 44 merge queue runs (13 to 18 December), counting only files whose source did not change, found these:

| File | Lines | Runs | Fix |
| --- | --- | ---: | --- |
| `BrowserCore/SnapshotFile.swift` | `?? []` autoclosure after a failed directory listing | 9 | `if let`; the failure path has no line of its own |
| `ArcusisBrowser/InspectorDetailsView.swift` | failure row 42-45 | 11 | `refreshFailureIsDrawnBelowTheDetails` draws it from a set failure |
| `ArcusisBrowser/BrowserEngine.swift` | closed-window guard in `scheduleDelayedRefreshes` | 12 | `windowClosedDuringADelaySkipsTheRemainingRefreshes` |
| `ArcusisBrowser/BrowserStoreSplitView.swift` | drag cleanup 141-143, 160-162 | 8 | two `testDragCleanup…` tests with `dragCleanupDelay = .zero` |
| `ArcusisBrowser/ProfileAccountSignIn.swift` | page poll in `watch()` | 1 (22 lines; failed merge queue run 50326387950 for #3935) | injected `pollInterval`; `watcherPollsUntilItsLimitAndFinishesWithoutAnAccount` runs every poll at zero interval |
| `ArcusisBrowser/PrivatePageSleeping.swift` | 30-second watch and its lifecycle probe | 1 of 34 reports, 18 to 19 December (9 lines, 50479911264) | `startSleepingTabWatch(every:)`; `watchAsksTheEngineAboutIdleTabsUntilTheSessionCloses` runs it at zero interval |
| `ArcusisBrowser/ProfileAccountSignIn.swift` | page shown in place of the loading cover, 368-377 | 1 of 34 reports, 18 to 19 December (6 lines, 50479798083) | `signInWindowReplacesTheLoadingCoverWithItsPage` waits for the page with a watcher that never polls |

Laptop only: `BrowserStoreSplitView.swift` 138 and 156 run while a real mouse button is down (`NSEvent.pressedMouseButtons`); hosted runners have no mouse. Seen once and not yet fixed: `ExtensionManagement.swift` (main-queue reply delivery), `RecentDownloadsPopover.swift`, `BrowserStoreConsents.swift` 18-20, `InspectorDetailsView.swift` 206-207. No ShaarVerification line flipped.

## A base that is not the branch's own

Manual runs 50338497437, 50343549708 and 50343542301 failed the gate on the Google account-list path (`ProfileAccountSignIn` `watchGoogle`, `evaluate`, `readPhoto`, with `BrowserEngine.navigateCurrentPage` and `DeveloperPageModel.update` 73-78). This was first recorded as a flip by an unidentified test. It was not a flip. The test is `googleSignInReadsTheAccountListAndFinishesWithTheFirstAccount`, which #3935 added. Those branches left production before #3935, but the plan compared a manual run with the current production tip, so the base had the test and the candidate did not. The base job's log lists the test, and the two earlier runs of the same branch, planned before #3935 merged, used the older base and passed.

`scripts/ci-plan.py` now uses `git merge-base origin/production HEAD` for manual runs. Pull requests do not run the coverage gate, and a merge group's base is the commit it is queued on, so merges were never affected. Read `CI_BASE_SHA` in both jobs before treating a difference between two runs as a flip.

## Rules

- A background loop that sleeps takes its wait or interval as a parameter (`wait:`, `pollInterval:`, `dragCleanupDelay`), so a test drives each step and the branch is covered every run. Keep `catch { return }` and `guard … else { return }` on the line they guard; a default closure body is a line of its own that only the real sleep runs, so prefer a plain `Duration` parameter.
- Await the task, or resume a continuation from the injected wait. The task keeps the main actor from its wait to its end, so it has finished when the test resumes.
- Do not add a branch whose only trigger is a race (a directory removed mid-write). Fold it into a path that always runs.
- Never widen `NOISE` or lower the ratchet for a flip. Find the flipping region with a per-segment diff of the two `coverage.json` reports; a whole autoclosure counts as its own function.

Related: [[Test_Coverage]], [[Test_Hygiene]], [[CI_Pipeline]].
