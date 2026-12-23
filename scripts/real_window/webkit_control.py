# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A small app with only a WebKit page, to tell a limit of a Mac from a fault of Shaar.

It is a real app bundle, as Shaar is one, because macOS treats a bare program differently in places.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
from pathlib import Path
import plistlib
import subprocess


SOURCE = Path(__file__).with_name("webkit_control.swift")
INFORMATION = {
    "CFBundleIdentifier": "org.arcusis.shaar.webkit-control", "CFBundleName": "WebKit Control",
    "CFBundleExecutable": "control", "CFBundlePackageType": "APPL", "NSPrincipalClass": "NSApplication",
    "NSAppTransportSecurity": {"NSAllowsArbitraryLoads": True},
}


def build(directory: Path) -> Path:
    """The program inside the app, built once per run."""
    contents = directory / "WebKit Control.app/Contents"
    program = contents / "MacOS/control"
    if not program.exists():
        program.parent.mkdir(parents=True, exist_ok=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps(INFORMATION))
        subprocess.run(["swiftc", "-O", "-swift-version", "6", "-o", program, SOURCE], check=True)
        subprocess.run(["codesign", "--force", "--sign", "-", contents.parent], check=True, capture_output=True)
    return program


@contextlib.contextmanager
def shown(directory: Path, address: str, hides_after: float | None = None,
          goes_fullscreen: bool = False) -> Iterator[int]:
    """Shows the page in front of everything, and presses its Play button. The window may leave the screen later.
    Or the page goes fullscreen and comes back.

    Gives the process id of its app."""
    option = "fullscreen" if goes_fullscreen else hides_after
    app = subprocess.Popen([build(directory), address, *([] if option is None else [str(option)])])
    try:
        yield app.pid
    finally:
        app.terminate()
        app.wait(10)
