#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Check embedded fullscreen against a patched, hidden Shaar verification candidate."""

import argparse
import hashlib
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


TAG = "engine-157.0.8103.51-shaar.58"
REVISION = "653674df293788cf4932c40d914e9e15b41a2d31"
PATCH = "ThirdParty/ChromiumEngine/patches/0166-shaar-embedded-tab-fullscreen.patch"
PATCH_SHA256 = "5b8ff58af9ae71d8c8450734cc1cef88f65fa1e6a0edda45d3359028874b188e"

PAGE = b"""<!DOCTYPE html><html data-arcusis-fixture="v1"><meta charset="utf-8">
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


class FullscreenFixture(Fixture):
    def do_GET(self):
        if self.path == "/account/fullscreen":
            self.server.fixture_requested = True
            self.html(PAGE)
        else:
            super().do_GET()


def validate_candidate(app: Path, applied: Path, framework_sha256: str) -> None:
    contents = app / "Contents"
    pin = read_report(contents / "Resources/ChromiumEngine/pin.json")
    if pin.get("releaseTag") != TAG:
        raise ValueError(f"Fullscreen verification requires the patched {TAG} bundle")
    receipt = read_report(applied)
    if "shaarPatches" in receipt:
        revision = receipt.get("chromium", {}).get("commit")
        entries = receipt["shaarPatches"]
    else:
        revision = receipt.get("chromiumRevision")
        entries = receipt.get("patches")
    if (receipt.get("schemaVersion") != 1 or revision != REVISION
            or receipt.get("failedShaarPatch") or not isinstance(entries, list)
            or [entry.get("sha256") for entry in entries if entry.get("file") == PATCH]
            != [PATCH_SHA256]):
        raise ValueError("Candidate receipt lacks the pinned embedded fullscreen patch")
    framework = contents / "Frameworks/Chromium Framework.framework/Chromium Framework"
    digest = hashlib.sha256()
    with framework.open("rb") as binary:
        for chunk in iter(lambda: binary.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != framework_sha256:
        raise ValueError("Bundled framework SHA-256 differs from the candidate")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=verification_app_path)
    parser.add_argument("--applied-patches", required=True, type=Path)
    parser.add_argument("--framework-sha256", required=True, help="Expected bundled binary digest")
    parser.add_argument("--receipt", required=True, type=receipt_output_path)
    options = parser.parse_args()
    app = options.app.resolve()
    try:
        validate_candidate(app, options.applied_patches, options.framework_sha256)
    except (OSError, ValueError, AttributeError) as error:
        parser.error(str(error))

    options.receipt.parent.mkdir(parents=True, exist_ok=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), FullscreenFixture) as server, probe_directory(
        prefix="arcusis-engine-probe-"
    ) as root:
        server.fixture_requested = False
        threading.Thread(target=server.serve_forever, daemon=True).start()
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        home = root / "home"
        home.mkdir()
        report = root / "initial.json"
        command = [str(app / "Contents/MacOS/ShaarVerification"), "--probe-data-dir", str(root),
                   "--probe-url", f"http://127.0.0.1:{server.server_port}/account",
                   "--probe-phase", "initial", "--probe-output", str(report),
                   "--probe-fullscreen-only"]
        environment = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
                           SHAAR_ENGINE_TESTING="1", RUNNER_TEMP=str(root.parent),
                           SHAAR_FULLSCREEN_PATCH_SHA256=PATCH_SHA256,
                           SHAAR_FULLSCREEN_FRAMEWORK_SHA256=options.framework_sha256)
        try:
            result = subprocess.run(command, env=environment, capture_output=True,
                                    text=True, timeout=190, check=False)
        except subprocess.TimeoutExpired:
            options.receipt.write_text(json.dumps({"passed": False, "timeout": True}) + "\n")
            raise
        finally:
            server.shutdown()
        evidence = read_report(report)
        passed = (result.returncode == 0 and evidence.get("passed") is True
                  and evidence.get("probeMode") == "fullscreen-only"
                  and evidence.get("fixtureStage") == "Fullscreen"
                  and evidence.get("localFixturesPassed") is True
                  and evidence.get("allWindowsHidden") is True and server.fixture_requested
                  and "clean quit closes the normal window and engine client"
                  in evidence.get("checks", []))
        receipt = {"passed": passed, "exitCode": result.returncode,
                   "fixtureRequested": server.fixture_requested, "report": evidence,
                   "frameworkSHA256": options.framework_sha256, "patchSHA256": PATCH_SHA256,
                   "releaseTag": TAG, "stderrTail": result.stderr[-4000:]}
        options.receipt.write_text(json.dumps(receipt, indent=2) + "\n")
        print(json.dumps({"passed": passed, "error": evidence.get("error")}))
        if not passed:
            raise SystemExit(1)


if __name__ == "__main__":
    main()
