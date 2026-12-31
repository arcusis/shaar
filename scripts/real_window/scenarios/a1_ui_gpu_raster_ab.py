# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A/B test: 5 fresh starts alternating --disable-features=UiGpuRasterization (off, on, off, on, ...)."""

from __future__ import annotations

import json
import os
import re
import statistics
import subprocess

from browser import Browser, BrowserError
from evidence import Evidence
from scenarios.departures import VIDEO, open_editor_behind
from scenarios.fullscreen_rounds import Place, open_player
from scenarios.own_fullscreen_window import OwnWindowDeparture, command_tab, playing
from steps import Case, run_cases, with_new_profile


PAIRS = 5


def gpu_feature_state(browser: Browser) -> dict:
    """Inspect the live GPU Helper process command line for --disable-features and --skia-graphite-dawn-backend."""
    out = subprocess.check_output(["ps", "-axo", "pid=,rss=,command="], text=True)
    app_prefix = str(browser.app.resolve())
    for line in out.splitlines():
        line = line.strip()
        if not line or "--type=gpu-process" not in line:
            continue
        if app_prefix in line or "Shaar Helper (GPU)" in line:
            parts = line.split(None, 2)
            pid = int(parts[0])
            rss_kb = int(parts[1])
            cmd = parts[2] if len(parts) > 2 else ""
            m = re.search(r"--disable-features=([^\s]+)", cmd)
            disable_features = m.group(1) if m else ""
            return {
                "pid": pid,
                "rss_mib": round(rss_kb / 1024.0, 1),
                "disable_features": disable_features,
                "ui_gpu_raster_disabled": "UiGpuRasterization" in disable_features.split(","),
                "shaar_defaults_preserved": "HttpsFirstDialogUi" in disable_features.split(","),
                "graphite_on": "--skia-graphite-dawn-backend" in cmd,
            }
    raise BrowserError("Shaar GPU Helper (--type=gpu-process) not found")


def run(browser: Browser, evidence: Evidence) -> None:
    summary: dict[str, list[dict]] = {"ui_gpu_raster_off": [], "ui_gpu_raster_on": []}

    def make_case(mode: str, pair_idx: int):
        disable_val = "UiGpuRasterization" if mode == "ui_gpu_raster_off" else ""

        def body(case: Case) -> None:
            feat_state = gpu_feature_state(case.browser)
            place = Place(case.name, VIDEO, "")
            departure = OwnWindowDeparture(case.browser, case.evidence, case.name, place.video, True)
            open_editor_behind(case.browser)
            open_player(case.browser, place)
            playing(departure.view)
            departure.round(1, command_tab)
            r1_detail = None
            for chk in reversed(case.evidence.checks):
                if chk.case == case.name and "sound and picture go on all the time (round 1)" in chk.name:
                    try:
                        r1_detail = json.loads(chk.detail)
                    except Exception:
                        r1_detail = chk.detail
                    break
            entry = {
                "pair": pair_idx,
                "mode": mode,
                "features": feat_state,
                "round1": r1_detail,
            }
            summary[mode].append(entry)
            expected_disabled = mode == "ui_gpu_raster_off"
            case.check(
                f"UiGpuRasterization flag state verified ({mode} #{pair_idx})",
                feat_state["ui_gpu_raster_disabled"] == expected_disabled
                and feat_state["shaar_defaults_preserved"]
                and feat_state["graphite_on"],
                entry,
            )

        wrapped = with_new_profile(body)

        def runner(case: Case) -> None:
            old = os.environ.get("A1_DISABLE_FEATURES")
            if disable_val:
                os.environ["A1_DISABLE_FEATURES"] = disable_val
            else:
                os.environ.pop("A1_DISABLE_FEATURES", None)
            try:
                wrapped(case)
            finally:
                if old is None:
                    os.environ.pop("A1_DISABLE_FEATURES", None)
                else:
                    os.environ["A1_DISABLE_FEATURES"] = old

        return runner

    cases = {}
    for i in range(1, PAIRS + 1):
        # Strictly alternating: off, on, off, on, ...
        for mode in ("ui_gpu_raster_off", "ui_gpu_raster_on"):
            cases[f"A1 {mode} pair {i}"] = make_case(mode, i)

    run_cases(browser, evidence, cases)

    def stats_for(mode: str) -> dict:
        stalls = [
            e["round1"]["longest without picture"]
            for e in summary[mode]
            if isinstance(e.get("round1"), dict) and "longest without picture" in e["round1"]
        ]
        return {
            "count": len(stalls),
            "longest_without_picture_s": stalls,
            "le_0_4s_count": sum(1 for x in stalls if x <= 0.4),
            "median_s": round(statistics.median(stalls), 2) if stalls else None,
            "min_s": min(stalls) if stalls else None,
            "max_s": max(stalls) if stalls else None,
        }

    evidence.check(
        "A1 UiGpuRasterization A/B summary",
        "A1 UiGpuRasterization OFF vs ON 5-start summary",
        len(summary["ui_gpu_raster_off"]) == PAIRS and len(summary["ui_gpu_raster_on"]) == PAIRS,
        {
            "ui_gpu_raster_off": stats_for("ui_gpu_raster_off"),
            "ui_gpu_raster_on": stats_for("ui_gpu_raster_on"),
        },
    )
