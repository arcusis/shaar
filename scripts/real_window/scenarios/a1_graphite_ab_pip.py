# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A/B test: 5 fresh starts alternating SkiaGraphite ON vs OFF for Round 1 floating video + GPU RSS."""

from __future__ import annotations

import json
import os
import statistics
import subprocess

from browser import Browser, BrowserError
from evidence import Evidence
from scenarios.departures import VIDEO, open_editor_behind
from scenarios.fullscreen_rounds import Place, open_player
from scenarios.own_fullscreen_window import OwnWindowDeparture, command_tab, playing
from steps import Case, run_cases, with_new_profile


PAIRS = 5


def gpu_helper_stats(browser: Browser) -> dict:
    """Return GPU Helper PID, RSS (MiB), and whether --skia-graphite-dawn-backend is present."""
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
            return {
                "pid": pid,
                "rss_mib": round(rss_kb / 1024.0, 1),
                "graphite_flag": "--skia-graphite-dawn-backend" in cmd,
            }
    raise BrowserError("Shaar GPU Helper (--type=gpu-process) not found")


def run(browser: Browser, evidence: Evidence) -> None:
    summary: dict[str, list[dict]] = {"graphite_on": [], "graphite_off": []}

    def make_case(mode: str, pair_idx: int):
        disable_val = "" if mode == "graphite_on" else "SkiaGraphite"

        def body(case: Case) -> None:
            gpu_before = gpu_helper_stats(case.browser)
            place = Place(case.name, VIDEO, "")
            departure = OwnWindowDeparture(case.browser, case.evidence, case.name, place.video, True)
            open_editor_behind(case.browser)
            open_player(case.browser, place)
            playing(departure.view)
            departure.round(1, command_tab)
            gpu_after = gpu_helper_stats(case.browser)
            # Extract the Round 1 sound/picture check detail just recorded.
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
                "gpu_before": gpu_before,
                "gpu_after": gpu_after,
                "round1": r1_detail,
            }
            summary[mode].append(entry)
            case.check(
                f"GPU helper stats ({mode} #{pair_idx})",
                gpu_after["graphite_flag"] == (mode == "graphite_on"),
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
        # Alternate order each pair to cancel warm/thermal bias.
        order = ("graphite_on", "graphite_off") if i % 2 == 1 else ("graphite_off", "graphite_on")
        for mode in order:
            cases[f"A1 PiP {mode} pair {i}"] = make_case(mode, i)

    run_cases(browser, evidence, cases)

    # Record consolidated summary check.
    def stats_for(mode: str) -> dict:
        stalls = [
            e["round1"]["longest without picture"]
            for e in summary[mode]
            if isinstance(e.get("round1"), dict) and "longest without picture" in e["round1"]
        ]
        rss = [e["gpu_after"]["rss_mib"] for e in summary[mode] if isinstance(e.get("gpu_after"), dict)]
        return {
            "count": len(stalls),
            "longest_without_picture_s": stalls,
            "median_s": round(statistics.median(stalls), 2) if stalls else None,
            "min_s": min(stalls) if stalls else None,
            "max_s": max(stalls) if stalls else None,
            "gpu_rss_mib": rss,
            "gpu_rss_median_mib": round(statistics.median(rss), 1) if rss else None,
        }

    evidence.check(
        "A1 Graphite A/B PiP summary",
        "A1 Graphite ON vs OFF 5-start PiP summary",
        len(summary["graphite_on"]) == PAIRS and len(summary["graphite_off"]) == PAIRS,
        {"graphite_on": stats_for("graphite_on"), "graphite_off": stats_for("graphite_off")},
    )
