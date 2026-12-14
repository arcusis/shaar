# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Portrait conform of the sound team's three locked ranges."""

import json
from functools import lru_cache
from math import cos, pi
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, ImageOps

out = Path("output/v5")
cache = Path("output/cache")
paper = "#fcfbf3"
ink = "#09241b"
jade = "#026748"
size = (1080, 1920)
cues = json.loads((out / "film-cues.json").read_text())
frames = [i for first, end in cues["vertical_source_frames"] for i in range(first, end)]
assert len(frames) == 900
mark = Image.open(cache / "logo.png").convert("RGBA")
scene = Image.open(out / "meadow-hero.png").convert("RGB")


def ramp(f, start, length):
    return 0.5 - 0.5 * cos(pi * min(1, max(0, (f - start) / length)))


@lru_cache(None)
def face(n, family="display"):
    return ImageFont.truetype(str(cache / (family + ".ttf")), n)


def brand(canvas, y, w):
    logo = mark.resize((w, w), Image.Resampling.LANCZOS)
    font = face(round(w * 0.88))
    x = round((1080 - font.getlength("Shaar") - 1.16 * w) / 2)
    canvas.paste(logo, (x, y - w // 2), logo)
    ImageDraw.Draw(canvas).text(
        (x + 1.16 * w, y), "Shaar", fill=ink, font=font, anchor="lm"
    )


def landscape(canvas, f, y):
    # Printed garden backdrop from the 4K gateway render.
    w = round(1712 + 100 * f / 900)
    im = scene.resize((w, round(w * 9 / 16)))
    x = (w - 1080) // 2
    im = im.crop((x, 0, x + 1080, im.height))
    mask = Image.new("L", (1, im.height), 255)
    for j in range(253):
        mask.putpixel((0, j), round(ramp(j, 0, 253) * 255))
    canvas.paste(im, (0, y), mask.resize(im.size))


def title(canvas, f, a, lines):
    n = 134
    while max(face(n).getlength(s) for s in lines) > 934:
        n -= 1
    for i, line in enumerate(lines):
        t = ramp(f, a + i * 4, 9)
        if t > 0:
            color = ink if i == 0 else jade
            y = round(480 + (i - 0.5) * n + 46 * (1 - t))
            text = Image.new("RGBA", (1080, 220))
            ImageDraw.Draw(text).text(
                (540, 109), line, font=face(n), fill=color, anchor="mm"
            )
            canvas.paste(
                text, (0, y - 110), text.getchannel("A").point(lambda x, t=t: x * t)
            )


def portrait(f, shot):
    if 352 <= f < 366 or 2109 <= f < 2152:
        return ImageOps.fit(shot, size, centering=(0.51, 0.5))
    if 225 <= f < 352:
        return Image.open(out / "portrait" / f"f{f:04d}.png").convert("RGB")
    c = Image.new("RGB", size, paper)
    if f >= 2152:
        landscape(c, f - 1350, 1038 - round(75 * ramp(f, 2152, 97)))
        brand(c, 349, round(165 + 17 * ramp(f, 2152, 25)))
        d = ImageDraw.Draw(c)
        for start, y, text, n, family, color in [
            (2163, 592, "Your gateway to the web.", 76, "display", ink),
            (2192, 773, "Free for Mac", 54, "body", jade),
            (2202, 862, "shaar.arcusis.com", 42, "label", ink),
        ]:
            if f >= start:
                d.text(
                    (540, y + round(30 * (1 - ramp(f, start, 10)))),
                    text,
                    font=face(n, family),
                    fill=color,
                    anchor="mm",
                )
        return c
    brand(c, 194, 96)
    beats = [
        (0, ("Three browsers.", "One deadline.")),
        (114, ("The wrong", "account.")),
        (577, ("Switch", "profiles.")),
        (638, ("Your favorites", "come with you.")),
        (690, ("Pin the brief.", "Open the page.")),
        (752, ("Side by", "side.")),
        (814, ("Find any tab", "across Spaces.")),
        (916, ("Even one", "you closed.")),
    ]
    a, lines = next(pair for pair in reversed(beats) if pair[0] <= f)
    if f < 2095:
        title(c, f, a, lines)
    landscape(c, f if f < 1000 else 955, 980)
    # Keep both edges of the physical screen in view, including the RTL rail.
    h = round(646 + 15 * ramp(f, a, 42))
    w = round(h * 16 / 9)
    layer = shot.resize((w, h), Image.Resampling.LANCZOS)
    inset = 28
    mask = Image.new("L", (w, h))
    ImageDraw.Draw(mask).rounded_rectangle(
        ((w - 1080) // 2 + inset, 0, (w + 1080) // 2 - inset, h - 1), 39, 255
    )
    y = 720 if f < 2095 else round(720 - 224 * ramp(f, 2095, 13))
    c.paste(layer, ((1080 - w) // 2, y), mask)
    return c


if __name__ == "__main__":
    import sys

    for f in map(int, sys.argv[1:]):
        im = Image.open(out / "preview2" / f"f{f:04d}.png")
        portrait(f, im).resize((243, 432)).save(out / f"p{f}.jpg", quality=95)
