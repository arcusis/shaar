# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Capture the App Store screens from a disposable copy of the verification app."""

import base64
import hashlib
import http.server
import os
import re
import shutil
import ssl
import subprocess
import sys
import tempfile
from pathlib import Path
from threading import Thread

hebrew = os.environ.get("SHAAR_MARKETING_LOCALE") == "he"
out = Path(__file__).resolve().parent / ("output-he" if hebrew else "output")
repo = out / "probe"
source = Path("Sources/ShaarVerification/MarketingScreenshots.swift")
swift = (repo / source).read_text()
original = (out.parents[2] / source).read_text()
story = (out.parent / "Story.swift.inc").read_text()
panel = original[
    original.index(
        "    guard let target = context.engine.siteControlTarget"
    ) : original.index("    let settings = BrowserSettingsView")
]
panel = panel.replace("https://arcusis.com", "https://orbit.shaar.arcusis.com")
story = story.replace(
    "    let profile = store.session.selectedSpace.profileID",
    "    let profile = store.session.selectedSpace.profileID\n" + panel,
)
fixture = original[: original.index("  static func seed()")] + story
fixture += original[
    original.index("  private func select(") : original.index(
        "  private func dismissCookieBanner"
    )
]
fixture += original[
    original.index("  private func save(") : original.index(
        "  private func disableDarkReader"
    )
]
fixture += original[
    original.index("  private func evaluate(") : original.index(
        "  private func writeManifest"
    )
]
fixture += original[original.index("  private func finish(") :]
fixture = fixture.replace("    try await dismissCookieBanner(tab)", "").replace(
    "milliseconds(700)", "milliseconds(400)"
)
os.chdir(repo)
if fixture != swift:
    source.write_text(fixture)
subprocess.run(
    ["bash", "scripts/bundle-app.sh", "--with-engine", "--verification"],
    env=dict(os.environ, SHAAR_DISTRIBUTION="appstore"),
    check=True,
)
sys.path.insert(0, str(repo / "scripts"))
from engine_fixture import require_verification_bundle_identity

app = repo / "build/Shaar Verification App Store.app"
require_verification_bundle_identity(app)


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
        if not re.fullmatch(r"/(?:favorite/)?[a-z]+", self.path):
            self.send_error(404)
            return
        from orbit import article

        data = article(self.path, hebrew)
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_HEAD(self):
        self.send_error(405)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Pages)
server.tls, pin = fixture_tls()
Thread(target=server.serve_forever, daemon=True).start()
switches = f"--proxy-server=http://127.0.0.1:{server.server_port} --ignore-certificate-errors-spki-list={pin}"
sessions = [
    (
        "en",
        [
            "overview",
            "drawer",
            "pins",
            "profile-0",
            "profile-1",
            "profile-2",
            "split",
            "inspector",
            "search",
            "site-controls",
        ],
    ),
    ("he", ["rtl"]),
]
if hebrew:
    sessions = [("he", sessions[0][1] + ["rtl", "private"])]
for language, names in sessions:
    with tempfile.TemporaryDirectory(
        prefix="arcusis-engine-probe-marketing-"
    ) as directory:
        root = Path(directory)
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        process = subprocess.Popen(
            [
                app / "Contents/MacOS/ShaarVerification",
                "--marketing-screenshots",
                "--probe-data-dir",
                root,
                "-BrowserLanguage.selection",
                language,
                "-AppleLanguages",
                f"({language})",
            ],
            env=dict(
                os.environ,
                SHAAR_ENGINE_TESTING="1",
                SHAAR_ENGINE_TEST_SWITCHES=switches,
            ),
        )
        print("Hidden verification PID", process.pid, flush=True)
        try:
            status = process.wait(timeout=650)
        except subprocess.TimeoutExpired:
            process.terminate()
            process.wait()
            raise
        if status:
            raise RuntimeError("Hidden verification failed")
        if "inspector" in names:
            shutil.copy(root / "prompt.txt", out / "inputs")
        for name in names:
            shutil.copyfile(root / f"{name}.png", out / "inputs" / f"{name}.png")
