#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Website fullscreen in the hidden verification bundle (#3955, #3961, #4094).

Five launches:

- dom: a nested player and video enter and leave fullscreen through the page and the host.
- transition: an unmuted playing video asks for fullscreen, and the window repeats the reports that
  a real one gave: covered and on another Space during the macOS animation, and still covered for
  14 ms, or for a second, after macOS has announced its end. The page must stay fullscreen. A later
  departure that lasts must still open picture-in-picture and keep it open, which shows that the
  video could have been taken out of fullscreen. Covers a player div, a video element and a player
  in a cross-origin iframe.
- window: the same, with the page in a fullscreen window of its own. The page must also keep its
  document, be visible there, and return to a browser window that did not change. Turning to the
  browser window brings a playing page back without picture-in-picture.
- mini: the same as window, from a Mini window.
- private: a private window. Its page stays in its own window wherever the user turns, returns, and
  closing the private window closes that window too. The app starts this fullscreen, because the
  engine lets no test act as the user in a private page.

The window state and the native transition are simulated from one trace. Another display or Mac can
report something else, so a fix is only proven by a real window.
"""

import argparse
from functools import partial
import hashlib
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import time
from urllib.parse import parse_qs, urlparse

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from engine_fixture import Fixture
from probe_runner import (
    crash_names, probe_directory, read_report, receipt_output_path, verification_app_path,
)


ROOT = Path(__file__).resolve().parents[1]
PLAYERS = ("div", "video", "iframe")
DEPARTURES = ("covered", "otherSpace")
CLEAN_QUIT = "clean quit closes the normal window and engine client"
# The engine gives its hidden view focus for a trusted click on this path only, and only when the
# fullscreen environment variable is set. Chromium refuses fullscreen to a view without focus.
PAGE_PATH = "/account/fullscreen"

DOM_PAGE = b"""<!DOCTYPE html><html data-arcusis-fixture="v1"><meta charset="utf-8">
<title>Fullscreen fixture</title>
<main><section id="player">
<button id="parity-action" type="button">Enter full screen</button>
<video id="video" width="320" height="180" muted playsinline>
</video></section></main>
<script>
let changes = 0, failure = '', pending = false;
document.addEventListener('fullscreenchange', () => { changes++; });
document.addEventListener('fullscreenerror', () => { failure ||= 'error: fullscreenerror'; });
function track(promise) {
  pending = true;
  promise.catch(error => {
    failure = 'error: ' + error.name + ' ' + error.message +
      ' focused=' + document.hasFocus() + ' visible=' + !document.hidden +
      ' enabled=' + document.fullscreenEnabled + ' changes=' + changes;
  })
         .finally(() => { pending = false; });
}
window.fullscreenState = () => failure || (pending ? 'pending' :
  (document.fullscreenElement?.id || '') + '/' + changes);
