# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Three-way A/B/C speed benchmark across 10 alternating rounds on one runner.

Compares three builds under identical session layout and rotating per-round order
(ABC, BCA, CAB, ...) so thermal and cache order bias cancels out:
- A: published signed release (UPDATE_FROM, e.g. v0.3.7)
- B: production unsigned build (installed via install_build.py --compare-run)
- C: candidate unsigned build (the installed app under test)

Each build prepares its own warmed seed profile (seed-A, seed-B, seed-C) with two
warm-up launches so no build pays a cross-version Chromium profile migration during
measured rounds.

Measures cold launch (window + first local page), local HTTP page load latency
across multiple pages, and Space switching (adjacent + far Space list and page).
"""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import statistics
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import remove, wait_until
from evidence import Evidence
from install_build import COMPARE_APP_NAME, DEFAULT_META
import releases
import saved_data
from scenarios.large_upgrade import open_app, processes, shared_keychain
from scenarios.session import kill
from scenarios.update import forget_keychain_item, read_info, replaced_app
from scenarios.upgrade_retention import dismiss_security_agent, install_old_version, keychain_prompts
import speed
from steps import Case, run_cases
import toolchain


ROUNDS = 10
SEED_WARMUP_LAUNCHES = 2
BUILDS = ("A", "B", "C")
BUILD_ROLES = {
    "A": "signed release (UPDATE_FROM)",
    "B": "production unsigned (compare_run)",
    "C": "candidate unsigned (candidate_run)",
}
PARKED_NAMES = {
    "A": "Shaar benchmark A.app",
    "B": "Shaar benchmark B.app",
    "C": "Shaar build under test",
}
SEED_PROFILES = ("Home", "Office")
SEED_SPACES = 8
SEED_TABS_PER_SPACE = 25
SEED_PINNED = 4
SEED_IN_PINNED_FOLDER = 2
SEED_IN_FOLDER = slice(6, 12)
SEED_IN_INNER_FOLDER = slice(12, 14)

SEED_SETTINGS: dict[str, object] = {
    "developmentModeEnabled": False,
    "settingsOfferToSaveCardsAndAddresses": False,
    "settingsSleepInactiveTabs": False,
    "launchSoundEnabled": False,
}

START_LIMIT = 60.0
PAGE_LIMIT = 60.0
SPACE_LIMIT = 60.0
CALM_LIMIT = 30.0
SETTLE_AFTER_SPACE = 2.0
TYPE_OPEN_WAIT = 2.0
TYPE_BEFORE_RETURN_WAIT = 1.5

METRICS = (
    "cold_launch_window_s",
    "cold_launch_first_page_s",
    "page_load_1_s",
    "page_load_2_s",
    "page_load_far_s",
    "page_load_mean_s",
    "space_switch_next_s",
    "space_switch_far_list_s",
    "space_switch_far_page_s",
)

CASE_NAME = "speed benchmark A/B/C"


def round_order(round_index: int) -> tuple[str, str, str]:
    """Rotates (A, B, C) -> (B, C, A) -> (C, A, B) across rounds."""
    shift = round_index % len(BUILDS)
    return tuple(BUILDS[(i + shift) % len(BUILDS)] for i in range(len(BUILDS)))  # type: ignore[return-value]


def percentile(sorted_values: list[float], fraction: float) -> float:
    """Linear-interpolated percentile on a non-empty sorted list."""
    if len(sorted_values) == 1:
        return sorted_values[0]
    pos = fraction * (len(sorted_values) - 1)
    low = int(pos)
    high = min(low + 1, len(sorted_values) - 1)
    weight = pos - low
    return sorted_values[low] + weight * (sorted_values[high] - sorted_values[low])


def summarize_samples(values: list[float]) -> dict[str, float | int | None]:
    """Computes n, median, mean, min, max, q1, q3, and IQR."""
    clean = sorted(v for v in values if v is not None)
    if not clean:
        return {"n": 0, "median": None, "mean": None, "min": None, "max": None,
                "q1": None, "q3": None, "iqr": None}
    q1 = percentile(clean, 0.25)
    q3 = percentile(clean, 0.75)
    return {
        "n": len(clean),
        "median": round(statistics.median(clean), 3),
        "mean": round(statistics.fmean(clean), 3),
        "min": round(clean[0], 3),
        "max": round(clean[-1], 3),
        "q1": round(q1, 3),
        "q3": round(q3, 3),
        "iqr": round(q3 - q1, 3),
    }


def _is_included(entry: dict, calm_only: bool) -> bool:
    return (not calm_only) or bool(entry.get("calm_after_launch", True))


def calm_counts(rounds: list[dict]) -> dict[str, dict[str, int]]:
    """Counts total, calm, and non-calm rounds per build."""
    counts: dict[str, dict[str, int]] = {}
    for label in BUILDS:
        entries = [r["builds"][label] for r in rounds if label in r["builds"]]
        calm = sum(1 for e in entries if e.get("calm_after_launch", True))
        counts[label] = {"total": len(entries), "calm": calm, "not_calm": len(entries) - calm}
    return counts


def compare_pair(
    rounds: list[dict],
    metric: str,
    target: str,
    baseline: str,
    calm_only: bool = False,
) -> dict[str, float | int | None]:
    """Compares target minus baseline (positive = target slower, negative = target faster)."""
    target_vals = [
        r["builds"][target]["metrics"].get(metric)
        for r in rounds
        if target in r["builds"] and _is_included(r["builds"][target], calm_only)
    ]
    base_vals = [
        r["builds"][baseline]["metrics"].get(metric)
        for r in rounds
        if baseline in r["builds"] and _is_included(r["builds"][baseline], calm_only)
    ]
    target_summary = summarize_samples([v for v in target_vals if v is not None])
    base_summary = summarize_samples([v for v in base_vals if v is not None])
    paired = [
        round(r["builds"][target]["metrics"][metric] - r["builds"][baseline]["metrics"][metric], 3)
        for r in rounds
        if target in r["builds"]
        and baseline in r["builds"]
        and _is_included(r["builds"][target], calm_only)
        and _is_included(r["builds"][baseline], calm_only)
        and r["builds"][target]["metrics"].get(metric) is not None
        and r["builds"][baseline]["metrics"].get(metric) is not None
    ]
    paired_stats = summarize_samples(paired)
    median_delta = (
        round(target_summary["median"] - base_summary["median"], 3)
        if target_summary["median"] is not None and base_summary["median"] is not None
        else None
    )
    mean_delta = (
        round(target_summary["mean"] - base_summary["mean"], 3)
        if target_summary["mean"] is not None and base_summary["mean"] is not None
        else None
    )
    return {
        "median_delta_s": median_delta,
        "mean_delta_s": mean_delta,
        "paired_n": paired_stats["n"],
        "paired_median_delta_s": paired_stats["median"],
        "paired_mean_delta_s": paired_stats["mean"],
        "paired_iqr_s": paired_stats["iqr"],
    }


def build_summary(rounds: list[dict], calm_only: bool = False) -> dict[str, dict]:
    """Aggregates per-build statistics and pairwise deltas across all metrics."""
    summary: dict[str, dict] = {}
    for metric in METRICS:
        per_build = {}
        for label in BUILDS:
            values = [
                r["builds"][label]["metrics"].get(metric)
                for r in rounds
                if label in r["builds"]
                and _is_included(r["builds"][label], calm_only)
                and r["builds"][label]["metrics"].get(metric) is not None
            ]
            per_build[label] = summarize_samples(values)
        summary[metric] = {
            "builds": per_build,
            "deltas": {
                "C_vs_B": compare_pair(rounds, metric, "C", "B", calm_only=calm_only),
                "C_vs_A": compare_pair(rounds, metric, "C", "A", calm_only=calm_only),
                "B_vs_A": compare_pair(rounds, metric, "B", "A", calm_only=calm_only),
            },
        }
    return summary


def missing_measurements(summary: dict[str, dict], expected_rounds: int) -> list[str]:
    """Lists any metric/build pairs that did not complete all expected rounds."""
    return [
        f"{metric}:{label} (n={summary[metric]['builds'][label]['n']}/{expected_rounds})"
        for metric in METRICS
        for label in BUILDS
        if summary[metric]["builds"][label]["n"] < expected_rounds
    ]


def commit_base_note(builds_info: dict[str, dict]) -> str:
    """Summarizes build commit bases from install metadata so any base-commit difference is explicit."""
    parts = []
    for label in BUILDS:
        info = builds_info.get(label, {})
        sha = (info.get("head_sha") or "")[:9]
        branch = info.get("head_branch") or ""
        run_id = info.get("run_id")
        if sha:
            detail = f"commit `{sha}`"
            if branch:
                detail += f" on `{branch}`"
            if run_id:
                detail += f" (run `{run_id}`)"
        else:
            detail = info.get("source") or BUILD_ROLES[label]
        parts.append(f"{label}: {detail}")
    b_sha = (builds_info.get("B", {}).get("head_sha") or "")[:9]
    c_sha = (builds_info.get("C", {}).get("head_sha") or "")[:9]
    caveat = ""
    if b_sha and c_sha and b_sha != c_sha:
        caveat = (
            f" Note: B (`{b_sha}`) and C (`{c_sha}`) come from different app commits, "
            "so `C vs B` reflects both the engine upgrade and any app-commit delta between those commits."
        )
    return "; ".join(parts) + "." + caveat


def _fmt(value: float | int | None, signed: bool = False) -> str:
    if value is None:
        return "n/a"
    return f"{value:+.3f}s" if signed else f"{value:.3f}s"


def _summary_rows(summary: dict[str, dict]) -> list[str]:
    rows = [
        "| Metric | A median (IQR) | B median (IQR) | C median (IQR) | C vs B (median / paired) | C vs A (median / paired) | B vs A (median) |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for metric in METRICS:
        entry = summary[metric]
        a, b, c = entry["builds"]["A"], entry["builds"]["B"], entry["builds"]["C"]
        cb = entry["deltas"]["C_vs_B"]
        ca = entry["deltas"]["C_vs_A"]
        ba = entry["deltas"]["B_vs_A"]
        rows.append(
            f"| `{metric}` "
            f"| {_fmt(a['median'])} ({_fmt(a['iqr'])}) "
            f"| {_fmt(b['median'])} ({_fmt(b['iqr'])}) "
            f"| {_fmt(c['median'])} ({_fmt(c['iqr'])}) "
            f"| {_fmt(cb['median_delta_s'], True)} / {_fmt(cb['paired_median_delta_s'], True)} "
            f"| {_fmt(ca['median_delta_s'], True)} / {_fmt(ca['paired_median_delta_s'], True)} "
            f"| {_fmt(ba['median_delta_s'], True)} |"
        )
    return rows


def format_summary_table(
    builds_info: dict[str, dict],
    summary: dict[str, dict],
    rounds_count: int,
    *,
    calm_stats: dict[str, dict[str, int]] | None = None,
    calm_only_summary: dict[str, dict] | None = None,
    seed_chromium_versions: dict[str, str] | None = None,
) -> str:
    """Formats a readable Markdown summary table for logs and GITHUB_STEP_SUMMARY."""
    lines = [
        f"## 3-Way A/B/C Speed Benchmark ({rounds_count} alternating rounds, per-build seeds)",
        "",
        "### Builds & Seeds",
    ]
    for label in BUILDS:
        info = builds_info.get(label, {})
        ver = info.get("short_version") or "?"
        build_num = info.get("bundle_version") or "?"
        signing = info.get("signing") or "?"
        source = info.get("source") or BUILD_ROLES[label]
        seed_cr = (seed_chromium_versions or {}).get(label)
        cr_text = f", seed Chromium: `{seed_cr}`" if seed_cr else ""
        lines.append(f"- **{label}**: {source} (`{ver}` build `{build_num}`, signing: `{signing}`{cr_text})")
    lines += [
        "",
        f"**Commit-base note:** {commit_base_note(builds_info)}",
    ]
    if calm_stats:
        calm_parts = [
            f"**{label}**: {calm_stats[label]['not_calm']}/{calm_stats[label]['total']} not calm"
            for label in BUILDS
            if label in calm_stats
        ]
        lines += [
            "",
            "**Launch calm check (`calm_after_launch == False`):** " + ", ".join(calm_parts),
        ]
    lines += [
        "",
        "### Results — All Rounds (median [IQR], seconds; positive delta = slower, negative = faster)",
        "",
        *_summary_rows(summary),
    ]
    if calm_only_summary is not None:
        calm_n = ", ".join(
            f"{label}: n={calm_only_summary[METRICS[0]]['builds'][label]['n']}"
            for label in BUILDS
        )
        lines += [
            "",
            f"### Results — Calm Rounds Only ({calm_n}; median [IQR], seconds)",
            "",
            *_summary_rows(calm_only_summary),
        ]
    lines += [
        "",
        "### Means & Ranges — All Rounds (seconds)",
        "",
        "| Metric | A mean (min..max) | B mean (min..max) | C mean (min..max) | C vs B mean | C vs A mean |",
        "| --- | ---: | ---: | ---: | ---: | ---: |",
    ]
    for metric in METRICS:
        entry = summary[metric]
        a, b, c = entry["builds"]["A"], entry["builds"]["B"], entry["builds"]["C"]
        cb = entry["deltas"]["C_vs_B"]
        ca = entry["deltas"]["C_vs_A"]
        lines.append(
            f"| `{metric}` "
            f"| {_fmt(a['mean'])} ({_fmt(a['min'])}..{_fmt(a['max'])}) "
            f"| {_fmt(b['mean'])} ({_fmt(b['min'])}..{_fmt(b['max'])}) "
            f"| {_fmt(c['mean'])} ({_fmt(c['min'])}..{_fmt(c['max'])}) "
            f"| {_fmt(cb['mean_delta_s'], True)} "
            f"| {_fmt(ca['mean_delta_s'], True)} |"
        )
    lines.append("")
    return "\n".join(lines)


def detect_seed_chromium_version(seed_dir: Path) -> str:
    """Reads the Chromium version recorded inside a prepared seed profile directory."""
    chromium_dir = seed_dir / "Chromium"
    if not chromium_dir.is_dir():
        return "unknown"
    versions: set[str] = set()
    for last_version in chromium_dir.rglob("Last Version"):
        try:
            text = last_version.read_text(encoding="utf-8").strip()
        except OSError:
            continue
        if text:
            versions.add(text)
    if not versions:
        for state_file in chromium_dir.rglob("Local State"):
            try:
                data = json.loads(state_file.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            for candidate in (
                data.get("user_experience_metrics", {}).get("stability", {}).get("stats_version"),
                data.get("last_version"),
            ):
                if isinstance(candidate, str) and candidate.strip():
                    versions.add(candidate.strip())
    if not versions:
        for prefs_file in chromium_dir.rglob("Preferences"):
            try:
                data = json.loads(prefs_file.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            for candidate in (
                data.get("profile", {}).get("created_by_version"),
                data.get("extensions", {}).get("last_chrome_version"),
            ):
                if isinstance(candidate, str) and candidate.strip():
                    versions.add(candidate.strip())
    return ", ".join(sorted(versions)) if versions else "unknown"


def benchmark_space(origin: str, number: int, profile: dict) -> dict:
    """Creates one Space with pinned tabs, nested folders, and local titled.html pages."""
    tabs = [saved_data.new_tab(origin, saved_data.tab_name(number, tab))
            for tab in range(1, SEED_TABS_PER_SPACE + 1)]
    pinned = saved_data.new_folder("Always", True)
    open_folder = saved_data.new_folder("Plans", False)
    inner = saved_data.new_folder("Later", False, parentID=open_folder["id"], isCollapsed=True)
    for tab in tabs[:SEED_PINNED]:
        tab["isPinned"] = True
    for folder, members in (
        (pinned, tabs[SEED_PINNED - SEED_IN_PINNED_FOLDER:SEED_PINNED]),
        (open_folder, tabs[SEED_IN_FOLDER]),
        (inner, tabs[SEED_IN_INNER_FOLDER]),
    ):
        for tab in members:
            tab["folderID"] = folder["id"]
    return {
        "id": saved_data.new_id(),
        "profileID": profile["id"],
        "name": saved_data.space_name(number),
        "symbol": saved_data.SYMBOLS[number % len(saved_data.SYMBOLS)],
        "tint": saved_data.TINTS[number % len(saved_data.TINTS)],
        "tabs": tabs,
        "selectedTabID": tabs[SEED_PINNED + number % 2]["id"],
        "folders": [pinned, open_folder, inner],
        "splits": [],
    }


def benchmark_workspace(origin: str, made_profiles: list[str]) -> dict:
    """Builds a single-window multi-Space workspace.json for speed benchmarking."""
    ids = [*made_profiles, *(saved_data.new_id() for _ in SEED_PROFILES[len(made_profiles):])]
    profiles = [
        {"id": ids[i], "name": name, "tint": saved_data.TINTS[i % len(saved_data.TINTS)]}
        for i, name in enumerate(SEED_PROFILES)
    ]
    spaces = [
        benchmark_space(origin, number, profiles[(number - 1) % len(profiles)])
        for number in range(1, SEED_SPACES + 1)
    ]
    session = {
        "version": 4,
        "profiles": profiles,
        "spaces": spaces,
        "selectedSpaceID": spaces[0]["id"],
        "closedTabs": [],
        "favorites": [],
        "favoritePages": [],
    }
    pinned = [tab["id"] for space in spaces for tab in space["tabs"] if tab["isPinned"]]
    window = {
        "id": saved_data.new_id(),
        "session": session,
        "pins": [{"tabID": tab, "pinID": tab} for tab in pinned],
    }
    catalog = {
        "profiles": profiles,
        "favorites": [],
        "spaces": [saved_data.shared_space(space) for space in spaces],
    }
    return {"version": 2, "catalog": catalog, "windows": [window], "focusedWindowID": window["id"]}


def stop_fast(browser: Browser) -> None:
    """Quits the app and waits until its process exits, killing it if it lingers."""
    for _ in range(2):
        browser.pid = browser.running()
        if not browser.pid:
            if wait_until(lambda: not processes(browser), 10, 0.2):
                return
            break
        if not browser.quit():
            kill(browser)
        if wait_until(lambda: not processes(browser), 8, 0.2):
            return
        kill(browser)
    if not wait_until(lambda: not processes(browser), 15, 0.2):
        raise BrowserError("The app did not exit between benchmark runs")


def executable_sha256(app: Path, executable: str) -> str:
    path = app / "Contents/MacOS" / executable
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def read_install_meta() -> dict:
    meta_path = Path(os.environ.get("REAL_WINDOW_META", str(DEFAULT_META)))
    if not meta_path.is_file():
        return {}
    try:
        return json.loads(meta_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def inspect_app(app: Path, label: str, install_meta: dict) -> dict:
    info = toolchain.inspect_bundle(app)
    plist = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    record: dict[str, object] = {
        "label": label,
        "role": BUILD_ROLES[label],
        "short_version": plist.get("CFBundleShortVersionString", ""),
        "bundle_version": plist.get("CFBundleVersion", ""),
        "executable_sha256": executable_sha256(app, plist["CFBundleExecutable"]),
        "signing": info.get("signing", ""),
    }
    if label == "A":
        record["source"] = f"published release v{releases.version_before_the_update()}"
    elif label == "B":
        compare = install_meta.get("compare", {})
        run_id = compare.get("run")
        sha = compare.get("headSha") or ""
        branch = compare.get("headBranch") or ""
        record["run_id"] = run_id
        record["head_sha"] = sha
        record["head_branch"] = branch
        record["source"] = f"production unsigned run {run_id} ({sha[:9]})" if run_id else BUILD_ROLES["B"]
        if compare:
            record["install_meta"] = compare
    else:
        run_id = install_meta.get("run")
        sha = install_meta.get("headSha") or ""
        branch = install_meta.get("headBranch") or ""
        record["run_id"] = run_id
        record["head_sha"] = sha
        record["head_branch"] = branch
        record["source"] = f"candidate unsigned run {run_id} ({sha[:9]})" if run_id else BUILD_ROLES["C"]
        if install_meta:
            record["install_meta"] = {k: v for k, v in install_meta.items() if k != "compare"}
    return record


def wait_for_calm_bounded(case: Case, timeout: float = CALM_LIMIT) -> bool:
    return bool(wait_until(lambda: speed.is_calm(case.browser.pid), timeout))


def measure_page_load(case: Case, name: str) -> dict[str, float | None]:
    """Opens a new tab, types a local titled.html URL, and times Return -> load in ms."""
    case.desktop.key("t", "cmd")
    time.sleep(TYPE_OPEN_WAIT)
    case.desktop.type(f"{case.site.origin}/titled.html?name={name}")
    time.sleep(TYPE_BEFORE_RETURN_WAIT)
    busy_before = speed.processor_seconds(case.browser.pid)
    started = time.monotonic()
    case.desktop.key("return")
    loaded = case.site.wait(name, "load", since=started, timeout=PAGE_LIMIT)
    cpu = round(speed.processor_seconds(case.browser.pid) - busy_before, 3)
    if not loaded:
        case.desktop.key("escape")
        return {"seconds": None, "cpu_seconds": cpu}
    return {"seconds": round(loaded["received"] - started, 3), "cpu_seconds": cpu}


def measure_space_switch_page(case: Case, target_page: str, key: str) -> dict[str, float | None]:
    """Times Ctrl+Opt+<key> until target_page reports visible."""
    busy_before = speed.processor_seconds(case.browser.pid)
    started = time.monotonic()
    case.desktop.key(key, "ctrl+alt")
    seen_at: float | None = None
    while time.monotonic() - started < SPACE_LIMIT:
        seen_at = speed.seen(case, target_page, started)
        if seen_at is not None:
            break
        time.sleep(0.05)
    cpu = round(speed.processor_seconds(case.browser.pid) - busy_before, 3)
    return {
        "seconds": round(seen_at - started, 3) if seen_at is not None else None,
        "cpu_seconds": cpu,
    }


def measure_far_space_switch(case: Case, far: speed.Far) -> dict[str, float | None]:
    """Times Ctrl+Opt+[ to the far Space: both sidebar list paint and selected page visibility."""
    pictures: list[tuple[float, Path]] = []

    def take_picture(folder: Path) -> None:
        file = folder / f"{len(pictures):04}.png"
        case.desktop.screenshot(file)
        pictures.append((time.monotonic(), file))

    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        take_picture(folder)
        busy_before = speed.processor_seconds(case.browser.pid)
        started = time.monotonic()
        case.desktop.key("[", "ctrl+alt")
        page_at: float | None = None
        while time.monotonic() - started < SPACE_LIMIT:
            if page_at is None:
                page_at = speed.seen(case, far.page, started)
            if page_at is not None and time.monotonic() > page_at + SETTLE_AFTER_SPACE:
                break
            take_picture(folder)
        take_picture(folder)
        cpu = round(speed.processor_seconds(case.browser.pid) - busy_before, 3)
        points = speed.text_points(far.area)
        number = speed.first_like_the_last([case.desktop.pixels(file, points) for _, file in pictures])
    list_s = round(pictures[number][0] - started, 3) if number is not None else None
    not_before_s = round(max(0.0, pictures[number - 1][0] - started), 3) if number else None
    page_s = round(page_at - started, 3) if page_at is not None else None
    return {
        "list_seconds": list_s,
        "list_not_before_seconds": not_before_s,
        "page_seconds": page_s,
        "cpu_seconds": cpu,
    }


def measure_cold_launch(case: Case, first_page: str) -> dict[str, float | None]:
    """Starts the app cold and times first window appearance and first local page load."""
    browser = case.browser
    began = open_app(browser)
    window_at: float | None = None
    first_page_at: float | None = None
    while time.monotonic() - began < START_LIMIT:
        if window_at is None and browser.pid and browser.window():
            window_at = time.monotonic()
        if first_page_at is None:
            for event in browser.site.events(first_page, since=began):
                if event.get("kind") == "load" or (event.get("state") and not event["state"].get("hidden")):
                    first_page_at = event["received"]
                    break
        if window_at is not None and first_page_at is not None:
            break
        if keychain_prompts(case):
            dismiss_security_agent(case)
        time.sleep(0.05)
    return {
        "window_seconds": round(window_at - began, 3) if window_at is not None else None,
        "first_page_seconds": round(first_page_at - began, 3) if first_page_at is not None else None,
    }


class BenchmarkHarness:
    """Manages parked A/B/C bundles and per-build warmed seed profile snapshots."""

    def __init__(self, browser: Browser, workspace_dir: Path):
        self.browser = browser
        self.workspace_dir = workspace_dir
        self.app = browser.app
        self.parked = {label: self.app.with_name(name) for label, name in PARKED_NAMES.items()}
        self.active: str | None = None
        self.data_dir = browser.data_directories()[0]
        self.seed_copies = {label: workspace_dir / f"seed-{label}" for label in BUILDS}
        self.seed_chromium_versions: dict[str, str] = {}
        self.selected_pages_by_build: dict[str, dict[str, list[str]]] = {}
        self.builds_info: dict[str, dict] = {}

    def prepare_builds(self) -> None:
        compare_src = self.app.with_name(COMPARE_APP_NAME)
        if not compare_src.exists():
            raise BrowserError(
                f"Compare build missing at {compare_src}; dispatch real-window.yml with compare_run=<run_id>"
            )
        compare_src.rename(self.parked["B"])
        release_dir = self.workspace_dir / "release-a"
        release_dir.mkdir(parents=True, exist_ok=True)
        install_old_version(self.browser, release_dir)
        self.app.rename(self.parked["A"])
        install_meta = read_install_meta()
        for label in BUILDS:
            self.builds_info[label] = inspect_app(self.parked[label], label, install_meta)

    def mount(self, label: str) -> None:
        if self.active == label:
            return
        self.unmount()
        self.parked[label].rename(self.app)
        self.active = label
        self.browser.info = read_info(self.browser)

    def unmount(self) -> None:
        if self.active is None:
            return
        stop_fast(self.browser)
        if self.app.exists():
            self.app.rename(self.parked[self.active])
        self.active = None

    def cleanup_parked(self) -> None:
        self.unmount()
        for label in ("A", "B"):
            remove(self.parked[label])

    def _write_seed_settings(self) -> None:
        identifier = self.browser.info["CFBundleIdentifier"]
        for name, value in SEED_SETTINGS.items():
            flag = "-bool" if isinstance(value, bool) else "-string"
            val = ("YES" if value else "NO") if isinstance(value, bool) else str(value)
            subprocess.run(["defaults", "write", identifier, name, flag, val], check=True)

    def prepare_seed_profiles(self, case: Case) -> None:
        """Creates an identical 8-Space/200-tab seed per build and warms each build twice."""
        for label in BUILDS:
            print(f"[speed_abc] preparing seed-{label} ({SEED_WARMUP_LAUNCHES} warm-up starts)", flush=True)
            self.mount(label)
            self.browser.reset_profile()
            self.browser.launch()
            self.browser.skip_first_run()
            stop_fast(self.browser)
            existing = saved_data.read_json(self.data_dir / "workspace.json")
            made_profiles = [p["id"] for p in existing["windows"][0]["session"]["profiles"]]
            workspace_json = benchmark_workspace(self.browser.site.origin, made_profiles)
            for file in self.data_dir.glob("workspace.json*"):
                remove(file)
            (self.data_dir / "workspace.json").write_text(json.dumps(workspace_json), encoding="utf-8")
            self._write_seed_settings()
            selected_pages = saved_data.selected_pages(workspace_json)
            self.selected_pages_by_build[label] = selected_pages
            first_page = selected_pages["Space 01"][0]
            for warmup in range(1, SEED_WARMUP_LAUNCHES + 1):
                self.browser.site.reset()
                launch = measure_cold_launch(case, first_page)
                if launch["window_seconds"] is None or launch["first_page_seconds"] is None:
                    raise BrowserError(f"Seed warm-up {warmup} failed on build {label}: {launch}")
                time.sleep(2.0)
                stop_fast(self.browser)
            seed_dest = self.seed_copies[label]
            remove(seed_dest)
            shutil.copytree(self.data_dir, seed_dest)
            self.seed_chromium_versions[label] = detect_seed_chromium_version(seed_dest)
            print(f"[speed_abc] seed-{label} ready (Chromium {self.seed_chromium_versions[label]})", flush=True)

    def restore_seed_profile(self, label: str) -> None:
        remove(self.data_dir)
        shutil.copytree(self.seed_copies[label], self.data_dir)


def run_one_build(case: Case, harness: BenchmarkHarness, round_num: int, label: str) -> dict:
    harness.mount(label)
    harness.restore_seed_profile(label)
    case.site.reset()

    selected_pages = harness.selected_pages_by_build[label]
    first_page = selected_pages["Space 01"][0]
    second_page = selected_pages["Space 02"][0]

    cold = measure_cold_launch(case, first_page)
    if cold["window_seconds"] is None:
        raise BrowserError(f"Round {round_num} build {label}: window did not appear")

    calm = wait_for_calm_bounded(case)
    window = case.browser.window()
    if window is None:
        raise BrowserError(f"Round {round_num} build {label}: window vanished after launch")

    page_1 = measure_page_load(case, f"r{round_num:02d}-{label}-p1")
    page_2 = measure_page_load(case, f"r{round_num:02d}-{label}-p2")

    space_next = measure_space_switch_page(case, second_page, "]")
    # Return to Space 01 so the far Space switch always starts from Space 01.
    measure_space_switch_page(case, first_page, "[")
    time.sleep(1.0)

    far = speed.far_space(window, selected_pages)
    space_far = measure_far_space_switch(case, far)
    page_far = measure_page_load(case, f"r{round_num:02d}-{label}-p3")

    stop_fast(case.browser)

    page_values = [page_1["seconds"], page_2["seconds"], page_far["seconds"]]
    page_mean = round(statistics.fmean(page_values), 3) if all(v is not None for v in page_values) else None

    return {
        "calm_after_launch": calm,
        "metrics": {
            "cold_launch_window_s": cold["window_seconds"],
            "cold_launch_first_page_s": cold["first_page_seconds"],
            "page_load_1_s": page_1["seconds"],
            "page_load_2_s": page_2["seconds"],
            "page_load_far_s": page_far["seconds"],
            "page_load_mean_s": page_mean,
            "space_switch_next_s": space_next["seconds"],
            "space_switch_far_list_s": space_far["list_seconds"],
            "space_switch_far_page_s": space_far["page_seconds"],
        },
        "details": {
            "cold_launch": cold,
            "page_1": page_1,
            "page_2": page_2,
            "space_next": space_next,
            "space_far": space_far,
            "page_far": page_far,
        },
    }


def run_benchmark(case: Case) -> None:
    browser = case.browser
    with tempfile.TemporaryDirectory() as tmp, replaced_app(browser):
        workspace_dir = Path(tmp)
        harness = BenchmarkHarness(browser, workspace_dir)
        try:
            harness.prepare_builds()
            forget_keychain_item()
            with shared_keychain(workspace_dir, *(harness.parked[label] for label in BUILDS)):
                harness.prepare_seed_profiles(case)
                rounds_data: list[dict] = []
                for round_index in range(ROUNDS):
                    round_num = round_index + 1
                    order = round_order(round_index)
                    round_entry: dict[str, object] = {
                        "round": round_num,
                        "order": list(order),
                        "builds": {},
                    }
                    for label in order:
                        print(f"[speed_abc] round {round_num}/{ROUNDS} build {label} ({order})", flush=True)
                        result = run_one_build(case, harness, round_num, label)
                        round_entry["builds"][label] = result  # type: ignore[index]
                    rounds_data.append(round_entry)
                    # Save incrementally after every round.
                    case.save("speed_abc.json", {
                        "rounds_requested": ROUNDS,
                        "rounds_completed": len(rounds_data),
                        "seed": {
                            "mode": "per-build",
                            "warmup_launches": SEED_WARMUP_LAUNCHES,
                            "spaces": SEED_SPACES,
                            "tabs_per_space": SEED_TABS_PER_SPACE,
                        },
                        "seed_chromium_versions": harness.seed_chromium_versions,
                        "commit_base_note": commit_base_note(harness.builds_info),
                        "builds": harness.builds_info,
                        "calm_after_launch": calm_counts(rounds_data),
                        "summary": build_summary(rounds_data),
                        "summary_calm_only": build_summary(rounds_data, calm_only=True),
                        "rounds": rounds_data,
                    })

                final_summary = build_summary(rounds_data)
                final_calm_only = build_summary(rounds_data, calm_only=True)
                final_calm_stats = calm_counts(rounds_data)
                summary_md = format_summary_table(
                    harness.builds_info,
                    final_summary,
                    len(rounds_data),
                    calm_stats=final_calm_stats,
                    calm_only_summary=final_calm_only,
                    seed_chromium_versions=harness.seed_chromium_versions,
                )
                case.path("").mkdir(parents=True, exist_ok=True)
                case.path("speed_abc_summary.md").write_text(summary_md, encoding="utf-8")
                print("\n" + summary_md, flush=True)
                if step_summary := os.environ.get("GITHUB_STEP_SUMMARY"):
                    with open(step_summary, "a", encoding="utf-8") as handle:
                        handle.write("\n" + summary_md + "\n")

                missing = missing_measurements(final_summary, ROUNDS)
                case.check(
                    "all 10 rounds measured cold launch, local page loads, and Space switches for A, B, and C",
                    not missing,
                    {
                        "missing": missing,
                        "calm_after_launch": final_calm_stats,
                        "seed_chromium_versions": harness.seed_chromium_versions,
                        "deltas_C_vs_B": {
                            m: final_summary[m]["deltas"]["C_vs_B"]["median_delta_s"] for m in METRICS
                        },
                    },
                )
        finally:
            harness.cleanup_parked()


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {CASE_NAME: run_benchmark})
