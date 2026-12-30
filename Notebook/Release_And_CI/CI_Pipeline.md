# CI pipeline

`source-checks.yml` orchestrates validation for each change. It calls reusable workflows for the build, the engine shards, the shipping bundle and CodeQL, and shares setup and evidence steps as composite actions. See [[CI_Xcode]], [[Commit_Gates]], [[Content_Leak_Checks]], [[Coverage_Determinism]], [[Engine_Test_Strategy]] and [[Sparkle_Update_Simulation]].

## Workflow triggers

- **Pull requests** start Fast gates, the complete Python suite and a Swift test build in parallel. All three block `CI required`. An independent early warning job starts the Swift unit suite at the same time. Its failures are visible and the merge queue can start while it runs. Real window scenarios run only by hand and nightly.
- **Merge queue:** the full pipeline, once for each merge, unless the diff is only documentation or the website.
- **Push to `production`:** the queue has fast-forwarded `production` to a commit it has tested, so the push runs only Python and Actions CodeQL and the shipping bundle with its attestation. `scripts/check-release-ci.py --queue-only` must find that queue run; if it cannot, everything runs.
- **Nightly and by hand:** everything, plus Address and Thread Sanitizer and a Periphery report of unused code. A run by hand takes `probe_iterations` from 1 to 10.
- **CodeQL for Swift** is in `swift-security.yml`: pushes to `production`, nightly and by hand.

`scripts/ci-plan.py` chooses the stages from the changed paths. An unknown or empty diff selects everything. A plan error fails the run.

## Stages

- **Fast gates** (`scripts/ci-checks.py`): Swift formatting, license headers, Notebook links, packaged resources, localization, actionlint, shellcheck, pinned actions and Swift packages, sensitive files, secrets and content leaks. Python tests run in their own job. The local hooks run the same commands. A missing tool fails.
- **Build and tests:** Swift build and tests with coverage and JUnit reports. An incomplete test log fails. In the queue three Macs build independently. Disjoint filters split the main suite, with the third shard taking the exact complement. One Mac also runs the isolated focus case and a second runs serial timing tests. Module coverage merges the profiles before counting lines. Coverage is compared by module with the base commit; the report of the queue run of that commit is used when the toolchain and the CI scripts are the same.
- **Pictures and text:** hosted sidebar visuals, tests that read text and English and Hebrew captures. These tests are never enabled on a developer Mac.
- **Engine:** one job builds a verification bundle that is bound to the source tree, the toolchain and the engine pin. The shards check the digest and signatures and run the fixtures. The private-window repetitions use dedicated Macs, so the blocking verdict waits only for their results.
- **Shipping:** the app as it ships, with a check that no verification code is in it, deep signature check, SHA-256, an SPDX inventory and a symlink list. Only a push to `production` attests the ZIP. It is signed ad hoc; Developer ID, notarization and Sparkle signing stay with the release, see [[Releasing]].

A stalled Swift build, a silent Swift test runner at startup, a real window that fails to appear at launch or an unanswered secondary Find request can retry once. The job summary and `retries.json` record the outcome. A second failure fails the job. Never replay privacy or isolation checks, a test assertion or a completed Find result. Every private-window repetition still needs its own successful initial and restart evidence.

## Nightly checks

- `nightly.yml` runs every window scenario on macOS 26 and macOS 27, with the app of the newest green run of `Source checks` on `production`, on at most 6 Macs per OS (12 total) at once, and runs `release_gate.py coverage` on each result so any unallowlisted `not tested` check fails the run. An app that has passed both OS versions is not tested again. See [[Real_Window_Tests]].
- `swift-security.yml` skips a commit that it has already analyzed.
- `nightly-report.yml` keeps one issue, "Nightly checks are failing", for the scheduled runs of these two and of `Source checks`. It opens on a failure and closes when all pass. The repository variable `NIGHTLY_ASSIGNEES` (comma separated) says who it is assigned to.

## Required checks

`CI required` is the one required status. It runs `always()` and fails on a failed, cancelled, missing or unexpectedly skipped stage. The repository variable `CI_ADVISORY_STAGES` names stages that report without blocking; `ALWAYS_BLOCKING` in `scripts/ci-gate.py` names those it cannot exempt, among them the private-window check. A warning names the failed jobs of the last nightly run.

A queue run stops at its first blocking failure: a small job cancels the rest of the run. Never force a cancel, because that also skips `always()`.

A release needs a successful queue run (or a full push run) and a successful Swift security run on the exact tagged commit, and no open code-scanning alert.

## Rules for the workflows

- Actions are pinned to full commit SHAs. Checkouts keep no credentials. The token is read-only unless a job needs more.
- Cached output never counts as a passed check: commands build and test again after a restore. Archives are checked before use, and symbolic links that lead out of the checkout are refused.
- Evidence is uploaded also after a failure: logs, JUnit, coverage and the files of authored fixtures, never a browser profile and never a memory dump.
- Run heavy jobs on GitHub. Reports and scripts refuse symbolic links as output folders.
