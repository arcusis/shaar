#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Hidden proof that an installed extension auto-updates from its update server after a restart.

The first launch installs a signed 1.0 CRX and the update server answers "noupdate". The
second launch restarts the engine with the server offering 2.0; the engine's own startup
check must fetch, verify and install it. The server is loopback only and stands in for the
Chrome Web Store update service through --apps-gallery-update-url.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import zipfile

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from probe_runner import crash_names, probe_directory, receipt_output_path


EXTENSION_NAME = "Shaar extension update probe"
OLD_VERSION = "1.0"
NEW_VERSION = "2.0"
UPDATE_PATH = "/service/update2/json"
LAUNCH_TIMEOUT_SECONDS = 90
# The engine probe CI environment is standard library only, so the CRX key comes from the OpenSSL CLI.
OPENSSL = shutil.which("openssl") or "/usr/bin/openssl"


def protobuf_field(number: int, payload: bytes) -> bytes:
    """One length-delimited protobuf field; every CRX3 header field has this wire type."""
    key = (number << 3) | 2
    return varint(key) + varint(len(payload)) + payload


def varint(value: int) -> bytes:
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def openssl(*arguments: str, data: bytes | None = None) -> bytes:
    return subprocess.run([OPENSSL, *arguments], input=data, capture_output=True, check=True).stdout


def generate_key(path: Path) -> Path:
    """A fresh 2048-bit RSA developer key in PEM form."""
    openssl("genrsa", "-out", str(path), "2048")
    return path


def public_key_der(key: Path) -> bytes:
    """The key's SubjectPublicKeyInfo in DER, as a CRX3 proof carries it."""
    return openssl("rsa", "-in", str(key), "-pubout", "-outform", "DER")


def sign_sha256(key: Path, message: bytes) -> bytes:
    """RSASSA-PKCS1-v1_5 over SHA-256, the CRX3 developer-key signature."""
    return openssl("dgst", "-sha256", "-sign", str(key), data=message)


def extension_id(key: Path) -> str:
    digest = hashlib.sha256(public_key_der(key)).digest()[:16]
    return "".join(chr(ord("a") + int(char, 16)) for char in digest.hex())


def extension_zip(version: str) -> bytes:
    manifest = {"manifest_version": 3, "name": EXTENSION_NAME, "version": version}
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("manifest.json", json.dumps(manifest))
    return buffer.getvalue()


def build_crx3(key: Path, version: str) -> bytes:
    """A CRX3 signed only by the developer key, like a self-hosted or policy CRX."""
    archive = extension_zip(version)
    spki = public_key_der(key)
    signed_data = protobuf_field(1, hashlib.sha256(spki).digest()[:16])
    message = b"CRX3 SignedData\x00" + struct.pack("<I", len(signed_data)) + signed_data + archive
    signature = sign_sha256(key, message)
    proof = protobuf_field(1, spki) + protobuf_field(2, signature)
    header = protobuf_field(2, proof) + protobuf_field(10000, signed_data)
    return b"Cr24" + struct.pack("<II", 3, len(header)) + header + archive


def update_response(app_id: str, status: str, crx_url: str = "", crx: bytes = b"") -> bytes:
    """An update protocol 4.0 response for one app."""
    check: dict = {"status": status}
    if status == "ok":
        digest = hashlib.sha256(crx).hexdigest()
        check |= {
            "nextversion": NEW_VERSION,
            "pipelines": [{
                "pipeline_id": "full",
                "operations": [
                    {"type": "download", "urls": [{"url": crx_url}], "size": len(crx),
                     "out": {"sha256": digest}},
                    {"type": "crx3", "in": {"sha256": digest}},
                ],
            }],
        }
    body = {"response": {"protocol": "4.0", "apps": [
        {"appid": app_id, "status": "ok", "updatecheck": check}]}}
    return b")]}'\n" + json.dumps(body).encode()


