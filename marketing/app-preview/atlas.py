# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Original Orbit pages for the isolated profile."""

import json
import os
import shutil
import subprocess
from pathlib import Path
from urllib.parse import quote

import numpy as np
from fontTools.ttLib import TTFont
from PIL import Image, ImageDraw, ImageFont, features

hebrew = os.environ.get("SHAAR_MARKETING_LOCALE") == "he"
if hebrew and not features.check("raqm"):
    # Without libraqm Pillow draws Hebrew in logical order, which reads backwards.
    raise SystemExit("Hebrew needs Pillow with libraqm; see README.md.")
out = Path("output-he" if hebrew else "output")
strings = json.loads(Path("he.json").read_text())["strings"] if hebrew else {}


def translate(content):
    for source in sorted(strings, key=len, reverse=True):
        content = content.replace(source, strings[source])
    return content


site = out / "site"
site.mkdir(exist_ok=True, parents=True)
if hebrew:
    shutil.copy(out / "heebo.ttf", site)
for family in () if hebrew else ("cabinet-grotesk", "switzer"):
    name = family + ".woff2"
    if not (out / name).exists():
        subprocess.run(
            [
                "curl",
                "-fsSL",
                "https://shaar.arcusis.com/assets/fonts/" + name,
                "-o",
                out / name,
            ],
            check=True,
        )
    shutil.copy((out / name), site)


def slides():
    """Original, silent screen share for the Orbit review call."""
    face = TTFont(site / ("heebo.ttf" if hebrew else "cabinet-grotesk.woff2"))
    face.flavor = None
    face.save(out / "slide.ttf")

    def font(size):
        f = ImageFont.truetype(out / "slide.ttf", size)
        f.set_variation_by_axes([690])
        return f

    title, body, caption = font(78), font(38), font(26)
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
            "libvpx-vp9",
            "-threads",
            "4",
            "-speed",
            "5",
            "-crf",
            "16",
            "-b:v",
            "0",
            "-pix_fmt",
            "yuv420p",
            site / "review.webm",
        ],
        stdin=subprocess.PIPE,
    ) as encode:
        for i in range(85):
            im = Image.new("RGB", (960, 540), "#194ca9")
            d = ImageDraw.Draw(im)
            for j in range(16):
                a = 2 * np.pi * j / 16 + i * 0.005
                r = np.array([np.cos(a), np.sin(a)])
                side = np.array([-r[1], r[0]])
                d.polygon(
                    [
                        tuple([714, 238] + x * r + y * side)
                        for x, y in [(59, 0), (210, 0), (168, 49), (47, 19)]
                    ],
                    fill="#bbdcfe" if j % 2 else "#d7fa5c",
                )
            d.text(
                (52, 40),
                "מורו   /   אריזות" if hebrew else "Morrow   /   Packaging",
                font=body,
                fill="white",
            )
            d.multiline_text(
                (52, 146),
                "קולקציית\nהאביב" if hebrew else "Spring\ncollection",
                font=title,
                spacing=-8,
                fill="white",
            )
            d.rounded_rectangle((36, 423, 462, 502), radius=40, fill="#102c65")
            d.text(
                (62, 446),
                "מיה משתפת מסך" if hebrew else "MK    Mia Kim · Presenting",
                font=caption,
                fill="white",
            )
            for j in range(6):
                h = 6 + int(16 * (1 + np.sin(i * 0.34 + j * 1.1)) / 2)
                x = 378 + j * 10
                d.rounded_rectangle(
                    (x, 462 - h, x + 5, 462 + h), radius=2, fill="#d7fa5c"
                )
            encode.stdin.write(im.tobytes())
        encode.stdin.close()
        if encode.wait():
            raise RuntimeError("Screen share encoding failed")


slides()
mastheads = [
    ("Kelmoraft", "team@orbit.shaar.arcusis.com", "TM", "#016949", "#edf6ef"),
    ("Morrow", "studio@orbit.shaar.arcusis.com", "MS", "#1d49a5", "#eaf0fd"),
    ("Dayleaf", "home@orbit.shaar.arcusis.com", "HM", "#a93d51", "#fff0e9"),
]


def local_page(html):
    if not hebrew:
        return html
    return (
        html.replace('lang="en"', 'lang="he" dir="rtl"')
        .replace("cabinet-grotesk.woff2", "heebo.ttf")
        .replace("switzer.woff2", "heebo.ttf")
        .replace("left", "TEMP")
        .replace("right", "left")
        .replace("TEMP", "right")
        .replace(
            "</style>",
            """
            h1,h2,h3,header b,.poster b,body,button{letter-spacing:0;line-height:1.12}
            pre,.authorize b,nav span,em,.studio footer{direction:ltr}
            .notes pre{text-align:right;font-family:Menlo,system-ui}
            .art{transform:scaleX(-1)}
            .authorize b{display:inline-block}
            </style>""",
        )
    )


template = local_page(Path("orbit.html").read_text())


def page(slug, title, index, content):
    title = translate(title)
    content = translate(content)
    brand, account, initials, accent, wash = mastheads[index]
    color = {
        "inbox": "#02705a",
        "calendar": "#e56b31",
        "files": "#1372cb",
        "reviews": "#294296",
        "plans": "#9953ba",
        "assets": "#00929b",
        "letters": "#b53554",
        "photos": "#ef9139",
    }.get(slug, accent)
    icon = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40"><rect width="40" height="40" rx="11" fill="{color}"/><text x="20" y="30" text-anchor="middle" font-family="Helvetica" font-weight="bold" font-size="28" fill="white">{title[0]}</text></svg>'
    markup = template
    for key, value in {
        "TITLE": title,
        "ICON": quote(icon),
        "ACCENT": accent,
        "WASH": wash,
        "SLUG": slug,
        "BRAND": brand,
        "ACCOUNT": account,
        "INITIALS": initials,
        "CONTENT": content,
    }.items():
        markup = markup.replace(key, value)
    (site / (slug + ".html")).write_text(markup)


