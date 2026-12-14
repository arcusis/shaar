# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Retarget only the disposable verification fixture. No production UI changes."""

import os
import shutil
import subprocess
import sys
import tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

out = Path(__file__).resolve().parent / "output"
repo = out / "probe"
source = Path("Sources/ShaarVerification/MarketingScreenshots.swift")
swift = (out.parents[2] / source).read_text()


def replace_block(start, end, replacement):
    global swift
    left = swift.index(start)
    swift = swift[:left] + replacement + swift[swift.index(end, left) :]


replace_block(
    "    let spaces =",
    "    return try BrowserSession",
    """
    let origin = ProcessInfo.processInfo.environment["FIELD_NOTES"]!
    let rtl = BrowserLanguage.currentLaunchLanguage.isRightToLeft
    let spaces = [
      BrowserSpace(
        profileID: profiles[0].id, name: rtl ? "מחקר" : "Studio", symbol: "briefcase", tint: .forest,
        tabs: rtl ? [
          tab(origin + "/he", "הירח", pinned: true),
          tab("https://he.wikipedia.org/wiki/מערכת_השמש", "מערכת השמש"),
          tab("https://he.wikipedia.org/wiki/ליקוי_ירח", "ליקוי ירח"),
          tab("https://he.wikipedia.org/wiki/שביל_החלב", "שביל החלב"),
          tab("https://he.wikipedia.org/wiki/קבוצת_כוכבים", "קבוצות כוכבים")
        ] : [
          tab("https://shaar.arcusis.com/", "Shaar", pinned: true),
          tab("https://en.wikipedia.org/wiki/Moon", "Moon"),
          tab("https://en.wikipedia.org/wiki/Moonlight", "Moonlight")
        ]),
      BrowserSpace(
        profileID: profiles[1].id, name: rtl ? "חלל" : "Astronomy", symbol: "moon.stars", tint: .ocean,
        tabs: [tab(origin + "/en", "Moonrise", pinned: true),
               tab("https://en.wikipedia.org/wiki/Apollo_11", "Apollo 11")])
    ]
""",
)
replace_block(
    "    // Visit every",
    "    guard let target",
    """
    if BrowserLanguage.currentLaunchLanguage.isRightToLeft {
      try await select(space: "מחקר")
      try await capture("rtl.png", "Hebrew field notes")
      finish(nil)
      return
    }
    // Match the hidden native Picture in Picture visual test with a Shaar landscape.
    let frame = NSRect(x: 0, y: 0, width: 576, height: 324)
    let video = NSView(frame: frame)
    for file in ["day.png", "gateway.webp"] {
      let layer = NSImageView(frame: frame)
      guard let scene = NSImage(contentsOf: root.appending(path: file)) else {
        throw Failure("Missing landscape")
      }
      layer.image = scene
      layer.imageScaling = .scaleAxesIndependently
      video.addSubview(layer)
    }
    let pip = PictureInPictureControlsView(frame: frame)
    pip.presentation = .init(isPlaying: true, isLive: false)
    pip.setControlsShown(true, animated: false)
    video.addSubview(pip)
    let panelWindow = NSWindow(contentRect: frame, styleMask: [], backing: .buffered, defer: false)
    panelWindow.contentView = video
    pip.layoutSubtreeIfNeeded()
    panelWindow.displayIfNeeded()
    try save(video, file: "pip.png", description: "Native controls on authored landscape")
    try await select(space: "Studio")
    try await capture("home.png", "Shaar homepage")
    try await select(space: "Astronomy")
    try await capture("space.png", "Astronomy")
    try await select(space: "Studio")
    let overview = LibrarySpacesOverview(
      store: context.store, query: "", onSelectSpace: { _ in },
      onSelectTab: { _, _ in }, onEditSpace: { _ in }, onCreateSpace: {})
    let cards = NSHostingView(rootView: overview.environment(\\.colorScheme, .light))
    let library = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 632, height: 302),
                           styleMask: [], backing: .buffered, defer: false)
    library.contentView = cards
    try await settle()
    try save(cards, file: "overview.png", description: "Spaces in the Library")
    let profile = context.store.session.selectedSpace.profileID
    context.store.showCommand()
    context.store.commandQuery = "moon"
    try await capture("search.png", "Moon search")
    context.store.dismissCommand()
    try await settle()

""",
)
replace_block("    try await installStoreExtensions()", "    finish(nil)", "")
# The legacy marketing bridge returns nil on the current engine. Use its
# supported owned-tab PNG operation and preserve the exact viewport aspect.
swift = swift.replace("try await dismissCookieBanner(tab)", "")
swift = swift.replace("captureMarketingProbeTabID", "captureProbeTabID")
replace_block(
    "    guard bitmap.pixelsWide == Int(page.bounds.width",
    "    else {",
    """
    let density = CGFloat(bitmap.pixelsWide) / page.bounds.width
    guard density >= 1, abs(CGFloat(bitmap.pixelsHigh) - page.bounds.height * density) < 2
""",
)
swift = swift.replace("Expected 2x viewport", "Expected matching viewport")
(repo / source).write_text(swift)
os.chdir(repo)
subprocess.run(
    ["bash", "scripts/bundle-app.sh", "--with-engine", "--verification"],
    env=dict(os.environ, SHAAR_DISTRIBUTION="appstore"),
    check=True,
)
sys.path.insert(0, str(repo / "scripts"))
from engine_fixture import require_verification_bundle_identity

app = repo / "build/Shaar Verification App Store.app"
require_verification_bundle_identity(app)


class FieldNotes(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path not in ("/en", "/he"):
            self.send_error(404)
            return
        html = (out.parent / "field-notes.html").read_text()
        data = html.replace('lang="en"', f'lang="{self.path[1:]}"').encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


server = ThreadingHTTPServer(("127.0.0.1", 0), FieldNotes)
Thread(target=server.serve_forever, daemon=True).start()
origin = f"http://127.0.0.1:{server.server_port}"
for language, names in [
    ("en", ["overview", "pip", "home", "space", "search", "site-controls", "profiles"]),
    ("he", ["rtl"]),
]:
    with tempfile.TemporaryDirectory(
        prefix="arcusis-engine-probe-marketing-"
    ) as directory:
        root = Path(directory)
        marker = root / ".arcusis-probe"
        marker.write_text("arcusis-engine-probe-v1\n")
        marker.chmod(0o600)
        shutil.copy(out / "inputs/day.png", root)
        shutil.copy(repo / "website/art/gateway.webp", root)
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
            env=dict(os.environ, SHAAR_ENGINE_TESTING="1", FIELD_NOTES=origin),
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
        for name in names:
            shutil.copyfile(root / f"{name}.png", out / "inputs" / f"{name}.png")