def requested_apps(body: bytes) -> list[dict]:
    try:
        request = json.loads(body).get("request", {})
    except (UnicodeDecodeError, json.JSONDecodeError, AttributeError):
        return []
    apps = request.get("apps", request.get("app", []))
    return [
        {"appid": app.get("appid"), "version": app.get("version")}
        for app in apps if isinstance(app, dict)
    ]


class UpdateServer(ThreadingHTTPServer):
    def __init__(self, app_id: str, new_crx: bytes) -> None:
        super().__init__(("127.0.0.1", 0), UpdateHandler)
        self.app_id = app_id
        self.new_crx = new_crx
        self.offer_update = False
        self.events: list[dict] = []
        self.lock = threading.Lock()

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.server_port}"

    def record(self, event: dict) -> None:
        with self.lock:
            self.events.append(event | {"offered": self.offer_update})


class UpdateHandler(BaseHTTPRequestHandler):
    server: UpdateServer

    def do_GET(self) -> None:
        path = self.path.split("?", 1)[0]
        if path == "/":
            self.reply(200, "text/html; charset=utf-8",
                       b"<!doctype html><title>Extension update</title><p>update fixture</p>")
        elif path == "/crx/new.crx" and self.server.offer_update:
            self.server.record({"kind": "download", "path": path})
            self.reply(200, "application/x-chrome-extension", self.server.new_crx)
        else:
            # The fixture tab also asks for /favicon.ico; only updater paths are evidence.
            if path.startswith(("/service/", "/crx/")):
                self.server.record({"kind": "unexpected", "method": "GET", "path": path})
            self.send_error(404)

    def do_POST(self) -> None:
        path = self.path.split("?", 1)[0]
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(min(length, 1 << 20))
        if path != UPDATE_PATH:
            self.server.record({"kind": "unexpected", "method": "POST", "path": path})
            self.send_error(404)
            return
        apps = requested_apps(body)
        self.server.record({"kind": "updatecheck", "apps": apps})
        ours = any(app["appid"] == self.server.app_id for app in apps)
        if ours and self.server.offer_update:
            response = update_response(
                self.server.app_id, "ok", f"{self.server.base_url}/crx/new.crx",
                self.server.new_crx)
        else:
            response = update_response(self.server.app_id, "noupdate")
        self.reply(200, "application/json", response)

    def reply(self, status: int, content_type: str, body: bytes) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args: object) -> None:
        pass


def prepare_data_dir(root: Path, app_id: str, old_crx: Path) -> Path:
    data = root / "arcusis-engine-probe-extension-update"
    data.mkdir(mode=0o700)
    marker = data / ".arcusis-probe"
    marker.write_text("arcusis-engine-probe-v1\n")
    marker.chmod(0o600)
    # Chromium's per-user external extension source on macOS installs the old CRX.
    external = data / "Chromium" / "External Extensions"
    external.mkdir(parents=True)
    (external / f"{app_id}.json").write_text(json.dumps(
        {"external_crx": str(old_crx), "external_version": OLD_VERSION}))
    return data


# Chromium holds BEST_EFFORT tasks, including the updater's startup check, until startup
# completes. Startup completes when a visible tab loads; the probe's windows stay hidden,
# so end the wait after 5 seconds instead of the 3 minute failsafe.
STARTUP_SWITCH = "--enable-features=ImprovedStartupBestEffortDelay:StartupDelayFailsafeTimeout/5s"


def store_switches(server: UpdateServer) -> list[str]:
    """Point the engine's Web Store update URL at the loopback server."""
    return [f"--apps-gallery-update-url={server.base_url}/service/update2/crx"]


