# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Original work fixtures for the isolated native browser and opening desk."""

import shutil
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

out = Path("output/v5")
site = out / "site"
site.mkdir(parents=True, exist_ok=True)
cache = Path("output/cache")
for family in ["cabinet-grotesk", "switzer"]:
    shutil.copy(cache / (family + ".woff2"), site)
css = """
@font-face{font-family:C;src:url(cabinet-grotesk.woff2)}
@font-face{font-family:S;src:url(switzer.woff2)}
*{box-sizing:border-box}
body{background:#fffdf6;margin:0;font:2vw S,sans-serif;color:#123b30}
header{display:flex;align-items:center;justify-content:space-between;padding:2.7vw 5vw;border-bottom:1px solid #143e3326;font-size:1.65vw}
b,h1{font-family:C;font-weight:740}
header b{font-size:3.1vw}
main{padding:5vw 6vw 0}
h1{font-size:7vw;letter-spacing:-.043em;line-height:.96;margin:2vw 0 3vw}
small{font-size:1.45vw;text-transform:uppercase;letter-spacing:.12em;font-weight:650}
p{line-height:1.4;margin:1.8vw 0}
section{padding:2.1vw 0;border-top:1px solid #13372730;display:flex;align-items:center;gap:3vw}
i{font-style:normal;display:inline-grid;place-items:center;border-radius:50%;width:4.5vw;height:4.5vw;background:#daf0da;color:#153831}
strong{margin-inline-start:auto;font-size:1.6vw}
aside{padding:2.4vw 3vw;background:#fceed0;border-left:.32vw solid #de9334;line-height:1.45}
button{font:600 1.9vw S;padding:1.45vw 2.7vw;border:0;border-radius:9vw;color:white;background:#164d39}
@media(max-aspect-ratio:1/1){body{font-size:3vw} header{padding-block:4vw;font-size:2.3vw}header b{font-size:4vw} main{padding-top:8vw}h1{font-size:9vw}p{margin:4vw 0}section{padding:3.3vw 0}small,strong{font-size:2.3vw}}
"""


def page(slug, title, account, brand, body, extra=""):
    direction = "rtl" if slug == "he" else "ltr"
    color = {
        "garden": "266343",
        "brief": "df9e53",
        "studio": "286aa3",
        "call": "6553b8",
    }.get(slug, "a64d3d")
    (
        site / (slug + ".html")
    ).write_text(f"""<!doctype html><html dir="{direction}"><meta charset="utf-8"><title>{title}</title>
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'%3E%3Crect x='1' y='1' width='30' height='30' rx='9' fill='%23{color}'/%3E%3Ccircle cx='16' cy='16' r='7' fill='white'/%3E%3C/svg%3E">
<style>{css}{extra}</style><header><b>{brand}</b><span>{account}</span></header><main>{body}</main></html>""")


page(
    "brief",
    "Brief",
    "Alder   /   Mira",
    "Folio",
    """<small>Creative brief &nbsp; / &nbsp; 04</small><h1>Opening day</h1>
<p>A public garden in the heart of the city.<br>Open the gates this Saturday at nine.</p>
<aside>Keep the title on one line.<br>Give visitors a clear way to book.</aside>
<p><b>Ready for review</b></p><section><i>01</i>Garden homepage<strong>Today</strong></section>""",
)
art = """<svg viewBox="0 0 1000 520" preserveAspectRatio="xMidYMax slice"><circle cx="725" cy="163" r="108" fill="#ffb754"/>
<path fill="#9fc48f" d="M0 300Q180 90 493 236T1000 104V520H0Z"/>
<path fill="#387d5d" d="M0 170Q220 150 557 333T1000 204V520H0Z"/>
<path fill="#194939" d="M0 450Q280 325 546 305T1000 161V520H0Z"/>
<path fill="#dfdd83" d="M0 520Q146 246 464 367T1000 421V520Z"/>
<path fill="#ffeed4" d="M653 520Q276 420 650 318Q413 417 840 520Z"/>"""
for x, y, h in [
    (174, 400, 203),
    (226, 390, 144),
    (794, 337, 218),
    (843, 360, 163),
    (925, 381, 228),
    (317, 371, 126),
]:
    art += f'<ellipse cx="{x}" cy="{y - h / 2}" rx="{h * 0.102}" ry="{h / 2}" fill="#0c392d"/><rect x="{x - 2}" y="{y - 10}" width="4" height="39" fill="#674526"/>'
