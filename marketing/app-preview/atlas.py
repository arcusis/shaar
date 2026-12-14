# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Original bilingual astronomy pages and WebM for the isolated profile."""

import shutil
import subprocess
from pathlib import Path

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
plane = sky(960)
with subprocess.Popen(
    [
        "ffmpeg",
        "-loglevel",
        "error",
        "-y",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-s",
        "960x540",
        "-r",
        "30",
        "-i",
        "-",
        "-c:v",
        "libvpx",
        "-deadline",
        "good",
        "-cpu-used",
        "4",
        "-b:v",
        "4M",
        "-g",
        "15",
        "-pix_fmt",
        "yuv420p",
        site / "film.webm",
    ],
    stdin=subprocess.PIPE,
) as sink:
    for frame in range(220):
        sink.stdin.write(transit(*plane, 0.52 - frame * 0.0042).tobytes())
    sink.stdin.close()
    if sink.wait():
        raise RuntimeError("WebM encoding failed")

template = """<!doctype html><html dir="{direction}"><meta charset="utf-8"><title>{title}</title>
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'%3E%3Ccircle cx='16' cy='16' r='13' fill='%2309241b' stroke='%23f5ae44' stroke-width='5'/%3E%3C/svg%3E">
<style>
@font-face{{font-family:C;src:url(cabinet-grotesk.woff2)}}@font-face{{font-family:S;src:url(switzer.woff2)}}
body{{margin:0;color:ivory;background:#070e18;font:18px S,Arial;overflow:hidden}}
header{{display:flex;justify-content:space-between;padding-inline-end:18%;align-items:center;margin:0 6%;padding-block:26px;
border-bottom:1px solid #ffffff40;font-size:15px}}b{{font:750 30px C,Arial;letter-spacing:-1px}}
main{{height:78vh;display:flex;align-items:center;margin:0 6%}}
article{{width:43%;z-index:1}}small{{font-weight:550;color:{accent};letter-spacing:2px}}
h1{{font:650 8vw/.92 C,Arial;letter-spacing:-.045em;margin:26px 0}}
p{{max-width:31vw;line-height:1.45;color:#d6e3ef}}
img{{position:absolute;inset-inline-start:14%;top:9%;width:108%;height:82%;object-fit:cover;
mask-image:radial-gradient(ellipse closest-side,black 55%,transparent)}}
video{{width:100%;height:100%;object-fit:contain}}
</style><header><b>◒ &nbsp;{brand}</b>{nav}</header><main>{body}</main>
<script>
const v=document.querySelector('video'), c=document.createElement('canvas');
c.width=960;c.height=540;
function frame(){{ c.getContext('2d').drawImage(v,0,0);return c.toDataURL('image/jpeg',.97) }}
</script></html>"""
for slug, title, heading, copy in [
    (
        "night",
        "Night sky",
        "Night<br>sky",
        "Look beyond the city lights. Follow the arc of the Milky Way across the sky.",
    ),
    (
        "eclipse",
        "Solar eclipse",
        "Solar<br>eclipse",
        "For a few minutes, the Moon passes in front of the Sun and daylight fades.",
    ),
    (
        "he",
        "ליקוי חמה",
        "ליקוי<br>חמה",
        "לרגע קצר הירח עובר בין כדור הארץ לשמש, ואור היום הולך ודועך.",
    ),
    ("film", "In orbit", "", ""),
]:
    he = slug == "he"
    night = slug == "night"
    section = (
        "מדריך לשמי הלילה"
        if he
        else "FIELD GUIDE  /  01"
        if night
        else "FIELD GUIDE  /  02"
    )
    art = "night" if night else "sun"
    body = f'<article><small>{section}</small><h1>{heading}</h1><p>{copy}</p></article><img src="{art}.jpg">'
    if slug == "film":
        body = '<video id="player" muted preload="auto" src="film.webm"></video>'
    (site / (slug + ".html")).write_text(
        template.format(
            direction="rtl" if he else "ltr",
            title=title,
            brand="מסלול" if he else "Orbit",
            accent="#83f0b4" if night else "#ffbd77",
            nav="תצפיות　　מדריכים　　סרטים"
            if he
            else "Observations　　 Field guides　　 Films",
            body=body,
        )
    )

# A blob gives the media element accurate seeking without a byte-range HTTP server.
film = site / "film.html"
film.write_text(
    film.read_text()
    .replace('src="film.webm"', "")
    .replace(
        "function frame()",
        """fetch('film.webm').then(r=>r.blob()).then(b=>v.src=URL.createObjectURL(b));
function frame()""",
    )
)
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
</style><div class="sun"></div><img class="art" src="gateway.webp">
<main><header><img src="shaar-logo.svg">Shaar</header><h1>Your gateway<br>to the web.</h1></main></html>""")

# Keep layout identical at the two viewport densities of the capture host.
for page in site.glob("*.html"):
    page.write_text(
        page.read_text().replace(
            "</style>",
            """
@media (min-width:1600px) {
  html { zoom:2 }
  body { height:717px }
  main { height:559.26px }
  article h1 { font-size:85.12px }
  p { max-width:329.84px }
  header + h1 { font-size:86.184px; margin:43.02px 0; width:585.2px }
  .sun { width:95.76px; height:95.76px }
}
</style>""",
        )
    )
