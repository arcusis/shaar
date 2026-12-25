# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A main display with two pixels per point. The hosted Macs have one of 1024 x 768 points with one pixel each."""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
import json
from pathlib import Path
import subprocess

from desktop import DesktopError, require_hosted_runner


SOURCE = Path(__file__).with_name("retina_display.m")


@contextlib.contextmanager
def retina_display(directory: Path, width: int, height: int) -> Iterator[dict]:
    """The display is there until the end. Start the app afterwards, so that its window opens on it."""
    require_hosted_runner()
    program = directory / "retina-display"
    subprocess.run(["clang", "-fobjc-arc", "-framework", "Foundation", "-framework", "CoreGraphics",
                    "-o", program, SOURCE], check=True)
    with subprocess.Popen([program, str(width), str(height)], stdout=subprocess.PIPE, text=True) as display:
        try:
            said = display.stdout.readline()
            if not said:
                raise DesktopError("There is no display with two pixels per point")
            yield json.loads(said)
        finally:
            display.terminate()
