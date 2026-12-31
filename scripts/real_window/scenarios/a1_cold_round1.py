# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Cold single-start Round 1 floating video check (1 VM = 1 cold start, nothing else)."""

from __future__ import annotations

import re
import subprocess

from browser import Browser
from evidence import Evidence
from scenarios.departures import VIDEO, open_editor_behind
from scenarios.fullscreen_rounds import Place, open_player
from scenarios.own_fullscreen_window import OwnWindowDeparture, command_tab, playing
from steps import Case, run_cases, with_new_profile


def gpu_info(browser: Browser) -> dict:
    out = subprocess.check_output(["ps", "-axo", "pid=,rss=,command="], text=True)
    app_prefix = str(browser.app.resolve())
    for line in out.splitlines():
        line = line.strip()
        if not line or "--type=gpu-process" not in line:
            continue
        if app_prefix in line or "Shaar Helper (GPU)" in line:
            parts = line.split(None, 2)
            cmd = parts[2] if len(parts) > 2 else ""
            m = re.search(r"--disable-features=([^\s]+)", cmd)
            return {
                "pid": int(parts[0]),
                "rss_mib": round(int(parts[1]) / 1024.0, 1),
                "graphite_flag": "--skia-graphite-dawn-backend" in cmd,
                "disable_features": m.group(1) if m else "",
            }
    return {"found": False}


def cold_round1(case: Case) -> None:
    place = Place(case.name, VIDEO, "")
    departure = OwnWindowDeparture(case.browser, case.evidence, case.name, place.video, True)
    open_editor_behind(case.browser)
    open_player(case.browser, place)
    playing(departure.view)
    departure.round(1, command_tab)
    case.check("GPU helper state", True, gpu_info(case.browser))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(
        browser,
        evidence,
        {"A1 cold Round 1": with_new_profile(cold_round1)},
    )