page(
    "garden",
    "Alder",
    "Visit &nbsp; &nbsp; &nbsp; Garden map &nbsp; &nbsp; &nbsp; Events",
    "Alder",
    """<meta name="generator" content="Folio Studio"><small>City garden &nbsp; / &nbsp; Opening Saturday</small><h1>Room to grow.</h1><button>Plan a visit</button>"""
    + art
    + "</svg>",
    """body{background:#f0f1da}svg{position:absolute;bottom:0;left:0;width:100%;height:43vh;z-index:-1}
h1{margin-top:3vw;width:34vw;font:normal 7.35vw Georgia,serif;letter-spacing:-.063em;line-height:1.05}
@media(max-aspect-ratio:1/1){svg{height:61vw}button{font-size:3vw;padding:2.5vw 5vw}h1{font-size:11vw;width:52vw}}
""",
)
(site / "garden-map.svg").write_text(
    art.replace("<svg ", '<svg xmlns="http://www.w3.org/2000/svg" ') + "</svg>"
)
for name, account in [("mail", "Personal"), ("studio", "Studio")]:
    page(
        name,
        "Inbox",
        account + " &nbsp; / &nbsp; Mira",
        "Postleaf",
        "<small>Monday &nbsp; / &nbsp; 14 June</small><h1>Inbox</h1>"
        + "".join(
            f"<section><i>{a[0]}</i><b>{a}</b>{b}<strong>{c}</strong></section>"
            for a, b, c in [
                ("Alder", "Preview link for today", "09:15"),
                ("Studio", "Garden review in ten", "09:03"),
                ("Print team", "Map proof approved", "08:47"),
                ("Jo", "New garden photos", "08:32"),
            ]
        ),
        "body{background:#eff6ff;color:#153756}",
    )
page(
    "week",
    "Week",
    "Personal &nbsp; / &nbsp; Mira",
    "Daybook",
    "<small>June &nbsp; / &nbsp; Monday 14</small><h1>This week</h1><section>09:30 <b>Garden review</b></section><section>12:15 <b>Lunch with Jo</b></section><section>18:00 <b>Pottery class</b></section>",
    "body{background:#fff1e6;color:#753c2b}",
)
page(
    "he",
    "יומן",
    "פרטי   /   מירה",
    "יומן",
    "<small>יום שני · 14 ביוני</small><h1>השבוע שלי</h1><section>09:30 פגישת צוות</section><section>12:15 ארוחת צהריים</section><section>18:00 חוג קרמיקה</section>",
)
page(
    "call",
    "Review",
    "Alder &nbsp; / &nbsp; Mira",
    "Huddle",
    """<small>Design review &nbsp; / &nbsp; 09:30</small><h1>Garden review</h1><div><article><i>M</i>Mira</article><article><i>J</i>Jo</article></div>""",
    """body{background:#132f32;color:white}div{display:flex;gap:2vw}article{display:grid;place-items:center;width:44vw;height:26vw;background:#305855;border-radius:2vw;padding:3vw}article+article{background:#36537a}i{width:12vw;height:12vw;font-size:6vw}""",
)


def lettering(img, pos, line, n, face="body", color="#10342b", anchor="lm"):
    d = ImageDraw.Draw(img)
    f = ImageFont.truetype(str(cache / f"{face}.ttf"), n)
    d.text(pos, line, fill=color, font=f, anchor=anchor)


