# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run from marketing/film in a venv. Only archived probe code changes."""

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

journey = "--v5" in sys.argv
out = Path("output/v5" if journey else "output/captures").resolve()
pickup = "--pickup" in sys.argv
stage = Path(
    "output/captures/pickups" if pickup else "output/captures/buildroot"
).resolve()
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
        "Live HTTPS site control center on https://arcusis.com.", "Loopback permissions"
    )
    controls = controls.replace(
        "HTTPS site controls did not report a secure page.", "Site controls failed."
    )
    if journey:
        controls = controls.replace(
            "    panelHost.removeFromSuperview()",
            """
    // Only the content settings of the isolated fixture. No device request.
    try await reel(1913..<1921)
    await model.setPermission(.camera,allowed:true)
    try await reel(1921..<1930)
    await model.setPermission(.microphone,allowed:true)
    try await reel(1930..<1941)
    try await capture("allowed.png", "Site controls for the client profile")
    panelHost.removeFromSuperview()""",
        )
    fixture = (
        Path("v5/Sequence.swift" if journey else "Sequence.swift")
        .read_text()
        .replace("// INSERT_CONTROLS", controls)
    )
    if journey:
        fixture += Path("v5/Recorder.swift").read_text()
        source = source.replace(".now() + 600", ".now() + 3600")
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
    end = source.index("  private func save(", start)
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
        if journey and self.path == "/garden-map.svg":
            import time

            time.sleep(0.83)
        super().do_GET()

    def do_HEAD(self):
        self.send_error(405)

    def translate_path(self, path):
        if (
            journey
            and path
            in ("/mail", "/garden", "/brief", "/call", "/week", "/he", "/studio")
            or path in ("/night", "/he", "/film", "/eclipse", "/gateway")
        ):
            path += ".html"
        return super().translate_path(path)


def record(language, port, pin):
    takes = out / ("retina" if "--retina" in sys.argv else "live")
    app = stage / "build/Shaar Verification App Store.app"
    require_verification_bundle_identity(app)
    with tempfile.TemporaryDirectory(prefix="arcusis-engine-probe-preview-") as tmp:
        root = Path(tmp)
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        takes.mkdir(exist_ok=True)
        with subprocess.Popen(
            [
                app / "Contents/MacOS/ShaarVerification",
                "--marketing-screenshots",
                "--probe-data-dir",
                root,
                "--force-device-scale-factor=2",
                *(["-settingsNeverSleepHosts", HOST] if journey else []),
                "-BrowserLanguage.selection",
                language,
            ],
            env=dict(
                os.environ,
                **({"FILM_PICKUP": "1"} if pickup else {}),
                **(
                    {"FILM_TAKE": str(takes)}
                    if journey and "--motion" in sys.argv
                    else {}
                ),
                PREVIEW_ORIGIN=ORIGIN,
                SHAAR_ENGINE_TEST_SWITCHES=f"--proxy-server=http://127.0.0.1:{port} --ignore-certificate-errors-spki-list={pin}",
            ),
        ) as child:
            print("Hidden probe PID", child.pid, flush=True)
            status = child.wait()
        if status and not (
            journey and status == 2 and (root / "manifest.json").is_file()
        ):
            raise RuntimeError(f"Probe exited {status}")
        if status:
            print(
                f"Probe exit {status} after writing manifest. Checking all outputs.",
                file=sys.stderr,
            )
        if pickup:
            if not (root / "manifest.json").exists():
                raise RuntimeError("Incomplete pickup")
            return
        validate(root / "manifest.json", language)
        for file in root.iterdir():
            if (
                file.name == "prompt.txt"
                or file.suffix in {".png", ".jpg"}
                or file.name == "manifest.json"
            ):
                shutil.copy(
                    file,
                    out / (language + ".json" if file.suffix == ".json" else file.name),
                )


def check_origin(manifest):
    if not any("document" in item for item in manifest["images"]):
        raise RuntimeError("Missing capture origin")
    for item in manifest["images"]:
        if "document" in item and not item["document"]["url"].startswith(ORIGIN + "/"):
            raise RuntimeError("Unexpected capture origin")


def validate(path, language):
    manifest = json.loads(path.read_text())
    check_origin(manifest)
    names = {item["file"] for item in manifest["images"]}
    expected = (
        {"he.png"}
        if language == "he"
        else {
            "home.png",
            "sky.png",
            "article.png",
            "split.png",
            "global.png",
            "local.png",
            "research.png",
            "inspect.png",
            "site-controls.png",
        }
    )
    if journey and language == "he":
        expected.add("he-search.png")
    if journey and language == "en":
        expected = {
            "home.png",
            "drawer.png",
            "allowed.png",
            "sleep.png",
            "mini.png",
            "consent.png",
            "extension0.png",
            "extension1.png",
            "extension2.png",
            "closed.png",
            "reopened.png",
            "fixed.png",
            "unpinned.png",
            "folder.png",
            "tidied.png",
            "moved.png",
            *(
                f"tool-{key}.png"
                for key in (
                    "overview",
                    "vitals",
                    "network",
                    "console",
                    "storage",
                    "report",
                )
            ),
            "library.png",
            "site-controls.png",
            "icon.png",
            "color.png",
            "connect.png",
            *(f"query{i}.png" for i in range(7)),
            "studio.png",
            "brief.png",
            "garden.png",
            "split.png",
            "inspect.png",
            "call.png",
        }
    if (
        names != expected
        or manifest["extensions"]
        or any(not (path.parent / name).is_file() for name in expected)
    ):
        raise RuntimeError("Unexpected probe manifest")


if __name__ == "__main__":
    if "--check-cache" in sys.argv:
        for locale in ("en", "he"):
            path = out / f"{locale}.json"
            if not path.exists():
                sys.exit(1)
            try:
                validate(path, locale)
            except (RuntimeError, ValueError, KeyError, TypeError):
                sys.exit(1)
        sys.exit(0)
    if "--built" not in sys.argv:
        build()
    if "--build-only" not in sys.argv:
        handler = functools.partial(Pages, directory=out / "site")
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            server.tls, pin = fixture_tls()
            threading.Thread(target=server.serve_forever, daemon=True).start()
            for language in (
                ["en"] if pickup or "--english" in sys.argv else ["he", "en"]
            ):
                record(language, server.server_port, pin)
            server.shutdown()
