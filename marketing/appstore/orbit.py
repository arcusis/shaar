# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Authored pages served only to the disposable, offline Orbit browser."""

from pathlib import Path
from urllib.parse import quote

titles = {
    "en": "Field Notes",
    "dawn": "First Light",
    "eclipse": "Lunar Eclipse",
    "stars": "Star Maps",
    "studio": "Orbit Studio",
    "trails": "Coastal Trails",
    "he": "זריחת הירח",
}
colors = ["#027556", "#2253a2", "#bf5636", "#8a519b", "#147998", "#9a6314"]


hebrew_titles = {
    "night": "זריחת הירח",
    "dawn": "אור ראשון",
    "eclipse": "ליקוי ירח",
    "stars": "מפות כוכבים",
    "moon": "אטלס הירח",
    "guide": "מדריך לשמיים",
    "studio": "סטודיו אורביט",
    "trails": "שביל החוף",
    "map": "מפות",
    "palette": "צבעים",
    "type": "טיפוגרפיה",
    "atlas": "אטלס",
    "notes": "רשימות",
    "calendar": "לוח שנה",
    "sky": "שמיים",
    "maps": "מפות",
    "routes": "מסלולים",
    "tickets": "כרטיסים",
    "design": "עיצוב",
    "color": "צבע",
    "gallery": "גלריה",
}


def article(path, hebrew=False):
    slug = path.split("/")[-1]
    html = Path(__file__).with_name("field-notes.html").read_text()
    if slug == "he":
        return html.replace('lang="en"', 'lang="he"').encode()
    title = titles.get(slug, slug.title())
    if hebrew:
        title = hebrew_titles[slug]
        html = html.replace('lang="en"', 'lang="he"').replace("זריחת הירח", title)
        html = html.replace(
            "</style>",
            """
        @media(max-width:1000px) {
          .he h1 {font-size:56px;margin:20px 7% 12px}
          .he p {font-size:18px;line-height:1.38}
          html:lang(he) circle {cx:764px;cy:422px}
          html:lang(he) circle:last-of-type {r:72px}
        }
        </style>""",
        )
        # Inspector selects the first h1. Remove the inactive article.
        html = (
            html[: html.index('<div class="en">')]
            + html[html.index('<div class="he">') :]
        )
        if slug in ("dawn", "trails"):
            html = (
                html.replace("שמי הלילה", "לאורך החוף")
                .replace(
                    "הגענו לרכס עם רדת הערב. מעבר לעמק, מעל קו ההרים, הופיע פס דק של אור. עצרנו לרגע והבטנו מזרחה.",
                    "עם הזריחה ירדנו בשביל אל הים. סירות הדיג הראשונות כבר יצאו מהנמל, ופס של זהב נמתח עד האופק.",
                )
                .replace(
                    "עד שפרשנו את המפה, הירח כבר עלה מעל הרכס. לאורו ראינו את השביל מתפתל בין הסלעים עד לנחל.",
                    "בקצה המזח התיישבנו על לוחות העץ וחיכינו לגאות. הגלים כיסו לאט את הסלעים לרגלינו.",
                )
            )
    hue = colors[sum(map(ord, slug)) % len(colors)]
    icon = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
      <rect width="32" height="32" rx="8" fill="{hue}"/>
      <text x="16" y="24" text-anchor="middle" fill="white" font-family="Arial" font-weight="bold" font-size="22">{title[:1]}</text></svg>"""
    start = html.index("data:image/")
    html = (
        html[:start]
        + "data:image/svg+xml,"
        + quote(icon)
        + html[html.index('">', start) :]
    )
    html = html.replace("<title>Field Notes", "<title>" + title)
    if slug != "en":
        html = html.replace("Moonrise", title)
    if slug in ("dawn", "studio", "trails"):
        for a, b in zip(
            [
                "10253d",
                "456883",
                "ed9a78",
                "745c68",
                "3d485b",
                "21374a",
                "102837",
                "102838",
            ],
            [
                "145962",
                "63a39c",
                "ffe597",
                "628576",
                "3b735f",
                "185043",
                "0b382c",
                "0b382d",
            ],
        ):
            html = html.replace("#" + a, "#" + b)
        html = (
            html.replace("THE NIGHT SKY", "ALONG THE COAST")
            .replace(
                "We reached the ridge at dusk. Across the valley, a thin line of light appeared above the mountains.",
                "At sunrise we followed the trail down to the sea. The first boats were already leaving the harbor.",
            )
            .replace(
                "By the time we unfolded the map, the moon had cleared the ridge. We could see the trail all the way down to the river.",
                "A path through the pines led us to the water. We stopped at the end of the pier to watch the morning tide.",
            )
        )
    return html.encode()
