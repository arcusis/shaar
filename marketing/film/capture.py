# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run from marketing/film in a venv. Only archived probe code changes."""

import functools
import http.server
import os
import shutil
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

repo = Path.cwd().parents[1]
sys.path.insert(0, str(repo / "scripts"))
from engine_fixture import require_verification_bundle_identity

out = Path("output/captures").resolve()
stage = out / "buildroot"
probe = Path("Sources/ShaarVerification/MarketingScreenshots.swift")


def build():
    if not stage.exists():
        stage.mkdir(parents=True)
        with subprocess.Popen(
            ["git", "archive", "HEAD"], cwd=repo, stdout=subprocess.PIPE
        ) as git:
            subprocess.run(["tar", "-x", "-C", stage], stdin=git.stdout, check=True)
            if git.wait():
                raise RuntimeError("Archive failed")
    source = (repo / probe).read_text()
    start = source.index("  static func seed()")
    end = source.index("  private func select(")
    controls = source[
        source.index(
            "    guard let target = context.engine.siteControlTarget"
        ) : source.index("    let settings = BrowserSettingsView")
    ]
    controls = controls.replace(
        "model.failure == nil, model.security == .secure", "model.failure == nil"
    )
    controls = controls.replace(
        "Live HTTPS site control center on https://arcusis.com.", "Loopback permissions"
    )
    controls = controls.replace(
        "HTTPS site controls did not report a secure page.", "Site controls failed."
    )
    settings = source[
        source.index("    let settings = BrowserSettingsView") : source.index(
            "    //", source.index('file: "profiles.png"')
        )
    ]
    settings = (
        settings[: settings.index('description: "Settings > Profiles')]
        + 'description: "Profiles")'
    )
    fixture = (
        Path("Sequence.swift")
        .read_text()
        .replace("// INSERT_CONTROLS", controls + settings)
    )
    source = source[:start] + fixture + source[end:]
    source = source.replace("width: 1440, height: 960", "width: 1280, height: 800")
    source = source.replace("milliseconds(700)", "milliseconds(280)")
    source = source.replace("milliseconds(250)", "milliseconds(20)")
    source = source.replace(" > 100", " > 15")
    # The legacy marketing selector is a stub in the current Shaar engine.
    source = source.replace("captureMarketingProbeTabID", "captureProbeTabID")
    source = source.replace("    try await dismissCookieBanner(tab)", "")
    source = (
        source[: source.index("  private func dismissCookieBanner")]
        + source[source.index("  private func capture(_") :]
    )
    source = (
        source[: source.index("  private func disableDarkReader")]
        + source[source.index("  private func evaluate(") :]
    )
    start = source.index(
        "    let data: Data? = await", source.index("  private func capture(_")
    )
    end = source.index("    guard let data, let image", start)
    source = source[:start] + Path("Viewport.swift").read_text() + source[end:]

    source = (
        source[: source.index('      "captureMethod":')]
        + """
      "captureMethod": "Hidden native host and Chromium probe with isolated profiles."
    ]
"""
        + source[
            source.index("    try JSONSerialization.data(withJSONObject: manifest") :
        ]
    )
    (stage / probe).write_text(source)
    subprocess.run(
        ["bash", "scripts/bundle-app.sh", "--with-engine", "--verification"],
        cwd=stage,
        env=dict(os.environ, SHAAR_DISTRIBUTION="appstore", PYTHON=sys.executable),
        check=True,
    )


class Pages(http.server.SimpleHTTPRequestHandler):
    def translate_path(self, path):
        if path in ("/night", "/he", "/film", "/eclipse", "/gateway"):
            path += ".html"
        return super().translate_path(path)


def record(language, port):
    app = stage / "build/Shaar Verification App Store.app"
    require_verification_bundle_identity(app)
    with tempfile.TemporaryDirectory(prefix="arcusis-engine-probe-preview-") as tmp:
        root = Path(tmp)
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        with subprocess.Popen(
            [
                app / "Contents/MacOS/ShaarVerification",
                "--marketing-screenshots",
                "--probe-data-dir",
                root,
                "--force-device-scale-factor=2",
                "-BrowserLanguage.selection",
                language,
            ],
            env=dict(os.environ, PREVIEW_ORIGIN=f"http://localhost:{port}"),
        ) as child:
            print("Hidden probe PID", child.pid, flush=True)
            status = child.wait()
        if status:
            raise RuntimeError(f"Probe exited {status}")
        for file in root.iterdir():
            if file.suffix in {".png", ".jpg"} or file.name == "manifest.json":
                shutil.copy(
                    file,
                    out / (language + ".json" if file.suffix == ".json" else file.name),
                )


if __name__ == "__main__":
    if "--built" not in sys.argv:
        build()
    if "--build-only" not in sys.argv:
        handler = functools.partial(Pages, directory=out / "site")
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            for language in ["he", "en"]:
                record(language, server.server_port)
            server.shutdown()