chart = "M0 158 C50 155 70 98 120 107 S200 160 260 103 S356 27 405 66 S495 152 577 85 S645 85 722 56 S800 8 870 12"
page(
    "studio",
    "Weekly report",
    0,
    f"""<section><h1>Weekly report</h1><button id="publish" aria-label="Share report">Share report</button></section>
<article><small>Store visits &nbsp; / &nbsp; Last 7 days</small><section><h2>24,860</h2><em>↑ 18.2%</em></section>
<svg viewBox="0 0 870 190" preserveAspectRatio="none"><defs><linearGradient id="a" x2="0" y2="1"><stop stop-color="#68e59a"/><stop offset="1" stop-color="#f7fffb"/></linearGradient></defs>
<path d="M0 30H870M0 95H870M0 160H870" stroke="#dce6df" stroke-dasharray="4 6"/>
<path d="{chart}V190H0Z" fill="url(#a)"/><path d="{chart}" stroke="#017553" stroke-width="6" fill="none"/></svg>
<footer>{"".join("<span>" + i + "</span>" for i in ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])}</footer></article>
<div class="row">Product views <strong>15,204</strong></div>""",
)
flower = (
    '<svg viewBox="-240 -240 480 480">'
    + "".join(
        f'<path d="M59 0H210L168 49L47 19Z" transform="rotate({i * 22.5})" fill="{["#d7fa5c", "#bbdcfe"][i % 2]}"/>'
        for i in range(16)
    )
    + "</svg>"
)
page(
    "portal",
    "Client portal",
    1,
    f"""<h1>Client portal</h1><div class="poster">{flower}<b>Spring<br>collection</b></div>
<section><h2>Packaging</h2><button>Review files</button></section><p>Round 03 &nbsp; · &nbsp; Ready for review</p>""",
)
page(
    "brief",
    "Launch brief",
    1,
    """<h1>Launch brief</h1><article><p><small>Spring collection &nbsp; / &nbsp; Round 03</small></p><h2>Packaging direction</h2><p>Carry the blue wrap across the full set. Keep the lime seal on the front of each box.</p><div class="row">Print proof<strong>Friday</strong></div></article>""",
)
page(
    "tasks",
    "Checklist",
    1,
    """<h1>Checklist</h1><article><div class="row">✓ &nbsp; Review artwork<strong>Done</strong></div><div class="row">○ &nbsp; Approve colors<strong>Today</strong></div><div class="row">○ &nbsp; Send to print<strong>Friday</strong></div></article>""",
)
page(
    "agenda",
    "My week",
    2,
    """<section><h1>Thursday, May 8</h1><button>New event</button></section><article>"""
    + "".join(
        f'<div class="row"><b>{time}</b><div><h3>{event}</h3><small>{place}</small></div></div>'
        for time, event, place in [
            ("8:30 AM", "Breakfast with Sam", "Market Square"),
            ("12:15 PM", "Pick up prints", "Paper shop"),
            ("4:00 PM", "Studio visit", "River Street"),
            ("6:30 PM", "Pottery class", "Workshop 2"),
        ]
    )
    + "</article>",
)
page(
    "notes",
    "Design notes",
    0,
    """<h1>Design notes</h1><pre></pre><article><small>Team review &nbsp; / &nbsp; Morrow</small><p></p><h2>Spring collection</h2><p>01 &nbsp; Check print colors</p><p>02 &nbsp; Review the wrap</p><p>03 &nbsp; Send final proof</p></article>""",
)
page(
    "authorize",
    "Terminal access",
    0,
    """<article><b>&gt;_ &nbsp; Kelmoraft CLI</b><h2>Authorize terminal access?</h2><p>Signed in as<br><strong>team@orbit.shaar.arcusis.com</strong></p><button>Continue</button></article>""",
)
page(
    "meet",
    "Design review",
    0,
    """<section><h2>Design review</h2><button class="off">Join meeting</button><small class="on">Mia is presenting</small></section>
<video id="v" muted playsinline preload="auto" ></video>
<script>const v=document.querySelector("video");
fetch("review.webm").then(r=>r.blob()).then(b=>v.src=URL.createObjectURL(b));</script>""",
)
for i, slugs in enumerate(
    [
        ["inbox", "calendar", "files"],
        ["reviews", "plans", "assets"],
        ["letters", "photos", "garden", "travel"],
    ]
):
    for slug in slugs:
        title = {"garden": "Garden plan", "travel": "Itinerary"}.get(
            slug, slug.capitalize()
        )
        page(slug, title, i, "<h1>" + title + "</h1><p>Recently opened</p>")

shutil.copy("../../website/art/gateway.webp", site)
shutil.copy("../../Branding/shaar-logo.svg", site)
gateway = """<!doctype html><html lang="en"><meta charset="utf-8">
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
<main><header><img src="shaar-logo.svg">Shaar</header><h1>Your gateway<br>to the web.</h1></main></html>"""
(site / "gateway.html").write_text(local_page(translate(gateway)))
