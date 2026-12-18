#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Save a loopback page as HTML only and as one MHTML file through the engine (#2994).

Each case launches the hidden verification host once, in English or Hebrew. The probe checks
the File menu item and its Control-Command-S shortcut, both saved files and their Download
Library entries, and renders the File menu, the save panel's Format choices and the library.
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
LOCALES = ("en", "he")
SCREENSHOTS = ("file-menu.png", "save-format.png", "download-library.png")
PAGE = """<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><title>Save me</title>
<link rel="stylesheet" href="/style.css"></head>
<body><h1 class="save-page-marker">Saved by Shaar</h1></body>
</html>
"""
STYLE = ".save-page-style-marker, h1 { color: rgb(20, 90, 160); }\n"


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        routes = {"/page": (PAGE, "text/html; charset=utf-8"), "/style.css": (STYLE, "text/css")}
        route = routes.get(self.path.split("?", 1)[0])
        if route is None:
            self.send_error(404)
            return
        body = route[0].encode()
        self.send_response(200)
        self.send_header("Content-Type", route[1])
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        return


def run_case(executable, framework, port, locale, shots):
    """One launch: save both formats in one language."""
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
        command = [str(executable), "--probe-save-page",
                   "--probe-framework", str(framework),
                   "--probe-output", str(report), "--probe-data-dir", str(root),
                   "--probe-url", f"http://127.0.0.1:{port}/page"]
        if locale == "he":
            command.extend(("-AppleLanguages", "(he)"))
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
                target = shots / locale / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, target)
                kept.append(str(target))
    return {
        "locale": locale,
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
                        default=ROOT / "build/save-page/receipt.json")
    parser.add_argument("--locales", nargs="+", choices=LOCALES, default=list(LOCALES))
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    framework = options.app / "Contents/Frameworks/Chromium Framework.framework"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    shots = options.receipt.parent / "screenshots"
    before = crash_names()
    cases = []
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        for locale in options.locales:
            case = run_case(executable, framework, server.server_port, locale, shots)
            cases.append(case)
            checks = (case["report"] or {}).get("checks", {})
            failed = sorted(name for name, value in checks.items() if not value)
            print(f"{locale}: {'pass' if case['passed'] else 'FAIL'} exit={case['exitCode']}"
                  f" {case['seconds']}s"
                  + (f" failed={failed} error={case['report'].get('error')}"
                     if case["report"] and not case["passed"] else ""), flush=True)
        server.shutdown()
    time.sleep(30)
    crashes = sorted(crash_names() - before)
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
