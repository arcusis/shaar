# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Temporary 20-second 1-fps diagnostic probe for Round-1 PiP rendering."""

from __future__ import annotations

import contextlib
import subprocess
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until
from evidence import Evidence
from scenarios.departures import CLIP_COLUMNS, CLIP_ROWS, VIDEO, open_editor_behind
from scenarios.fullscreen import FullscreenCase, is_shaded_clip
from scenarios.own_fullscreen_window import command_tab
from scenarios.public_sites import FULLSCREEN, PAUSE, PLAY, REFUSE, UNMUTE, SiteCase, VideoSite
from space_order import VIDEO_TITLE
from steps import Case, run_cases, with_new_profile


PROBE_SECONDS = 20
AWAY_POINTER = (100.0, 100.0)
PUBLIC_CANDIDATES = (
    VideoSite("YouTube", "https://www.youtube.com/watch?v=aqz-KE-bpKQ", "YouTube"),
    VideoSite("Wikimedia Commons", "https://commons.wikimedia.org/wiki/File:Big_Buck_Bunny_4K.webm"),
)


def pip_window(browser: Browser) -> dict | None:
    floating = browser.floating_windows()
    for item in floating:
        if item.get("title") == VIDEO_TITLE:
            return item
    return floating[0] if floating else None


def capture_pip_crop(
    case: Case, name: str, frame: dict | None
) -> tuple[str | None, list[int] | None, list[list[list[int]]]]:
    """Captures full screen to read exact RGBs, saves cropped PiP PNG, deletes full temp PNG."""
    tmp_full = case.path("_tmp_full.png")
    crop_path = case.path(f"{name}.png")
    center_rgb: list[int] | None = None
    rows_rgb: list[list[list[int]]] = []
    saved_name: str | None = None
    try:
        case.desktop.screenshot(tmp_full)
        if frame and frame.get("width", 0) > 10 and frame.get("height", 0) > 10:
            x, y, w, h = frame["x"], frame["y"], frame["width"], frame["height"]
            pts = [(x + w * 0.5, y + h * 0.5)]
            for r in CLIP_ROWS:
                for c in CLIP_COLUMNS:
                    pts.append((x + w * c, y + h * r))
            sampled = case.desktop.pixels(tmp_full, pts)
            center_rgb = sampled[0]
            idx = 1
            for _ in CLIP_ROWS:
                rows_rgb.append(sampled[idx : idx + len(CLIP_COLUMNS)])
                idx += len(CLIP_COLUMNS)
            rect = f"{int(round(x))},{int(round(y))},{int(round(w))},{int(round(h))}"
            crop_path.parent.mkdir(parents=True, exist_ok=True)
            res = subprocess.run(
                ["screencapture", "-x", "-R", rect, str(crop_path)],
                capture_output=True,
                text=True,
                timeout=15,
            )
            if res.returncode == 0 and crop_path.is_file():
                saved_name = crop_path.name
            else:
                tmp_full.replace(crop_path)
                saved_name = crop_path.name
        else:
            tmp_full.replace(crop_path)
            saved_name = crop_path.name
    finally:
        with contextlib.suppress(OSError):
            if tmp_full.is_file():
                tmp_full.unlink()
    return saved_name, center_rgb, rows_rgb


def sample_pip(case: Case, label: str, page: str | None, t0: float) -> dict:
    dt = round(time.monotonic() - t0, 3)
    win = pip_window(case.browser)
    frame = win["frame"] if win else None
    kb = case.browser.keyboard_window()
    state = case.site.state(page) if page else None
    video = (state or {}).get("video") or {}
    saved_png, center_rgb, rows_rgb = capture_pip_crop(case, label, frame)
    shaded_ok = any(sum(map(is_shaded_clip, row)) >= 2 for row in rows_rgb) if rows_rgb else False
    frames = video.get("frames")
    current_time = round(video["time"], 3) if isinstance(video.get("time"), (int, float)) else None
    paused = video.get("paused")
    kb_title = kb.get("title") if kb else None
    rec = {
        "label": label,
        "dt": dt,
        "png": saved_png,
        "pip_title": win.get("title") if win else None,
        "pip_layer": win.get("layer") if win else None,
        "frame": frame,
        "center_rgb": center_rgb,
        "rows_rgb": rows_rgb,
        "shaded_clip_ok": shaded_ok,
        "keyboard_title": kb_title,
        "pictureInPicture": (state or {}).get("pictureInPicture"),
        "frames": frames,
        "currentTime": current_time,
        "paused": paused,
    }
    row0 = rows_rgb[0] if rows_rgb else None
    print(
        f"[pip_20s_probe] {case.name} {label} +{dt:.2f}s center={center_rgb} "
        f"row0={row0} shaded={shaded_ok} "
        f"frames={frames} time={current_time} paused={paused} "
        f"frame={frame} kb={kb_title!r}",
        flush=True,
    )
    return rec


