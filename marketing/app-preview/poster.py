# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Poster frame index taken from the App Store listing's preview frame time code."""

import json
from pathlib import Path

FRAME_RATE = 30
LISTING = Path(__file__).resolve().parents[1] / "appstore/listing.json"


def poster_frame(listing=LISTING):
    """Return the frame App Store Connect shows as the poster (`HH:MM:SS:FF` at 30 fps)."""
    code = json.loads(listing.read_text(encoding="utf-8"))["media"]["appPreview"]["frameTimeCode"]
    hours, minutes, seconds, frames = (int(part) for part in code.split(":"))
    if not (minutes < 60 and seconds < 60 and frames < FRAME_RATE):
        raise ValueError(f"Invalid frame time code {code!r}")
    return ((hours * 60 + minutes) * 60 + seconds) * FRAME_RATE + frames


if __name__ == "__main__":
    print(poster_frame())
