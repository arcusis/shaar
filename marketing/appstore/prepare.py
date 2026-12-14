# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import hashlib
import os
import subprocess
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

hebrew = os.environ.get("SHAAR_MARKETING_LOCALE") == "he"
out = Path("output-he" if hebrew else "output")
fonts = out / "fonts"
fonts.mkdir(parents=True, exist_ok=True)
for name, weight, digest in [
    (
        "cabinet-grotesk",
        700,
        "8d5d1213c3913508dcf8b2c76c8c0a91a559529736fab33ad89a5c7030a1d8d9",
    ),
    (
        "switzer",
        450,
        "d1bf801ffb1a6096def70a7c532255722ad87d948b13a8a586e342f7091f8ee4",
    ),
    (
        "geist-mono",
        550,
        "684ad5b531f81d43c1e8c7038262d5db7cdc1f68006e04d6c7769efa8d33c8cc",
    ),
]:
    path = fonts / f"{name}.woff2"
    if not path.exists():
        prefix = "" if name == "geist-mono" else "fonts/"
        subprocess.run(
            [
                "curl",
                "-fsSL",
                f"https://shaar.arcusis.com/assets/{prefix}{path.name}",
                "-o",
                path,
            ],
            check=True,
        )
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise ValueError(f"Review website font change: {name}")
    font = instantiateVariableFont(TTFont(path), {"wght": weight})
    font.flavor = None
    font.save(path.with_suffix(".ttf"))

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
