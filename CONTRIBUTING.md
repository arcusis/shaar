# Contributing

Contributions should be focused, documented where needed, and include tests for
behavior changes. Open an issue to discuss substantial changes before starting
work.

Each 0.3.x release can carry both new features and bug fixes. See
[Versions](Notebook/Release_And_CI/Versions.md) for the version numbers and the
[milestones](https://github.com/arcusis/shaar/milestones) for planned work.

## Your first pull request

1. Find or open an [issue](https://github.com/arcusis/shaar/issues) and say that you want to work on it.
2. Fork the repository, clone your fork, run `bash scripts/bootstrap.sh`, and make a branch such as `fix/sidebar-scrolling`.
3. Keep the change focused. Add a regression test for a bug fix.
4. Run `swift test` and the format check below.
5. Open a pull request against `production` that names the issue.

## Requirements

- macOS 26 or later on Apple silicon
- Xcode 26 or later with Swift 6.2 or later
- Python 3.13 for Python tooling (`.python-version`); stock macOS Python 3.9 cannot import the hook support code
- `curl` and `jq` for the script that downloads the engine
- pnpm for the website and the Inspector renderer contracts only

## Build and test

Set up each checkout once. Scripts, hooks and the Python tests expect `.venv/bin/python`, and the
secret scan and other checks need the pinned tools in `build/ci-tools`:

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
.venv/bin/python scripts/check-localization.py
.venv/bin/python scripts/check-content-leaks.py --staged
.venv/bin/python scripts/check-notebook-links.py
bash scripts/test-engine.sh
```

`scripts/test-python.py` puts `build/ci-tools` on `PATH` for the pinned Gitleaks test. `--jobs 4`
runs four test directories at once. To select multiple modules, repeat the glob option.

```sh
.venv/bin/python scripts/test-python.py --pattern test_browser_resources --pattern 'test_license*'
```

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
Read [Build and Run](Notebook/Architecture/Build_And_Run.md) and
[Source and Native Verification](Notebook/Verification/Source_And_Native_Verification.md)
for setup instructions and test coverage. Do not include private profiles,
credentials, or real user data in tests or reports.

## Code and documentation

Follow nearby Swift style and keep functions small and named for their purpose.
Add comments to explain why behavior is required, not to restate code. Keep
documentation accurate and free of personal data. Preserve upstream license and
notice files when changing bundled components. Include new dependencies in
[`scripts/acknowledgements.py`](scripts/acknowledgements.py) and verify that their
licenses open offline from **Shaar → About Shaar → Acknowledgements**.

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
[Notebook maintenance](Notebook/Verification/Notebook_Maintenance.md).

Start every new source file with the MPL-2.0 header used across the repository;
`scripts/check-license-headers.py` enforces it.

## Commit and push checks

After `bash scripts/bootstrap.sh`, install the hooks for this worktree (the installer also
refreshes the pinned lint and scan tools):

```sh
.venv/bin/python scripts/install-hooks.py
```

Install once per checkout. The installer preserves existing hooks and leaves your
global Git configuration and other worktrees unchanged.

- **Pre-commit** checks staged content and selects tests based on the files you changed. Stage Swift edits first because Swift tests use the working tree.
- **Pre-push** checks outgoing commits and runs the full Python suite.
- **Manual checks** cover formatting, license headers, Notebook links, workflow and shell scripts, dependency versions and secrets. Run them with the command below.

```sh
PATH="$PWD/build/ci-tools:$PATH" .venv/bin/python scripts/ci-checks.py
```

This repository is public, so new commits must not contain personal data. The
pre-commit hook, pre-push hook and CI reject added lines with email addresses
outside the reviewed allowlist, home-directory paths, machine host names and
phone numbers. The `commit-msg` hook also rejects AI attribution trailers such as
`Co-Authored-By` naming an AI tool and "Generated with" footers, plus personal
paths and emails in the message. Only new content is checked; existing history is
not rescanned. Public fixtures belong in `scripts/leak-allowlist.json` with a
reason; see [Content leak checks](Notebook/Release_And_CI/Content_Leak_Checks.md). Rerun the
hook installer once to add the `commit-msg` launcher to an existing checkout.

Private-key filenames (`.p8`, `.pem`, `.key`, `.p12`, `.pfx`, conventional SSH keys
and Sparkle private/secret keys), environment files (`.env`, `.env.*`, `*.env`,
`.dev.vars`), escaping symlinks and files larger than 10 MiB are blocked. The size
limit applies regardless of extension. Store large distribution assets in releases.
CI enforces the same tree policy and scans all new commits, including files or
secrets added and deleted before the final revision. Bypassing a local hook does
not bypass those CI gates. See [Commit gates](Notebook/Release_And_CI/Commit_Gates.md).

## Changes and commits

Use a short imperative sentence for commit and pull request titles. Omit prefixes.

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

Link the issue and explain the problem, the change, how you tested it and any
remaining gaps. For interface changes, include screenshots in English and Hebrew.
Remove private information from screenshots, logs and test data.
