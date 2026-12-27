# First-run setup

A fresh clone must set up and pass its local checks on the first try ([#3852](https://github.com/arcusis/shaar/issues/3852)). One command prepares a checkout:

```sh
bash scripts/bootstrap.sh
```

It creates `.venv` from `python3.13` (or `BOOTSTRAP_PYTHON`), refuses an interpreter or an existing `.venv` older than `.python-version`, installs the hash-pinned `scripts/release-requirements.txt`, and runs `scripts/install-ci-tools.py` for the checksum-pinned Gitleaks, actionlint and shellcheck in `build/ci-tools`. It is safe to rerun and never touches Git hooks or configuration; `scripts/install-hooks.py` stays a separate, optional step. `Tests/HookTests/test_bootstrap.py` drives it with stand-in interpreters, without network access.

## Two traps

- Playwright 1.58 never finishes extracting its browser archive on Node 26, so `playwright install` hangs. `Tests/InspectorContractTests/install-browser.cjs` refuses Node 25 and later and prints the Node 22 command, which CI uses. Remove the guard when Playwright is upgraded past a release that extracts on Node 26.
- Git exports `GIT_DIR` and `GIT_INDEX_FILE` to hooks, and SwiftPM's own `git` commands then work on this repository instead of a dependency checkout. `run_swift_tests` passes `detached_environment`, which drops every variable that `git rev-parse --local-env-vars` lists.

## Parallel Python tests

`scripts/test-python.py --jobs N` runs each test directory in its own interpreter (up to N at once), prints each directory's log whole when it finishes, and merges the per-directory JUnit reports into one. `--pattern` filters still apply inside each worker. A worker that dies before writing its report is recorded as an error. With one selected directory, or a symlinked test directory to report, it runs serially in-process as before. One suite, `BundleScriptTests`, takes about half of the time, so more than four jobs gains little. `ci-checks.py` and both hooks pass `--jobs 4` (`LOCAL_PYTHON_TEST_JOBS` in `scripts/ci_support.py`); the CI Python job stays serial.

See [[Build_And_Run]], [[Commit_Gates]] and [[CI_Pipeline]].
