#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Quit with a page that asks before it unloads, by Cmd-Q, the Dock's Quit and a quit Apple event.

Each case launches the hidden verification host once with the asking page selected or in a
background tab, in English or Hebrew. The probe answers the first prompt Stay, which must cancel
the quit and keep the page, and the second Leave, which must end the engine (#3930).
"""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import itertools
import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import time

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from ci_crash_reports import read_report, report_time, utc
from probe_runner import crash_paths, probe_directory, receipt_output_path, running_processes


ROOT = Path(__file__).resolve().parents[1]
ROUTES = ("cmd-q", "dock", "apple-event")
PLACEMENTS = ("selected", "background")
LOCALES = ("en", "he")
GUARDED = """<!doctype html>
<meta charset="utf-8">
<title>Guarded</title>
<button id="parity-action" style="position:fixed;left:8px;top:8px;width:200px;height:40px">
Unsaved draft</button>
<script>
window.clicked = false;
document.getElementById("parity-action").addEventListener("click", event => {
  window.clicked = event.isTrusted;
});
window.guard = event => { event.preventDefault(); event.returnValue = ""; };
addEventListener("beforeunload", window.guard);
addEventListener("pagehide", () => navigator.sendBeacon("/left"));
</script>
"""
OTHER = """<!doctype html>
<meta charset="utf-8">
<title>Other</title>
<p>Another tab</p>
"""


class Fixture(BaseHTTPRequestHandler):
    left = 0
    lock = threading.Lock()

    def do_GET(self):
        pages = {"/guarded": GUARDED, "/other": OTHER}
        page = pages.get(self.path.split("?", 1)[0])
        if page is None:
            self.send_error(404)
            return
        body = page.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.path.split("?", 1)[0] != "/left":
            self.send_error(404)
            return
        with Fixture.lock:
            Fixture.left += 1
        self.send_response(204)
        self.end_headers()

    def log_message(self, format, *args):
        return


def run_case(executable, framework, port, route, placement, locale, shots):
    """One launch: Stay then Leave on one route, placement and language."""
    with probe_directory(prefix="arcusis-engine-probe-", app=executable.parents[2]) as root:
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        home = root / "home"
        home.mkdir()
        report = root / "report.json"
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           SHAAR_ENGINE_TESTING="1", SHAAR_MOCK_KEYCHAIN="1")
        command = [str(executable), "--probe-beforeunload-quit",
                   "--probe-framework", str(framework),
                   "--probe-output", str(report), "--probe-data-dir", str(root),
                   "--probe-url", f"http://127.0.0.1:{port}/guarded",
                   "--probe-other-url", f"http://127.0.0.1:{port}/other",
                   "--probe-route", route, "--probe-placement", placement]
        if locale == "he":
            command.extend(("-AppleLanguages", "(he)"))
        left_before = Fixture.left
        started = time.monotonic()
        try:
            process = subprocess.run(command, env=environment, capture_output=True, text=True,
                                     timeout=120, check=False)
            exit_code, stderr = process.returncode, process.stderr
        except subprocess.TimeoutExpired as error:
            exit_code = None
            stderr = error.stderr.decode(errors="replace") if isinstance(error.stderr, bytes) \
                else (error.stderr or "")
        evidence = json.loads(report.read_text()) if report.is_file() else None
        screenshot = root / "prompt.png"
        shot = None
        if screenshot.is_file():
            shot = shots / locale / f"{route}-{placement}.png"
            shot.parent.mkdir(parents=True, exist_ok=True)
            shot.write_bytes(screenshot.read_bytes())
        removal_started = time.time()
    # The folder goes once the helpers that outlive the app are done, so the removal includes that
    # wait and no helper should be listed after it. Compare with crashedAt in the crash evidence
    # (#3953).
    removal_ended = time.time()
    return {
        "route": route,
        "placement": placement,
        "locale": locale,
        "exitCode": exit_code,
        "seconds": round(time.monotonic() - started, 1),
        "pagehideBeacons": Fixture.left - left_before,
        "report": evidence,
        "screenshot": str(shot) if shot else None,
        "stderrTail": stderr[-2000:],
        "dataFolderRemoval": {"startedAt": utc(removal_started), "endedAt": utc(removal_ended)},
        "processesAfterRemoval": running_processes(executable.parents[2]),
        "passed": exit_code == 0 and bool(evidence and evidence.get("passed")) and shot is not None,
    }


def runner_crashes(before: set[str], runner_started_at: float) -> list[str]:
    """Exclude delayed reports only when their process demonstrably predates this runner."""
    crashes = set()
    for path in crash_paths():
        if path.name in before:
            continue
        launched = report_time((read_report(path) or {}).get("procLaunch"))
        if launched is None or launched >= runner_started_at:
            crashes.add(path.name)
    return sorted(crashes)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar Verification.app")
    parser.add_argument("--receipt", type=receipt_output_path,
                        default=ROOT / "build/beforeunload-quit/receipt.json")
    parser.add_argument("--routes", nargs="+", choices=ROUTES, default=list(ROUTES))
    parser.add_argument("--placements", nargs="+", choices=PLACEMENTS, default=list(PLACEMENTS))
    parser.add_argument("--locales", nargs="+", choices=LOCALES, default=list(LOCALES))
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    framework = options.app / "Contents/Frameworks/Chromium Framework.framework"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    shots = options.receipt.parent / "screenshots"
    before = {path.name for path in crash_paths()}
    runner_started_at = time.time()
    cases = []
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        for locale, route, placement in itertools.product(
                options.locales, options.routes, options.placements):
            case = run_case(executable, framework, server.server_port, route, placement, locale,
                            shots)
            cases.append(case)
            checks = (case["report"] or {}).get("checks", {})
            failed = sorted(name for name, value in checks.items() if not value)
            print(f"{locale} {route} {placement}: {'pass' if case['passed'] else 'FAIL'}"
                  f" exit={case['exitCode']} {case['seconds']}s"
                  + (f" failed={failed} error={case['report'].get('error')}"
                     if case["report"] and not case["passed"] else ""), flush=True)
        server.shutdown()
    time.sleep(30)
    crashes = runner_crashes(before, runner_started_at)
    receipt = {
        "verificationExecutable": str(executable),
        "cases": cases,
        "crashReports": crashes,
        "passed": bool(cases) and all(case["passed"] for case in cases) and not crashes,
    }
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
    print(json.dumps({"passed": receipt["passed"], "cases": len(cases),
                      "failed": sum(not case["passed"] for case in cases),
                      "crashReports": crashes}, indent=2))
    if not receipt["passed"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
