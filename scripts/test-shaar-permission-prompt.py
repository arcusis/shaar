#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Hidden website permission probe for Shaar Verification.app.

Camera and microphone must show Shaar's sheet, allow a combined getUserMedia
request, and deny the same request from a distinct origin. Geolocation,
notifications, MIDI, and protocol-handler registration use loopback pages.
Launch through shaar-heavy.
"""

import argparse
import errno
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import time

CRASHES = Path.home() / "Library/Logs/DiagnosticReports"
BUTTON = (
    '<button id="plain" style="position:fixed;left:8px;top:8px;'
    'width:180px;height:48px">Run</button>'
)
SCRIPT_HEAD = """
function finish(result) { window.parityResult = result; }
function fail(error) {
  finish({
    outcome: 'rejected',
    name: error && error.name ? error.name : 'Error',
    message: error && error.message ? String(error.message) : String(error)
  });
}
"""
MEDIA_REQUEST = """
      document.getElementById('plain').onclick = () => {
        navigator.mediaDevices.getUserMedia({audio:true, video:true}).then(stream => {
          const audio = stream.getAudioTracks().length;
          const video = stream.getVideoTracks().length;
          stream.getTracks().forEach(track => track.stop());
          finish({outcome:'resolved', audio, video});
        }).catch(fail);
      };
    """
PAGES = {
    "media-allow": MEDIA_REQUEST,
    "media-deny": MEDIA_REQUEST,
    "geolocation": """
      document.getElementById('plain').onclick = () => {
        navigator.geolocation.getCurrentPosition(
          position => finish({outcome:'resolved', latitude:position.coords.latitude}),
          error => finish({outcome:'rejected', code:error.code, message:error.message}),
          {timeout:4000, maximumAge:0});
      };
    """,
    "notifications": """
      document.getElementById('plain').onclick = () => {
        Notification.requestPermission().then(state => finish({outcome:'resolved', state})).catch(fail);
      };
    """,
    "midi": """
      document.getElementById('plain').onclick = () => {
        if (!navigator.requestMIDIAccess) { finish({outcome:'missing'}); return; }
        navigator.requestMIDIAccess({sysex:false})
          .then(access => finish({outcome:'resolved', inputs:access.inputs.size})).catch(fail);
      };
    """,
    "protocol": """
      document.getElementById('plain').onclick = () => {
        try {
          navigator.registerProtocolHandler('web+shaarparity', location.origin + '/handled?u=%s');
          finish({outcome:'registered'});
        } catch (error) { fail(error); }
      };
    """,
    "mailto": """
      document.getElementById('plain').onclick = () => {
        try {
          navigator.registerProtocolHandler('mailto', location.origin + '/handled?u=%s');
          finish({outcome:'registered'});
        } catch (error) { fail(error); }
      };
    """,
    "handled": "finish({outcome:'handled', href:location.href});",
}


def page(title, body, script):
    return (
        "<!doctype html><meta charset=utf-8>"
        f"<title>{title}</title>{body}<script>{SCRIPT_HEAD}{script}</script>"
    )


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        route = self.path.split("?", 1)[0].strip("/")
        script = PAGES.get(route)
        if script is None:
            self.send_error(404)
            return
        body = "" if route == "handled" else BUTTON
        data = page(route, body, script).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_args):
        return


def dishonest_protocol(checks):
    for check in checks:
        if check.get("name") not in {"protocol", "mailto"} or not check.get("prompted"):
            continue
        kinds = set(check.get("kinds") or [])
        if "protocolHandler" not in kinds:
            return True
        if check.get("externalScheme"):
            return True
        handled = str(check.get("handledURL") or "")
        if handled.startswith("web+"):
            return True
    return False


def registered_protocol_handlers(data_root: Path):
    """Read the handlers each profile persisted, to tell a lost grant from a routing miss.

    `default` is false when Chromium kept the grant but stopped routing links to it.
    """
    handlers = []
    for path in sorted(data_root.rglob("Preferences")):
        if path.is_symlink() or not path.is_file():
            continue
        try:
            root = json.loads(path.read_text())
        except (OSError, json.JSONDecodeError):
            continue
        custom = root.get("custom_handlers") if isinstance(root, dict) else None
        entries = custom.get("registered_protocol_handlers") if isinstance(custom, dict) else None
        for entry in entries if isinstance(entries, list) else []:
            if isinstance(entry, dict):
                handlers.append({
                    "profile": str(path.parent.relative_to(data_root)),
                    "protocol": str(entry.get("protocol", "")),
                    "url": str(entry.get("url", "")),
                    "default": entry.get("default") is True,
                })
    return handlers


def crash_names():
    if not CRASHES.is_dir():
        return set()
    return {item.name for item in CRASHES.iterdir() if "Shaar" in item.name or "shaar" in item.name}


def evidence_directory(value: str) -> Path:
    path = Path(value)
    if path.is_symlink():
        raise argparse.ArgumentTypeError(f"evidence directory must not be a symlink: {path}")
    if path.parent.is_symlink():
        raise argparse.ArgumentTypeError(
            f"evidence directory parent must not be a symlink: {path.parent}")
    return path


def remove_probe_root(path: Path, *, attempts: int = 40, delay: float = 0.05) -> None:
    """Retry transient ENOTEMPTY races while Chromium helper processes finish writes."""
    for attempt in range(attempts):
        try:
            shutil.rmtree(path)
            return
        except FileNotFoundError:
            return
        except OSError as error:
            if error.errno not in {errno.ENOTEMPTY, errno.EEXIST, errno.EBUSY}:
                raise
            if attempt + 1 == attempts:
                raise
            time.sleep(delay)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--evidence", required=True, type=evidence_directory)
    options = parser.parse_args()
    app = options.app.resolve()
    evidence = options.evidence.resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    before = crash_names()
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        root = Path(tempfile.mkdtemp(prefix="shaar-permission-"))
        try:
            data = root / "arcusis-engine-probe-permission"
            data.mkdir(mode=0o700)
            marker = data / ".arcusis-probe"
            marker.write_text("arcusis-engine-probe-v1\n")
            marker.chmod(0o600)
            home = root / "home"
            home.mkdir()
            report = root / "report.json"
            framework = app / "Contents/Frameworks/Chromium Framework.framework"
            command = [
                str(app / "Contents/MacOS/ShaarVerification"),
                "--probe-website-permission",
                "--probe-framework", str(framework),
                "--probe-output", str(report),
                "--probe-data-dir", str(data),
                "--probe-fixture-url", f"http://127.0.0.1:{server.server_port}/",
            ]
            if os.environ.get("SHAAR_V02_PROOF_LOCALE") == "he":
                command.extend(["-AppleLanguages", "(he)"])
            environment = dict(
                os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                SHAAR_ENGINE_TESTING="1", RUNNER_TEMP=str(root))
            try:
                process = subprocess.run(
                    command, env=environment, capture_output=True, text=True,
                    timeout=150, check=False)
            except subprocess.TimeoutExpired as error:
                print(json.dumps({"timeout": True, "stderr": str(error)[-2000:]}))
                raise SystemExit(1)
            if report.exists():
                shutil.copyfile(report, evidence / "report.json")
            for image in root.glob("*.png"):
                shutil.copyfile(image, evidence / image.name)
            (evidence / "stderr.txt").write_text(process.stderr[-8000:])
            payload = json.loads(report.read_text()) if report.exists() else {}
            handlers = registered_protocol_handlers(data)
            new_crashes = sorted(crash_names() - before)
            prompted = set(payload.get("prompts") or [])
            required = {"geolocation", "notifications", "midi", "protocol"}
            remembered = set(payload.get("rememberedPermissions") or [])
            required_remembered = {"geolocation", "notifications", "midi"}
            missing_prompts = required - prompted
            missing_remembered = required_remembered - remembered
            summary = {
                "exitCode": process.returncode,
                "passed": payload.get("passed"),
                "mediaPrompted": payload.get("mediaPrompted"),
                "mediaAllowPrompted": payload.get("mediaAllowPrompted"),
                "mediaDenyPrompted": payload.get("mediaDenyPrompted"),
                "mediaTracks": payload.get("mediaTracks"),
                "mediaDenied": payload.get("mediaDenied"),
                "allWindowsHidden": payload.get("allWindowsHidden"),
                "prompts": sorted(prompted),
                "missingPrompts": sorted(missing_prompts),
                "rememberedPermissions": sorted(remembered),
                "missingRememberedPermissions": sorted(missing_remembered),
                "verdictFailed": (
                    payload.get("passed") is not True or missing_prompts != set()
                    or missing_remembered != set()
                    or payload.get("mediaPrompted") is not True
                    or payload.get("mediaTracks") is not True
                    or payload.get("mediaDenied") is not True),
                "openedProtocols": sorted(payload.get("openedProtocols") or []),
                "handlerLinks": payload.get("handlerLinks") or [],
                "registeredProtocolHandlers": handlers,
                "unexpectedSurfaces": payload.get("unexpectedSurfaces") or [],
                "newCrashes": new_crashes,
                "error": payload.get("error", ""),
            }
            print(json.dumps(summary, indent=2))
            completed = (
                process.returncode in (0, 1) and not new_crashes
                and payload.get("mediaPrompted") and payload.get("mediaTracks")
                and payload.get("mediaDenied")
                and payload.get("allWindowsHidden")
                and not payload.get("unexpectedSurfaces")
                and not payload.get("error") and payload.get("passed") is True
                and not missing_prompts and not missing_remembered)
            opened_protocols = set(payload.get("openedProtocols") or [])
            # Chromium auto-allows mailto to the system handler before Shaar's
            # custom protocol consent delegate; only web+shaarparity is evidence
            # for the permission prompt exercised here.
            expected_protocols = {"web+shaarparity"}
            if not completed:
                raise SystemExit(1)
            if dishonest_protocol(payload.get("checks") or []):
                raise SystemExit(1)
            if expected_protocols - opened_protocols:
                raise SystemExit(2)
        finally:
            remove_probe_root(root)
            server.shutdown()
            thread.join(timeout=5)


if __name__ == "__main__":
    main()
