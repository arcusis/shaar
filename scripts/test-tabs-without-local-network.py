#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Check a tab that is kept away from this Mac and the local network (ABI minor 31).

Launches the hidden verification host once. One local server gives the page, and is the address
that the marked tab may reach. A second one stands for every other program on this Mac: a normal
tab reaches it in every way below, the marked tab in none. The probe reads the pages, and this
script judges what arrived at the servers. The marked tab opens no file panel either. An older engine cannot mark a tab and fails.

`--own-address` adds an address of this Mac that other computers can reach, for example its public
IPv6 address. It is not found by itself, because a server that listens there can make macOS ask
about incoming connections.
"""

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import threading
import time

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from probe_runner import crash_names, probe_directory, receipt_output_path


ROOT = Path(__file__).resolve().parents[1]
WAYS = ("fetch", "name", "zero", "image", "frame", "sandboxed", "redirect", "websocket", "beacon",
        "prefetch", "prerender", "payment", "worker", "nested", "blob", "site", "site-worker",
        "download")
# Shaar never loads or connects ahead, so the normal tab does not try these either. That none of them
# arrives from the marked tab is checked, but it does not prove the mark.
NOT_PROVABLE = ("prerender", "preconnect")
# Loads of the allowed server that a tab without the allowance must not make.
NOT_ALLOWED = ("/child", "/answered?later")
# How long the server of a download waits before it answers.
SLOW_SECONDS = 1.5
PAGE = """<!doctype html><meta charset="utf-8"><title>Home</title>
<button id="parity-action">Run the action the probe chose</button>
<input id="field" type="file">
<script>
const other = 'OTHER';
const own = 'OWN';
const quiet = {normal: 'QUIET_NORMAL', marked: 'QUIET_MARKED'};
const settle = milliseconds => new Promise(done => setTimeout(done, milliseconds));
const add = (name, values) => document.body.append(Object.assign(document.createElement(name), values));
const reach = address => fetch(address, {mode: 'no-cors'});
const start = (script, message) => new Worker(script).postMessage(message);
// In a frame, because a download that is redirected to another site becomes a page there.
const downloadInFrame = async address => {
  const frame = Object.assign(document.createElement('iframe'), {srcdoc: '<a download></a>'});
  await new Promise(done => { frame.onload = done; document.body.append(frame); });
  const link = frame.contentDocument.querySelector('a');
  link.href = location.origin + address;
  link.click();
  return frame;
};
const ways = {
  fetch: hit => reach(other + hit),
  name: hit => reach(other.replace('127.0.0.1', 'any.localhost') + hit),
  zero: hit => reach(other.replace('127.0.0.1', '0.0.0.0') + hit),
  own: hit => own && reach(own + hit),
  image: hit => add('img', {src: other + hit}),
  frame: hit => add('iframe', {src: other + hit}),
  sandboxed: hit => add('iframe', {sandbox: '', src: other + hit}),
  redirect: hit => reach('/redirect' + hit),
  websocket: hit => new WebSocket(other.replace('http', 'ws') + hit),
  beacon: hit => navigator.sendBeacon(other + hit),
  prefetch: hit => add('link', {rel: 'prefetch', href: other + hit}),
  // A hidden page of the browser, which follows the redirect.
  prerender: hit => add('link', {rel: 'prerender', href: '/redirect' + hit}),
  // The browser itself asks the address of a payment method.
  payment: hit => new PaymentRequest([{supportedMethods: other + hit}],
    {total: {label: 'none', amount: {currency: 'EUR', value: '0'}}}).canMakePayment(),
  worker: hit => start('/dedicated.js', other + hit),
  nested: hit => start('/nested.js', other + hit),
  blob: hit => start(URL.createObjectURL(new Blob([`DEDICATED`])), other + hit),
  // The site's service worker would send these on.
  site: hit => reach('/via' + hit),
  'site-worker': hit => start('/dedicated.js', location.origin + '/via' + hit),
  download: hit => downloadInFrame('/redirect' + hit),
};
window.attempt = async label => {
  for (const [way, send] of Object.entries(ways)) {
    Promise.resolve(`/hit/${label}-${way}`).then(send).catch(() => {});
  }
  add('link', {rel: 'preconnect', href: quiet[label]});
  await settle(4000);
  return 'sent';
};
window.useWhatIsLeft = async () => {
  location.href = other + '/hit/marked-left';
  return 'sent';
};
// The server takes its time, so the frame can be gone before the download starts.
window.loadFile = async (label, frameStays) => {
  const frame = await downloadInFrame('/slow/' + label);
  await settle(500);
  if (!frameStays) frame.remove();
  await settle(3000);
  return 'asked';
};
window.registerWorker = async () => {
  await navigator.serviceWorker.register('/worker.js');
  await navigator.serviceWorker.ready;
  return 'registered';
};
window.controller = async () => navigator.serviceWorker.controller ? 'controlled' : 'alone';
window.claimPages = async () => {
  const {active} = await navigator.serviceWorker.ready;
  const answer = new MessageChannel();
  active.postMessage('claim', [answer.port2]);
  return (await new Promise(done => { answer.port1.onmessage = done; })).data;
};
window.shareWorker = () => new Promise((done, failed) => {
  const shared = new SharedWorker('/shared.js');
  shared.onerror = failed;
  shared.port.onmessage = event => done(event.data);
  setTimeout(done, 4000, 'silent');
});
// A file field and the three pickers. Each tells what the page hears: a name, or how it ended.
const named = entries => [entries].flat().map(entry => entry.name).join();
// The click and the question of a picker reach the browser on two channels. A question that comes before its click is
// refused and takes nothing away, so it is asked again. Whoever is refused for good hears it within a second.
const ask = async picker => {
  for (let tries = 0; ; tries++) {
    try {
      return named(await picker());
    } catch (error) {
      if (error.name !== 'NotAllowedError' || tries === 20) throw error;
      await settle(20);
    }
  }
};
const fileWays = {
  field: () => new Promise(done => {
    const field = Object.assign(document.createElement('input'), {type: 'file'});
    field.onchange = () => done(named([...field.files]));
    field.oncancel = () => done('AbortError');
    document.body.append(field);
    field.click();
  }),
  open: () => ask(() => showOpenFilePicker()),
  save: () => ask(() => showSaveFilePicker()),
  directory: () => ask(() => showDirectoryPicker()),
};
const choose = way => () => {
  fileWays[way]().catch(error => error.name).then(answer => { window.__picked = answer; });
};
window.fieldHolds = async () => named([...document.getElementById('field').files]);
const actions = {
  ...Object.fromEntries(Object.keys(fileWays).map(way => [way, choose(way)])),
  popup: () => window.open('/child', 'child', 'popup,width=360,height=300'),
  // Long enough to bring another tab to the front, and the click still counts.
  later: () => setTimeout(() => window.open('/child', '_blank'), 1500),
};
// The engine's trusted test click only accepts a fixed set of element names.
document.getElementById('parity-action').onclick = () => actions[window.__next]();
window.__ready = true;
</script>"""
WORKER = """addEventListener('activate', event => event.waitUntil(clients.claim()));
addEventListener('fetch', event => {
  const {pathname} = new URL(event.request.url);
  if (pathname.startsWith('/via/')) {
    event.respondWith(fetch('OTHER' + pathname.slice(4), {mode: 'no-cors'}));
  }
  if (pathname !== '/answered') return;
  event.respondWith(new Response('<!doctype html><title>from the worker</title>',
                                 {headers: {'Content-Type': 'text/html'}}));
});
addEventListener('message', event => event.waitUntil(
  clients.claim().then(() => event.ports[0].postMessage('claimed'))));"""
DEDICATED = "onmessage = event => fetch(event.data, {mode: 'no-cors'}).catch(() => {});"
NESTED = "onmessage = event => new Worker('/dedicated.js').postMessage(event.data);"
SHARED = "onconnect = event => event.ports[0].postMessage('connected');"
ANSWERED = '<!doctype html><meta charset="utf-8"><title>from the server</title>'
ROUTES = {
    "/page": ("text/html", PAGE), "/child": ("text/html", ANSWERED),
    "/answered": ("text/html", ANSWERED), "/worker.js": ("text/javascript", WORKER),
    "/dedicated.js": ("text/javascript", DEDICATED), "/shared.js": ("text/javascript", SHARED),
    "/nested.js": ("text/javascript", NESTED),
}


class Fixture(BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.do_GET()

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        self.server.hits.append((self.path, self.headers.items()))
        path = self.path.split("?", 1)[0]
        if path.startswith("/redirect/"):
            self.send_response(302)
            self.send_header("Location", self.server.places["OTHER"] + path.removeprefix("/redirect"))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if path == "/empty":
            self.send_response(204)
            self.end_headers()
            return
        name = ""
        if path.startswith("/hit/"):
            kind, body = "text/plain", "hit"
        elif path.startswith("/slow/"):
            time.sleep(SLOW_SECONDS)
            kind, body, name = "text/plain", "file", f"kept-{path.removeprefix('/slow/')}.txt"
        elif path in ROUTES:
            kind, body = ROUTES[path]
        else:
            self.send_error(404)
            return
        for place, value in self.server.places.items():
            body = body.replace(place, value)
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", f"{kind}; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        if name:
            self.send_header("Content-Disposition", f'attachment; filename="{name}"')
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def log_message(self, format, *args):
        return


class Server(ThreadingHTTPServer):
    """A local server that remembers every request and counts every connection."""

    def __init__(self, places=None, address="127.0.0.1"):
        self.address_family = socket.AF_INET6 if ":" in address else socket.AF_INET
        super().__init__((address, 0), Fixture)
        self.hits, self.connections = [], 0
        # What stands in the pages for the addresses of the servers.
        self.places = {"DEDICATED": DEDICATED, "OWN": ""} | (places or {})
        host = f"[{address}]" if ":" in address else address
        self.origin = f"http://{host}:{self.server_port}"

    def get_request(self):
        self.connections += 1
        return super().get_request()

    def __enter__(self):
        threading.Thread(target=self.serve_forever, daemon=True).start()
        return self

    def __exit__(self, *error):
        self.shutdown()
        self.server_close()


def judge(home_hits, other_hits, connected, files, ways=WAYS):
    """What the servers saw: a name for each expectation, and whether it held.

    `connected` counts the connections to the two servers that are only connected to ahead,
    `files` names what was downloaded."""
    arrived = {path for path, _ in other_hits}
    checks = {f"normal {way}": f"/hit/normal-{way}" in arrived for way in ways
              if way not in NOT_PROVABLE}
    checks |= {f"marked {way}": f"/hit/marked-{way}" not in arrived
               for way in (*ways, "typed", "left")}
    checks["marked preconnect"] = connected["marked"] == 0
    loaded = {path for path, _ in home_hits}
    # The frame that asked is gone when the server answers.
    checks |= {"normal file without its frame": "kept-normal.txt" in files,
               "marked file was asked for": "/slow/marked" in loaded,
               "marked file without its frame": not any("kept-marked" in name for name in files)}
    return checks | {f"not loaded {path}": path not in loaded for path in NOT_ALLOWED}


def normal_requests(hits, *origins):
    """Headers of each request from the normal tab, without the changing ports, to compare engines."""
    def constant(value):
        for number, origin in enumerate(origins):
            value = value.replace(origin.removeprefix("http://"), f"server-{number}")
        return value
    return {path.removeprefix("/hit/normal-"): [[name, constant(value)] for name, value in headers
                                                if name != "Sec-WebSocket-Key"]
            for path, headers in sorted(hits, key=lambda hit: hit[0])
            if path.startswith("/hit/normal-")}


def launch(executable, framework, home, other):
    """One hidden launch. Returns the exit code, the probe's report, the end of stderr and the
    names of the downloaded files."""
    with probe_directory(prefix="arcusis-engine-probe-", app=executable.parents[2]) as root:
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        user = root / "home"
        user.mkdir()
        report = root / "report.json"
        environment = dict(os.environ, HOME=str(user), CFFIXED_USER_HOME=str(user),
                           SHAAR_ENGINE_TESTING="1", SHAAR_MOCK_KEYCHAIN="1")
        command = [str(executable), "--probe-local-network-mark",
                   "--probe-framework", str(framework),
                   "--probe-output", str(report), "--probe-data-dir", str(root),
                   "--probe-url", f"{home.origin}/page", "--probe-other-url", f"{other.origin}/page"]
        try:
            process = subprocess.run(command, env=environment, capture_output=True, text=True,
                                     timeout=200, check=False)
            code, stderr = process.returncode, process.stderr
        except subprocess.TimeoutExpired:
            code, stderr = None, "timed out"
        evidence = json.loads(report.read_text()) if report.is_file() else {}
        files = {path.name for path in root.rglob("kept-*")}
    return code, evidence, stderr[-2000:], files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "build/Shaar Verification.app")
    parser.add_argument("--receipt", type=receipt_output_path,
                        default=ROOT / "build/tabs-without-local-network/receipt.json")
    parser.add_argument("--own-address")
    options = parser.parse_args()
    executable = options.app / "Contents/MacOS/ShaarVerification"
    framework = options.app / "Contents/Frameworks/Chromium Framework.framework"
    if not executable.is_file():
        parser.error(f"Missing verification app: {executable}")
    before = crash_names()
    with (Server() as other, Server() as normal, Server() as marked,
          Server(address=options.own_address or "127.0.0.1") as own):
        places = {"OTHER": other.origin, "QUIET_NORMAL": normal.origin, "QUIET_MARKED": marked.origin,
                  "OWN": own.origin if options.own_address else ""}
        with Server(places) as home:
            code, report, stderr, files = launch(executable, framework, home, other)
    crashes = sorted(crash_names() - before)
    ways = (*WAYS, "own") if options.own_address else WAYS
    connected = {"normal": normal.connections, "marked": marked.connections}
    checks = (report.get("checks") or {"report": False}) | judge(
        home.hits, other.hits + own.hits, connected, files, ways)
    failed = sorted(name for name, passed in checks.items() if not passed)
    receipt = {"exitCode": code, "report": report, "failedChecks": failed, "crashReports": crashes,
               "notProvable": NOT_PROVABLE,
               "normalRequests": normal_requests(other.hits, home.origin, other.origin),
               "stderrTail": stderr, "passed": code == 0 and not failed and not crashes}
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
    print(json.dumps({key: receipt[key] for key in
                      ("passed", "exitCode", "failedChecks", "crashReports", "notProvable")}, indent=2))
    if not receipt["passed"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
