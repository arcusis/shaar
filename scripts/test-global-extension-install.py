#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Install a real Web Store extension as a global extension into profiles without a copy (#3794).

Operator run only: it downloads from Google's update servers, so it is not a CI runner. The
script asks the update server for the extension's current version, then launches the hidden
verification host once per language. The probe installs the extension into two profiles that
do not have it, reinstalls it into one from the other's approved copy, and checks an ID the
store does not serve fails in both profiles and is retried on the next reconcile.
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
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ElementTree

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from probe_runner import crash_names, receipt_output_path


ROOT = Path(__file__).resolve().parents[1]
LOCALES = ("en", "he")
UPDATE_URL = "https://clients2.google.com/service/update2/crx"
BROWSER_VERSION = "157.0.8103.51"
# uBlock Origin Lite: small, from the Web Store, no install-time prompt beyond host access.
DEFAULT_EXTENSION = "ddkjiahejlhfcafbddmgiahcphecmpfh"
MISSING_EXTENSION = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
# Chromium holds BEST_EFFORT tasks, including the CRX download's file writes, until startup
# completes, which needs a visible tab. Hidden probe windows would wait for the 3 minute failsafe.
STARTUP_SWITCH = "--enable-features=ImprovedStartupBestEffortDelay:StartupDelayFailsafeTimeout/5s"
PAGE = """<!doctype html>
<meta charset="utf-8">
<title>Global extensions</title>
<p>Global extension install</p>
"""


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        body = PAGE.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        return


def store_version(extension_id):
    """The version the update server serves now, read from its update check reply."""
    request = urllib.parse.quote(f"id={extension_id}&uc", safe="")
    url = (f"{UPDATE_URL}?response=updatecheck&prodversion={BROWSER_VERSION}"
           f"&acceptformat=crx3&x={request}")
    with urllib.request.urlopen(url, timeout=30) as response:
        root = ElementTree.fromstring(response.read())
    for element in root.iter():
        if element.tag.endswith("updatecheck") and element.get("version"):
            return element.get("version")
    raise SystemExit(f"The update server did not offer {extension_id}.")


def run_case(executable, framework, port, locale, extension_id, version, shots, engine_log):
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
        switches = [STARTUP_SWITCH]
        if engine_log:
            engine_log.mkdir(parents=True, exist_ok=True)
            switches += ["--enable-logging=stderr",
                         f"--log-net-log={(engine_log / f'netlog-{locale}.json').resolve()}"]
        environment["SHAAR_ENGINE_TEST_SWITCHES"] = " ".join(switches)
        command = [str(executable), "--probe-global-extension-install",
                   "--probe-framework", str(framework),
                   "--probe-output", str(report), "--probe-data-dir", str(root),
                   "--probe-url", f"http://127.0.0.1:{port}/page",
                   "--probe-extension-id", extension_id,
                   "--probe-approved-version", version,
                   "--probe-missing-id", MISSING_EXTENSION]
        if locale == "he":
            command.extend(("-AppleLanguages", "(he)"))
        started = time.monotonic()
        try:
            process = subprocess.run(command, env=environment, capture_output=True, text=True,
                                     timeout=360, check=False)
            exit_code, stderr = process.returncode, process.stderr
        except subprocess.TimeoutExpired as error:
            exit_code = None
            stderr = error.stderr.decode(errors="replace") if isinstance(error.stderr, bytes) \
                else (error.stderr or "")
        evidence = json.loads(report.read_text()) if report.is_file() else None
        if engine_log:
            (engine_log / f"stderr-{locale}.log").write_text(stderr)
        shot = None
        source = root / "global-extensions.png"
        if source.is_file():
            shot = shots / locale / "global-extensions.png"
            shot.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, shot)
    return {
        "locale": locale,
        "exitCode": exit_code,
        "seconds": round(time.monotonic() - started, 1),
        "report": evidence,
        "screenshot": str(shot) if shot else None,
        "stderrTail": stderr[-2000:],
        "passed": exit_code == 0 and bool(evidence and evidence.get("passed")) and shot is not None,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar Verification.app")
    parser.add_argument("--receipt", type=receipt_output_path,
                        default=ROOT / "build/global-extension-install/receipt.json")
    parser.add_argument("--extension-id", default=DEFAULT_EXTENSION)
    parser.add_argument("--locales", nargs="+", choices=LOCALES, default=list(LOCALES))
    parser.add_argument("--engine-log", type=Path,
                        help="Directory for the engine's stderr log and net log, per language")
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    framework = options.app / "Contents/Frameworks/Chromium Framework.framework"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    version = store_version(options.extension_id)
    print(f"{options.extension_id}: store version {version}", flush=True)
    shots = options.receipt.parent / "screenshots"
    before = crash_names()
    cases = []
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        for locale in options.locales:
            case = run_case(executable, framework, server.server_port, locale,
                            options.extension_id, version, shots, options.engine_log)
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
        "extensionId": options.extension_id,
        "storeVersion": version,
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
