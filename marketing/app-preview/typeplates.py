# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Typeset only the editorial layer. UI comes entirely from the probe."""

import json
import os
from pathlib import Path

from fontTools.ttLib import TTFont
from PIL import Image, ImageDraw, ImageFont

hebrew = os.environ.get("SHAAR_MARKETING_LOCALE") == "he"
out = Path("output-he" if hebrew else "output")


def face(name, size, weight):
    if hebrew:
        name = "heebo"
    else:
        font = TTFont(out / (name + ".woff2"))
        font.flavor = None
        font.save(out / (name + ".ttf"))
    face = ImageFont.truetype(out / (name + ".ttf"), size)
    face.set_variation_by_axes([weight])
    return face


display = face("cabinet-grotesk", 78, 650)
text = face("switzer", 35, 550)
for i, (label, line) in enumerate(
    json.loads(Path("he.json").read_text())["captions"]
    if hebrew
    else [
        ("", "All your profiles. One browser."),
        ("Spaces", "One click to switch profiles."),
        ("Command-T", "Find a tab across Spaces."),
        ("Split tabs", "See the whole project."),
        ("Pins", "Keep the brief close."),
        ("Favorites", "A different set for each profile."),
        ("Smart Mini", "Terminal links open in the right Space."),
        ("Meetings", "Allow camera and mic in one click."),
        ("Picture in Picture", "Keep the call in view."),
        ("Shaar Inspector", "Pick an element."),
        ("Copy for AI", "Turn it into a prompt."),
    ]
):
    plate = Image.new("RGBA", (1920, 240))
    draw = ImageDraw.Draw(plate)
    if hebrew:
        headline = face("heebo", 112, 700) if i == 0 else display
        assert draw.textlength(line, font=headline, direction="rtl") < 1760
        draw.text(
            (1840, 82), label, font=text, fill="#83f0b4", anchor="rs", direction="rtl"
        )
        draw.text(
            (1840, 170 if i else 150),
            line,
            font=headline,
            fill="#f7fcf2",
            anchor="rs",
            direction="rtl",
        )
    elif i == 0:
        headline = face("cabinet-grotesk", 122, 680)
        draw.text((960, 150), line, font=headline, fill="#f7fcf2", anchor="ms")
        assert draw.textlength(line, font=headline) < 1780
    else:
        draw.text((80, 82), label, font=text, fill="#83f0b4", anchor="ls")
        draw.text((78, 170), line, font=display, fill="#f7fcf2", anchor="ls")
    plate.save(out / f"title{i}.png")

# Click locator for small native controls.
ring = Image.new("RGBA", (240, 240))
draw = ImageDraw.Draw(ring)
draw.ellipse((6, 6, 234, 234), outline="#026748", width=8)
draw.ellipse((14, 14, 226, 226), outline="#83f0b4", width=4)
ring.save(out / "ring.png")