document.getElementById('parity-action').onclick = event => {
  if (!event.isTrusted || !navigator.userActivation.isActive) {
    failure = 'error: missing trusted renderer activation';
    return;
  }
  const player = changes === 0 || changes === 4;
  track(document.getElementById(player ? 'player' : 'video').requestFullscreen());
};
window.leaveFullscreen = () => {
  if (!document.fullscreenElement) return 'not active';
  track(document.exitFullscreen());
  return 'exiting';
};
window.blockPageExit = () => {
  if (changes !== 6 || document.fullscreenElement?.id !== 'video' ||
      !document.getElementById('player').matches(':fullscreen')) return 'missing stack';
  document.exitFullscreen = () => {
    failure = 'error: host exit depended on page JavaScript';
    return Promise.reject(new Error(failure));
  };
  return 'stacked';
};
</script></html>"""

# An unmuted video with an audio track whose samples are all silent, so nothing can be heard even
# if the engine's testing mute regresses.
PLAYER = """<style>
body{margin:0}
#player{width:640px;height:360px;background:#000}
#player:fullscreen{width:100%;height:100%}
#video{width:100%;height:100%}
</style>
<div id="player"><video id="video" playsinline></video></div>
<script>
const player = document.getElementById('player'), video = document.getElementById('video');
let report = () => {};
document.addEventListener('fullscreenchange', () => {
  report(document.fullscreenElement ? 'enter' : 'exit');
});
video.addEventListener('enterpictureinpicture', () => report('pip-open'));
video.addEventListener('leavepictureinpicture', () => report('pip-close'));
const fail = error => report('error: ' + error.name + ' ' + error.message);
const actions = {
  start() {
    const canvas = document.createElement('canvas');
    canvas.width = 320; canvas.height = 180;
    const context = canvas.getContext('2d');
    let hue = 0;
    setInterval(() => {
      context.fillStyle = `hsl(${hue = (hue + 9) % 360} 60% 50%)`;
      context.fillRect(0, 0, 320, 180);
    }, 50);
    const audio = new AudioContext(), tone = audio.createOscillator(), gain = audio.createGain();
    const sink = audio.createMediaStreamDestination();
    gain.gain.value = 0;
    tone.connect(gain).connect(sink);
    tone.start();
    video.srcObject = new MediaStream([
      ...canvas.captureStream(20).getVideoTracks(), ...sink.stream.getAudioTracks()]);
    video.play().catch(fail);
  },
  enter(element) {
    (element === 'video' ? video : player).requestFullscreen().catch(fail);
  },
  stop() { video.pause(); },
};
</script>"""

EMBED_PAGE = f"""<!DOCTYPE html><meta charset="utf-8"><title>Embedded player</title>
{PLAYER}
<script>
report = event => parent.postMessage({{event}}, '*');
addEventListener('message', message => actions[message.data.action]?.('div'));
parent.postMessage({{ready: true}}, '*');
</script>"""


def transition_page(player: str, name: str, port: int) -> str:
    """The page for one case. Its button starts playback, then enters fullscreen."""
    if player == "iframe":
        # localhost is another site than 127.0.0.1, so the player runs in its own renderer.
        # Capability delegation carries the trusted click into it, as a page's own button does.
        origin = f"http://localhost:{port}"
        body = f"""<iframe id="embed" src="{origin}/embedded-player" width="640" height="360"
 allow="autoplay; fullscreen; picture-in-picture"></iframe>
<script>
const embed = document.getElementById('embed');
addEventListener('message', message => {{
  if (message.source !== embed.contentWindow) return;
  if (message.data.ready) state.ready = true;
  if (message.data.event) state.events.push(message.data.event);
}});
const act = action => embed.contentWindow.postMessage({{action}},
  {{targetOrigin: '{origin}', ...(action === 'enter' ? {{delegate: 'fullscreen'}} : {{}})}});
</script>"""
    else:
        body = f"""{PLAYER}
<script>
report = event => state.events.push(event);
const act = action => actions[action]('{player}');
state.ready = true;
</script>"""
    return f"""<!DOCTYPE html><html data-arcusis-fixture="v1"><meta charset="utf-8">
<title>Fullscreen transition</title>
<script>const state = {{case: {json.dumps(name)}, ready: false, events: []}};</script>
{body}
<button id="parity-action" type="button"
 style="position:fixed;left:8px;top:400px;width:160px;height:40px">Player</button>
<script>
let started = false;
document.getElementById('parity-action').onclick = event => {{
  if (!event.isTrusted) return;
  act(started ? 'enter' : 'start');
  started = true;
}};
window.stopPlayback = () => act('stop');
window.playerState = () => ({{...state, fullscreen: !!document.fullscreenElement,
  element: document.fullscreenElement?.id || '', visibility: document.visibilityState,
  document: performance.timeOrigin}});
