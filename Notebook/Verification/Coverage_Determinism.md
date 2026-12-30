# Coverage determinism

`scripts/check-coverage.py` compares candidate coverage with the base revision. Nondeterministic line coverage can fail unrelated changes.

## Queue shards

All three Macs build the same revision with the pinned toolchain and atomic counters. The main pass partitions `BrowserAppTests` with two disjoint `--filter` expressions and gives the third Mac their exact `--skip` complement, preserving the ordinary exclusions on all three. The focus and timing passes run once each. The first shard supplies the LLVM coverage maps for every test product. Module coverage checks the identities of all three shards, merges all five profiles with `llvm-profdata` and exports a single line summary with `llvm-cov`. A line exercised on more than one Mac counts once.

## Sources of variance

**Lost counter increments.** Plain profile counters are not atomic. With Swift Testing running in parallel, two tests that run the same code lose increments, and llvm-cov, which derives some region counts by subtraction, can then report a line that never ran as covered. `test_commands` in `scripts/ci-stage.py` therefore builds base and candidate with `ATOMIC_COVERAGE_COUNTERS`.

**Work that outlives its test.** A background task with a real sleep runs its body only when the test process happens to live long enough.

A manual run compares with `git merge-base origin/production HEAD`, not with the tip of `production`, which may have tests that the branch does not. Read `CI_BASE_SHA` in both jobs before you call a difference between two runs a flip. Without a mouse, hosted runners never run the lines that need a pressed button.

## Rules

- A background loop that sleeps takes its wait or interval as a parameter (`wait:`, `pollInterval:`, `dragCleanupDelay`), so a test drives each step and the branch is covered every run. Keep `catch { return }` and `guard … else { return }` on the line they guard; a default closure body is a line of its own that only the real sleep runs, so prefer a plain `Duration` parameter.
- Await the task, or resume a continuation from the injected wait. The task keeps the main actor from its wait to its end, so it has finished when the test resumes.
- Do not add a branch whose only trigger is a race (a directory removed mid-write). Fold it into a path that always runs.
- Never widen `NOISE` or lower the ratchet for a flip. Find the flipping region with a per-segment diff of the two `coverage.json` reports; a whole autoclosure counts as its own function.

Related: [[Test_Coverage]], [[Test_Hygiene]], [[CI_Pipeline]].
