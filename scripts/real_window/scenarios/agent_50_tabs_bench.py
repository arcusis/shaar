# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""50-tab multi-agent A/B speed benchmark across 10 alternating rounds on one runner.

Compares two builds under an identical 50-tab local HTTP session and alternating per-round order
(AB, BA, AB, ...) so thermal and cache order bias cancels out:
- A: published signed release (UPDATE_FROM, e.g. v0.3.7)
- B: candidate unsigned build (#4610 under test)

Each build prepares its own warmed seed profile (seed-A, seed-B) with two warm-up launches so no
build pays a cross-version Chromium profile migration during measured rounds.

Hard pass/fail condition (first):
- Zero command errors and zero wrong-tab hits across all 50 tabs in all 10 rounds.

Performance measurement (second):
- Measures total batch time, per-phase times (concurrent snapshot/fill/click/reload + sequential
  snapshot/fill/click), and per-op latency (median, IQR, mean) with B vs A deltas.
- Writes agent_50_tabs_bench.json and agent_50_tabs_bench_summary.md to the artifact directory
  and appends the Markdown summary to GITHUB_STEP_SUMMARY.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import statistics
import subprocess
import tempfile
import time

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import remove, wait_until
from evidence import Evidence
from install_build import DEFAULT_META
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
BUILDS = ("A", "B")
BUILD_ROLES = {
    "A": "signed release (UPDATE_FROM)",
    "B": "candidate unsigned (#4610)",
}
PARKED_NAMES = {
    "A": "Shaar benchmark A.app",
    "B": "Shaar build under test",
}

TAB_COUNT = 50
CONCURRENCY = 8
CONCURRENT_FILL_COUNT = 25
SEQUENTIAL_COUNT = 10
RELOAD_COUNT = 15
PAGE_FILE = "agent-bench.html"

SEED_SETTINGS: dict[str, object] = {
    SETTING: True,
    "developmentModeEnabled": False,
    "settingsOfferToSaveCardsAndAddresses": False,
    "settingsSleepInactiveTabs": False,
    "launchSoundEnabled": False,
}

START_LIMIT = 60.0
CALM_LIMIT = 30.0
TAB_LIST_LIMIT = 20.0

PHASE_METRICS = (
    "total_batch_s",
    "snapshot_50_concurrent_s",
    "fill_25_concurrent_s",
    "click_25_concurrent_s",
    "sequential_10_ops_s",
    "reload_15_concurrent_s",
)

OP_METRICS = (
    "snapshot_op_ms",
    "fill_op_ms",
    "click_op_ms",
    "reload_op_ms",
)

ALL_METRICS = (*PHASE_METRICS, *OP_METRICS)

CASE_NAME = "agent 50 tabs benchmark"

_TAB_MARKER_RE = re.compile(r"(?:Note for|Apply) (tab-\d{2})")
_REF_RE = re.compile(r"\[(e\d+)\]")
_STATE_SCRIPT = (
    "(() => ({"
    "tab: window.benchTab || '', "
    "title: document.title || '', "
    "value: (document.getElementById('note') || {}).value || '', "
    "clicks: Number(window.benchClicks || 0), "
    "status: (document.getElementById('status') || {}).textContent || ''"
    "}))()"
)


def tab_names(count: int = TAB_COUNT) -> list[str]:
    return [f"tab-{index:02d}" for index in range(1, count + 1)]


def round_order(round_index: int) -> tuple[str, str]:
    """Alternates (A, B) and (B, A) across rounds."""
    return ("A", "B") if round_index % 2 == 0 else ("B", "A")


def percentile(sorted_values: list[float], fraction: float) -> float:
    """Linear-interpolated percentile on a non-empty sorted list."""
    if len(sorted_values) == 1:
        return sorted_values[0]
    pos = fraction * (len(sorted_values) - 1)
    low = int(pos)
    high = min(low + 1, len(sorted_values) - 1)
    weight = pos - low
    return sorted_values[low] + weight * (sorted_values[high] - sorted_values[low])


def summarize_samples(values: list[float], decimals: int = 3) -> dict[str, float | int | None]:
    """Computes n, median, mean, min, max, q1, q3, and IQR."""
    clean = sorted(v for v in values if v is not None)
    if not clean:
        return {
            "n": 0,
            "median": None,
            "mean": None,
            "min": None,
            "max": None,
            "q1": None,
            "q3": None,
            "iqr": None,
        }
    q1 = percentile(clean, 0.25)
    q3 = percentile(clean, 0.75)
    return {
        "n": len(clean),
        "median": round(statistics.median(clean), decimals),
        "mean": round(statistics.fmean(clean), decimals),
        "min": round(clean[0], decimals),
        "max": round(clean[-1], decimals),
        "q1": round(q1, decimals),
        "q3": round(q3, decimals),
        "iqr": round(q3 - q1, decimals),
    }


def extract_tab_refs(outline: str, expected_tab: str) -> tuple[str | None, str | None, str | None]:
    """Validates a tab snapshot belongs exclusively to expected_tab and extracts input/button refs.

    Returns (input_ref, button_ref, mismatch_reason).
    """
    markers = set(_TAB_MARKER_RE.findall(outline))
    foreign = sorted(m for m in markers if m != expected_tab)
    if foreign:
        return None, None, f"snapshot for {expected_tab} contained foreign tab markers: {foreign}"
    if expected_tab not in markers:
        return None, None, f"snapshot for {expected_tab} missing expected tab marker"

    input_label = f'"Note for {expected_tab}"'
    button_label = f'"Apply {expected_tab}"'
    input_ref: str | None = None
    button_ref: str | None = None
    for line in outline.splitlines():
        if input_ref is None and input_label in line:
            match = _REF_RE.search(line)
            if match:
                input_ref = match[1]
        if button_ref is None and button_label in line:
            match = _REF_RE.search(line)
            if match:
                button_ref = match[1]
    if not input_ref or not button_ref:
        return (
            input_ref,
            button_ref,
            f"snapshot for {expected_tab} missing refs (input={input_ref!r}, button={button_ref!r})",
        )
    return input_ref, button_ref, None


def verify_tab_states(
    observed: dict[str, dict[str, object]],
    expected: dict[str, tuple[str, int]],
) -> list[dict[str, object]]:
    """Compares observed DOM state of every tab against expected (value, clicks).

    Returns a list of wrong-tab / state mismatch records (empty means 100% exact).
    """
    mismatches: list[dict[str, object]] = []
    for tab_name, (expected_value, expected_clicks) in expected.items():
        state = observed.get(tab_name)
        if not isinstance(state, dict):
            mismatches.append({"tab": tab_name, "reason": "missing_state", "observed": state})
            continue
        expected_status = f"clicks={expected_clicks};value={expected_value};tab={tab_name}"
        if (
            state.get("tab") != tab_name
            or state.get("value") != expected_value
            or state.get("clicks") != expected_clicks
            or state.get("status") != expected_status
        ):
            mismatches.append({
                "tab": tab_name,
                "expected": {"tab": tab_name, "value": expected_value, "clicks": expected_clicks, "status": expected_status},
                "observed": state,
            })
    return mismatches


def compare_pair(
    rounds: list[dict],
    metric: str,
    target: str = "B",
    baseline: str = "A",
) -> dict[str, float | int | None]:
    """Compares target minus baseline (negative = target faster, positive = target slower)."""
    target_vals = [
        r["builds"][target]["metrics"].get(metric)
        for r in rounds
        if target in r["builds"] and r["builds"][target]["metrics"].get(metric) is not None
    ]
    base_vals = [
        r["builds"][baseline]["metrics"].get(metric)
        for r in rounds
        if baseline in r["builds"] and r["builds"][baseline]["metrics"].get(metric) is not None
    ]
    target_summary = summarize_samples(target_vals)
    base_summary = summarize_samples(base_vals)
    paired = [
        round(r["builds"][target]["metrics"][metric] - r["builds"][baseline]["metrics"][metric], 3)
        for r in rounds
        if target in r["builds"]
        and baseline in r["builds"]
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
    pct_change = (
        round((median_delta / base_summary["median"]) * 100.0, 1)
        if median_delta is not None and base_summary["median"]
        else None
    )
    return {
        "median_delta": median_delta,
        "mean_delta": mean_delta,
        "median_pct_change": pct_change,
        "paired_n": paired_stats["n"],
        "paired_median_delta": paired_stats["median"],
        "paired_mean_delta": paired_stats["mean"],
        "paired_iqr": paired_stats["iqr"],
    }


def correctness_totals(rounds: list[dict]) -> dict[str, dict[str, int]]:
    """Aggregates error and wrong-tab counts per build across all rounds."""
    totals: dict[str, dict[str, int]] = {}
    for label in BUILDS:
        entries = [r["builds"][label] for r in rounds if label in r["builds"]]
        totals[label] = {
            "rounds": len(entries),
            "errors": sum(int(e.get("errors", 0)) for e in entries),
            "wrong_tab_hits": sum(int(e.get("wrong_tab_hits", 0)) for e in entries),
        }
    return totals


def build_summary(rounds: list[dict]) -> dict[str, dict]:
    """Aggregates per-build statistics and B vs A deltas across all metrics."""
    summary: dict[str, dict] = {}
    for metric in ALL_METRICS:
        per_build = {}
        for label in BUILDS:
            values = [
                r["builds"][label]["metrics"].get(metric)
                for r in rounds
                if label in r["builds"] and r["builds"][label]["metrics"].get(metric) is not None
            ]
            per_build[label] = summarize_samples(values)
        summary[metric] = {
            "builds": per_build,
            "deltas": {
                "B_vs_A": compare_pair(rounds, metric, "B", "A"),
            },
        }
    return summary


def missing_measurements(summary: dict[str, dict], expected_rounds: int) -> list[str]:
    """Lists any metric/build pairs that did not complete all expected rounds."""
    return [
        f"{metric}:{label} (n={summary[metric]['builds'][label]['n']}/{expected_rounds})"
        for metric in ALL_METRICS
        for label in BUILDS
        if summary[metric]["builds"][label]["n"] < expected_rounds
    ]


def _fmt_metric(metric: str, value: float | int | None, signed: bool = False) -> str:
    if value is None:
        return "n/a"
    unit = "ms" if metric.endswith("_ms") else "s"
    if unit == "ms":
        return f"{value:+.1f}ms" if signed else f"{value:.1f}ms"
    return f"{value:+.3f}s" if signed else f"{value:.3f}s"


def _fmt_pct(value: float | None) -> str:
    if value is None:
        return "n/a"
    return f"{value:+.1f}%"


def format_summary_table(
    builds_info: dict[str, dict],
    summary: dict[str, dict],
    rounds_count: int,
    correctness: dict[str, dict[str, int]],
    *,
    seed_chromium_versions: dict[str, str] | None = None,
) -> str:
    """Formats a readable Markdown summary table for artifacts and GITHUB_STEP_SUMMARY."""
    lines = [
        f"## 50-Tab Multi-Agent A/B Benchmark ({rounds_count} alternating rounds, per-build seeds)",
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
        "### Condition 1 — Correctness (Hard Pass/Fail: 0 errors, 0 wrong-tab hits)",
        "",
        "| Build | Rounds | Errors | Wrong-Tab Hits | Status |",
        "| --- | ---: | ---: | ---: | --- |",
    ]
    for label in BUILDS:
        stats = correctness.get(label, {"rounds": 0, "errors": 0, "wrong_tab_hits": 0})
        status = "PASS" if stats["errors"] == 0 and stats["wrong_tab_hits"] == 0 else "FAIL"
        lines.append(
            f"| **{label}** | {stats['rounds']} | {stats['errors']} | {stats['wrong_tab_hits']} | {status} |"
        )

    lines += [
        "",
        "### Condition 2 — Batch & Per-Op Latency (median [IQR], negative delta = B faster)",
        "",
        "| Metric | A median (IQR) | B median (IQR) | B vs A (median / paired) | Change | A mean | B mean |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for metric in ALL_METRICS:
        entry = summary[metric]
        a = entry["builds"]["A"]
        b = entry["builds"]["B"]
        delta = entry["deltas"]["B_vs_A"]
        lines.append(
            f"| `{metric}` "
            f"| {_fmt_metric(metric, a['median'])} ({_fmt_metric(metric, a['iqr'])}) "
            f"| {_fmt_metric(metric, b['median'])} ({_fmt_metric(metric, b['iqr'])}) "
            f"| {_fmt_metric(metric, delta['median_delta'], True)} / {_fmt_metric(metric, delta['paired_median_delta'], True)} "
            f"| {_fmt_pct(delta['median_pct_change'])} "
            f"| {_fmt_metric(metric, a['mean'])} "
            f"| {_fmt_metric(metric, b['mean'])} |"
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
    return ", ".join(sorted(versions)) if versions else "unknown"


def benchmark_workspace(origin: str, made_profiles: list[str], count: int = TAB_COUNT) -> dict:
    """Builds a single-window 1-Space workspace.json with 50 distinct local HTTP agent-bench tabs."""
    profile_id = made_profiles[0] if made_profiles else saved_data.new_id()
    profile = {"id": profile_id, "name": "Bench", "tint": saved_data.TINTS[0]}
    tabs = [
        {
            "id": saved_data.new_id(),
            "url": f"{origin}/{PAGE_FILE}?name={name}",
            "title": f"Bench {name}",
            "isPinned": False,
        }
        for name in tab_names(count)
    ]
    space = {
        "id": saved_data.new_id(),
        "profileID": profile["id"],
        "name": "Agent Bench 50",
        "symbol": saved_data.SYMBOLS[0],
        "tint": saved_data.TINTS[0],
        "tabs": tabs,
        "selectedTabID": tabs[0]["id"],
        "folders": [],
        "splits": [],
    }
    session = {
        "version": 4,
        "profiles": [profile],
        "spaces": [space],
        "selectedSpaceID": space["id"],
        "closedTabs": [],
        "favorites": [],
        "favoritePages": [],
    }
    window = {
        "id": saved_data.new_id(),
        "session": session,
        "pins": [],
    }
    catalog = {
        "profiles": [profile],
        "favorites": [],
        "spaces": [saved_data.shared_space(space)],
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
    else:
        run_id = install_meta.get("run")
        sha = install_meta.get("headSha") or ""
        branch = install_meta.get("headBranch") or ""
        record["run_id"] = run_id
        record["head_sha"] = sha
        record["head_branch"] = branch
        record["source"] = f"candidate unsigned run {run_id} ({sha[:9]})" if run_id else BUILD_ROLES["B"]
        if install_meta:
            record["install_meta"] = {k: v for k, v in install_meta.items() if k != "compare"}
    return record


def measure_cold_launch(case: Case, first_page: str) -> dict[str, float | None]:
    """Starts the app cold and waits for its window and first tab to load."""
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


def wait_for_calm_bounded(case: Case, timeout: float = CALM_LIMIT) -> bool:
    return bool(wait_until(lambda: speed.is_calm(case.browser.pid), timeout))


def map_bench_tabs(tool: AgentTool, expected_names: list[str]) -> dict[str, str]:
    """Lists open tabs via shaar CLI and maps each expected tab-XX name to its tab id."""
    def lookup() -> dict[str, str] | None:
        reply = tool.reply("tab", "list")
        if "error" in reply:
            return None
        tabs = reply.get("result", [])
        mapping: dict[str, str] = {}
        for tab in tabs:
            url = str(tab.get("url", ""))
            for name in expected_names:
                if f"name={name}" in url:
                    mapping[name] = str(tab["id"])
                    break
        return mapping if len(mapping) == len(expected_names) else None

    found = wait_until(lookup, TAB_LIST_LIMIT, 0.5)
    if not found:
        raise BrowserError(f"shaar tab list did not return all {len(expected_names)} benchmark tabs")
    return found


def _timed_reply(tool: AgentTool, *words: object) -> tuple[dict, float]:
    started = time.monotonic()
    try:
        reply = tool.reply(*words)
    except Exception as exc:
        elapsed_ms = round((time.monotonic() - started) * 1000.0, 2)
        return {"error": {"code": "exception", "message": str(exc)}}, elapsed_ms
    elapsed_ms = round((time.monotonic() - started) * 1000.0, 2)
    return reply, elapsed_ms


class BenchmarkHarness:
    """Manages parked A/B bundles and per-build warmed 50-tab seed profile snapshots."""

    def __init__(self, browser: Browser, workspace_dir: Path):
        self.browser = browser
        self.workspace_dir = workspace_dir
        self.app = browser.app
        self.parked = {label: self.app.with_name(name) for label, name in PARKED_NAMES.items()}
        self.active: str | None = None
        self.data_dir = browser.data_directories()[0]
        self.seed_copies = {label: workspace_dir / f"seed-{label}" for label in BUILDS}
        self.seed_chromium_versions: dict[str, str] = {}
        self.builds_info: dict[str, dict] = {}

    def prepare_builds(self) -> None:
        if not self.parked["B"].exists():
            raise BrowserError(f"Candidate build missing at {self.parked['B']}")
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
        remove(self.parked["A"])

    def _write_seed_settings(self) -> None:
        identifier = self.browser.info["CFBundleIdentifier"]
        for name, value in SEED_SETTINGS.items():
            flag = "-bool" if isinstance(value, bool) else "-string"
            val = ("YES" if value else "NO") if isinstance(value, bool) else str(value)
            subprocess.run(["defaults", "write", identifier, name, flag, val], check=True)

    def prepare_seed_profiles(self, case: Case) -> None:
        """Creates an identical 50-tab seed per build and warms each build twice."""
        first_page = tab_names(TAB_COUNT)[0]
        for label in BUILDS:
            print(f"[agent_50_tabs_bench] preparing seed-{label} ({SEED_WARMUP_LAUNCHES} warm-up starts)", flush=True)
            self.mount(label)
            self.browser.reset_profile()
            self.browser.launch()
            self.browser.skip_first_run()
            stop_fast(self.browser)
            existing = saved_data.read_json(self.data_dir / "workspace.json")
            made_profiles = [p["id"] for p in existing["windows"][0]["session"]["profiles"]]
            workspace_json = benchmark_workspace(self.browser.site.origin, made_profiles, TAB_COUNT)
            for file in self.data_dir.glob("workspace.json*"):
                remove(file)
            (self.data_dir / "workspace.json").write_text(json.dumps(workspace_json), encoding="utf-8")
            self._write_seed_settings()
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
            print(f"[agent_50_tabs_bench] seed-{label} ready (Chromium {self.seed_chromium_versions[label]})", flush=True)

    def restore_seed_profile(self, label: str) -> None:
        remove(self.data_dir)
        shutil.copytree(self.seed_copies[label], self.data_dir)
        self._write_seed_settings()


def _read_all_tab_states(
    browser: Browser,
    tab_ids: dict[str, str],
    errors: list[dict[str, object]],
) -> dict[str, dict[str, object]]:
    """Reads DOM state from all 50 tabs concurrently to verify zero wrong-tab hits."""
    tools = [AgentTool(browser, agent=f"verify-{i + 1}") for i in range(CONCURRENCY)]
    names = list(tab_ids)

    def read_one(index: int, name: str) -> tuple[str, dict[str, object] | None]:
        tool = tools[index % len(tools)]
        reply, _ = _timed_reply(tool, "eval", "--tab", tab_ids[name], _STATE_SCRIPT)
        if "error" in reply:
            errors.append({"phase": "verify_eval", "tab": name, "error": reply["error"]})
            return name, None
        value = reply.get("result", {}).get("value")
        return name, value if isinstance(value, dict) else None

    observed: dict[str, dict[str, object]] = {}
    with ThreadPoolExecutor(max_workers=CONCURRENCY) as pool:
        futures = [pool.submit(read_one, i, name) for i, name in enumerate(names)]
        for future in futures:
            name, state = future.result()
            if state is not None:
                observed[name] = state
    return observed


def run_one_build(case: Case, harness: BenchmarkHarness, round_num: int, label: str) -> dict:
    harness.mount(label)
    harness.restore_seed_profile(label)
    case.site.reset()

    names = tab_names(TAB_COUNT)
    first_page = names[0]
    cold = measure_cold_launch(case, first_page)
    if cold["window_seconds"] is None:
        raise BrowserError(f"Round {round_num} build {label}: window did not appear")

    calm = wait_for_calm_bounded(case)
    lead_tool = AgentTool(case.browser, agent="bench-lead")
    agent_tools = [AgentTool(case.browser, agent=f"bench-agent-{i + 1}") for i in range(CONCURRENCY)]
    tab_ids = map_bench_tabs(lead_tool, names)

    errors: list[dict[str, object]] = []
    wrong_tab_details: list[dict[str, object]] = []
    snapshot_ms: list[float] = []
    fill_ms: list[float] = []
    click_ms: list[float] = []
    reload_ms: list[float] = []

    # Phase 1: Concurrent snapshot across all 50 tabs.
    refs: dict[str, tuple[str, str]] = {}
    phase1_start = time.monotonic()

    def snap_one(index: int, name: str) -> tuple[str, dict, float]:
        tool = agent_tools[index % CONCURRENCY]
        reply, elapsed_ms = _timed_reply(tool, "snapshot", "--tab", tab_ids[name], "--interactive")
        return name, reply, elapsed_ms

    with ThreadPoolExecutor(max_workers=CONCURRENCY) as pool:
        snap_results = list(pool.map(lambda pair: snap_one(*pair), enumerate(names)))
    snapshot_50_s = round(time.monotonic() - phase1_start, 3)

    for name, reply, elapsed_ms in snap_results:
        snapshot_ms.append(elapsed_ms)
        if "error" in reply:
            errors.append({"phase": "snapshot_concurrent", "tab": name, "error": reply["error"]})
            continue
        outline = str(reply.get("result", {}).get("snapshot", ""))
        input_ref, button_ref, mismatch = extract_tab_refs(outline, name)
        if mismatch:
            wrong_tab_details.append({"phase": "snapshot_concurrent", "tab": name, "reason": mismatch})
            continue
        if input_ref and button_ref:
            refs[name] = (input_ref, button_ref)

    concurrent_targets = names[:CONCURRENT_FILL_COUNT]
    sequential_targets = names[CONCURRENT_FILL_COUNT:CONCURRENT_FILL_COUNT + SEQUENTIAL_COUNT]
    untouched_targets = names[CONCURRENT_FILL_COUNT + SEQUENTIAL_COUNT:]
    reload_targets = names[:RELOAD_COUNT]

    # Phase 2a: Concurrent fill across 25 tabs.
    phase2a_start = time.monotonic()

    def fill_one(index: int, name: str) -> tuple[str, dict, float]:
        if name not in refs:
            return name, {"error": {"code": "missingRef", "message": f"no ref for {name}"}}, 0.0
        tool = agent_tools[index % CONCURRENCY]
        payload = f"r{round_num:02d}-{label}-{name}"
        reply, elapsed_ms = _timed_reply(tool, "fill", "--tab", tab_ids[name], "--ref", refs[name][0], payload)
        return name, reply, elapsed_ms

    with ThreadPoolExecutor(max_workers=CONCURRENCY) as pool:
        fill_results = list(pool.map(lambda pair: fill_one(*pair), enumerate(concurrent_targets)))
    fill_25_s = round(time.monotonic() - phase2a_start, 3)

    for name, reply, elapsed_ms in fill_results:
        if elapsed_ms > 0:
            fill_ms.append(elapsed_ms)
        if "error" in reply:
            errors.append({"phase": "fill_concurrent", "tab": name, "error": reply["error"]})

    # Phase 2b: Concurrent click across 25 tabs.
    phase2b_start = time.monotonic()

    def click_one(index: int, name: str) -> tuple[str, dict, float]:
        if name not in refs:
            return name, {"error": {"code": "missingRef", "message": f"no ref for {name}"}}, 0.0
        tool = agent_tools[index % CONCURRENCY]
        reply, elapsed_ms = _timed_reply(tool, "click", "--tab", tab_ids[name], "--ref", refs[name][1])
        return name, reply, elapsed_ms

    with ThreadPoolExecutor(max_workers=CONCURRENCY) as pool:
        click_results = list(pool.map(lambda pair: click_one(*pair), enumerate(concurrent_targets)))
    click_25_s = round(time.monotonic() - phase2b_start, 3)

    for name, reply, elapsed_ms in click_results:
        if elapsed_ms > 0:
            click_ms.append(elapsed_ms)
        if "error" in reply:
            errors.append({"phase": "click_concurrent", "tab": name, "error": reply["error"]})

    # Phase 3: Sequential snapshot + fill + click across 10 tabs.
    phase3_start = time.monotonic()
    for name in sequential_targets:
        snap_reply, s_ms = _timed_reply(lead_tool, "snapshot", "--tab", tab_ids[name], "--interactive")
        snapshot_ms.append(s_ms)
        if "error" in snap_reply:
            errors.append({"phase": "snapshot_sequential", "tab": name, "error": snap_reply["error"]})
            continue
        outline = str(snap_reply.get("result", {}).get("snapshot", ""))
        input_ref, button_ref, mismatch = extract_tab_refs(outline, name)
        if mismatch or not input_ref or not button_ref:
            wrong_tab_details.append({"phase": "snapshot_sequential", "tab": name, "reason": mismatch})
            continue

        seq_payload = f"r{round_num:02d}-{label}-seq-{name}"
        fill_reply, f_ms = _timed_reply(lead_tool, "fill", "--tab", tab_ids[name], "--ref", input_ref, seq_payload)
        fill_ms.append(f_ms)
        if "error" in fill_reply:
            errors.append({"phase": "fill_sequential", "tab": name, "error": fill_reply["error"]})
            continue

        click_reply, c_ms = _timed_reply(lead_tool, "click", "--tab", tab_ids[name], "--ref", button_ref)
        click_ms.append(c_ms)
        if "error" in click_reply:
            errors.append({"phase": "click_sequential", "tab": name, "error": click_reply["error"]})
    sequential_10_s = round(time.monotonic() - phase3_start, 3)

    # Phase 4: Verify exact DOM state across ALL 50 tabs (zero wrong-tab hits).
    expected_before_reload: dict[str, tuple[str, int]] = {}
    for name in concurrent_targets:
        expected_before_reload[name] = (f"r{round_num:02d}-{label}-{name}", 1)
    for name in sequential_targets:
        expected_before_reload[name] = (f"r{round_num:02d}-{label}-seq-{name}", 1)
    for name in untouched_targets:
        expected_before_reload[name] = (f"init-{name}", 0)

    observed_before_reload = _read_all_tab_states(case.browser, tab_ids, errors)
    for mismatch in verify_tab_states(observed_before_reload, expected_before_reload):
        wrong_tab_details.append({"phase": "verify_before_reload", **mismatch})

    # Phase 5: Concurrent reload across 15 tabs.
    phase5_start = time.monotonic()

    def reload_one(index: int, name: str) -> tuple[str, dict, float]:
        tool = agent_tools[index % CONCURRENCY]
        reply, elapsed_ms = _timed_reply(tool, "reload", "--tab", tab_ids[name])
        return name, reply, elapsed_ms

    with ThreadPoolExecutor(max_workers=CONCURRENCY) as pool:
        reload_results = list(pool.map(lambda pair: reload_one(*pair), enumerate(reload_targets)))
    reload_15_s = round(time.monotonic() - phase5_start, 3)

    for name, reply, elapsed_ms in reload_results:
        reload_ms.append(elapsed_ms)
        if "error" in reply:
            errors.append({"phase": "reload_concurrent", "tab": name, "error": reply["error"]})

    # Verify reloaded tabs reset to initial state while non-reloaded tabs kept their values.
    expected_after_reload = dict(expected_before_reload)
    for name in reload_targets:
        expected_after_reload[name] = (f"init-{name}", 0)
    observed_after_reload = _read_all_tab_states(case.browser, tab_ids, errors)
    for mismatch in verify_tab_states(observed_after_reload, expected_after_reload):
        wrong_tab_details.append({"phase": "verify_after_reload", **mismatch})

    stop_fast(case.browser)

    total_batch_s = round(snapshot_50_s + fill_25_s + click_25_s + sequential_10_s + reload_15_s, 3)
    op_stats = {
        "snapshot_op_ms": summarize_samples(snapshot_ms, decimals=1),
        "fill_op_ms": summarize_samples(fill_ms, decimals=1),
        "click_op_ms": summarize_samples(click_ms, decimals=1),
        "reload_op_ms": summarize_samples(reload_ms, decimals=1),
    }

    return {
        "calm_after_launch": calm,
        "cold_launch": cold,
        "errors": len(errors),
        "wrong_tab_hits": len(wrong_tab_details),
        "error_details": errors[:20],
        "wrong_tab_details": wrong_tab_details[:20],
        "metrics": {
            "total_batch_s": total_batch_s,
            "snapshot_50_concurrent_s": snapshot_50_s,
            "fill_25_concurrent_s": fill_25_s,
            "click_25_concurrent_s": click_25_s,
            "sequential_10_ops_s": sequential_10_s,
            "reload_15_concurrent_s": reload_15_s,
            "snapshot_op_ms": op_stats["snapshot_op_ms"]["median"],
            "fill_op_ms": op_stats["fill_op_ms"]["median"],
            "click_op_ms": op_stats["click_op_ms"]["median"],
            "reload_op_ms": op_stats["reload_op_ms"]["median"],
        },
        "op_stats": op_stats,
    }


def run_benchmark(case: Case) -> None:
    browser = case.browser
    browser.hidden_settings = (SETTING,)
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
                        print(f"[agent_50_tabs_bench] round {round_num}/{ROUNDS} build {label} ({order})", flush=True)
                        result = run_one_build(case, harness, round_num, label)
                        round_entry["builds"][label] = result  # type: ignore[index]
                    rounds_data.append(round_entry)
                    case.save("agent_50_tabs_bench.json", {
                        "rounds_requested": ROUNDS,
                        "rounds_completed": len(rounds_data),
                        "workload": {
                            "tabs": TAB_COUNT,
                            "concurrency": CONCURRENCY,
                            "concurrent_fill_click_tabs": CONCURRENT_FILL_COUNT,
                            "sequential_tabs": SEQUENTIAL_COUNT,
                            "reload_tabs": RELOAD_COUNT,
                        },
                        "seed": {
                            "mode": "per-build",
                            "warmup_launches": SEED_WARMUP_LAUNCHES,
                        },
                        "seed_chromium_versions": harness.seed_chromium_versions,
                        "builds": harness.builds_info,
                        "correctness": correctness_totals(rounds_data),
                        "summary": build_summary(rounds_data),
                        "rounds": rounds_data,
                    })

                final_correctness = correctness_totals(rounds_data)
                final_summary = build_summary(rounds_data)
                summary_md = format_summary_table(
                    harness.builds_info,
                    final_summary,
                    len(rounds_data),
                    final_correctness,
                    seed_chromium_versions=harness.seed_chromium_versions,
                )
                case.path("").mkdir(parents=True, exist_ok=True)
                case.path("agent_50_tabs_bench_summary.md").write_text(summary_md, encoding="utf-8")
                print("\n" + summary_md, flush=True)
                if step_summary := os.environ.get("GITHUB_STEP_SUMMARY"):
                    with open(step_summary, "a", encoding="utf-8") as handle:
                        handle.write("\n" + summary_md + "\n")

                total_errors = sum(stats["errors"] for stats in final_correctness.values())
                total_wrong = sum(stats["wrong_tab_hits"] for stats in final_correctness.values())
                case.check(
                    "zero errors and zero wrong-tab hits across all 50-tab agent rounds",
                    total_errors == 0 and total_wrong == 0,
                    final_correctness,
                )

                missing = missing_measurements(final_summary, ROUNDS)
                case.check(
                    "all 10 alternating rounds measured 50-tab agent latency for A and B",
                    not missing,
                    {
                        "missing": missing,
                        "deltas_B_vs_A": {
                            m: final_summary[m]["deltas"]["B_vs_A"]["median_delta"] for m in ALL_METRICS
                        },
                    },
                )
        finally:
            harness.cleanup_parked()


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {CASE_NAME: run_benchmark})
