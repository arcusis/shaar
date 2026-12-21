#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A download in Shaar never creates Chromium's own download windows (#3948).

Through engine 67 Chromium opened its download bubble ("Recent Download History") and a 64x64
download-started animation, both anchored to the browser window Shaar keeps hidden. Shaar shows
downloads in its own UI.

Each launch opens a loopback page in the hidden verification host and downloads, with trusted
clicks, one text file and one file that Chromium holds because it arrives over plain HTTP. (This
engine is built without Safe Browsing, so it never holds a file for its type.)

- hidden: the page window is ordered out.
- shown: the page window is ordered in at alpha 0, so Chromium sees the page as a user would.

Both must finish the safe download, hold and then cancel the insecure one, and create no
Chromium Views window. The host refuses and records every request to come on screen, so this
proves what Chromium asks for. It does not show what appears on a real screen.
"""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from probe_runner import crash_names, read_report, receipt_output_path


ROOT = Path(__file__).resolve().parents[1]
SURFACES = ("hidden", "shown")
REQUIRED_CHECKS = frozenset({
    "pageReady", "downloadFinished", "downloadedBytesMatch", "insecureDownloadHeld",
    "insecureDownloadCancelled", "noChromiumWindowCreated", "noChromiumWindowOrderedIn",
    "windowsHidden",
})
PAGE = """<!doctype html>
<meta charset="utf-8">
<title>Downloads</title>
<a id="arcusis-download-probe" href="/file/none"
  style="position:fixed;left:8px;top:8px;padding:12px">Download</a>
"""


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/page":
            self.reply(PAGE.encode(), "text/html; charset=utf-8")
        elif self.path.startswith("/file/bubble-probe."):
            self.reply(b"bubble probe\n", "application/octet-stream", attachment=True)
        else:
            self.send_error(404)

    def reply(self, body, content_type, attachment=False):
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if attachment:
            self.send_header("Content-Disposition", "attachment")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        return


def verdict(report):
    """The failed checks of one launch. A missing check counts as failed."""
    checks = (report or {}).get("checks", {})
    failed = sorted(name for name in REQUIRED_CHECKS if checks.get(name) is not True)
    return failed, not failed and report.get("passed") is True


def run_case(executable, framework, port, surface):
    with tempfile.TemporaryDirectory(
            prefix="arcusis-engine-probe-", ignore_cleanup_errors=True) as temporary:
        root = Path(temporary)
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        home = root / "home"
        home.mkdir()
        output = root / "report.json"
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           SHAAR_ENGINE_TESTING="1", SHAAR_MOCK_KEYCHAIN="1")
        command = [str(executable), "--probe-download-bubble",
                   "--probe-framework", str(framework),
                   "--probe-output", str(output), "--probe-data-dir", str(root),
                   "--probe-url", f"http://127.0.0.1:{port}/page"]
        if surface == "shown":
            command.append("--probe-shown")
        try:
            process = subprocess.run(command, env=environment, capture_output=True, text=True,
                                     errors="replace", timeout=150, check=False)
            exit_code, stderr = process.returncode, process.stderr
        except subprocess.TimeoutExpired as error:
            exit_code = None
            stderr = error.stderr.decode(errors="replace") if isinstance(error.stderr, bytes) \
                else (error.stderr or "")
        report = read_report(output)
    failed, passed = verdict(report)
    return {"surface": surface, "exitCode": exit_code, "report": report, "failedChecks": failed,
            "stderrTail": stderr[-2000:], "passed": passed and exit_code == 0}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar Verification.app")
    parser.add_argument("--receipt", type=receipt_output_path,
                        default=ROOT / "build/download-bubble/receipt.json")
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    framework = options.app / "Contents/Frameworks/Chromium Framework.framework"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    before = crash_names()
    cases = []
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        for surface in SURFACES:
            case = run_case(executable, framework, server.server_port, surface)
            cases.append(case)
            windows = [(entry["title"], entry["frame"])
                       for entry in case["report"].get("createdWindows", [])]
            print(f"{surface}: {'pass' if case['passed'] else 'FAIL'} exit={case['exitCode']}"
                  f" failed={case['failedChecks']} chromiumWindows={windows}", flush=True)
        server.shutdown()
    crashes = sorted(crash_names() - before)
    passed = all(case["passed"] for case in cases) and not crashes
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    options.receipt.write_text(json.dumps(
        {"cases": cases, "crashReports": crashes, "passed": passed}, indent=2) + "\n")
    print(json.dumps({"passed": passed, "crashReports": crashes}))
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
