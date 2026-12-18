#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Tail a log file into the DevTools Console through the Server log panel (#1594).

One launch opens the engine's DevTools for a loopback page, connects the Server log panel to a
log file stand-in, appends a line, and checks the Console shows every line beside the page's own
message. DevTools is English only, so there is no Hebrew case.
"""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from probe_runner import crash_names, receipt_output_path


ROOT = Path(__file__).resolve().parents[1]
SCREENSHOTS = ("server-log-panel.png", "console.png")
PAGE = """<!doctype html>
<meta charset="utf-8">
<title>Server log</title>
<p>App under development</p>
<script>console.log("page: app booted");</script>
"""


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split("?", 1)[0] != "/page":
            self.send_error(404)
            return
        body = PAGE.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        return


def run_case(executable, framework, port, shots):
    with tempfile.TemporaryDirectory(prefix="arcusis-engine-probe-") as temporary:
        root = Path(temporary)
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        home = root / "home"
        home.mkdir()
        report = root / "report.json"
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           SHAAR_ENGINE_TESTING="1", SHAAR_MOCK_KEYCHAIN="1")
        command = [str(executable), "--probe-server-log",
                   "--probe-framework", str(framework),
                   "--probe-output", str(report), "--probe-data-dir", str(root),
                   "--probe-url", f"http://127.0.0.1:{port}/page"]
        started = time.monotonic()
        try:
            process = subprocess.run(command, env=environment, capture_output=True, text=True,
                                     timeout=150, check=False)
            exit_code, stderr = process.returncode, process.stderr
        except subprocess.TimeoutExpired as error:
            exit_code = None
            stderr = error.stderr.decode(errors="replace") if isinstance(error.stderr, bytes) \
                else (error.stderr or "")
        evidence = json.loads(report.read_text()) if report.is_file() else None
        kept = []
        for name in SCREENSHOTS:
            source = root / name
            if source.is_file():
                shots.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, shots / name)
                kept.append(str(shots / name))
    return {
        "exitCode": exit_code,
        "seconds": round(time.monotonic() - started, 1),
        "report": evidence,
        "screenshots": kept,
        "stderrTail": stderr[-2000:],
        "passed": exit_code == 0 and bool(evidence and evidence.get("passed"))
        and len(kept) == len(SCREENSHOTS),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar Verification.app")
    parser.add_argument("--receipt", type=receipt_output_path,
                        default=ROOT / "build/server-log/receipt.json")
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    framework = options.app / "Contents/Frameworks/Chromium Framework.framework"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    before = crash_names()
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        case = run_case(executable, framework, server.server_port,
                        options.receipt.parent / "screenshots")
        server.shutdown()
    checks = (case["report"] or {}).get("checks", {})
    failed = sorted(name for name, value in checks.items() if not value)
    print(f"server log: {'pass' if case['passed'] else 'FAIL'} exit={case['exitCode']}"
          f" {case['seconds']}s"
          + (f" failed={failed} error={case['report'].get('error')}"
             if case["report"] and not case["passed"] else ""), flush=True)
    time.sleep(30)
    crashes = sorted(crash_names() - before)
    receipt = {
        "verificationExecutable": str(executable),
        "case": case,
        "crashReports": crashes,
        "passed": case["passed"] and not crashes,
    }
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
    print(json.dumps({"passed": receipt["passed"], "crashReports": crashes}, indent=2))
    if not receipt["passed"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
