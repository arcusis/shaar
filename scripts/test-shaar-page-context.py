#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Exercise page menu actions against one hidden Chromium tab and a disposable pasteboard."""

import argparse
import base64
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import threading

if str(Path(__file__).resolve().parent) not in sys.path:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
from engine_fixture import Fixture
from probe_runner import probe_directory, read_report, receipt_output_path, verification_app_path


PIXEL = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
)


class PageFixture(Fixture):
    def do_GET(self):
        if self.path == "/account/page-context":
            self.html(b"""<!doctype html><html data-arcusis-fixture="v1">
              <meta charset="utf-8"><title>Page menu</title>
              <p><span id="parity-action">Shaar [text]</span></p>
              <a href="/article?utm_source=demo&amp;id=3"><img id="image" width="60" height="60"
                src="/menu.png" alt="Selected pixel"></a>
              <p><input id="editor" value="editable"></p></html>""")
        elif self.path == "/menu.png":
            self.server.image_requests.append(self.path)
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(PIXEL)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(PIXEL)
        else:
            super().do_GET()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=verification_app_path)
    parser.add_argument("--receipt", required=True, type=receipt_output_path)
    options = parser.parse_args()
    executable = options.app.resolve() / "Contents/MacOS/ShaarVerification"
    pin = read_report(options.app / "Contents/Resources/ChromiumEngine/pin.json")
    tag = pin.get("releaseTag")
    native_tag = "engine-157.0.8103.51-shaar.61"
    if tag not in ("engine-157.0.8103.51-shaar.56", native_tag):
        parser.error("Page menu verification requires the .56 or .60 engine")
    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), PageFixture) as server, probe_directory(
        prefix="arcusis-engine-probe-"
    ) as root:
        server.image_requests = []
        threading.Thread(target=server.serve_forever, daemon=True).start()
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        home = root / "home"
        home.mkdir()
        report = root / "initial.json"
        command = [str(executable), "--probe-data-dir", str(root),
                   "--probe-url", f"http://127.0.0.1:{server.server_port}/account",
                   "--probe-phase", "initial", "--probe-output", str(report),
                   "--probe-page-context-only"]
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           SHAAR_ENGINE_TESTING="1", SHAAR_PAGE_MENU_PROBE="1", RUNNER_TEMP=str(root))
        try:
            result = subprocess.run(command, env=environment, capture_output=True,
                                    text=True, timeout=190, check=False)
        except subprocess.TimeoutExpired:
            options.receipt.write_text(json.dumps({"timeout": True}) + "\n")
            raise
        finally:
            server.shutdown()
        evidence = read_report(report)
        image = root / "PageDownloads/menu.png"
        matches = image.is_file() and image.read_bytes() == PIXEL
        checks = evidence.get("checks", [])
        native = "Invoked Shaar Download Image in Chromium's intercepted image menu" in checks
        copied = "Chromium Copy Image wrote matching pixels to the isolated pasteboard" in checks
        selected = "Native selection commands copied plain text, Markdown and quote to the isolated pasteboard" in checks
        passed = (result.returncode == 0 and evidence.get("passed") is True
                  and evidence.get("probeMode") == "page-context-only"
                  and evidence.get("localFixturesPassed") is True
                  and evidence.get("allWindowsHidden") is True
                  and native == (tag == native_tag)
                  and copied == native and selected == native
                  and len(server.image_requests) == 1 and matches)
        receipt = {"passed": passed, "exitCode": result.returncode,
                   "releaseTag": tag, "nativeMenuVerified": native,
                   "nativeImagePixels": copied, "nativeSelectionCopied": selected,
                   "imageRequests": len(server.image_requests), "originalImageSaved": matches,
                   "report": evidence, "stderrTail": result.stderr[-4000:]}
        options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
        print(json.dumps({"passed": passed, "nativeMenuVerified": native,
                          "nativeImagePixels": copied, "nativeSelectionCopied": selected,
                          "imageRequests": len(server.image_requests),
                          "originalImageSaved": matches, "error": evidence.get("error")}))
        if not passed:
            raise SystemExit(1)


if __name__ == "__main__":
    main()
