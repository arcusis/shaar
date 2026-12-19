# First-run setup

Issue [#3852](https://github.com/arcusis/shaar/issues/3852): a fresh clone must set up and pass its local checks on the first try. One command prepares a checkout:

```sh
bash scripts/bootstrap.sh
```

It creates `.venv` from `python3.13` (or `BOOTSTRAP_PYTHON`), refuses an interpreter or an existing `.venv` older than `.python-version`, installs the hash-pinned `scripts/release-requirements.txt`, and runs `scripts/install-ci-tools.py` for the checksum-pinned Gitleaks, actionlint and shellcheck in `build/ci-tools`. It is safe to rerun and never touches Git hooks or configuration; `scripts/install-hooks.py` stays a separate, optional step. `Tests/HookTests/test_bootstrap.py` drives it with stand-in interpreters, without network access.

## Fresh-clone reproduction (2026-12-18)

Clone of production `f334c5d6` in a temporary directory on a development Mac, no app launch:

| Step | Before | Fix |
| --- | --- | --- |
| `.venv` and requirements | Worked with `python3.13` (2 s) | Wrapped in `bootstrap.sh` with version checks |
| `test-python.py` before `install-hooks.py` | The real-Gitleaks test fails when Gitleaks is not on `PATH` (passed here only because Homebrew had one); the documented order ran tests first | Bootstrap installs the pinned tools before any test; the assertion message names the command |
| `test-python.py` | 1424 tests, about 105 s serial | `--jobs 4`: about 56 s, same 1424 tests |
| `ci-checks.py` (13 gates) | Passed, about 118 s | Python gate runs with `--jobs 4` |
| `pnpm --dir website install --frozen-lockfile` and `pnpm check` | Passed (pnpm switches to the pinned 10.32.1) | None needed |
| Inspector contracts | `pnpm test` failed: no browser in `build/PlaywrightBrowsers`, and there was no documented local install step (only the CI workflow installed it there) | `pnpm run install-browser` installs into the path the contracts use; CI calls the same script |
| Inspector browser install on Node 26 | Hung forever after "extracting archive" | The script refuses Node 25 and later and prints the Node 22 command |
| `swift build -j 4` | Passed, about 60 s | None needed |
| First commit whose pre-commit hook runs Swift tests before packages are resolved | `swift test` failed: "Couldn't check out revision … unable to read tree" for Sparkle | The hook runs `swift test` without Git's hook variables |

Root cause of the hang: Playwright 1.58's bundled zip extraction never settles on Node 26.15. Extracting the same 91 MB Chromium headless shell archive with Playwright's own `zipBundle.extract` took 475 ms on Node 22.24 and 467 ms on Node 24.24; on Node 26.15 the promise never resolved (1.5 MB written, then the event loop drained). In `playwright install` the IPC channel keeps the child alive, so it hangs instead of exiting. CI uses Node 22, so only developer Macs with Homebrew's default Node 26 hit it. The contracts themselves pass on Node 26 once the browser is present. Remove the guard in `Tests/InspectorContractTests/install-browser.cjs` when Playwright is upgraded past a release that extracts on Node 26.

Root cause of the Sparkle checkout failure: Git exports `GIT_DIR` and `GIT_INDEX_FILE` to hooks, and the pre-commit hook started `swift test` with that environment. SwiftPM's own `git` commands for its dependency checkouts then read and wrote the Shaar repository and index instead of the Sparkle clone. Run by hand with only `GIT_DIR` set, the same resolution replaced a worktree's index with Sparkle's 602 files (the working files were untouched; `git read-tree HEAD` restored it). `run_swift_tests` now passes `detached_environment`, the helper the snapshot gates already use, which drops every variable `git rev-parse --local-env-vars` lists. Once `.build` had resolved packages the failure stopped showing, which is why it only hit first runs. Renderer-contract paths (`Tests/InspectorContractTests/*`) now select the two Python suites that read them instead of every Python and Swift suite.

## Parallel Python tests

`scripts/test-python.py --jobs N` runs each test directory in its own interpreter (up to N at once), prints each directory's log whole when it finishes, and merges the per-directory JUnit reports into one. `--pattern` filters still apply inside each worker. A worker that dies before writing its report is recorded as an error. With one selected directory, or a symlinked test directory to report, it runs serially in-process as before. `BundleScriptTests` alone takes about 49 s of the 94 s of test time, so more than four jobs gains little. `ci-checks.py` and both hooks pass `--jobs 4` (`LOCAL_PYTHON_TEST_JOBS` in `scripts/ci_support.py`); the CI Python job stays serial.

Not verified here: `swift test` and `bash scripts/test-engine.sh` (the engine bundle and fixture run on a separate test Mac). See [[Build_And_Run]], [[Commit_Gates]] and [[CI_Pipeline]].
