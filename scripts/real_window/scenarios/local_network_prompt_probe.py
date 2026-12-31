# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Diagnostic probe: watch for macOS local-network prompt while Shaar sits idle on 127.0.0.1."""

from __future__ import annotations

import json
import re
import subprocess
import time

from browser import Browser
from desktop import PROMPT_OWNERS, static_text, walk, without_isolates
from evidence import Evidence
from steps import Case, run_cases, with_new_profile


PROBE_DURATION_SECONDS = 900.0
POLL_INTERVAL_SECONDS = 2.0
HEARTBEAT_INTERVAL_SECONDS = 120.0
WATCHED_OWNERS = (*PROMPT_OWNERS, "SecurityAgent")
LOCAL_NETWORK_NEEDLES = ("local network", "devices on local networks")
LOG_PREDICATE = (
    'process == "nehelper" OR process == "mDNSResponder" '
    'OR eventMessage CONTAINS[c] "local network" '
    'OR eventMessage CONTAINS[c] "LocalNetwork" '
    'OR eventMessage CONTAINS[c] "Shaar"'
)
LOG_HIGHLIGHT_NEEDLES = ("nehelper", "mdnsresponder", "localnetwork", "local network")
MAX_STDOUT_LOG_LINES = 250


def prompt_buttons(tree: dict) -> list[str]:
    return [
        without_isolates(str(node.get("title") or node.get("label") or "")).strip()
        for node in walk(tree)
        if node.get("role") == "AXButton"
    ]


def scan_system_prompts(case: Case) -> list[dict]:
    found: list[dict] = []
    for window in case.desktop.windows():
        if window["owner"] not in WATCHED_OWNERS or window.get("alpha", 1) <= 0:
            continue
        try:
            tree = case.desktop.tree(window["pid"])
        except Exception as error:
            print(f"      warn  could not read tree for {window['owner']} ({window['pid']}): {error}", flush=True)
            continue
        text = without_isolates(static_text(tree)).strip()
        found.append({
            "owner": window["owner"],
            "pid": window["pid"],
            "title": without_isolates(str(window.get("title") or "")).strip(),
            "text": text,
            "buttons": prompt_buttons(tree),
            "tree": tree,
        })
    return found


def is_local_network_prompt(prompt: dict) -> bool:
    haystack = f"{prompt['title']} {prompt['text']}".lower()
    return any(needle in haystack for needle in LOCAL_NETWORK_NEEDLES)


def process_etime(pid: int) -> str:
    if not pid:
        return ""
    done = subprocess.run(["ps", "-o", "etime=", "-p", str(pid)], capture_output=True, text=True, timeout=15)
    return done.stdout.strip() if done.returncode == 0 else ""


def collect_shaar_processes() -> tuple[list[str], set[str]]:
    done = subprocess.run(
        ["ps", "-axo", "pid,ppid,etime,comm,args"],
        capture_output=True,
        text=True,
        timeout=30,
    )
    lines = done.stdout.splitlines()
    header = lines[:1]
    matched: list[str] = []
    pids: set[str] = set()
    for line in lines[1:]:
        lower = line.lower()
        if ("shaar" in lower or "chromium" in lower) and "local_network_prompt_probe" not in lower:
            matched.append(line)
            parts = line.strip().split()
            if parts and parts[0].isdigit():
                pids.add(parts[0])
    return header + matched, pids


def collect_unified_log() -> tuple[str, int]:
    done = subprocess.run(
        ["log", "show", "--last", "16m", "--style", "compact", "--predicate", LOG_PREDICATE],
        capture_output=True,
        text=True,
        timeout=120,
    )
    output = done.stdout
    if done.stderr:
        output = f"{output}\n--- stderr ---\n{done.stderr}" if output else done.stderr
    return output, done.returncode


def filter_interesting_log_lines(log_text: str, shaar_pids: set[str]) -> list[str]:
    pid_pattern = re.compile(rf"\b(?:{'|'.join(sorted(shaar_pids))})\b") if shaar_pids else None
    matched: list[str] = []
    for line in log_text.splitlines():
        lower = line.lower()
        if "local network" in lower or "localnetwork" in lower:
            matched.append(line)
            continue
        if not any(needle in lower for needle in LOG_HIGHLIGHT_NEEDLES):
            continue
        if "shaar" in lower or "helper" in lower or (pid_pattern is not None and pid_pattern.search(line)):
            matched.append(line)
    return matched


def write_text_artifact(case: Case, name: str, content: str) -> None:
    path = case.path(name)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