for key in ["terminal", "wrong", "accounts", "inbox", "schedule", "portal"]:
    dark = key == "terminal"
    pic = Image.new(
        "RGB", (1540, 550 if dark else 856), "#132c2c" if dark else "#fffdf7"
    )
    d = ImageDraw.Draw(pic)
    for j, tint in enumerate(["#f17e60", "#f5c15b", "#5dc78f"]):
        x = 68 + j * 50
        d.ellipse((x - 14, 40, x + 14, 68), fill=tint)
    if key == "portal":
        d.rectangle((0, 120, 1540, 856), "#e3efdb")
        lettering(pic, (80, 248), "Alder", 110, "display")
        lettering(pic, (80, 426), "Client preview", 83, "body")
        lettering(pic, (80, 655), "Opening day   /   09:30", 54, "label")
    elif key in ("inbox", "schedule"):
        mail = key == "inbox"
        d.rounded_rectangle((238, 16, 1236, 94), 32, "#eef1ed")
        lettering(
            pic, (737, 54), "orbit.shaar.arcusis.com", 39, "label", "#2c443e", "mm"
        )
        d.rectangle((0, 120, 1540, 856), "#daeaff" if mail else "#ffe4d4")
        lettering(
            pic, (80, 222), "Studio mail" if mail else "My calendar", 90, "display"
        )
        rows = (
            [
                "Alder    /    Preview due today",
                "Jo    /    New garden photos",
                "Studio    /    Review in ten",
            ]
            if mail
            else [
                "09:30    Garden review",
                "12:15    Lunch with Jo",
                "18:00    Pottery class",
            ]
        )
        for j, row in enumerate(rows):
            y = 380 + j * 162
            d.line((80, y - 64, 1460, y - 64), fill="#aec1c4", width=3)
            lettering(pic, (80, y), row, 52)
    elif dark:
        lettering(pic, (82, 194), "$ alder preview", 60, "label", "#ffffff")
        lettering(pic, (82, 296), "Open your client workspace", 49, "label", "#cbded4")
        lettering(
            pic, (82, 414), "orbit.shaar.arcusis.com/garden", 60, "label", "#89f3bc"
        )
    elif key == "wrong":
        lettering(pic, (110, 190), "Alder    /    Client preview", 54)
        lettering(pic, (110, 370), "You’re signed in as", 112, "display")
        lettering(pic, (110, 485), "the wrong account.", 112, "display")
        d.rounded_rectangle((110, 624, 720, 754), 65, "#14543a")
        lettering(pic, (415, 689), "Switch account", 54, "body", "white", "mm")
    else:
        lettering(pic, (106, 205), "Choose a profile", 90, "display")
        for j, name in enumerate(["Studio", "Personal", "Client"]):
            y = 376 + j * 161
            d.ellipse(
                (108, y - 55, 218, y + 55), fill=["#285989", "#c77467", "#167255"][j]
            )
            lettering(pic, (270, y), name, 62)
    pic.save(out / (key + ".png"))


def title(name, words, face, size, color):
    f = ImageFont.truetype(str(face), size)
    x, y, r, b = f.getbbox(words)
    im = Image.new("RGBA", (r - x + 16, b - y + 16))
    ImageDraw.Draw(im).text((8 - x, 8 - y), words, font=f, fill=color)
    im.save(out / (name + ".png"))


title("launch", "A gateway to your web.", cache / "display.ttf", 198, "white")
title("word", "Shaar", cache / "display.ttf", 360, "#09241B")
title("tag", "Your gateway to the web.", cache / "body.ttf", 124, "#09241B")
title("free", "Free for Mac", cache / "body.ttf", 102, "#02563d")
title("url", "shaar.arcusis.com", cache / "label.ttf", 74, "#103c31")
title(
    "hebrew",
    "שער" if ImageFont.core.HAVE_RAQM else "רעש",
    "/System/Library/Fonts/SFHebrewRounded.ttf",
    214,
    "white",
)

# Native Library detail crops end in the open area below the last tab.
if "--details" in sys.argv:
    library = Image.open(out / "library.png")
    for i, x in enumerate([220, 828, 1436]):
        library.crop((x, 164, x + 572, 662)).save(out / f"space{i}.png")
    Image.open(out / "call.png").crop((475, 203, 2464, 1394)).save(out / "meeting.png")