def fixture_trial(case: Case) -> None:
    """Fresh Shaar start, fullscreen test video, Command-Tab away, 1-fps 20s probe + hover + round 2."""
    open_editor_behind(case.browser)
    case.browser.open(VIDEO.path(case.browser), VIDEO.page)
    view = FullscreenCase(case.browser, case.evidence, VIDEO, case.name)
    if not view.start_video():
        raise BrowserError("The video does not play")
    if not view.enter("round 1"):
        raise BrowserError("The page did not stay fullscreen")
    # Place pointer far from bottom-right PiP corner before leaving; do not touch mouse during 20s probe.
    case.desktop.move(*AWAY_POINTER)
    time.sleep(0.2)
    left_at = time.monotonic()
    samples: list[dict] = []
    opened_ms: int | None = None

    with command_tab(case.browser) as come_back:
        opened = case.site.wait(VIDEO.page, "enterpictureinpicture", since=left_at, timeout=6)
        if opened:
            opened_ms = int((time.monotonic() - left_at) * 1000)
        wait_until(lambda: pip_window(case.browser), 2, interval=0.1)
        t0 = time.monotonic()
        for sec in range(PROBE_SECONDS + 1):
            wait = (t0 + sec) - time.monotonic()
            if wait > 0:
                time.sleep(wait)
            samples.append(sample_pip(case, f"t{sec:02d}", VIDEO.page, t0))

        # Hover over PiP window at t=21s, wait 1s, capture
        win = pip_window(case.browser)
        if win:
            case.desktop.move(*center(win["frame"]))
            time.sleep(1.0)
        samples.append(sample_pip(case, "t_hover", VIDEO.page, t0))

        # Move mouse away again, wait 1s, capture
        case.desktop.move(*AWAY_POINTER)
        time.sleep(1.0)
        samples.append(sample_pip(case, "t_after_hover", VIDEO.page, t0))

        come_back()
        wait_until(lambda: not case.browser.floating_windows(), 8)
        time.sleep(1.0)

    # Round 2: re-enter fullscreen and leave again
    if view.enter("round 2"):
        case.desktop.move(*AWAY_POINTER)
        time.sleep(0.2)
        r2_left = time.monotonic()
        with command_tab(case.browser) as come_back2:
            case.site.wait(VIDEO.page, "enterpictureinpicture", since=r2_left, timeout=6)
            wait_until(lambda: pip_window(case.browser), 2, interval=0.1)
            time.sleep(3.0)
            samples.append(sample_pip(case, "t_round2", VIDEO.page, r2_left))
            come_back2()
            wait_until(lambda: not case.browser.floating_windows(), 8)

    case.save("probe.json", {"opened_ms": opened_ms, "samples": samples})
    t00 = samples[0] if samples else {}
    t20 = samples[20] if len(samples) > 20 else {}
    case.check(
        "probe completed 20s sampling",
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


def public_video_trial(case: Case) -> None:
    """Non-fatal 1-trial probe on a real public video site (YouTube, fallback Wikimedia Commons)."""
    open_editor_behind(case.browser)
    last_reason = "no candidate succeeded"
    for video_site in PUBLIC_CANDIDATES:
        site_case = SiteCase(case.browser, case.evidence, video_site)
        try:
            case.browser.enter_address(video_site.url.format(origin=case.site.origin), "l")
            time.sleep(8)
            case.desktop.dismiss_system_prompt()
            site_case.press(REFUSE, wait=2)
            site_case.hover_player()
            if not site_case.button(PAUSE):
                site_case.press(PLAY, wait=3)
            site_case.hover_player()
            site_case.press(UNMUTE, wait=1)
            site_case.hover_player()
            control = wait_until(lambda: site_case.button(FULLSCREEN), 6, interval=0.5)
            if not control:
                last_reason = f"{video_site.name}: no fullscreen button reachable"
                print(f"[pip_20s_probe] public skipped: {last_reason}", flush=True)
                continue
            case.desktop.click(*center(control["frame"]))
            time.sleep(4)
            case.desktop.move(*AWAY_POINTER)
            time.sleep(0.2)
            samples: list[dict] = []
            with command_tab(case.browser) as come_back:
                win = wait_until(lambda: pip_window(case.browser), 6, interval=0.2)
                if not win:
                    last_reason = f"{video_site.name}: no floating PiP window opened after Command-Tab"
                    print(f"[pip_20s_probe] public skipped: {last_reason}", flush=True)
                    come_back()
                    time.sleep(1)
                    case.desktop.key("escape")
                    time.sleep(1)
                    continue
                t0 = time.monotonic()
                for sec in range(PROBE_SECONDS + 1):
                    wait = (t0 + sec) - time.monotonic()
                    if wait > 0:
                        time.sleep(wait)
                    samples.append(sample_pip(case, f"t{sec:02d}", None, t0))
                win = pip_window(case.browser)
                if win:
                    case.desktop.move(*center(win["frame"]))
                    time.sleep(1.0)
                samples.append(sample_pip(case, "t_hover", None, t0))
                case.desktop.move(*AWAY_POINTER)
                time.sleep(1.0)
                samples.append(sample_pip(case, "t_after_hover", None, t0))
                come_back()
                wait_until(lambda: not case.browser.floating_windows(), 8)
                time.sleep(1.0)
            case.save("probe.json", {"site": video_site.name, "url": video_site.url, "samples": samples})
            case.check(
                "public video 20s probe completed",
                len(samples) >= PROBE_SECONDS + 1,
                {"site": video_site.name, "samples": len(samples)},
            )
            return
        except (BrowserError, DesktopError) as error:
            last_reason = f"{video_site.name}: {error}"
            print(f"[pip_20s_probe] public error: {last_reason}", flush=True)
            with contextlib.suppress(DesktopError):
                case.desktop.key("escape")
                time.sleep(1)
    case.not_tested("public video 20s probe", last_reason)


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {
        "trial 1 fresh start": with_new_profile(fixture_trial),
        "trial 2 fresh start": with_new_profile(fixture_trial),
        "trial 3 fresh start": with_new_profile(fixture_trial),
        "public video trial": with_new_profile(public_video_trial),
    }
    run_cases(browser, evidence, cases)
