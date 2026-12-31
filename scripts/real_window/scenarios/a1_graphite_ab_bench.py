# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A/B test: 3 alternating pairs of Speedometer 3.1, MotionMark 1.3.1, and GPU RSS (Graphite ON vs OFF)."""

from __future__ import annotations

import os
import re
import statistics
import subprocess
import time

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from steps import Case, run_cases, with_new_profile


PAIRS = 3
SPEEDOMETER_URL = "https://browserbench.org/Speedometer3.1/"
MOTIONMARK_URL = "https://browserbench.org/MotionMark1.3.1/"


def gpu_helper_stats(browser: Browser) -> dict:
    """Return GPU Helper PID, RSS (MiB), physical footprint (MiB if available), and Graphite flag."""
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
            phys_mib = None
            try:
                fp = subprocess.run(
                    ["footprint", "--pid", str(pid)],
                    capture_output=True,
                    text=True,
                    timeout=15,
                )
                m = re.search(r"phys_footprint:\s*([0-9.]+)\s*([KMGT]?B)", fp.stdout)
                if m:
                    val = float(m.group(1))
                    unit = m.group(2)
                    scale = {"B": 1 / (1024 * 1024), "KB": 1 / 1024, "MB": 1.0, "GB": 1024.0}.get(unit, 1.0)
                    phys_mib = round(val * scale, 1)
            except Exception:
                pass
            return {
                "pid": pid,
                "rss_mib": round(rss_kb / 1024.0, 1),
                "phys_footprint_mib": phys_mib,
                "graphite_flag": "--skia-graphite-dawn-backend" in cmd,
            }
    raise BrowserError("Shaar GPU Helper (--type=gpu-process) not found")


def run_speedometer(tool: AgentTool) -> float:
    opened = tool.ask("tab", "open", SPEEDOMETER_URL)
    tab = opened["id"] if isinstance(opened, dict) else str(opened)
    ready = wait_until(
        lambda: bool(tool.value(tab, "Boolean(document.querySelector(button.start-tests-button))")),
        45,
        1.0,
    )
    if not ready:
        raise BrowserError("Speedometer 3.1 start button did not appear")
    tool.value(tab, "document.querySelector(button.start-tests-button).click(); true")

    def read_score() -> float | None:
        raw = tool.value(tab, "(document.querySelector(#result-number)?.textContent || ).trim()")
        if isinstance(raw, str) and raw:
            try:
                val = float(raw)
                if val > 0:
                    return val
            except ValueError:
                pass
        return None

    score = wait_until(read_score, 300, 2.0)
    if score is None:
        raise BrowserError("Speedometer 3.1 did not finish within 300s")
    tool.ask("tab", "close", "--tab", tab)
    return round(float(score), 2)


def run_motionmark(tool: AgentTool) -> float:
    opened = tool.ask("tab", "open", MOTIONMARK_URL)
    tab = opened["id"] if isinstance(opened, dict) else str(opened)
    ready = wait_until(
        lambda: bool(tool.value(tab, "Boolean(document.querySelector(#start-button) && window.benchmarkController)")),
        45,
        1.0,
    )
    if not ready:
        raise BrowserError("MotionMark 1.3.1 start button did not appear")
    tool.value(tab, "benchmarkController.startBenchmark(); true")

    def read_score() -> float | None:
        raw = tool.value(
            tab,
            "(() => { const r = document.querySelector(#results); "
            "if (!r || !r.classList.contains(selected)) return ; "
            "return (r.querySelector(.score)?.textContent || ).trim(); })()",
        )
        if isinstance(raw, str) and raw:
            m = re.search(r"([0-9]+(?:\.[0-9]+)?)", raw)
            if m:
                val = float(m.group(1))
                if val > 0:
                    return val
        return None

    score = wait_until(read_score, 300, 2.0)
    if score is None:
        raise BrowserError("MotionMark 1.3.1 did not finish within 300s")
    tool.ask("tab", "close", "--tab", tab)
    return round(float(score), 2)


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).is_in_app(evidence, "A1 Graphite A/B bench"):
        return
    browser.hidden_settings = (*browser.hidden_settings, SETTING)
    summary: dict[str, list[dict]] = {"graphite_on": [], "graphite_off": []}

    def make_case(mode: str, pair_idx: int):
        disable_val = "" if mode == "graphite_on" else "SkiaGraphite"

        def body(case: Case) -> None:
            tool = AgentTool(case.browser)
            # Wait for CLI socket to be ready.
            wait_until(lambda: isinstance(tool.reply("tab", "list").get("result"), list), 30, 0.5)
            time.sleep(2.0)
            gpu_idle = gpu_helper_stats(case.browser)
            sp3 = run_speedometer(tool)
            gpu_after_sp3 = gpu_helper_stats(case.browser)
            mm = run_motionmark(tool)
            gpu_after_mm = gpu_helper_stats(case.browser)
            entry = {
                "pair": pair_idx,
                "mode": mode,
                "speedometer3": sp3,
                "motionmark": mm,
                "gpu_idle": gpu_idle,
                "gpu_after_sp3": gpu_after_sp3,
                "gpu_after_mm": gpu_after_mm,
            }
            summary[mode].append(entry)
            case.check(
                f"Benchmarks complete ({mode} #{pair_idx})",
                gpu_idle["graphite_flag"] == (mode == "graphite_on") and sp3 > 0 and mm > 0,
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
        order = ("graphite_on", "graphite_off") if i % 2 == 1 else ("graphite_off", "graphite_on")
        for mode in order:
            cases[f"A1 Bench {mode} pair {i}"] = make_case(mode, i)

    run_cases(browser, evidence, cases)

    def agg(mode: str) -> dict:
        rows = summary[mode]
        sp3 = [r["speedometer3"] for r in rows]
        mm = [r["motionmark"] for r in rows]
        rss_idle = [r["gpu_idle"]["rss_mib"] for r in rows]
        rss_mm = [r["gpu_after_mm"]["rss_mib"] for r in rows]
        fp_mm = [r["gpu_after_mm"]["phys_footprint_mib"] for r in rows if r["gpu_after_mm"].get("phys_footprint_mib") is not None]
        return {
            "count": len(rows),
            "speedometer3": sp3,
            "speedometer3_median": round(statistics.median(sp3), 2) if sp3 else None,
            "motionmark": mm,
            "motionmark_median": round(statistics.median(mm), 2) if mm else None,
            "gpu_idle_rss_mib": rss_idle,
            "gpu_after_mm_rss_mib": rss_mm,
            "gpu_after_mm_rss_median_mib": round(statistics.median(rss_mm), 1) if rss_mm else None,
            "gpu_after_mm_phys_footprint_mib": fp_mm,
        }

    evidence.check(
        "A1 Graphite A/B bench summary",
        "A1 Graphite ON vs OFF 3-pair benchmark summary",
        len(summary["graphite_on"]) == PAIRS and len(summary["graphite_off"]) == PAIRS,
        {"graphite_on": agg("graphite_on"), "graphite_off": agg("graphite_off")},
    )
