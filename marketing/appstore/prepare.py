# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Prepare the fonts and the sky artwork that the App Store pictures use.

import os
import subprocess
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

hebrew = os.environ.get("SHAAR_MARKETING_LOCALE") == "he"
out = Path("output-he" if hebrew else "output")
fonts = out / "fonts"
fonts.mkdir(parents=True, exist_ok=True)
root = Path("../..")
website_fonts = {
    "arcusis-sans-700": (root / "website/fonts/ArcusisSans.woff2", 700),
    "arcusis-sans-450": (root / "website/fonts/ArcusisSans.woff2", 450),
    "geist-mono": (root / "website/dist/assets/geist-mono.woff2", 550),
}
for name, (source, weight) in website_fonts.items():
    font = instantiateVariableFont(TTFont(source), {"wght": weight})
    font.flavor = None
    font.save(fonts / f"{name}.ttf")

if hebrew:
    for weight in (700, 450):
        font = instantiateVariableFont(TTFont(out / "heebo.ttf"), {"wght": weight})
        font.save(fonts / f"heebo-{weight}.ttf")

# Keep the same projection and vector paths as the website's animated sky.
source = Path("../../website/src/components/landscape.ts").read_text()
art = source[source.index("<defs>") : source.index("</svg>")]
for night in [False, True]:
    colors = ("061932", "1b3d64", "738db5") if night else ("bde4f5", "e6f6f4", "fff4cf")
    hide = ".sun-body,.clouds,.birds" if night else ".moon-body,.stars"
    svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 900">
    <style>{hide} {{display:none}}</style>
    <linearGradient id="sky" x2="0" y2="1">
    <stop stop-color="#{colors[0]}"/><stop offset=".5" stop-color="#{colors[1]}"/>
    <stop offset=".78" stop-color="#{colors[2]}"/></linearGradient>
    <rect width="1600" height="900" fill="url(#sky)"/>
    {art.replace(" data-sun ", " ").replace(" data-moon ", " ")}
    </svg>"""
    filename = "night" if night else "day"
    subprocess.run(
        ["rsvg-convert", "-w", "4320", "-o", f"{out}/inputs/{filename}.png"],
        input=svg.encode(),
        check=True,
    )
subprocess.run(
    [
        "rsvg-convert",
        "-w",
        "512",
        "../../Branding/shaar-logo.svg",
        "-o",
        f"{out}/inputs/logo.png",
    ],
    check=True,
)
