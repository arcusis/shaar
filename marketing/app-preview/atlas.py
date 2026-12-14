# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Original Orbit pages for the isolated profile."""

import shutil
import subprocess
from pathlib import Path
from urllib.parse import quote

import numpy as np
from PIL import Image

site = Path("output/site")
site.mkdir(exist_ok=True, parents=True)
for family in ("cabinet-grotesk", "switzer"):
    name = family + ".woff2"
    if not Path("output", name).exists():
        subprocess.run(
            [
                "curl",
                "-fsSL",
                "https://shaar.arcusis.com/assets/fonts/" + name,
                "-o",
                "output/" + name,
            ],
            check=True,
        )
    shutil.copy(Path("output", name), site)
rng = np.random.default_rng(831)


def sky(width, night=False):
    height = width * 9 // 16
    y, x = np.mgrid[:height, :width].astype("f")
    x, y = (x - width / 2) / height, y / height - 0.5
    r = np.hypot(x, y)
    a = np.arctan2(y, x)
    field = np.zeros_like(x)
    for i in range(1, 9):
        n = 2**i
        grid = Image.fromarray(rng.standard_normal((n, 2 * n)).astype("f"))
        field += (
            np.array(grid.resize((width, height), Image.Resampling.BICUBIC)) / n**0.42
        )
    stars = rng.random(x.shape)
    dust = np.where(stars > 0.999, rng.random(x.shape) ** 3, 0)
    for _ in range(45):
        p, q = rng.uniform(-0.85, 0.85), rng.uniform(-0.5, 0.5)
        d = (x - p) ** 2 + (y - q) ** 2
        dust += 0.32 * np.exp(-d / 0.00005) + np.exp(-d / 0.000003)
    base = np.array([3, 9, 18]) + dust[..., None] * 215
    if night:
        cloud = np.exp(-10 * (y - 0.48 * x + 0.14 * field) ** 2) * np.exp(0.7 * field)
        colors = base + cloud[..., None] * [24, 71, 112]
        colors += np.maximum(0, field[..., None]) * [22, 31, 53]
        for i in range(1, 5):
            ring = np.abs(np.hypot(x + 0.35, y - 0.15) - i * 0.225)
            colors += np.maximum(0, 1 - ring * 950)[..., None] * [95, 145, 140]
        return colors
    rays = sum(np.sin(i * a + rng.uniform(0, 6) + 2 * r) for i in range(3, 270, 3))
    h = np.maximum(r - 0.262, 0)
    glow = np.exp(-h * (13 + 0.48 * rays + 2 * field))
    base += glow[..., None] * [255, 113, 30]
    base += (np.exp(-h * 74) + np.exp(-h * 450))[..., None] * [255, 218, 158]
    base[r < 0.262] = [255, 246, 201]
    return x, y, base.astype("f")


def transit(x, y, sun, offset):
    d = np.hypot(x - offset, y + 0.18 * offset) - 0.253
    mask = np.clip(d * 550 + 0.5, 0, 1)[..., None]
    return ((1 - mask) * [7, 12, 21] + mask * sun).clip(0, 255).astype("uint8")


Image.fromarray(sky(1920, True).clip(0, 255).astype("uint8")).save(
    site / "night.jpg", quality=96
)
Image.fromarray(transit(*sky(1920), 0.005)).save(site / "sun.jpg", quality=97)

