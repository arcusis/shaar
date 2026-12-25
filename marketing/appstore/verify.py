# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Check the size, format, count and visible text of the finished App Store pictures.

import json
import os
import re
import struct
import subprocess
from pathlib import Path

hebrew = os.environ.get("SHAAR_MARKETING_LOCALE") == "he"
out = Path("output-he" if hebrew else "output")
# A hidden Chromium surface can report ready with just the first tile
# painted. The illustrated moon must be present below that tile in both locales.
for name, x, y in [
    ("pins", 1214, 690) if hebrew else ("pins", 2195, 894),
    ("rtl", 1214, 690),
    ("split", 365, 880) if hebrew else ("split", 1240, 970),
    ("split", 1590, 880) if hebrew else ("split", 2450, 970),
]:
    value = subprocess.check_output(
        [
            "magick",
            out / f"inputs/{name}.png",
            "-format",
            f"%[fx:p{{{x},{y}}}.r]",
            "info:",
        ]
    )
    if float(value) < 0.9:
        raise ValueError(f"Incomplete article in {name}. Rebuild with RECAPTURE=1.")

pages = json.loads(Path("copy.he.json" if hebrew else "copy.json").read_text())
for dimensions in [
    "1280x800",
    "1440x900",
    "2560x1600",
    "2880x1800",
    "4320x1080",
    "1200x630",
]:
    files = sorted(out.glob(f"*-{dimensions}.png"))
    count = (
        len(pages)
        if dimensions in ("1280x800", "1440x900", "2560x1600", "2880x1800")
        else 1
    )
    if len(files) != count:
        raise ValueError(f"Expected {count} files at {dimensions}")
    for i, path in enumerate(files, 1):
        if count > 1 and not path.name.startswith(f"{i:02}-"):
            raise ValueError(path)
        with path.open("rb") as f:
            header = f.read(26)
        w, h, depth, mode = struct.unpack(">IIBB", header[16:])
        if (
            header[:8] != b"\x89PNG\r\n\x1a\n"
            or f"{w}x{h}" != dimensions
            or (depth, mode) != (8, 2)
        ):
            raise ValueError(path)
        if w == 2880:
            words = subprocess.check_output(
                ["tesseract", path, "stdout", "--psm", "11"],
                text=True,
                stderr=subprocess.DEVNULL,
            )
            if re.search(
                r"/Users/|localhost|127\.0\.0\.1|extension|bitwarden|check for updates|chrome web store",
                words,
                re.IGNORECASE,
            ):
                raise ValueError(f"Excluded UI in {path}")
    print(f"{dimensions} — {count} RGB PNGs")
