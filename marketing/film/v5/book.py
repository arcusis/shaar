# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Gate A review book. One story beat and corresponding image per page."""

import os
import itertools
import json
import sys
from pathlib import Path

from PIL import Image
from reportlab.lib.colors import HexColor
from reportlab.lib.utils import simpleSplit
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfgen.canvas import Canvas

data = json.loads(Path(os.environ["SHAAR_SOUND_SESSION"]).parent / "film-cues.json".read_text())
out = Path("output/v5")
for face in ["display", "body", "label"]:
    pdfmetrics.registerFont(TTFont(face, f"output/cache/{face}.ttf"))
W, H = 864, 1120
paper = "#FAFAF3"
green = "#026748"
ink = "#09241B"
c = Canvas(str(out / "Opening-day.pdf"), pagesize=(W, H), pageCompression=1)
c.setTitle("Shaar   /   Opening day   /   Script and shot list")
c.setAuthor("Shaar")


def text(x, y, s, face="body", size=14, col=ink, right=False):
    c.setFont(face, size)
    c.setFillColor(HexColor(col))
    assert pdfmetrics.stringWidth(s, face, size) <= (x - 20 if right else W - x - 20), s
    (c.drawRightString if right else c.drawString)(x, H - y, s)


def tc(f):
    return f"{f // 1800:02}:{f // 30 % 60:02}:{f % 30:02}"


def line(y):
    c.setLineWidth(0.6)
    c.setStrokeColor(HexColor("#b5cabf"))
    c.line(44, H - y, 820, H - y)


def picture(path, x, y, w, h):
    c.drawImage(str(path), x, H - y - h, width=w, height=h, mask="auto")


def header(i):
    c.setFillColor(HexColor(paper))
    c.rect(0, 0, W, H, fill=1, stroke=0)
    picture("output/cache/logo.png", 44, 24, 28, 28)
    text(82, 45, "Shaar", "display", 22)
    text(
        206,
        44,
        "OPENING DAY    /    LAUNCH FILM     05   /   FAST CUT",
        "label",
        11,
        green,
    )
    text(820, 44, f"GATE A     /     {i + 1:02} OF 10", "label", 11, green, True)


def footer():
    line(1071)
    text(
        44,
        1096,
        "75 SECONDS    /    128 BPM    /    30 FPS    /    MM:SS:FF",
        "label",
        10,
        green,
    )
    text(820, 1096, "SHAAR.ARCUSIS.COM", "label", 10, green, True)
    c.showPage()


names = [
    "The wrong account",
    "Meet Shaar",
    "A Space of your own",
    "One click away",
    "Side by side",
    "Stay in the room",
    "From page to prompt",
    "Your gateway to the web.",
]
timing = [data["shots"][idx]["start_frame"] for idx in (0, 3, 5, 8, 11, 16, 22, 27)] + [
    data["frames"]
]
for i, (at, end) in enumerate(itertools.pairwise(timing)):
    frame = data["style_frames"][i][0]
    header(i)
    text(44, 111, names[i], "display", 46)
    text(820, 108, tc(at) + "  -  " + tc(end), "label", 13, green, True)
    src = "proof" if "--draft" in sys.argv else "frames"
    path = out / src / f"{i + 1:02}.png"
    with Image.open(path) as im:
        if src == "frames":
            assert im.size == (1920, 1080)
        tmp = out / "proof" / f"book-{i}.jpg"
        im.convert("RGB").save(tmp, quality=95, subsampling=0)
    picture(tmp, 44, 137, 776, 436.5)
    text(44, 595, f"STYLE FRAME   {frame:04}     /     {tc(frame)}", "label", 10, green)
    text(820, 595, "1920 × 1080     /     CYCLES", "label", 10, green, True)
    if i == 5:
        text(381, 595, "STAGED HUDDLE INSET", "label", 10, green)
    if i == 0:
        text(381, 595, "STAGED ACCOUNT ERROR", "label", 10, green)
    line(614)
    text(44, 641, "NARRATION", "label", 11, green)
    text(338, 641, "SHOT LIST    /    SEQUENCE STARTS", "label", 11, green)
    y = 674
    for t, s in data["narration"]:
        f = round(t * 30)
        if at <= f < end:
            text(44, y, tc(f), "label", 10, green)
            y += 22
            for part in simpleSplit(s.replace("Sha-ar", "Shaar"), "body", 16.5, 251):
                text(44, y, part, "body", 16.5)
                y += 21
            y += 12
    assert y < 1110, (i, y)
    if i == 0:
        text(44, 974, "VOICE   /   MALE", "label", 11, green)
        text(44, 999, "Orus. Brisk, warm, precise.", "body", 15)
        text(44, 1022, "Shaar has two beats, sha-AR.", "body", 15)
    direction = [
        (
            "THE DEADLINE",
            "Mira has a client review at 9:30. The garden opens Saturday. She needs to show the homepage today, and the preview link has put her in her personal account.",
        ),
        (
            "THE TURN",
            "Carry the green reflection on the glass into the opening orb. Let the silk fill the screen before the name appears. The folds will become the ribs of the arch.",
        ),
        (
            "THE GARDEN",
            "Follow the curve of the path into the light. Keep the cypresses and the low sun in the same order when this landscape reappears on the client’s homepage.",
        ),
        (
            "THE SWITCH",
            "Keep the cursor still through the cut. Replace the personal calendar with the client brief in the same spot. Hold long enough to read the request to keep the headline on one line.",
        ),
    ]
    if i < len(direction):
        cue, note = direction[i]
        assert y < 945
        text(338, 974, cue, "label", 11, green)
        for row, part in enumerate(simpleSplit(note, "body", 15, 476)):
            assert row < 4
            text(338, 999 + row * 19, part, "body", 15)
    shots = [s for s in data["shots"] if at <= s["start_frame"] < end]
    for size in [14.5, 14, 13.5, 13, 12.5]:
        groups = [
            simpleSplit(
                s["action"].replace("שער", "the Hebrew name").replace("→", "/"),
                "body",
                size,
                476,
            )
            for s in shots
        ]
        leading = size * 1.24
        total = sum(30 + len(g) * leading for g in groups)
        if total < 399:
            break
    y = 673
    for shot, group in zip(shots, groups):
        text(338, y, tc(shot["start_frame"]), "label", 10, green)
        text(414, y, shot["name"], "display", 17)
        y += leading + 2
        for s in group:
            text(338, y, s, "body", size)
            y += leading
        y += 10
    print(i + 1, size, y - leading - 10)
    assert y - leading - 10 < 1066
    footer()
assert len(data["cuts"]) == 88
for page in range(2):
    header(page + 8)
    text(44, 110, "Cut list", "display", 46)
    text(
        820,
        106,
        f"SHOTS   {1 + page * 44:02} - {44 + page * 44:02}    /    88",
        "label",
        13,
        green,
        True,
    )
    text(
        44,
        143,
        "One or two beats per shot. Read down each column. Timecodes mark the first frame of each shot.",
        "body",
        15,
    )
    for k, (start, title) in enumerate(data["cuts"][page * 44 : page * 44 + 44]):
        x = 44 + 398 * (k // 22)
        y = 186 + (k % 22) * 41
        group, view = title.split(" / ", 1)
        c.setStrokeColor(HexColor("#b5cabf"))
        c.setLineWidth(0.48)
        c.line(x, H - y + 15, x + 375, H - y + 15)
        text(x, y, tc(start), "label", 11, green)
        text(x + 90, y, view, "display", 16)
        text(x + 90, y + 15, group, "body", 12, green)
    footer()
c.save()
