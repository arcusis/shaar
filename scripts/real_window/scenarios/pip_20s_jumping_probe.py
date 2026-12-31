# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Temporary 20-second 1-fps diagnostic probe for Round-1 PiP on jumping_clip."""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.departures import open_editor_behind
from scenarios.fullscreen import FullscreenCase
from scenarios.jumping_clip import JUMPING_CLIP, STARTS
from scenarios.loop_restart import PATIENCE
from scenarios.own_fullscreen_window import command_tab
from scenarios.pip_20s_probe import AWAY_POINTER, PROBE_SECONDS, pip_window, sample_pip
from steps import Case, run_cases, with_new_profile


def wait_for_jumping_start(case: Case) -> None:
    """Waits for the clip to start jumping after user activation has expired."""
    deadline = time.monotonic() + PATIENCE
    while time.monotonic() < deadline:
        report = case.site.wait(JUMPING_CLIP.page, STARTS, since=time.monotonic(), timeout=PATIENCE / 2)
        if report and not report["state"]["userActive"]:
            return
    raise BrowserError("The clip did not start to jump")


def jumping_trial(case: Case) -> None:
    """Fresh Shaar start, jumping_clip playing, Command-Tab during jump, 20s 1-fps probe + hover + round 2."""
    open_editor_behind(case.browser)
    case.browser.open(JUMPING_CLIP.path(case.browser), JUMPING_CLIP.page)
    view = FullscreenCase(case.browser, case.evidence, JUMPING_CLIP, case.name)
    if not view.start_video():
        raise BrowserError("The video does not play")
    # Park pointer away before waiting for the jump; never touch mouse during the 20s probe.
    case.desktop.move(*AWAY_POINTER)
    wait_for_jumping_start(case)

    left_at = time.monotonic()
    samples: list[dict] = []
    opened_ms: int | None = None

    with command_tab(case.browser) as come_back:
        opened = case.site.wait(JUMPING_CLIP.page, "enterpictureinpicture", since=left_at, timeout=6)
        if opened:
            opened_ms = int((time.monotonic() - left_at) * 1000)
        wait_until(lambda: pip_window(case.browser), 2, interval=0.1)
        t0 = time.monotonic()
        for sec in range(PROBE_SECONDS + 1):
            wait = (t0 + sec) - time.monotonic()
            if wait > 0:
                time.sleep(wait)
            samples.append(sample_pip(case, f"t{sec:02d}", JUMPING_CLIP.page, t0))

        # Hover over PiP window at t=21s, wait 1s, capture
        win = pip_window(case.browser)
        if win:
            case.desktop.move(*center(win["frame"]))
            time.sleep(1.0)
        samples.append(sample_pip(case, "t_hover", JUMPING_CLIP.page, t0))

        # Move mouse away again, wait 1s, capture
        case.desktop.move(*AWAY_POINTER)
        time.sleep(1.0)
        samples.append(sample_pip(case, "t_after_hover", JUMPING_CLIP.page, t0))

        come_back()
        wait_until(lambda: not case.browser.floating_windows(), 8)
        time.sleep(1.0)

    # Round 2: wait for next jump and leave again
    case.desktop.move(*AWAY_POINTER)
    wait_for_jumping_start(case)
    r2_left = time.monotonic()
    with command_tab(case.browser) as come_back2:
        case.site.wait(JUMPING_CLIP.page, "enterpictureinpicture", since=r2_left, timeout=6)
        wait_until(lambda: pip_window(case.browser), 2, interval=0.1)
        time.sleep(3.0)
        samples.append(sample_pip(case, "t_round2", JUMPING_CLIP.page, r2_left))
        come_back2()
        wait_until(lambda: not case.browser.floating_windows(), 8)

    case.save("probe.json", {"opened_ms": opened_ms, "samples": samples})
    t00 = samples[0] if samples else {}
    t20 = samples[20] if len(samples) > 20 else {}
    case.check(
        "jumping probe completed 20s sampling",
        len(samples) >= PROBE_SECONDS + 1 and opened_ms is not None,
        {
            "opened_ms": opened_ms,
            "t00_center": t00.get("center_rgb"),
            "t00_shaded": t00.get("shaded_clip_ok"),
            "t20_center": t20.get("center_rgb"),
            "t20_shaded": t20.get("shaded_clip_ok"),
            "total_samples": len(samples),
        },
    )


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {
        "jumping trial 1 fresh start": with_new_profile(jumping_trial),
        "jumping trial 2 fresh start": with_new_profile(jumping_trial),
        "jumping trial 3 fresh start": with_new_profile(jumping_trial),
    }
    run_cases(browser, evidence, cases)
