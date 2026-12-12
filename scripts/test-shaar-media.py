#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run the strict hidden media fixture against the locally staged Shaar engine."""

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import wave
from http.server import ThreadingHTTPServer

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from engine_fixture import Fixture
from probe_runner import receipt_output_path, verification_app_path


class MusicFixture(Fixture):
    """Owned loopback players only. Block PiP even if a video loses its attribute."""

    csp = ("default-src 'none'; frame-src 'self'; media-src blob:; "
           "script-src 'unsafe-inline'; connect-src 'self'")

    def end_headers(self):
        self.send_header("Permissions-Policy", "picture-in-picture=()")
        super().end_headers()

    def do_GET(self):
        if self.path in ("/account/music/players", "/account/music/preview"):
            page = Path(__file__).resolve().parents[1] / "Tests/Fixtures/Media/music.html"
            self.html(page.read_bytes(), csp=self.csp)
        elif self.path == "/music-preview":
            self.html(b"<!doctype html><video muted loop playsinline disablepictureinpicture></video>",
                      csp=self.csp)
        elif self.path == "/music.wav":
            # Signed 16-bit PCM silence. No sound even if a mute control regresses.
            data = io.BytesIO()
            with wave.open(data, "wb") as wav:
                wav.setparams((1, 2, 8000, 0, "NONE", "not compressed"))
                wav.writeframes(bytes(2 * 8000 * 120))
            body = data.getvalue()
            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            super().do_GET()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=verification_app_path)
    parser.add_argument("--receipt", required=True, type=receipt_output_path)
    parser.add_argument("--music-candidate", action="store_true",
                        help="Only check engine-58 music controls and blocked PiP")
    options = parser.parse_args()
    app = options.app.resolve()
    if options.music_candidate:
        pin = json.loads((app / "Contents/Resources/ChromiumEngine/pin.json").read_text())
        if pin.get("releaseTag") != "engine-157.0.8103.51-shaar.58":
            parser.error("Music controls require the engine-58 verification bundle")
        framework = app / "Contents/Frameworks/Chromium Framework.framework/Chromium Framework"
        digest = hashlib.sha256()
        with framework.open("rb") as binary:
            for chunk in iter(lambda: binary.read(1024 * 1024), b""):
                digest.update(chunk)
    handler = MusicFixture if options.music_candidate else Fixture
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        temporary = tempfile.mkdtemp(prefix="arcusis-engine-probe-")
        try:
            root = Path(temporary)
            marker = root / ".arcusis-probe"
            marker.write_text("arcusis-engine-probe-v1\n")
            marker.chmod(0o600)
            (root / "home").mkdir()
            report = root / "initial.json"
            fixture = f"http://127.0.0.1:{server.server_port}/account"
            if options.music_candidate:
                fixture += "/music"
            executable = app / "Contents/MacOS/ShaarVerification"
            command = [str(executable), "--probe-data-dir", str(root),
                       "--probe-url", fixture, "--probe-phase", "initial",
                       "--probe-output", str(report), "--probe-media-session-only"]
            environment = dict(os.environ, HOME=str(root / "home"),
                               CFFIXED_USER_HOME=str(root / "home"),
                               SHAAR_ENGINE_TESTING="1",
                               RUNNER_TEMP=str(root.parent if options.music_candidate else root))
            try:
                process = subprocess.run(command, env=environment, capture_output=True,
                                         text=True, timeout=180, check=False)
            except subprocess.TimeoutExpired as error:
                options.receipt.write_text(json.dumps({"timeout": True,
                                                       "stderr": str(error)}) + "\n")
                raise
            evidence = json.loads(report.read_text()) if report.exists() else None
            receipt = {"exitCode": process.returncode, "report": evidence,
                       "stderrTail": process.stderr[-4000:]}
            passed = not process.returncode and bool(evidence and evidence.get("passed"))
            if options.music_candidate:
                passed = (passed and evidence.get("fixtureStage") == "MusicSession"
                          and evidence.get("probeMode") == "media-session-only"
                          and evidence.get("localFixturesPassed") is True
                          and evidence.get("allWindowsHidden") is True
                          and "clean quit closes the normal window and engine client"
                          in evidence.get("checks", []))
                receipt.update(passed=passed, releaseTag=pin["releaseTag"],
                               frameworkSHA256=digest.hexdigest())
            options.receipt.parent.mkdir(parents=True, exist_ok=True)
            options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
            print(json.dumps({"exitCode": process.returncode,
                              "passed": passed,
                              "error": evidence.get("error") if evidence else "missing report"},
                             indent=2))
            if not passed:
                raise SystemExit(1)
        finally:
            shutil.rmtree(temporary, ignore_errors=True)
        server.shutdown()


if __name__ == "__main__":
    main()
