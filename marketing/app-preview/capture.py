# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run from marketing/app-preview in a venv. Only archived probe code changes."""

import functools
import hashlib
import http.server
import json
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

out = Path("output").resolve()
stage = out / "buildroot"
revision = subprocess.check_output(
    ["git", "rev-parse", "HEAD"], cwd=repo, text=True
).strip()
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
        (stage / ".revision").write_text(revision)
    if (stage / ".revision").read_text() != revision:
        raise RuntimeError(
            "Archive from another revision. Move output/buildroot aside."
        )
    source = (repo / probe).read_text()
    start = source.index("  static func seed()")
    end = source.index("  private func select(")
    source = source[:start] + Path("Sequence.swift.inc").read_text() + source[end:]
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
    # Chromium may paint at 1x even with a Retina AppKit host. Double the
    # offscreen page area, then restore native chrome before caching it.
    source = source.replace(
        "    let data: Data? = await withCheckedContinuation",
        """
    let enlarge = (document["dpr"] as? NSNumber)?.doubleValue == 1
    if enlarge {
      guard let width = document["width"] as? Int, let height = document["height"] as? Int
      else { throw Failure("Missing viewport dimensions") }
      let large = NSSize(width: size.width + CGFloat(width), height: size.height + CGFloat(height))
      context.window.setFrame(NSRect(origin: .zero, size: large), display: false)
      try await settle()
    }
    let data: Data? = await withCheckedContinuation""",
    ).replace(
        "    guard let data, let image = NSImage(data: data),",
        """
    if enlarge {
      context.window.setFrame(NSRect(origin: .zero, size: size), display: false)
      try await settle()
    }
    guard let data, let image = NSImage(data: data),""",
    )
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
        validate(root, language)
        for file in root.iterdir():
            if file.suffix in {".png", ".jpg"} or file.name == "manifest.json":
                shutil.copy(
                    file,
                    out / (language + ".json" if file.suffix == ".json" else file.name),
                )


def validate(root, language):
    manifest = json.loads((root / "manifest.json").read_text())
    names = {item["file"] for item in manifest["images"]}
    expected = (
        {"he.png"}
        if language == "he"
        else {
            "home.png",
            "sky.png",
            "article.png",
            "selected.png",
            "found.png",
            "private.png",
            "film.png",
            "controls.png",
            *(f"query{i}.png" for i in range(5)),
        }
    )
    if names != expected or manifest["extensions"]:
        raise RuntimeError("Unexpected probe manifest")
    if language == "en":
        frames = {
            hashlib.sha256((root / f"pip-{i}.jpg").read_bytes()).digest()
            for i in range(210)
        }
        if len(frames) != 210:
            raise RuntimeError("Repeated video frames")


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
