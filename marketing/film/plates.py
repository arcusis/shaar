# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import subprocess
import sys
from pathlib import Path
from urllib.request import urlretrieve

import numpy as np
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from PIL import Image, ImageDraw, ImageFont

cache = Path("output/cache")
cache.mkdir(parents=True, exist_ok=True)
site = Path("../../website")
for key, file, weight in [
    ("display", "fonts/cabinet-grotesk", 730),
    ("body", "fonts/switzer", 475),
    ("label", "geist-mono", 550),
]:
    source = cache / (Path(file).name + ".woff2")
    if not source.exists():
        urlretrieve(f"https://shaar.arcusis.com/assets/{file}.woff2", source)
    font = instantiateVariableFont(TTFont(source), {"wght": weight})
    font.flavor = None
    font.save(cache / f"{key}.ttf")


def save(name, image):
    image = image.convert("RGBA")
    if not name.startswith("pip-"):
        image.save(cache / f"{name}.png")
    (cache / f"{name}.raw").write_bytes(
        np.array(image.size, "<u4").tobytes() + image.tobytes()
    )


subprocess.run(
    [
        "rsvg-convert",
        "-w",
        "960",
        "../../Branding/shaar-logo.svg",
        "-o",
        cache / "mark.png",
    ],
    check=True,
)
mark = Image.open(cache / "mark.png")
save("logo", mark.crop(mark.getbbox()))
if "--brand-only" in sys.argv:
    sys.exit(0)
save("land", Image.open(site / "art/gateway.webp"))


def lettering(name, text, face, size, color):
    f = ImageFont.truetype(str(cache / f"{face}.ttf"), size * 2)
    image = Image.new("RGBA", (int(f.getlength(text)) + size, 4 * size))
    ImageDraw.Draw(image).text((size // 2, 0), text, font=f, fill=color)
    save(name, image.crop(image.getbbox()))


ink = "#09241B"
paper = "#F9F9F3"
lettering("name", "Shaar", "display", 200, ink)
lettering("tag", "Your gateway to the web.", "body", 64, ink)
lettering("free", "Free for Mac", "body", 52, "#026748")
lettering("url", "shaar.arcusis.com", "label", 38, ink)

root = Path("output/captures")


# Camera-ready concept props. Exact native surfaces stay separate.
def font(n, face="display"):
    return ImageFont.truetype(str(cache / f"{face}.ttf"), n)


def prop(w, h, bg="white"):
    global canvas, d
    canvas = Image.new("RGBA", (w, h), bg)
    d = ImageDraw.Draw(canvas)


def text(x, y, title, n, color=ink, face="display", anchor="lm"):
    d.text((x, y), title, font=font(n, face), fill=color, anchor=anchor)


def dot(x, y, r, color):
    d.ellipse((x - r, y - r, x + r, y + r), fill=color)


def avatar(x, y, r, color):
    dot(x, y, r, color)
    dot(x, y - r * 0.22, r * 0.22, paper)
    d.pieslice(
        (x - r * 0.49, y + r * 0.1, x + r * 0.49, y + r * 0.91), 180, 360, fill=paper
    )


def gem(x, y, r):
    dot(x, y, r, "#015C4C")
    d.arc(
        (x - r * 0.71, y - r * 0.71, x + r * 0.71, y + r * 0.71),
        205,
        515,
        fill="#C8F736",
        width=round(0.115 * r),
    )
    dot(x + r * 0.42, y - r * 0.45, r * 0.19, "#83F0B4")


for key, title, color in [
    ("personal", "Personal", "#238059"),
    ("research", "Work", "#24538C"),
]:
    prop(1160, 300)
    avatar(158, 150, 105, color)
    text(320, 150, title, 117)
    save(key, canvas)

prop(960, 644)
for j, col in enumerate(["#F8AF76", "#E9CD53", "#83D394"]):
    dot(56 + j * 46, 48, 14, col)
avatar(480, 189, 77, "#24538C")
text(480, 342, "Sign in again", 83, anchor="mm")
d.rounded_rectangle((205, 445, 755, 555), 55, fill=ink)
text(480, 498, "Continue", 48, paper, "body", "mm")
save("signin", canvas)
prop(980, 228)
gem(112, 114, 70)
text(230, 112, "Solar eclipse", 72)
d.line((874, 96, 914, 136), fill=ink, width=6)
d.line((914, 96, 874, 136), fill=ink, width=6)
save("transit", canvas)


def glyph(key, points):
    prop(512, 512, (0, 0, 0, 0))
    d.polygon(points, fill=paper)
    save(key, canvas)


glyph("bookmark", [(117, 64), (395, 64), (395, 460), (256, 357), (117, 460)])
glyph(
    "cursor",
    [(74, 42), (432, 271), (288, 294), (364, 439), (284, 478), (205, 326), (90, 440)],
)
glyph(
    "star",
    [
        (256 + r * np.sin(i * np.pi / 5), 256 - r * np.cos(i * np.pi / 5))
        for i in range(10)
        for r in [226 if i % 2 == 0 else 108]
    ],
)
prop(512, 512, (0, 0, 0, 0))
d.ellipse((106, 52, 406, 352), outline=paper, width=53)
d.line((256, 329, 256, 459), fill=paper, width=58)
d.line((256, 417, 354, 417), fill=paper, width=54)
save("key", canvas)
prop(512, 512, (0, 0, 0, 0))
gem(256, 256, 250)
save("fly", canvas)
for key, title in [
    ("pin", "Pins."),
    ("favorites", "Favorites."),
    ("copy", "Copy for AI"),
]:
    lettering(key, title, "display", 130, paper)

prop(1600, 782, "#FCFBF6")
d.rounded_rectangle((66, 64, 1534, 164), 50, fill="#E5EEE8")
text(123, 114, "New prompt", 40, face="label")
text(80, 275, "Make this heading fit on one line.", 81)
d.line((80, 373, 1520, 373), fill="#CCDAD2", width=3)
canvas.paste(
    Image.open(root / "article.png").crop((514, 668, 1074, 1035)).resize((320, 210)),
    (80, 452),
)
save("chat", canvas)
prop(1060, 246, (0, 0, 0, 0))
for i, line in enumerate(
    [
        "Attached browser context from",
        "https://orbit.shaar.arcusis.com/eclipse",
        "<h1>Solar<br>eclipse</h1>",
    ]
):
    text(0, 40 + 81 * i, line, 40, ink, "label")
save("prompt", canvas)

for key in ["home", "sky", "split", "inspect", "article"]:
    save(key, Image.open(root / f"{key}.png"))
save("permissions", Image.open(root / "site-controls.png").crop((1864, 434, 2496, 748)))
for key, src in [("dock", "home"), ("workDock", "sky")]:
    save(key, Image.open(root / f"{src}.png").crop((8, 76, 411, 612)))
for key, src in [("scope", "local"), ("global", "global")]:
    prop(1460, 318)
    gem(146, 159, 92)
    text(288, 118, "Orbit", 78)
    text(288, 211, "Extension", 46, "#577067", "body")
    control = Image.open(root / f"{src}.png").convert("RGBA")
    control = control.resize(
        (control.width * 2, control.height * 2), Image.Resampling.LANCZOS
    )
    canvas.alpha_composite(control, (1440 - control.width, 159 - control.height // 2))
    save(key, canvas)
save("example", Image.open(root / "research.png"))
