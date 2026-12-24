# Contributing

Contributions should be focused, documented where needed, and include tests for
behavior changes. Open an issue to discuss substantial changes before starting
work.

Each 0.3.x release can carry both new features and bug fixes. See
[Versions](Notebook/Versions.md) for the version numbers and the
[milestones](https://github.com/arcusis/shaar/milestones) for planned work.

## In short

1. Find or open an [issue](https://github.com/arcusis/shaar/issues) and say that you want to work on it.
2. Fork the repository, run `bash scripts/bootstrap.sh`, and make a branch such as `fix/sidebar-scrolling`.
3. Change one thing, with a test for it.
4. Run `swift test` and the format check below.
5. Open a pull request against `production` that names the issue.

The rest of this page has the details of each step.

## Requirements

- macOS 26 or later on Apple silicon
- Xcode 26 or later with Swift 6.2 or later
- Python 3.13 for Python tooling (`.python-version`); stock macOS Python 3.9 cannot import the hook support code
- `curl` and `jq` for the script that downloads the engine
- pnpm for the website and the Inspector renderer contracts only

## Build and test

Set up each checkout once. Scripts, hooks and the Python tests expect `.venv/bin/python`, and the
Gitleaks test and fast gates need the pinned tools in `build/ci-tools`:

```sh
bash scripts/bootstrap.sh
```

It creates `.venv` with Python 3.13 (set `BOOTSTRAP_PYTHON` to use another 3.13 or newer
interpreter), installs the hash-pinned `scripts/release-requirements.txt` and downloads the
checksum-pinned Gitleaks, actionlint and shellcheck. It is safe to rerun and refuses a `.venv` made
by an older Python, such as stock macOS Python 3.9.

```sh
swift build
swift test --jobs 2
.venv/bin/python scripts/test-python.py --jobs 4
swift format lint --strict --recursive Package.swift Sources Tests
.venv/bin/python scripts/check-license-headers.py
.venv/bin/python scripts/check-notebook-links.py
bash scripts/test-engine.sh
```

`scripts/test-python.py` puts `build/ci-tools` on `PATH` for the pinned Gitleaks test. `--jobs 4`
runs four test directories at once, each in its own interpreter (about 55 s instead of 105 s); without
it the suite runs serially, as in CI. Use `--pattern <glob>` to run only matching modules, for example
`.venv/bin/python scripts/test-python.py --pattern test_bundle_app`.

The website and the Inspector renderer contracts use pnpm with frozen lockfiles:

```sh
pnpm --dir website install --frozen-lockfile && pnpm --dir website check
pnpm --dir Tests/InspectorContractTests install --frozen-lockfile
brew install node@22
PATH="$(brew --prefix node@22)/bin:$PATH" pnpm --dir Tests/InspectorContractTests run install-browser
pnpm --dir Tests/InspectorContractTests test
```

`install-browser` puts the pinned headless Chromium shell in `build/PlaywrightBrowsers`, where the
contracts look for it. Run it with Node 22, as CI does: Playwright 1.58 hangs while extracting the
browser on Node 26, so the script refuses Node 25 and later. The contracts themselves run on any
current Node.

Optional tooling has its own hash-pinned requirements: `Resources/Installer/requirements.txt` (DMG
layout) and `marketing/appstore/requirements.txt` (App Store preview fonts). Install one with
`.venv/bin/python -m pip install --require-hashes --only-binary=:all: -r <file>`.

`bash scripts/test-engine.sh` downloads the pinned engine and builds its own
verification app. To build the browser with that engine, use
`bash scripts/bundle-app.sh --with-engine`.
Read [Build and Run](Notebook/Build_And_Run.md) and
[Source and Native Verification](Notebook/Source_And_Native_Verification.md)
for setup and verification boundaries. Do not include private profiles,
credentials, or real user data in tests or reports.

## Code and documentation

Follow nearby Swift style and keep functions small and named for their purpose.
Add comments to explain why behavior is required, not to restate code. Keep
documentation accurate and free of personal data. Preserve upstream license and
notice files when changing bundled components.

Update `Notebook/` when a pull request changes how something works or why,
including tooling, tests and CI. A repair that brings back the described
behavior, or a corrected text, needs no note. Update an existing note or add a
short atomic note for each new concept. Link every note directly from at least
one `_INDEX_*.md` using a `[[Note_Name]]` wiki link; links from other notes
alone do not count.
Keep index links current when renaming or removing notes. Describe behavior
present on the target branch separately from proposals in open pull requests,
and state verification limits. Run `.venv/bin/python scripts/check-notebook-links.py`
before submitting; CI rejects notes missing index links. See
[Notebook maintenance](Notebook/Notebook_Maintenance.md).

Start every new source file with the MPL-2.0 header used across the repository;
`scripts/check-license-headers.py` enforces it.

## Commit and push checks

After `bash scripts/bootstrap.sh`, install the hooks for this worktree (the installer also
refreshes the pinned lint and scan tools):

```sh
.venv/bin/python scripts/install-hooks.py
```

The installer uses Git worktree configuration and preserves the previous hooks,
including global identity and leak guards. Other worktrees keep their own hook
configuration; install once in each checkout. No Git identity or global hook is
changed. A stable launcher also preserves prior guards on older checkouts that
predate this runner.

Pre-commit runs the shared fast gates against the exact index, so partial staging
and unstaged edits remain intact, then only the Python and Swift tests that the
staged paths map to (`scripts/hook_test_selection.py`). Shared code and unmapped
paths fall back to the full suite; Swift tests run in the working tree and need
Swift edits to be staged. Pre-push checks each outgoing tree and its new commit
history and runs the full Python suite, four test directories at a time. Checks include Swift formatting, license
headers, Notebook links, actionlint, shellcheck, pins, Python tests and redacted
Gitleaks scans. Run them manually with
`PATH="$PWD/build/ci-tools:$PATH" .venv/bin/python scripts/ci-checks.py`.
Missing tools fail rather than silently skipping checks. A manual run scans a
snapshot of tracked plus untracked-not-ignored files with Gitleaks, so ignored
outputs and `build/` are not read.

This repository is public, so new commits must not contain personal data. The
pre-commit hook, pre-push hook and CI reject added lines with email addresses
outside the reviewed allowlist, home-directory paths, machine host names and
phone numbers. The `commit-msg` hook also rejects AI attribution trailers such as
`Co-Authored-By` naming an AI tool and "Generated with" footers, plus personal
paths and emails in the message. Only new content is checked; existing history is
not rescanned. Public fixtures belong in `scripts/leak-allowlist.json` with a
reason; see [Content leak checks](Notebook/Content_Leak_Checks.md). Rerun the
hook installer once to add the `commit-msg` launcher to an existing checkout.

Private-key filenames (`.p8`, `.pem`, `.key`, `.p12`, `.pfx`, conventional SSH keys
and Sparkle private/secret keys), environment files (`.env`, `.env.*`, `*.env`,
`.dev.vars`), escaping symlinks and files larger than 10 MiB are blocked. The size
limit applies regardless of extension. Store large distribution assets in releases.
CI enforces the same tree policy and scans all new commits, including files or
secrets added and deleted before the final revision. Bypassing a local hook does
not bypass those CI gates. See [Commit gates](Notebook/Commit_Gates.md).

## Changes and commits

Write the title of a commit and of a pull request as an instruction that names
the effect, without a prefix:

```text
Keep the selected tab when a window is restored
Name the site in the question about notifications
Explain how to build the engine from source
```

Name branches after the kind of work and the subject: `feat/`, `fix/`, `docs/`,
`ci/`, `test/` or `refactor/`, and a few plain words.

Commits must be signed. GitHub explains
[how to sign commits](https://docs.github.com/en/authentication/managing-commit-signature-verification/signing-commits).

Open pull requests against `production`, the default branch. The `CI required`
check must pass. Pull requests then merge through a merge queue, which runs the
checks again and squashes the commits into one.

Keep one subject in each pull request. Say what the problem is, what you change
and how you tested it, link the issue, and name what you could not test. Changes
of the interface need a picture in English and in Hebrew.
