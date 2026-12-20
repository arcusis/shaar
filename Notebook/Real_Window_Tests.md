# Real window tests

The other engine and app checks run a verification bundle with hidden windows, and some simulate what macOS reports. These tests run the **shipping app** in a visible window on a GitHub-hosted macOS runner, with real mouse and keyboard events (#3974).

## How a run works

`.github/workflows/real-window.yml` selects builds and splits the scenarios into five macOS shards per build so every job finishes well within its 60-minute limit and side effects stay isolated:

- `core`: `fullscreen`, `fullscreen_trace`, `launch`, `windows`, `public_sites`
- `prompts`: `dialogs`, `payments`, `notifications`, `permissions`, `screen_sharing` (`notifications` runs before `permissions`; `screen_sharing` runs last because it restarts `tccd`)
- `state`: `session`, `profiles`, `private_windows`, `extensions`
- `updates`: `update`, `update_window` (isolated because update cases swap the app bundle)
- `files`: `upload`, `finder_drops`, `downloads`, `pdf_viewer`, `printing`, `save_and_open`, `certificate_and_media`, `sidebar_order` (`pdf_viewer` runs before `printing` so the one-time local-network prompt is checked there first)

Each shard installs the app into `/Applications`, then `scripts/real_window/run.py` runs its scenarios. Each scenario starts with a reset loopback server, a deleted profile and the first-run window. After the macOS jobs finish, an Ubuntu `verify` job (`scripts/real_window/verify_shards.py`) downloads all shard artifacts and checks merged completeness across every build.

- `baseline` is the last release, from its published disk image.
- `candidate` is the shipping bundle of a "Source checks" run (`ci-shipping-*` artifact, kept for seven days). `Tests/RealWindowTests/builds.json` names the run; `null` means the newest successful production run. It has an ad-hoc signature, so signing, notarization and Gatekeeper are not covered.

The workflow runs for a pull request that changes its own files, and by hand. A pull request that changes only scenario files runs only those scenarios; a change to shared code runs all. A manual run chooses the scenarios, the build, the candidate run and the runner (`macos-26`, the default, or `xcode-27`):

```sh
gh workflow run real-window.yml -f scenarios=fullscreen,windows -f build=candidate -f candidate_run=<run id> -f runner=macos-26
```

It is not part of `CI required`. Run it before each release.

The scripts take over the screen and delete the app's profile, so they refuse to run outside GitHub Actions.

## What is real

- `desktop.swift` posts `CGEvent`s at the HID level, so they take the same path as a mouse and keyboard.
- Results come from outside the app: screenshots and their pixels, the window list (`CGWindowList`), the accessibility tree, and what the test page reports to a loopback server. The shipping app has no test hook.
- Positions in a page are found by moving the mouse over it and comparing the screen position with the one the page reports. The window position that the browser tells the page is not trusted.
- `appkit_trace.py` reads the AppKit notifications and the window state that the app receives, with `dtrace`. This works because the runners have System Integrity Protection switched off. It slows the app, so no check runs while it is on.

When a website makes macOS ask for a permission, `desktop.dismiss_system_prompt()` answers Don't Allow. An open prompt takes the keyboard, and every later step would fail.

On some cold starts the first click on Skip Setup does nothing. The helper repeats it once and reports "first-run setup closes on the first click" as not tested, with the app's thread stacks in `ignored-clicks.json`. The cause is not known. An app that does not quit fails its scenario and is then stopped, so the next scenario still runs.

Reading the accessibility tree switches on Chromium's accessibility mode, as a screen reader does.

## Add a scenario

1. Add `scripts/real_window/scenarios/<name>.py` with `def run(browser: Browser, evidence: Evidence) -> None`, register it in `SHARDS` in `scripts/real_window/select_runs.py`, and update the shard test in `Tests/RealWindowTests/test_real_window.py`.
2. Put test pages in `Tests/RealWindowTests/pages/` and include `/report.js`, which reports clicks, keys, focus, size and fullscreen.
3. Use `browser.open`, `browser.click_page` and `browser.click_control` to act, and `evidence.check` to record a result. Take a screenshot before, during and after.
4. Add a control: the same steps in a case where the bug cannot happen. It shows that the check can pass.
5. Use `evidence.not_tested` when the runner or a public site stops the test. It is never counted as a pass.

## Known failures

`known_failures` in `builds.json` maps a check (`<case> / <check>`) to the issue that describes it. A listed check must fail: if it passes, degrades to `not tested`, or is never checked on a full run, the run fails. On sharded full runs, the `verify` job enforces this completeness across the merged shard results for each build. This keeps proof that a check can see its bug. Remove the entry when a build with the fix becomes the baseline.

A run where every check is `not tested` (zero passes and zero failures) also fails.

A bug that does not happen every time goes in `intermittent_failures`, where a pass is accepted too. Use it for the baseline only. The candidate has no such record for a bug that must be fixed before release: its run stays red until the bug is gone.

## Evidence

Screenshots, window lists, page events and `results.md` are uploaded for 30 days. Reports start with a `### Build and toolchain` table (and a merged `## Builds and toolchains` comparison table in the workflow summary), and the harness fails any step or scenario that leaves modifier keys held down. The artifacts are public: use test pages and public sites only. Raw memory dumps are removed before the upload; see [[Engine_Test_Strategy]].

## Limits

One 1024x768 display with a virtual GPU and a virtual audio input (so `getUserMedia({ audio: true })` returns a live track), without a camera or physical speakers. Several displays, a notch, real hardware and signed-in sites are not covered.

Files, printing and media:

- The runner has no printer. Printing is checked through Save as PDF in the system's panel, and through the text of the saved pages. The print test page uses Arial, because macOS turns the system font into shapes when it writes a PDF.
- There are no physical speakers. Sound is checked by decoded bytes, a rising `currentTime` and the frequency of the decoded file, not by ear.
- Each drop from Finder has two controls: the same drop in Safari, and a drop of an element inside the page.
- `finder_drops` judges "the page and its typed text are kept" apart from "the file is shown in a new tab", because a page that was never asked to open a file also keeps its text.
- While a tab is held, places to drop on appear at the top of the sidebar and push the list down. `sidebar_order` first measures that distance, and reports a drop that misses the edge of the row as not tested.
- The first print makes macOS ask about the local network. The helper refuses the question and keeps a picture of it.

Related: [[HTML5_Fullscreen_Video]], [[Engine_Test_Strategy]], [[CI_Pipeline]].
