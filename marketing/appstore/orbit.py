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


def article(path):
    slug = path.split("/")[-1]
    html = Path(__file__).with_name("field-notes.html").read_text()
    if slug == "he":
        return html.replace('lang="en"', 'lang="he"').encode()
    title = titles.get(slug, slug.title())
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
