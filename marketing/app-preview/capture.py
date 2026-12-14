# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run from marketing/app-preview in a venv. Only archived probe code changes."""

import base64
import functools
import hashlib
import http.server
import json
import os
import shutil
import ssl
import subprocess
import sys
import tempfile
import threading
from pathlib import Path
from urllib.parse import urlsplit

repo = Path.cwd().parents[1]
sys.path.insert(0, str(repo / "scripts"))
from engine_fixture import require_verification_bundle_identity

language = os.environ.get("SHAAR_MARKETING_LOCALE", "en")
out = Path("output-he" if language == "he" else "output").resolve()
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
        "\n    let data: Data? = await withCheckedContinuation",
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
        "\n    guard let data, let image = NSImage(data: data),",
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


HOST = "orbit.shaar.arcusis.com"
ORIGIN = "https://" + HOST


def fixture_tls():
    # Pin this temporary certificate only in the disposable Chromium processes.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    with tempfile.TemporaryDirectory() as temp:
        key, cert = Path(temp) / "key.pem", Path(temp) / "cert.pem"
        subprocess.run(
            [
                "openssl",
                "req",
                "-x509",
                "-newkey",
                "ec",
                "-pkeyopt",
                "ec_paramgen_curve:P-256",
                "-noenc",
                "-days",
                "1",
                "-subj",
                f"/CN={HOST}",
                "-addext",
                f"subjectAltName=DNS:{HOST}",
                "-keyout",
                key,
                "-out",
                cert,
            ],
            check=True,
        )
        context.load_cert_chain(cert, key)
        public = subprocess.check_output(
            ["openssl", "pkey", "-in", key, "-pubout", "-outform", "DER"]
        )
    return context, base64.b64encode(hashlib.sha256(public).digest()).decode()


class Pages(http.server.SimpleHTTPRequestHandler):
    """Terminate the fixture's HTTPS locally. Never forward traffic."""

    def do_CONNECT(self):
        if self.path != HOST + ":443" or isinstance(self.connection, ssl.SSLSocket):
            self.send_error(403)
            return
        self.send_response_only(200, "Connection Established")
        self.end_headers()
        with self.server.tls.wrap_socket(self.connection, server_side=True) as stream:
            Pages(stream, self.client_address, self.server, directory=self.directory)

    def do_GET(self):
        if (
            not isinstance(self.connection, ssl.SSLSocket)
            or self.headers.get("Host") != HOST
        ):
            self.send_error(403)
            return
        self.path = urlsplit(self.path).path
        super().do_GET()

    def do_HEAD(self):
        self.send_error(405)

    def translate_path(self, path):
        if path.startswith("/") and path[1:].isalpha():
            path += ".html"
        return super().translate_path(path)


def record(language, port, pin):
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
                "-AppleLanguages",
                f"({language})",
            ],
            env=dict(
                os.environ,
                PREVIEW_ORIGIN=ORIGIN,
                PREVIEW_STRINGS=json.dumps(
                    json.loads(Path("he.json").read_text())["strings"]
                    if language == "he"
                    else {}
                ),
                SHAAR_ENGINE_TEST_SWITCHES=f"--proxy-server=http://127.0.0.1:{port} --ignore-certificate-errors-spki-list={pin}",
            ),
        ) as child:
            print("Hidden probe PID", child.pid, flush=True)
            status = child.wait()
        if status:
            (out / "failed").mkdir(exist_ok=True)
            for f in root.glob("*.png"):
                shutil.copy(f, out / "failed")
            raise RuntimeError(f"Probe exited {status}")
        validate(root)
        for file in root.iterdir():
            if file.suffix in {".png", ".jpg"} or file.name in {
                "manifest.json",
                "prompt.txt",
            }:
                shutil.copy(
                    file,
                    out / (language + ".json" if file.suffix == ".json" else file.name),
                )


def check_origin(manifest):
    for item in manifest["images"]:
        if "document" in item and not item["document"]["url"].startswith(ORIGIN + "/"):
            raise RuntimeError("Unexpected capture origin")


def validate(root):
    manifest = json.loads((root / "manifest.json").read_text())
    check_origin(manifest)
    names = {item["file"] for item in manifest["images"]}
    expected = {
        name + ".png"
        for name in [
            "spaces0",
            "spaces1",
            "profile0",
            "profile1",
            "profile2",
            "before",
            "pinned",
            "pair",
            "trio",
            "gateway",
            "consent",
            "meeting",
            "controls",
            "lobby",
            "notes",
            "selected",
            "mini",
            "routed",
            *(f"query{i}" for i in range(6)),
            "inspect",
            "prompt",
        ]
    }
    if len({(root / f"pip-{i}.jpg").read_bytes() for i in range(75)}) != 75:
        raise RuntimeError("Duplicate meeting frames")
    if names != expected or manifest["extensions"]:
        raise RuntimeError("Unexpected probe manifest")
    if "Selector:" not in (root / "prompt.txt").read_text():
        raise RuntimeError("Missing Inspector copy")


if __name__ == "__main__":
    if "--built" not in sys.argv:
        build()
    if "--build-only" not in sys.argv:
        handler = functools.partial(Pages, directory=out / "site")
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            server.tls, pin = fixture_tls()
            threading.Thread(target=server.serve_forever, daemon=True).start()
            record(language, server.server_port, pin)
            server.shutdown()