template = """<!doctype html><html lang="en"><meta charset=utf-8>
<title>TITLE</title><link rel="icon" href="data:image/svg+xml,ICON">
<style>
@font-face{font-family:C;src:url(cabinet-grotesk.woff2)}
@font-face{font-family:S;src:url(switzer.woff2)}
html,body{height:100%;margin:0;overflow:hidden}
body{background:#faf8ee;color:#013c3c;font:500 18px S}
header{position:absolute;top:8%;left:8%;display:flex;align-items:center;gap:12px}
header:before{content:"";width:32px;height:16px;border:3px solid;border-radius:50%;transform:rotate(-35deg)}
main{position:absolute;top:31%;left:8%}.studio main{top:26%}
h1{font:700 86px/.94 C;letter-spacing:-.052em;margin:0 0 32px}
button{background:#026748;color:white;font:550 18px S;padding:15px 26px;border:none;border-radius:40px}
svg{position:absolute;right:-8%;width:67%;top:50%;transform:translateY(-50%)}
pre{font:19px/1.65 Menlo;white-space:pre-wrap}
.notes main{top:21%;width:87%}.notes h1{font-size:58px}
.night,.eclipse,.lunar{color:white;background:#031121 center/cover}
.eclipse h1{max-width:310px}.eclipse main{top:55%}@media(max-width:570px){.eclipse h1{max-width:none}}.night h1{text-shadow:0 2px 20px #03254699}.night{background-image:url(night.jpg)}.eclipse{background-image:url(sun.jpg)}
.lunar{background:linear-gradient(130deg,#264365,#0a192c)}
.lunar svg{width:48%;right:4%}
.valley{background:linear-gradient(#ffd499,#ffe9c3);color:#562317}
.valley svg{width:100%;right:0;top:auto;bottom:0;transform:none}
.valley main{top:24%}
@media(max-width:780px){h1{font-size:62px}.studio svg{right:-20%}}
@media(max-width:570px){h1{font-size:54px}.night main{top:23%}
.eclipse main,.lunar main{top:auto;bottom:3%}.eclipse h1,.lunar h1{font-size:36px;margin:0 0 14px}
.lunar svg{width:76%;top:42%;right:12%}}
@media(min-width:1600px){html{zoom:2}}
</style><body class="SLUG">ART<header>Orbit / SECTION</header><main><h1>HEADING</h1>EXTRA</main></body></html>"""
rings = (
    '<svg viewBox="-300 -300 600 600">'
    + "".join(
        f'<ellipse rx="125" ry="262" fill="none" stroke="hsl({162 - i},76%,{20 + i}%)" stroke-width="4" transform="rotate({i * 5}) translate(0 -18)"/>'
        for i in range(36)
    )
    + "</svg>"
)
hills = (
    '<svg viewBox="0 0 1000 540"><circle cx="715" cy="190" r="114" fill="#fffbd1"/>'
    + "".join(
        f'<path fill="{color}" d="M0 {y} Q200 {y + d} 480 {y} T1000 {y} V540H0Z"/>'
        for y, d, color in [
            (260, 210, "#eda067"),
            (310, -190, "#cd634c"),
            (367, 150, "#98374a"),
            (440, -185, "#602842"),
            (475, 150, "#37243b"),
        ]
    )
    + "</svg>"
)
moons = (
    '<svg viewBox="0 0 400 100">'
    + "".join(
        f'<circle cx="{x}" cy="50" r="42" fill="#ffefc2"/><circle cx="{x + dx}" cy="44" r="39" fill="#142a43"/>'
        for x, dx in [(50, 18), (350, -18)]
    )
    + '<circle cx="150" cy="50" r="42" fill="#ffefc2"/><circle cx="250" cy="50" r="42" fill="#ffefc2"/><path d="M250 8a42 42 0 0 1 0 84" fill="#142a43"/></svg>'
)
pages = [
    (
        "studio",
        "Orbit Studio",
        "Design",
        "Orbit<br>Studio",
        rings,
        '<button aria-label="Explore collection" id="explore">Explore collection</button>',
    ),
    ("night", "Night sky", "Astronomy", "Night sky", "", ""),
    ("eclipse", "Solar eclipse", "Astronomy", "Solar eclipse", "", ""),
    ("lunar", "Moon phases", "Astronomy", "Moon phases", moons, ""),
    ("valley", "Valley walks", "Outdoors", "Valley walks", hills, ""),
    ("notes", "Design notes", "Studio", "Design notes", "", "<pre></pre>"),
]
for slug in [
    "garden",
    "dawn",
    "drafts",
    "calendar",
    "palette",
    "atlas",
    "stars",
    "library",
    "trails",
    "photos",
]:
    pages.append((slug, slug.capitalize(), "Collection", slug.capitalize(), "", ""))
for i, (slug, title, section, heading, art, extra) in enumerate(pages):
    color = ["#026748", "#1666a4", "#d06223", "#40518b", "#bb495b", "#386d56"][i % 6]
    icon = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><rect width="40" height="40" rx="11" fill="{color}"/><text x="20" y="30" text-anchor="middle" font-family="Helvetica" font-weight="bold" font-size="28" fill="white">{title[0]}</text></svg>'
    page = (
        template.replace("TITLE", title)
        .replace("ICON", quote(icon))
        .replace("SLUG", slug)
        .replace("ART", art)
        .replace("SECTION", section)
        .replace("HEADING", heading)
        .replace("EXTRA", extra)
    )
    (site / (slug + ".html")).write_text(page)

shutil.copy("../../website/art/gateway.webp", site)
shutil.copy("../../Branding/shaar-logo.svg", site)
(
    site / "gateway.html"
).write_text("""<!doctype html><html lang="en"><meta charset="utf-8">
<title>Shaar</title><link rel="icon" href="shaar-logo.svg">
<style>
@font-face{font-family:C;src:url(cabinet-grotesk.woff2)}
body{margin:0;height:100vh;overflow:hidden;background:linear-gradient(#cceaf2,#faf9ed 65%);color:#09241b}
header{display:flex;gap:12px;align-items:center;font:740 38px C;letter-spacing:-1.5px}
header img{width:46px}main{position:absolute;top:12%;left:7%}
h1{font:690 8.1vw/.94 C;letter-spacing:-.055em;margin:6vh 0;width:55vw}
.art{position:absolute;width:110%;bottom:0;right:0}
.sun{position:absolute;right:26%;bottom:36%;width:9vw;height:9vw;border-radius:50%;
background:linear-gradient(#fff5c1,#ffcb51);box-shadow:0 0 75px 25px #ffefa6}
@media(min-width:1600px){html{zoom:2}body{height:717px}h1{font-size:86px;margin:43px 0;width:585px}.sun{width:96px;height:96px}}</style><div class="sun"></div><img class="art" src="gateway.webp">
<main><header><img src="shaar-logo.svg">Shaar</header><h1>Your gateway<br>to the web.</h1></main></html>""")
