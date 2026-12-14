# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from pathlib import Path
import subprocess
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
    image.save(cache / f"{name}.png")
    (cache / f"{name}.raw").write_bytes(
        np.array(image.size, "<u4").tobytes() + image.tobytes()
    )


def capture(name, box=None):
    image = Image.open(site / f"screens/{name}.webp").convert("RGBA")
    return image.crop(box) if box else image


subprocess.run(["rsvg-convert", "-w", "960", "../../Branding/shaar-logo.svg",
                "-o", cache / "mark.png"], check=True)
mark = Image.open(cache / "mark.png")
save("logo", mark.crop(mark.getbbox()))
save("land", Image.open(site / "art/gateway.webp"))
save("profiles", capture("profiles", (411, 66, 823, 370)))
save("color", capture("profiles", (846, 67, 1788, 890)))
save("search", capture("command-t", (1062, 766, 2218, 1293)))
save("tools", capture("extensions", (2728, 84, 2849, 146)))
save("controls", capture("site-controls", (2183, 445, 2817, 1024)))
save("private", capture("private-window-light", (705, 203, 1905, 1080)))
save("rtl", capture("hebrew-window", (2466, 0, 2880, 630)))
save("ltr", capture("extensions", (0, 0, 414, 630)))
pip = np.array(capture("picture-in-picture"))
# Remove the blank player matte, preserving the native translucent controls.
pip[:, :, 3] = np.clip(np.linalg.norm(pip[:, :, :3].astype(float) - pip[0, 0, :3], axis=2)*4, 0, 255)
save("pip", Image.fromarray(pip))


def lettering(name, text, face, size, color):
    f = ImageFont.truetype(str(cache / f"{face}.ttf"), size * 2)
    image = Image.new("RGBA", (int(f.getlength(text)) + size, 4 * size))
    ImageDraw.Draw(image).text((size//2, 0), text, font=f, fill=color)
    save(name, image.crop(image.getbbox()))


ink = "#09241B"
paper = "#F9F9F3"
lettering("name", "Shaar", "display", 200, ink)
lettering("tag", "Your gateway to the web.", "body", 64, ink)
lettering("free", "Free for Mac", "body", 52, "#026748")
lettering("url", "shaar.arcusis.com", "label", 38, ink)
for i, (label, title, detail) in enumerate([
    ("SPACES  /  PROFILES", "Switch Spaces.", "Keep sign-ins separate with profiles."),
    ("COMMAND–T", "Open Nativ.", "Find tabs, bookmarks and commands."),
    ("GLOBAL EXTENSIONS", "Sign in once.", "Use one extension across profiles."),
    ("SITE CONTROLS", "You decide.", "Choose what each site can access."),
    ("PRIVATE WINDOWS", "Browse privately.", "Keep visits out of saved history."),
    ("HEBREW", "Right to left.", "From the sidebar to Settings."),
    ("PICTURE IN PICTURE", "Stay in view.", "Switch tabs. Keep watching."),
    ("PRIVACY", "HTTPS-first.", "Get a warning before loading public HTTP pages."),
]):
    dark = i in (1, 2, 4, 6, 7)
    lettering(f"label{i}", label, "label", 36, "#C8F736" if dark else "#026748")
    lettering(f"title{i}", title, "display", 150, paper if dark else ink)
    lettering(f"detail{i}", detail, "body", 46, paper if dark else ink)