def capture_diagnostics(
    case: Case,
    prompt: dict | None,
    prompt_after_seconds: float | None,
    all_seen: list[dict],
) -> dict:
    shot_name = "prompt-appeared" if prompt else "no-prompt-900s"
    case.shoot(shot_name)
    case.save(f"{shot_name}-windows.json", case.desktop.windows())
    if prompt:
        case.save("prompt-tree.json", prompt["tree"])

    main_pid = case.browser.pid
    etime = process_etime(main_pid)
    proc_lines, shaar_pids = collect_shaar_processes()
    write_text_artifact(case, "shaar-pids.txt", "\n".join(proc_lines) + "\n")
    print("=== Shaar processes ===", flush=True)
    for line in proc_lines:
        print(line, flush=True)

    log_text, log_rc = collect_unified_log()
    write_text_artifact(case, "local-network-log.txt", log_text)
    interesting = filter_interesting_log_lines(log_text, shaar_pids)
    print(
        f"=== Unified log matches ({len(interesting)} of {len(log_text.splitlines())} total lines, rc={log_rc}) ===",
        flush=True,
    )
    for line in interesting[:MAX_STDOUT_LOG_LINES]:
        print(line, flush=True)
    if len(interesting) > MAX_STDOUT_LOG_LINES:
        print(f"... truncated {len(interesting) - MAX_STDOUT_LOG_LINES} additional lines (see local-network-log.txt)", flush=True)

    summary = {
        "prompt_detected": bool(prompt),
        "prompt_after_seconds": round(prompt_after_seconds, 2) if prompt_after_seconds is not None else None,
        "main_pid": main_pid,
        "main_pid_etime": etime,
        "prompt_owner": prompt["owner"] if prompt else None,
        "prompt_title": prompt["title"] if prompt else None,
        "prompt_text": prompt["text"] if prompt else None,
        "prompt_buttons": prompt["buttons"] if prompt else [],
        "all_prompts_seen": all_seen,
        "shaar_pid_count": len(shaar_pids),
        "unified_log_returncode": log_rc,
        "unified_log_total_lines": len(log_text.splitlines()),
        "unified_log_matching_lines": len(interesting),
    }
    case.save("probe-summary.json", summary)
    print("=== Probe summary ===", flush=True)
    print(json.dumps(summary, indent=2, sort_keys=True), flush=True)
    return summary


def probe_local_network_prompt(case: Case) -> None:
    launched_at = time.monotonic()
    case.browser.open("/plain.html?name=probe", "probe")
    case.shoot("plain-page-open")
    print(
        f"probe started: main_pid={case.browser.pid}, etime={process_etime(case.browser.pid)}, "
        f"watching for {PROBE_DURATION_SECONDS:.0f}s every {POLL_INTERVAL_SECONDS:.0f}s",
        flush=True,
    )

    matched_prompt: dict | None = None
    prompt_after_seconds: float | None = None
    seen_keys: set[tuple[str, str]] = set()
    all_seen: list[dict] = []
    next_heartbeat = launched_at + HEARTBEAT_INTERVAL_SECONDS
    deadline = launched_at + PROBE_DURATION_SECONDS

    while True:
        now = time.monotonic()
        elapsed = now - launched_at
        for prompt in scan_system_prompts(case):
            key = (prompt["owner"], prompt["text"])
            if key not in seen_keys:
                seen_keys.add(key)
                record = {
                    "elapsed_seconds": round(elapsed, 2),
                    "owner": prompt["owner"],
                    "pid": prompt["pid"],
                    "title": prompt["title"],
                    "text": prompt["text"],
                    "buttons": prompt["buttons"],
                }
                all_seen.append(record)
                print(f"      prompt at +{elapsed:.1f}s ({prompt['owner']}): {prompt['text']!r}", flush=True)
            if is_local_network_prompt(prompt):
                matched_prompt = prompt
                prompt_after_seconds = elapsed
                break
        if matched_prompt is not None or now >= deadline:
            break
        if now >= next_heartbeat:
            print(f"      heartbeat +{elapsed:.0f}s / {PROBE_DURATION_SECONDS:.0f}s: no local-network prompt yet", flush=True)
            next_heartbeat = now + HEARTBEAT_INTERVAL_SECONDS
        time.sleep(min(POLL_INTERVAL_SECONDS, max(0.0, deadline - time.monotonic())))

    summary = capture_diagnostics(case, matched_prompt, prompt_after_seconds, all_seen)
    if matched_prompt is not None:
        dismissed = case.desktop.dismiss_system_prompt()
        print(f"      dismissed prompt after capture: {dismissed!r}", flush=True)
    case.check("local network prompt probe completed", True, summary)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(
        browser,
        evidence,
        {"local network prompt probe": with_new_profile(probe_local_network_prompt)},
    )
