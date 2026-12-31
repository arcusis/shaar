# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Measure process CPU time for the same looping video in four window states."""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.own_fullscreen_window import FLOATS_ITSELF, started
from space_order import VIDEO_TITLE
from steps import Case, run_cases, with_new_profile


def process_times(rows, browser_pid, app):
    result = {"browser": {}, "renderer": {}, "gpu": {}}
    for line in rows.splitlines():
        pid, clock, command = line.split(None, 2)
        if int(pid) == browser_pid:
            group = "browser"
        elif not command.startswith(app + "/"):
            continue
        elif "--type=renderer" in command:
            group = "renderer"
        elif "--type=gpu-process" in command:
            group = "gpu"
        else:
            continue
        seconds = 0.0
        for part in clock.split(":"):
            seconds = seconds * 60 + float(part)
        result[group][int(pid)] = seconds
    return result


def snapshot(browser):
    rows = subprocess.check_output(["ps", "-axww", "-o", "pid=,time=,command="], text=True)
    return process_times(rows, browser.pid, str(browser.app.resolve()))


def usage(first, last, elapsed):
    result = {}
    for group, processes in first.items():
        if not processes.keys() & last[group].keys() or last[group].keys() - processes.keys():
            raise BrowserError(f"Missing or changed {group} processes: {first} to {last}")
        # Spare renderers can exit. Never subtract their lifetime CPU from the active renderer.
        seconds = sum(value - processes[pid] for pid, value in last[group].items())
        result[group] = {"seconds": round(seconds, 3), "core_percent": round(seconds * 100 / elapsed, 2)}
    return result


def tucked(frame, width):
    return frame["x"] + frame["width"] <= 30 or frame["x"] >= width - 30


def floating(browser):
    return next((w["frame"] for w in browser.floating_windows() if w["title"] == VIDEO_TITLE), None)


def measure(case, page, name, state):
    if not wait_until(state, 8):
        raise BrowserError(f"Could not reach {name}")
    time.sleep(2)
    case.shoot(name)
    first = snapshot(case.browser)
    start = time.monotonic()
    time.sleep(20)
    last = snapshot(case.browser)
    elapsed = time.monotonic() - start
    reports = case.site.events(page, "state", since=start)
    playing = [item["state"]["video"]["time"] for item in reports
               if item["state"]["pictureInPicture"] and not item["state"]["video"]["paused"]]
    row = {"elapsed": elapsed, "start": first, "end": last, "samples": len(playing),
           "floating": floating(case.browser), **usage(first, last, elapsed)}
    case.save(f"{name}.json", row)
    case.check(name, state() and len(set(playing)) > 1, row)


def record(case: Case):
    browser, desktop = case.browser, case.desktop
    view = started(case, FLOATS_ITSELF)
    width = view.screen["width"]
    desktop.key("p")

    def visible():
        frame = floating(browser)
        return bool(frame and not tucked(frame, width))

    def minimized():
        frame = floating(browser)
        return bool(frame and tucked(frame, width))

    # Let the startup renderers retire before the first sample.
    time.sleep(22)
    measure(case, view.player.page, "visible", visible)
    frame = floating(browser)
    if not frame:
        raise BrowserError("Floating window disappeared")
    # Center of the minimize button in PictureInPictureControlsView.
    x, y = frame["x"] + frame["width"] - 54, frame["y"] + 22
    desktop.move(x, y)
    time.sleep(0.5)
    desktop.click(x, y)
    measure(case, view.player.page, "tucked", minimized)
    frame = floating(browser)
    if not frame:
        raise BrowserError("Tucked window disappeared")
    desktop.click(14 if frame["x"] < 0 else width - 14, frame["y"] + frame["height"] / 2)
    if not wait_until(visible, 5):
        raise BrowserError("Video did not return from the edge")
    browser.bring_to_front()
    desktop.key("h", "cmd")
    measure(case, view.player.page, "hidden", lambda: not browser.windows())
    browser.bring_to_front()
    if not wait_until(visible, 5):
        raise BrowserError("Video did not return after showing the app")
    with desktop.other_app("space") as other:
        def another_space():
            return (desktop.session()["frontmostPID"] == other.pid and not browser.large_windows()
                    and any(w["frame"]["width"] >= width for w in desktop.windows(other.pid)))
        measure(case, view.player.page, "other-space", another_space)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"Floating video CPU": with_new_profile(record)})
