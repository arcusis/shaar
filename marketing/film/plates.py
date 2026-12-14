# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import json
import subprocess
from pathlib import Path
from urllib.request import urlretrieve

import numpy as np
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from PIL import Image, ImageDraw, ImageFilter, ImageFont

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
details = {
    "profiles": ("profiles", (413, 68, 821, 382)),
    "search": ("query4", (901, 644, 2058, 1094)),
    "choice": ("selected", (901, 644, 2058, 1094)),
    "permissions": ("site-controls", (1864, 434, 2496, 1105)),
    "incognito": ("private", (878, 186, 2084, 677)),
    "protection": ("private", (878, 682, 2084, 1015)),
}
for shot in json.loads(Path("edit.json").read_text())["film"]:
    if len(shot) == 2:
        continue
    _, key, label, title = shot
    light = key in details or key == "warning"
    lettering(key + "Label", label, "label", 52, "#026748" if light else "#C8F736")
    lettering(key + "Title", title, "display", 196, ink if light else paper)
    if key in ("player", "cinema"):
        continue
    if key == "warning":
        image = Image.open(site / "screens/https-first-warning.png").crop(
            (965, 306, 2310, 1285)
        )
    else:
        file, box = details.get(key, ("article" if key == "back" else key, None))
        image = Image.open(root / f"{file}.png")
        if box:
            # Reconstruct closeups once with Lanczos before subpixel camera moves.
            image = image.crop(box).convert("RGB")
            factor = 4 if key == "profiles" else 3
            image = image.resize(
                (image.width * factor, image.height * factor), Image.Resampling.LANCZOS
            ).filter(
                ImageFilter.UnsharpMask(radius=factor * 0.72, percent=78, threshold=4)
            )
    if key == "query4":
        # Focus on the native launcher without leaving partial headlines behind it.
        for i in range(1, 5):
            page = Image.open(root / f"query{i}.png")
            box = details["search"][1]
            mask = Image.new("L", page.size, 255)
            ImageDraw.Draw(mask).rectangle((418, 150, 2545, 1584), fill=0)
            ImageDraw.Draw(mask).rounded_rectangle(box, radius=35, fill=255)
            save(
                f"step{i}",
                Image.composite(page, page.filter(ImageFilter.GaussianBlur(21)), mask),
            )
        continue
    save(key, image)

save("controls", Image.open(root / "controls.png"))
for frame in range(150):
    save(f"pip-{frame}", Image.open(root / f"pip-{frame}.png"))