def launch(app: Path, root: Path, data: Path, server: UpdateServer, *, stage: str,
           expected: str, engine_log: Path | None) -> dict:
    report = root / f"{stage}.json"
    framework = app / "Contents/Frameworks/Chromium Framework.framework"
    command = [
        str(app / "Contents/MacOS/ShaarVerification"),
        "--probe-extension-update",
        "--probe-framework", str(framework),
        "--probe-output", str(report),
        "--probe-data-dir", str(data),
        "--probe-page-url", f"{server.base_url}/",
        "--probe-extension-id", server.app_id,
        "--probe-expected-version", expected,
    ]
    switches = [STARTUP_SWITCH, *store_switches(server)]
    if engine_log:
        switches += ["--enable-logging=stderr", "--vmodule=*update*=2,*extension_downloader*=2"]
    environment = dict(
        os.environ, HOME=str(root / "home"), CFFIXED_USER_HOME=str(root / "home"),
        SHAAR_ENGINE_TESTING="1", SHAAR_MOCK_KEYCHAIN="1", RUNNER_TEMP=str(root),
        SHAAR_ENGINE_TEST_SWITCHES=" ".join(switches))
    process = subprocess.run(
        command, env=environment, capture_output=True, text=True,
        timeout=LAUNCH_TIMEOUT_SECONDS, check=False)
    if engine_log:
        with engine_log.open("a") as log:
            log.write(f"===== {stage} =====\n{process.stderr}\n")
    result = json.loads(report.read_text()) if report.exists() else {}
    result["exitCode"] = process.returncode
    if process.returncode or not result.get("passed"):
        result["stderr"] = process.stderr[-2500:]
    return result


def update_checks(events: list[dict], app_id: str, version: str) -> list[dict]:
    return [
        event for event in events
        if event["kind"] == "updatecheck"
        and {"appid": app_id, "version": version} in event["apps"]
    ]


def verdict(installed: dict, updated: dict, events: list[dict], app_id: str,
            new_crashes: list[str]) -> list[str]:
    failures = []
    if not installed.get("passed"):
        failures.append(f"version {OLD_VERSION} was not installed")
    if not updated.get("passed"):
        failures.append(f"version {NEW_VERSION} was not installed after the restart")
    offered = [event for event in events if event["offered"]]
    if not update_checks(offered, app_id, OLD_VERSION):
        failures.append(f"the restarted engine never asked the update server about {OLD_VERSION}")
    if not any(event["kind"] == "download" for event in offered):
        failures.append("the restarted engine never downloaded the new CRX")
    if any(event["kind"] == "unexpected" for event in events):
        failures.append("the engine made an unexpected request to the update server")
    if not installed.get("allWindowsHidden") or not updated.get("allWindowsHidden"):
        failures.append("a window became visible")
    if new_crashes:
        failures.append(f"new crash reports: {', '.join(new_crashes)}")
    return failures


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--receipt", type=receipt_output_path)
    parser.add_argument("--engine-log", type=Path,
                        help="append the engine's updater log for each launch to this file")
    options = parser.parse_args()
    app = options.app.resolve()
    before = crash_names()
    with probe_directory(prefix="shaar-extension-update-", app=app) as root:
        (root / "home").mkdir()
        key = generate_key(root / "developer-key.pem")
        app_id = extension_id(key)
        old_crx = root / "old.crx"
        old_crx.write_bytes(build_crx3(key, OLD_VERSION))
        data = prepare_data_dir(root, app_id, old_crx)
        with UpdateServer(app_id, build_crx3(key, NEW_VERSION)) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            installed = launch(app, root, data, server, stage="install",
                               expected=OLD_VERSION, engine_log=options.engine_log)
            server.offer_update = True
            updated = launch(app, root, data, server, stage="update",
                             expected=NEW_VERSION, engine_log=options.engine_log)
            server.shutdown()
            events = list(server.events)
    new_crashes = sorted(crash_names() - before)
    failures = verdict(installed, updated, events, app_id, new_crashes)
    receipt = {
        "schemaVersion": 1,
        "passed": not failures,
        "failures": failures,
        "extensionId": app_id,
        "install": installed,
        "update": updated,
        "serverEvents": events,
        "newCrashes": new_crashes,
    }
    text = json.dumps(receipt, indent=2)
    if options.receipt:
        options.receipt.parent.mkdir(parents=True, exist_ok=True)
        options.receipt.write_text(text + "\n")
    if failures:
        raise SystemExit(text)
    print(text)


if __name__ == "__main__":
    main()
