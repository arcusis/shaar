#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Check the windows a page opens: popup size (#3949) and Document Picture-in-Picture (#3947).

Launches the hidden verification host once against a loopback page. Needs an engine with ABI
minor 25; an older engine fails the size, position and picture-in-picture checks.
"""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import threading

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from probe_runner import crash_names, probe_directory, receipt_output_path


ROOT = Path(__file__).resolve().parents[1]
PAGE = """<!doctype html><meta charset="utf-8"><title>Opener</title>
<button id="parity-action">Run the action the probe chose</button>
<a id="link" target="_blank" href="/other">Link</a>
<p id="player">player</p>
<canvas id="canvas" width="64" height="36"></canvas><video id="video" muted autoplay></video>
<script>
const canvas = document.getElementById('canvas');
const paint = canvas.getContext('2d');
setInterval(() => {
  paint.fillStyle = `rgb(${Date.now() % 255}, 90, 160)`;
  paint.fillRect(0, 0, 64, 36);
}, 100);
document.getElementById('video').srcObject = canvas.captureStream(10);
window.__actions = {
  draft: () => window.open('/draft', 'draft', 'popup,width=460,height=520'),
  sized: () => window.open('/popup', 'sized', 'popup,width=360,height=600,left=200,top=150'),
  empty: () => {
    const child = window.open('', 'empty', 'width=480,height=400');
    child.location = '/popup';
  },
  tiny: () => window.open('/popup', 'tiny', 'popup,width=160,height=120'),
  huge: () => window.open('/popup', 'huge', 'popup,width=9000,height=9000'),
  unsized: () => window.open('/popup', 'unsized', 'popup'),
  link: () => document.getElementById('link').click(),
  pip: async () => {
    const pip = await documentPictureInPicture.requestWindow({width: 320, height: 200});
    pip.document.body.append(window.__player);
    pip.addEventListener('pagehide', () => document.body.append(window.__player));
    window.__pip = pip;
  },
  focus: () => window.focus(),
};
window.__player = document.getElementById('player');
// The engine's trusted test click only accepts a fixed set of element names.
document.getElementById('parity-action').onclick = () => window.__actions[window.__next]();
window.addEventListener('message', event => { window.__message = event.data; });
window.__ready = true;
</script>"""
POPUP = """<!doctype html><meta charset="utf-8"><title>Popup</title>
<script>window.opener.postMessage('from popup', location.origin);</script>"""
OTHER = '<!doctype html><meta charset="utf-8"><title>Other</title>'
DRAFT = """<!doctype html><meta charset="utf-8"><title>Draft</title>
<button id="parity-action">Write</button><textarea></textarea>
<script>
document.querySelector('button').onclick = () => {
  document.querySelector('textarea').value = 'draft';
  window.onbeforeunload = event => {
    for (const end = performance.now() + 4000; performance.now() < end;);
    event.preventDefault();
    event.returnValue = '';
  };
};
</script>"""
ROUTES = {"/page": PAGE, "/popup": POPUP, "/other": OTHER, "/draft": DRAFT}


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        page = ROUTES.get(self.path.split("?", 1)[0])
        if page is None:
            self.send_error(404)
            return
        body = page.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        return


def launch(executable, framework, port):
    """One hidden launch. Returns the exit code, the probe's report and the end of stderr."""
    with probe_directory(prefix="arcusis-engine-probe-", app=executable.parents[2]) as root:
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        home = root / "home"
        home.mkdir()
        report = root / "report.json"
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           SHAAR_ENGINE_TESTING="1", SHAAR_MOCK_KEYCHAIN="1")
        command = [str(executable), "--probe-popup-windows",
                   "--probe-framework", str(framework),
                   "--probe-output", str(report), "--probe-data-dir", str(root),
                   "--probe-url", f"http://127.0.0.1:{port}/page"]
        try:
            process = subprocess.run(command, env=environment, capture_output=True, text=True,
                                     timeout=200, check=False)
            code, stderr = process.returncode, process.stderr
        except subprocess.TimeoutExpired:
            code, stderr = None, "timed out"
        evidence = json.loads(report.read_text()) if report.is_file() else {}
    return code, evidence, stderr[-2000:]


def failed_checks(report):
    """Names of the checks that did not pass; a missing report fails as a whole."""
    checks = report.get("checks") or {"report": False}
    return sorted(name for name, passed in checks.items() if not passed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar Verification.app")
    parser.add_argument("--receipt", type=receipt_output_path,
                        default=ROOT / "build/popup-windows/receipt.json")
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    framework = options.app / "Contents/Frameworks/Chromium Framework.framework"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    before = crash_names()
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        code, report, stderr = launch(executable, framework, server.server_port)
        server.shutdown()
    crashes = sorted(crash_names() - before)
    failed = failed_checks(report)
    receipt = {"exitCode": code, "report": report, "failedChecks": failed,
               "crashReports": crashes, "stderrTail": stderr,
               "passed": code == 0 and not failed and not crashes}
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
    print(json.dumps({key: receipt[key] for key in
                      ("passed", "exitCode", "failedChecks", "crashReports")}, indent=2))
    if not receipt["passed"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
