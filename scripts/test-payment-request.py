#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page's PaymentRequest.show() opens the payment sheet in Shaar, as in Chrome (#3938).

Google Pay's pay.js and Stripe call PaymentRequest.show() from their buttons. Through engine 65
Chromium asked its own hidden browser window whether the tab was active, so every show() was
refused with "Cannot show PaymentRequest UI in a preview page or a background tab."

Each launch opens a loopback checkout page twice in the hidden verification host:

- hidden: a trusted click in the hidden window must still be refused as a background tab.
- shown: the window is an invisible rendering surface, so the page is visible as it is to a user.
  A trusted click must open the payment sheet. The surface guard keeps the sheet off screen and
  records it, and the page then aborts the request.

Runs in English and Hebrew. Proof stops where a wallet takes over: no payment app completes.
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
from probe_runner import crash_names, receipt_output_path


ROOT = Path(__file__).resolve().parents[1]
LOCALES = ("en", "he")
BACKGROUND_TAB = "Cannot show PaymentRequest UI in a preview page or a background tab."
CHECKOUT = """<!doctype html>
<meta charset="utf-8">
<title>Checkout</title>
<button id="parity-action" style="position:fixed;left:8px;top:8px;width:200px;height:40px">
Pay</button>
<script>
const state = {ready: true, paymentRequest: "PaymentRequest" in window};
window.__payRead = () => state;
document.getElementById("parity-action").addEventListener("click", event => {
  state.trusted = event.isTrusted;
  state.visibility = document.visibilityState;
  const request = new PaymentRequest(
    [{supportedMethods: "basic-card"}],
    {total: {label: "Total", amount: {currency: "USD", value: "1.00"}}});
  request.show().then(
    response => { state.show = "resolved"; response.complete("fail"); },
    error => { state.show = state.show || `${error.name}: ${error.message}`; });
  setTimeout(() => {
    if (state.show) return;
    state.show = "pending";
    request.abort().then(() => { state.abort = "aborted"; },
                         error => { state.abort = `${error.name}: ${error.message}`; });
  }, 3000);
});
</script>
"""


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split("?", 1)[0] != "/checkout":
            self.send_error(404)
            return
        body = CHECKOUT.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        return


def probe_cases(port):
    page = f"http://127.0.0.1:{port}/checkout"
    return [
        {"name": name, "url": page, "script": "true", "click": True,
         "renderSurface": name == "shown", "settleSeconds": 1, "waitSeconds": 5}
        for name in ("hidden", "shown")
    ]


def page_state(case):
    page = (case or {}).get("page")
    return page if isinstance(page, dict) else {}


def sheet_opened(case):
    """A shown page's trusted click opened a payment sheet window and was not refused."""
    state = page_state(case)
    return (state.get("trusted") is True and BACKGROUND_TAB not in str(state.get("show"))
            and bool((case or {}).get("surfaces")))


def background_refused(case):
    """A hidden page is still refused as a background tab and opens no window."""
    state = page_state(case)
    return (state.get("trusted") is True and BACKGROUND_TAB in str(state.get("show"))
            and not (case or {}).get("surfaces"))


def verdict(report):
    cases = {case.get("name"): case for case in (report or {}).get("cases", [])}
    checks = {
        "sheetOpened": sheet_opened(cases.get("shown")),
        "backgroundRefused": background_refused(cases.get("hidden")),
        "allWindowsHidden": (report or {}).get("allWindowsHidden") is True,
    }
    return checks, all(checks.values())


def run_locale(executable, framework, port, locale):
    with tempfile.TemporaryDirectory(prefix="arcusis-engine-probe-") as temporary:
        root = Path(temporary)
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        home = root / "home"
        home.mkdir()
        cases = root / "cases.json"
        cases.write_text(json.dumps(probe_cases(port)))
        report = root / "report.json"
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           SHAAR_ENGINE_TESTING="1", SHAAR_MOCK_KEYCHAIN="1")
        command = [str(executable), "--probe-payments", "--probe-framework", str(framework),
                   "--probe-output", str(report), "--probe-data-dir", str(root),
                   "--probe-cases", str(cases), "-AppleLanguages", f"({locale})"]
        try:
            process = subprocess.run(command, env=environment, capture_output=True, text=True,
                                     timeout=150, check=False)
            exit_code, stderr = process.returncode, process.stderr
        except subprocess.TimeoutExpired as error:
            exit_code = None
            stderr = error.stderr.decode(errors="replace") if isinstance(error.stderr, bytes) \
                else (error.stderr or "")
        evidence = json.loads(report.read_text()) if report.is_file() else None
    checks, passed = verdict(evidence)
    return {"locale": locale, "exitCode": exit_code, "checks": checks, "report": evidence,
            "stderrTail": stderr[-2000:], "passed": exit_code == 0 and passed}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar Verification.app")
    parser.add_argument("--receipt", type=receipt_output_path,
                        default=ROOT / "build/payment-request/receipt.json")
    parser.add_argument("--locales", nargs="+", choices=LOCALES, default=list(LOCALES))
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    framework = options.app / "Contents/Frameworks/Chromium Framework.framework"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    before = crash_names()
    runs = []
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        for locale in options.locales:
            run = run_locale(executable, framework, server.server_port, locale)
            runs.append(run)
            shown = page_state(next((case for case in (run["report"] or {}).get("cases", [])
                                     if case.get("name") == "shown"), None))
            print(f"{locale}: {'pass' if run['passed'] else 'FAIL'} exit={run['exitCode']}"
                  f" checks={run['checks']} show={shown.get('show')!r}", flush=True)
        server.shutdown()
    crashes = sorted(crash_names() - before)
    receipt = {
        "verificationExecutable": str(executable),
        "runs": runs,
        "crashReports": crashes,
        "passed": bool(runs) and all(run["passed"] for run in runs) and not crashes,
    }
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
    print(json.dumps({"passed": receipt["passed"], "crashReports": crashes}, indent=2))
    if not receipt["passed"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