</script></html>"""


class FullscreenFixture(Fixture):
    def do_GET(self):
        request = urlparse(self.path)
        query = {key: values[0] for key, values in parse_qs(request.query).items()}
        if request.path == "/embedded-player":
            self.page(EMBED_PAGE.encode())
        elif request.path == PAGE_PATH and query.get("player") in PLAYERS:
            self.page(transition_page(
                query["player"], query.get("case", ""), self.server.server_port).encode())
        elif request.path == PAGE_PATH:
            self.page(DOM_PAGE)
        else:
            super().do_GET()

    def page(self, body: bytes) -> None:
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


def dom_checks(report: dict) -> dict[str, bool]:
    return {
        "reportPassed": report.get("passed") is True
        and report.get("probeMode") == "fullscreen-only"
        and report.get("localFixturesPassed") is True,
        "allWindowsHidden": report.get("allWindowsHidden") is True,
        "cleanQuit": CLEAN_QUIT in report.get("checks", []),
    }


def case_checks(case: dict) -> dict[str, bool]:
    """Whether one page was able to lose its fullscreen to picture-in-picture, and kept it."""
    page = case.get("afterTransition") or {}
    departed = (case.get("afterDeparture") or {}).get("events") or []
    return {
        "videoEligible": case.get("eligible") is True,
        "fullscreenGranted": case.get("granted") is True,
        "nativeEntryRequested": case.get("transitioned") is True,
        "pageStaysFullscreen": page.get("fullscreen") is True and page.get("events") == ["enter"],
        "appStaysFullscreen": case.get("appFullscreen") is True
        and case.get("windowFullscreen") is True,
        "departureOpensPictureInPicture": case.get("departureOpensPictureInPicture") is True,
        "departureKeepsPictureInPicture": "pip-open" in departed and "pip-close" not in departed,
    }


def window_checks(case: dict) -> dict[str, bool]:
    """Whether the page went to its own window and came back without a trace."""
    stages = [case.get(stage) or {} for stage in ("beforeEntry", "afterTransition", "afterReturn")]
    documents = {stage.get("document") for stage in stages}
    return {
        "pageKeepsItsDocument": len(documents) == 1 and None not in documents,
        "pageIsVisibleInItsWindow": stages[1].get("visibility") == "visible",
        "browserWindowUntouched": case.get("browserWindowChanges") == [],
        "pageReturns": case.get("pageIsBack") is True and stages[2].get("fullscreen") is False,
    }


def return_checks(case: dict) -> dict[str, bool]:
    """Whether turning to the browser window brought the page back, with nothing floating."""
    before, after = case.get("beforeSwipe") or {}, case.get("afterSwipe") or {}
    return {
        "videoEligible": case.get("eligible") is True,
        "fullscreenBefore": case.get("transitioned") is True and before.get("fullscreen") is True,
        "nothingFloats": "events" in after and "pip-open" not in after["events"],
        "pageLeavesFullscreen": after.get("fullscreen") is False
        and case.get("appFullscreen") is False,
        "pageIsBack": case.get("returned") is True and case.get("pageIsBack") is True
        and after.get("visibility") == "visible",
        "pageKeepsItsDocument": before.get("document") is not None
        and before.get("document") == after.get("document"),
    }


def separate_window_checks(report: dict, mini: bool = False) -> dict[str, bool]:
    checks = transition_checks(report)
    checks["separateWindow"] = report.get("separateWindow") is True
    checks["expectedKindOfWindow"] = report.get("miniWindow") is mini
    for case in report.get("cases", []):
        for name, passed in window_checks(case).items():
            checks[f"{case.get('player')}/{case.get('departure')}/{name}"] = passed
    returns = {case.get("player"): case for case in report.get("returns", [])}
    for player in PLAYERS:
        for name, passed in return_checks(returns.get(player) or {}).items():
            checks[f"{player}/browserWindow/{name}"] = passed
    return checks


def private_window_checks(report: dict) -> dict[str, bool]:
    """Whether the view of a private page moves, stays, returns, and ends with its window."""
    case = (report.get("cases") or [{}])[0]
    closing = report.get("closing") or {}
    checks = {"completed": not report.get("error"),
              "privateWindow": report.get("privateWindow") is True,
              "noWindowOnScreen": report.get("onScreenWindows") == 0
              and report.get("orderedInWindows") == 0,
              **{f"page/{name}": passed for name, passed in window_checks(case).items()}}
    for name in ("transitioned", "pageIsInItsWindow", "staysWhileCovered", "staysAfterSwipe",
                 "placeholder"):
        checks[f"page/{name}"] = case.get(name) is True
    for name in ("transitioned", "pageIsInItsWindow", "closed", "pageWindowGone", "contextGone"):
        checks[f"closing/{name}"] = closing.get(name) is True
    return checks


def transition_checks(report: dict) -> dict[str, bool]:
    cases = {(case.get("player"), case.get("departure")): case
             for case in report.get("cases", [])}
    checks = {"completed": bool(cases) and not report.get("error"),
              "noWindowOnScreen": report.get("onScreenWindows") == 0
              and report.get("orderedInWindows") == 0}
    for player in PLAYERS:
        for departure in DEPARTURES:
            for name, passed in case_checks(cases.get((player, departure)) or {}).items():
                checks[f"{player}/{departure}/{name}"] = passed
    return checks


def launch(app: Path, framework_sha256: str, mode: list[str], timeout: int) -> dict:
    """Runs one launch in a disposable profile and returns its exit code and report."""
    with probe_directory(prefix="arcusis-engine-probe-", app=app) as root:
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        home = root / "home"
        home.mkdir()
        report = root / "report.json"
        command = [str(app / "Contents/MacOS/ShaarVerification"), "--probe-data-dir", str(root),
                   "--probe-output", str(report), *mode]
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           RUNNER_TEMP=str(root.parent), SHAAR_ENGINE_TESTING="1",
                           SHAAR_MOCK_KEYCHAIN="1",
                           SHAAR_FULLSCREEN_FRAMEWORK_SHA256=framework_sha256)
        started = time.monotonic()
        try:
            process = subprocess.run(command, env=environment, capture_output=True, text=True,
                                     timeout=timeout, check=False)
            exit_code, stderr = process.returncode, process.stderr
        except subprocess.TimeoutExpired as error:
            exit_code = None
            stderr = error.stderr.decode(errors="replace") if isinstance(error.stderr, bytes) \
                else (error.stderr or "")
        return {"exitCode": exit_code, "seconds": round(time.monotonic() - started, 1),
                "report": read_report(report), "stderrTail": stderr[-4000:]}


def file_sha256(path: Path) -> str:
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=verification_app_path,
                        default=ROOT / "build/Shaar Verification.app")
    parser.add_argument("--receipt", type=receipt_output_path,
                        default=ROOT / "build/fullscreen/receipt.json")
    options = parser.parse_args()
    app = options.app.resolve()
    framework = app / "Contents/Frameworks/Chromium Framework.framework"
    framework_sha256 = file_sha256(framework / "Chromium Framework")
    pin = read_report(app / "Contents/Resources/ChromiumEngine/pin.json")
    before = crash_names()
    launches = {}
    with ThreadingHTTPServer(("127.0.0.1", 0), FullscreenFixture) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{server.server_port}"
        transition = ["--probe-fullscreen-transition", "--probe-framework", str(framework),
                      "--probe-url", f"{base}{PAGE_PATH}"]
        for name, mode, timeout, verdict in (
            ("dom", ["--probe-fullscreen-only", "--probe-phase", "initial",
                     "--probe-url", f"{base}/account"], 190, dom_checks),
            ("transition", transition, 230, transition_checks),
            ("window", [*transition, "--probe-separate-window"], 230, separate_window_checks),
            ("mini", [*transition, "--probe-mini-window"], 230,
             partial(separate_window_checks, mini=True)),
            ("private", [*transition, "--probe-private-window"], 230, private_window_checks),
        ):
            result = launch(app, framework_sha256, mode, timeout)
            checks = verdict(result["report"])
            passed = result["exitCode"] == 0 and all(checks.values())
            launches[name] = {**result, "checks": checks, "passed": passed}
            failed = sorted(check for check, value in checks.items() if not value)
            print(f"{name}: {'pass' if passed else 'FAIL'} exit={result['exitCode']}"
                  f" {result['seconds']}s"
                  + (f" failed={failed} error={result['report'].get('error')}" if not passed
                     else ""), flush=True)
        server.shutdown()
    crashes = sorted(crash_names() - before)
    receipt = {
        "passed": all(item["passed"] for item in launches.values()) and not crashes,
        "releaseTag": pin.get("releaseTag"),
        "frameworkSHA256": framework_sha256,
        "windowStateSimulated": True,
        "launches": launches,
        "crashReports": crashes,
    }
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
    print(json.dumps({"passed": receipt["passed"], "crashReports": crashes}, indent=2))
    if not receipt["passed"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
