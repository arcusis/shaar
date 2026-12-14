# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Typeset only the editorial layer. UI comes entirely from the probe."""

from pathlib import Path

from fontTools.ttLib import TTFont
from PIL import Image, ImageDraw, ImageFont

out = Path("output")


def face(name, size, weight):
    font = TTFont(out / (name + ".woff2"))
    font.flavor = None
    font.save(out / (name + ".ttf"))
    face = ImageFont.truetype(out / (name + ".ttf"), size)
    face.set_variation_by_axes([weight])
    return face


display = face("cabinet-grotesk", 78, 650)
text = face("switzer", 32, 540)
for i, (label, line) in enumerate(
    [
        ("Spaces", "Switch projects in a keystroke."),
        ("Command-T", "Find a tab across Spaces."),
        ("Nativ", "Jump to the open tab."),
        ("Private window", "Browse without saving history."),
        ("Picture in Picture", "Keep watching as you browse."),
        ("Hebrew", "From right to left."),
    ],
    start=1,
):
    plate = Image.new("RGBA", (1920, 220))
    draw = ImageDraw.Draw(plate)
    draw.text((80, 70), label, font=text, fill="#83f0b4", anchor="ls")
    draw.text((78, 156), line, font=display, fill="#f7fcf2", anchor="ls")
    plate.save(out / f"title{i}.png")
