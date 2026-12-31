# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Alternating foreground benchmarks with separate evidence for every launch."""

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
from steps import Case, run_cases
from crash_reports import SETTLE_SECONDS, ended_at, programs, reports_about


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


def foreground(browser, tool, url):
    browser.bring_to_front()
    browser.enter_address(url)

    def visible_tab():
        for tab in tool.ask("tab", "list"):
            if tab["url"].rstrip("/") != url.rstrip("/"):
                continue
            if tool.value(tab["id"], 'document.readyState === "complete" && !document.hidden && document.hasFocus()'):
                return tab["id"]
        return None

    tab = wait_until(visible_tab, 60, 0.5)
    if not tab:
        raise BrowserError(f"No focused, visible tab for {url}")
    return tab


def score(tool, tab, selector):
    def read():
        raw = tool.value(tab, f'document.querySelector("{selector}")?.textContent.trim() || ""')
        match = re.match(r"^([0-9]+(?:\.[0-9]+)?)", raw or "")
        return float(match[1]) if match else None

    result = wait_until(read, 360, 2)
    if not result:
        raise BrowserError(f"No positive score at {selector} after 360 seconds")
    return {"score": result}


def run_speedometer(tool, tab):
    tool.value(tab, 'document.querySelector("button.start-tests-button").click(); true')
    return score(tool, tab, "#result-number")


def run_motionmark(tool, tab):
    ready = 'Boolean(window.benchmarkController && document.querySelector("#start-button:enabled"))'
    if not wait_until(lambda: tool.value(tab, ready), 45):
        raise BrowserError("MotionMark did not load")
    tool.value(tab, 'benchmarkController.benchmarkDefaultParameters["test-interval"] = 10; '
                    'benchmarkController.startBenchmark(); true')
    return score(tool, tab, "#results .score")


SCROLL = """
(async () => {
    const video = document.createElement("video");
    video.muted = true;
    video.loop = true;
    video.src = "/audible-clip-10s.webm";
    video.style.cssText = "position:fixed;right:20px;top:20px;width:45%;z-index:1";
    document.body.replaceChildren(video);
    for (let i = 0; i < 500; i++) {
        const row = document.createElement("div");
        row.style.cssText = `height:90px;background:hsl(${i % 360} 55% 80%)`;
        row.textContent = String(i);
        document.body.append(row);
    }
    await video.play();
    const decoded = () => video.getVideoPlaybackQuality().totalVideoFrames;
    const initial = decoded();
    return new Promise((resolve, reject) => {
        let start, previous, late = 0, frames = 0, longest = 0;
        function step(now) {
            if (document.hidden || !document.hasFocus() || video.paused)
                return reject(new Error("Foreground playback interrupted"));
            start ??= now;
            if (previous !== undefined) {
                const gap = now - previous;
                frames++;
                if (gap > 25) late++;
                longest = Math.max(longest, gap);
            }
            previous = now;
            scrollTo(0, now - start);
            if (now - start < 8000) return requestAnimationFrame(step);
            resolve({frames, late, longest, scroll: scrollY, videoFrames: decoded() - initial});
        }
        requestAnimationFrame(step);
    });
})()
"""


def run_scroll(tool, tab):
    result = tool.value(tab, SCROLL)
    if not result or min(result["frames"], result["videoFrames"], result["scroll"]) <= 0:
        raise BrowserError(f"No scrolling video playback: {result}")
    return result


def pairs():
    for pair in range(1, PAIRS + 1):
        for enabled in (pair % 2 == 1, pair % 2 == 0):
            yield pair, enabled


def sample(case, enabled, stage):
    try:
        gpu = gpu_helper_stats(case.browser)
    except (BrowserError, subprocess.SubprocessError) as error:
        case.check(f"GPU {stage}", False, str(error))
        return {}
    case.save(f"gpu-{stage}.json", gpu)
    case.check(f"GPU {stage}", gpu["graphite_flag"] == enabled, gpu)
    return {f"{stage}_{key}": value for key, value in gpu.items() if key.endswith("_mib") and value is not None}


def measure(case, enabled, pair, url, benchmark, rows):
    tool = AgentTool(case.browser)
    tab = foreground(case.browser, tool, url)
    row = {"pair": pair, **sample(case, enabled, "before")}
    try:
        result = benchmark(tool, tab)
        case.save("result.json", result)
        case.check("Measurement", True, result)
        row.update(result)
    finally:
        rows.append(row)
        row.update(sample(case, enabled, "after"))


def case_at(windows, moment):
    return next((name for started, name in reversed(windows) if started <= moment), None)


def summarize(rows):
    keys = sorted({key for row in rows for key in row} - {"pair"})
    return {"runs": rows, "medians": {key: statistics.median(row[key] for row in rows if key in row)
                                      for key in keys}}


def action(enabled, pair, url, benchmark, rows):
    def launch(case: Case):
        old = os.environ.get("A1_DISABLE_FEATURES")
        os.environ["A1_DISABLE_FEATURES"] = "" if enabled else "SkiaGraphite"
        try:
            case.browser.start_clean()
            measure(case, enabled, pair, url, benchmark, rows)
        finally:
            if old is None:
                os.environ.pop("A1_DISABLE_FEATURES", None)
            else:
                os.environ["A1_DISABLE_FEATURES"] = old
    return launch


def compare(browser: Browser, evidence: Evidence, benchmarks):
    if not AgentTool(browser).is_in_app(evidence, "Graphite comparison"):
        return
    settings = browser.hidden_settings
    browser.hidden_settings = (*settings, SETTING)
    names = programs(browser.app, browser.info["CFBundleExecutable"])
    existing = reports_about(names)
    windows, cases, results, modes = [], {}, {}, {}

    for label, url, benchmark in benchmarks:
        for pair, enabled in pairs():
            mode = "on" if enabled else "off"
            group = f"{label} Graphite {mode}"
            name = f"{group} pair {pair}"
            modes[name] = mode
            cases[name] = action(enabled, pair, url, benchmark, results.setdefault(group, []))

    try:
        for name, launch in cases.items():
            windows.append((time.time(), name))
            run_cases(browser, evidence, {name: launch})
    finally:
        browser.hidden_settings = settings

    for group, rows in results.items():
        summary = summarize(rows)
        evidence.save(group, "summary.json", summary)
        complete = sum("score" in row or "late" in row for row in rows) == PAIRS
        evidence.check(group, "All three measurements", complete, summary)

    time.sleep(SETTLE_SECONDS)
    counts = {"on": 0, "off": 0}
    for report in sorted(reports_about(names) - existing):
        name = case_at(windows, ended_at(report))
        if name:
            if "(GPU)" in report.name:
                counts[modes[name]] += 1
            evidence.check(name, "Crash report", False, report.stem)
    evidence.check("Graphite comparison", "GPU crashes by mode", not any(counts.values()), counts)


def run(browser: Browser, evidence: Evidence) -> None:
    compare(browser, evidence, [
        ("Speedometer 3.1", SPEEDOMETER_URL, run_speedometer),
        ("Scroll and video", f"{browser.site.origin}/agent-bench.html?name=scroll", run_scroll),
    ])
