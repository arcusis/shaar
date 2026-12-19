# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Conform hidden-window takes. All coordinates below are inside the screen."""

import itertools
import subprocess
import sys
from math import pi, sin
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

out = Path("output/v5")
scale = 2 if "--retina" in sys.argv else 1
W, H = 1600 * scale, 900 * scale
media = out / "retina" if scale == 2 else out
media.mkdir(exist_ok=True)
size = W, H


def src(f, layer="screen"):
    folder = "retina" if scale == 2 else "live"
    return Image.open(out / folder / f"{layer}-{f:04d}.jpg").convert("RGB")


def region_of(im, box):
    ratio = 4 / 3 if im.size == (2560, 1600) else 1
    return tuple(round(x * ratio) for x in box)


def excerpt(im, box):
    return im.crop(region_of(im, box))


def ease(f, a, b):
    t = max(0, min(1, (f - a) / (b - a)))
    return t * t * (3 - 2 * t)


def path(f, points):
    for (a, *p), (b, *q) in itertools.pairwise(points):
        if f < b:
            t = ease(f, a, b)
            return tuple(round(x + (y - x) * t) for x, y in zip(p, q))
    return points[-1][1:]


def crop(im, x, y, w):
    h = w * 9 / 16
    return im.resize(
        size, Image.Resampling.LANCZOS, region_of(im, (x, y, x + w, y + h))
    )


def detail(im, f, *points):
    return crop(im, *path(f, points))


def overlay(im, layer, x, y, w, r=22):
    x, y, w, r = [a * scale for a in (x, y, w, r)]
    h = round(layer.height * w / layer.width)
    w, h = max(1, w), max(1, h)
    mask = Image.new("L", (w, h))
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, w - 1, h - 1), r, 255)
    d = ImageDraw.Draw(im, "RGBA")
    for i in range(0, 25, 3):
        d.rounded_rectangle(
            (x - i, y + 9 - i, x + w + i, y + h + 9 + i), r + i, (5, 28, 20, 16)
        )
    im.paste(layer.resize((w, h)), (x, y), mask)
    return im


def pointer(im, f, points, clicks=()):
    x, y = [v * scale for v in path(f, points)]
    d = ImageDraw.Draw(im, "RGBA")
    k = 1
    for a in clicks:
        t = ease(f, a - 2, a + 13)
        if 0 < t < 1:
            cx, cy = [v * scale for v in path(a, points)]
            R = round((21 + 73 * t) * scale)
            d.ellipse(
                (cx - R, cy - R, cx + R, cy + R),
                fill=(57, 229, 154, int(95 * (1 - t))),
                outline=(0, 147, 95, int(255 * (1 - t))),
                width=7 * scale,
            )
            k = 1 - 0.25 * sin(pi * ease(f, a - 2, a + 3))
    verts = [
        (x + round(dx * k * scale), y + round(dy * k * scale))
        for dx, dy in [
            (0, 0),
            (2, 56),
            (16, 43),
            (28, 67),
            (40, 61),
            (29, 38),
            (48, 37),
            (0, 0),
        ]
    ]
    d.polygon(verts, fill="#072921")
    d.line(verts, "white", 4 * scale, joint="curve")
    return im


def keys(im, f, a, b, word):
    t = ease(f, a, a + 5) - ease(f, b - 5, b)
    if t <= 0:
        return
    font = ImageFont.truetype("/System/Library/Fonts/Apple Symbols.ttf", 78 * scale)
    y = round((952 - 139 * t) * scale)
    d = ImageDraw.Draw(im)
    w = round(font.getlength(word) / 2) + 42 * scale
    d.rounded_rectangle(
        (800 * scale - w, y - 56 * scale, 800 * scale + w, y + 56 * scale),
        28 * scale,
        "#083a32",
        outline="#80eab6",
        width=3,
    )
    d.text((800 * scale, y), word, font=font, anchor="mm", fill="white")


def drag(im, f, a, b, start, end, region):
    if not a <= f < b:
        return
    x, y = path(f, [(a, *start), (b, *end)])
    tile = excerpt(src(f), region)
    overlay(im, tile, x - 92, y - 26, 380, 14)


def first(f):
    im = src(f)
    if f < 464:
        # Follow the native profile wizard from chooser to connected account.
        p = detail(
            im,
            f,
            (394, 0, 48, 1000),
            (415, 0, 225, 1000),
            (429, 10, 309, 980),
            (430, 0, 0, 965),
            (442, 0, 0, 952),
            (463, 0, 12, 990),
        )
        return pointer(
            p,
            f,
            [
                (394, 1275, 740),
                (411, 899, 403),
                (430, 632, 545),
                (445, 970, 423),
                (458, 386, 568),
                (464, 552, 384),
            ],
            [430, 458],
        )
    if f < 492:
        p = detail(im, f, (464, 0, 176, 1000), (478, 0, 435, 1000), (491, 0, 257, 1000))
        return pointer(
            p,
            f,
            [(464, 1324, 740), (478, 199, 674), (484, 199, 501), (492, 320, 201)],
            [478, 484],
        )
    if f < 534:
        p = detail(
            im,
            f,
            (492, 0, 232, 1000),
            (502, 0, 460, 1000),
            (514, 0, 460, 1000),
            (532, 0, 92, 1000),
        )
        return pointer(
            p,
            f,
            [
                (492, 1087, 722),
                (502, 443, 855),
                (512, 275, 855),
                (526, 307, 359),
                (533, 1172, 478),
            ],
            [502, 512],
        )
    if 537 <= f < 600:
        p = Image.new("RGB", size, "#e7efe9")
        for j, x in enumerate((166, 622, 1078)):
            card = excerpt(im, (x, 126, x + 420, 599))
            selected = [0, 0, 0]
            for begin, end, idx in (
                (530, 551, 1),
                (551, 574, 2),
                (574, 589, 0),
                (589, 609, 1),
            ):
                if idx == j:
                    selected[j] += ease(f, begin - 1, begin + 6) - ease(
                        f, end - 1, end + 6
                    )
            w = round(472 + 47 * selected[j])
            y = round(
                201 - 85 * selected[j] + 32 * (1 - ease(f, 537 + j * 2, 545 + j * 2))
            )
            overlay(p, card, 282 + j * 518 - w // 2, y, w, 19)
        return pointer(
            p,
            f,
            [
                (537, 243, 634),
                (551, 1262, 310),
                (574, 213, 307),
                (589, 753, 307),
                (600, 831, 292),
            ],
            [551, 574, 589, 600],
        )
    if f < 661:
        p = detail(
            im,
            f,
            (534, 0, 0, 1830),
            (605, 0, 0, 1740),
            (621, 0, 0, 1010),
            (635, 0, 0, 930),
            (654, 0, 0, 1570),
            (661, 0, 150, 1135),
        )
        return pointer(
            p,
            f,
            [
                (534, 133, 98),
                (605, 463, 431),
                (622, 165, 170),
                (634, 331, 72),
                (641, 873, 748),
                (651, 667, 570),
                (661, 167, 773),
            ],
            [537, 605, 622, 641],
        )
    if f < 731:
        p = crop(im, 0, 0, 1920)
        y = path(f, [(661, 301), (665, 83), (694, 84), (710, 123), (730, 148)])[0]
        overlay(p, excerpt(im, (10, y, 301, y + 508)), 42, 22, 489)
        if 668 <= f <= 676:
            d = ImageDraw.Draw(p, "RGBA")
            d.rounded_rectangle(
                tuple(a * scale for a in (59, 255, 514, 329)),
                16,
                (4, 166, 112, round(80 * (1 - ease(f, 668, 676)))),
            )
        drag(p, f, 675, 692, (181, 286), (242, 274), (14, 212, 299, 261))
        return pointer(
            p,
            f,
            [
                (661, 211, 770),
                (665, 204, 281),
                (675, 181, 286),
                (692, 242, 274),
                (707, 396, 399),
                (721, 174, 617),
                (731, 159, 548),
            ],
            [665, 692, 707],
        )
    if f < 802:
        p = detail(
            im,
            f,
            (731, 0, 0, 1430),
            (739, 0, 0, 1920),
            (754, 288, 110, 1616),
            (775, 273, 125, 1640),
            (801, 0, 0, 1920),
        )
        drag(p, f, 731, 739, (155, 285), (1200, 422), (10, 271, 296, 322))
        if 739 < f < 749:
            x = round(1600 - 620 * ease(f, 739, 749))
            ImageDraw.Draw(p, "RGBA").rounded_rectangle(
                tuple(a * scale for a in (x, 128, 1598, 882)),
                20,
                (33, 177, 105, 38),
                outline="#0e996e",
                width=5,
            )
        return pointer(
            p,
            f,
            [
                (731, 155, 285),
                (739, 1200, 422),
                (755, 366, 420),
                (768, 806, 474),
                (783, 814, 607),
                (801, 1192, 545),
            ],
            [739, 755, 783],
        )
    if f < 844:
        p = detail(
            im,
            f,
            (802, 0, 69, 1250),
            (818, 0, 158, 988),
            (829, 0, 0, 960),
            (843, 0, 0, 1450),
        )
        drag(p, f, 808, 830, (173, 617), (130, 172), (9, 523, 297, 566))
        return pointer(
            p,
            f,
            [(802, 600, 555), (808, 173, 617), (830, 130, 172), (843, 234, 267)],
            [808, 833],
        )
    if f < 910:
        p = detail(
            im,
            f,
            (844, 0, 0, 1920),
            (856, 372, 234, 1440),
            (864, 506, 282, 1208),
            (891, 594, 328, 1035),
            (909, 554, 326, 1060),
        )
        keys(p, f, 844, 866, "⌘ T")
        return pointer(
            p,
            f,
            [
                (844, 908, 187),
                (857, 526, 241),
                (884, 925, 398),
                (896, 935, 443),
                (904, 884, 496),
                (910, 856, 516),
            ],
            [910],
        )
    if f < 984:
        p = detail(
            im,
            f,
            (910, 0, 0, 1920),
            (922, 0, 0, 1480),
            (932, 0, 0, 1410),
            (948, 0, 0, 1490),
            (962, 0, 0, 1411),
            (983, 0, 0, 1920),
        )
        keys(p, f, 928, 946, "⌘ W")
        keys(p, f, 948, 975, "⇧ ⌘ T")
        return pointer(
            p,
            f,
            [
                (910, 782, 436),
                (932, 306, 350),
                (948, 289, 270),
                (953, 237, 399),
                (975, 743, 474),
                (984, 1137, 635),
            ],
            [910, 932, 953],
        )


def encode(name, start, end, fn, size=size):
    temp = media / (name + "-work.mp4")
    with subprocess.Popen(
        [
            "ffmpeg",
            "-v",
            "error",
            "-y",
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgb24",
            "-s",
            f"{size[0]}x{size[1]}",
            "-r",
            "30",
            "-i",
            "-",
            "-an",
            "-c:v",
            "libx264",
            "-crf",
            "8" if scale == 2 else "12",
            "-preset",
            "veryfast",
            "-g",
            "12",
            "-pix_fmt",
            "yuv444p" if scale == 2 else "yuv420p",
            str(temp),
        ],
        stdin=subprocess.PIPE,
    ) as child:
        for f in range(start, end):
            im = fn(f)
            assert im.size == size, (f, im.size)
            child.stdin.write(im.tobytes())
        child.stdin.close()
        if child.wait():
            raise RuntimeError(name)
    temp.replace(media / (name + ".mp4"))
    print(name, start, end, flush=True)


if "duo" in sys.argv:
    encode(
        "left",
        1308,
        1392,
        lambda f: pointer(
            crop(src(f, "left"), 0, 0, 1920),
            f,
            [(1308, 1163, 661), (1328, 344, 270), (1350, 165, 197), (1392, 706, 453)],
            [1350],
        ),
    )
    encode("right", 1308, 1392, lambda f: crop(src(f, "right"), 0, 0, 1920))
    encode(
        "room",
        1308,
        1392,
        lambda f: pointer(
            crop(src(f, "room"), 330, 190, 1584),
            f,
            [(1308, 1390, 664), (1336, 388, 622), (1352, 1240, 508), (1392, 1484, 78)],
            [1308, 1350, 1393],
        ),
    )


def middle(f):
    if f < 1013:
        p = crop(src(f), 0, 0, 1920)
        y = round(162 + 510 * (1 - ease(f, 981, 991)) + 536 * ease(f, 1006, 1015))
        overlay(p, terminal(min(121, f - 884)), 153, y, 1294)
        return pointer(
            p, f, [(984, 660, 792), (1000, 980, 517), (1013, 1324, 309)], [1000]
        )
    if f < 1069:
        mini = src(f)
        p = crop(mini, 0, 0, 1360)
        z = ease(f, 1026, 1038)
        w = round(576 + 540 * z)
        if z > 0:
            overlay(
                p,
                excerpt(mini, (847, 55, 1337, 156)),
                1571 - w,
                round(68 + 135 * z),
                w,
                15,
            )
        return pointer(
            p,
            f,
            [
                (1013, 563, 571),
                (1034, 684, 361),
                (1045, 695, 329),
                (1059, 1258, 332),
                (1068, 1265, 326),
            ],
            [1041, 1067],
        )
    if f < 1097:
        p = detail(
            src(f), f, (1069, 0, 0, 1920), (1080, 0, 86, 1560), (1096, 0, 0, 1890)
        )
        return pointer(
            p, f, [(1069, 1444, 159), (1083, 145, 662), (1097, 1241, 407)], [1083]
        )
    if f < 1125 or 1209 <= f < 1223:
        p = Image.new("RGB", size, "#d9eddf")
        w = round(1380 + 92 * ease(f, 1097, 1109))
        overlay(p, src(f), (1600 - w) // 2, 178, w)
        return pointer(
            p,
            f,
            [
                (1097, 939, 587),
                (1107, 1271, 538),
                (1124, 1012, 501),
                (1209, 818, 622),
                (1211, 809, 536),
                (1223, 1064, 574),
            ],
            [1107, 1211],
        )
    if f < 1209:
        p = crop(src(f), 0, 0, 1920)
        if f >= 1138:
            x = round(1600 - 641 * ease(f, 1137, 1148))
            notes = src(f, "drawer").crop((0, 0, 700, 924))
            if f >= 1160:
                y = path(f, [(1160, 323), (1172, 399), (1195, 470), (1208, 548)])[0]
                ImageDraw.Draw(notes, "RGBA").rounded_rectangle(
                    (32, y - 28, 662, y + 26), 12, (45, 182, 113, 45)
                )
            zoom = ease(f, 1160, 1176) - ease(f, 1196, 1209)
            width = 641 + round(323 * zoom)
            overlay(p, notes, x + 641 - width, 61 - round(90 * zoom), width, 13)
        return pointer(
            p,
            f,
            [
                (1125, 1110, 444),
                (1138, 1467, 29),
                (1148, 1291, 354),
                (1153, 94, 93),
                (1172, 868, 508),
                (1195, 780, 615),
                (1209, 1442, 67),
            ],
            [1138, 1153, 1172, 1195],
        )
    room = src(f, "room")
    if f < 1247:
        p = crop(room, 0, 0, 1920)
        w = round(845 + 191 * ease(f, 1223, 1232))
        overlay(p, src(f), (1600 - w) // 2, (900 - round(w * 672 / 880)) // 2, w)
        return pointer(
            p, f, [(1223, 495, 332), (1233, 918, 471), (1246, 1131, 766)], [1246]
        )
    p = detail(
        room,
        f,
        (1247, 0, 0, 1920),
        (1265, 189, 137, 1700),
        (1297, 325, 233, 1584),
        (1308, 325, 181, 1584),
    )
    if f < 1282:
        # Native saved permissions, recorded separately in the isolated profile.
        x = round(1576 - 735 * (ease(f, 1247, 1254) - ease(f, 1274, 1283)))
        overlay(
            p,
            excerpt(src(1913 + max(0, min(27, f - 1250))), (1410, 135, 1869, 481)),
            x,
            87,
            721,
        )
    return pointer(
        p,
        f,
        [
            (1247, 1195, 766),
            (1258, 1500, 570),
            (1267, 1500, 461),
            (1282, 703, 532),
            (1308, 1390, 664),
        ],
        [1258, 1267, 1282],
    )


def terminal(f):
    return excerpt(src(f, "terminal"), (337, 131, 1896, 690))


if "desk" in sys.argv:
    encode(
        "accounts",
        26,
        85,
        lambda f: excerpt(src(f, "accounts"), (337, 132, 1896, 1130)).resize(size),
    )
    encode(
        "terminal",
        73,
        122,
        lambda f: terminal(f).resize((1560 * scale, 560 * scale)),
        (1560 * scale, 560 * scale),
    )
    encode(
        "wrong",
        121,
        225,
        lambda f: excerpt(src(f, "wrong"), (337, 132, 1896, 1044)).resize(size),
    )
if "first" in sys.argv:
    encode("reel394", 394, 984, first)
if "middle" in sys.argv:
    encode("reel984", 984, 1308, middle)


def last(f):
    if f < 1420:
        p = crop(src(f, "right"), 0, 0, 1920)
        room = crop(src(f, "room"), 332, 201, 1584)
        w = path(
            f,
            [
                (1392, 760),
                (1401, 1600),
                (1405, 1600),
                (1411, 673),
                (1416, 673),
                (1420, 1600),
            ],
        )[0]
        overlay(p, room, 1600 - w, 900 - round(0.5625 * w), w)
        # Optical dissolve within the existing four-frame return. Prevent a
        # single dark peak as the Huddle window expands into the bright flight.
        if f > 1416:
            next_shot = crop(src(1420, "video"), 0, 0, 1920)
            p = Image.blend(p, next_shot, (f - 1416) / 4)
        return pointer(
            p,
            f,
            [(1392, 1495, 536), (1405, 1490, 68), (1416, 1495, 573), (1420, 1250, 614)],
            [1393, 1405, 1416],
        )
    if f < 1434:
        p = detail(
            src(f, "video"),
            f,
            (1420, 0, 0, 1920),
            (1426, 0, 0, 1920),
            (1431, 339, 146, 1550),
        )
        return pointer(
            p, f, [(1420, 1250, 614), (1426, 1494, 809), (1434, 1778, 951)], [1426]
        )
    if f < 1445:
        return pointer(crop(src(f), 0, 0, 1800), f, [(1434, 564, 401), (1445, 166, 91)])
    if f < 1519:
        live = src(f, "idle")
        p = crop(live, 0, 0, 1920)
        x = path(f, [(1445, -575), (1451, 31), (1495, 31), (1519, -588)])[0]
        rail = excerpt(live, (6, 334, 307, 760))
        if 1451 <= f < 1487:
            ImageDraw.Draw(rail, "RGBA").rounded_rectangle(
                tuple(round(a * rail.width / 301) for a in (4, 134, 131, 189)),
                10,
                (232, 242, 237, 107),
            )
        overlay(p, rail, x, 40, 570)
        if f < 1464:
            x = path(f, [(1445, 0), (1456, 630), (1461, 630), (1464, 1630)])[0]
            overlay(
                p,
                excerpt(src(f), (413, 273, 1776, 693)),
                x,
                52,
                1600 - round(min(1, x / 630) * 670),
            )
        return pointer(
            p,
            f,
            [
                (1445, 166, 91),
                (1449, 1283, 201),
                (1461, 1031, 249),
                (1478, 369, 324),
                (1487, 256, 345),
                (1518, 818, 603),
            ],
            [1449, 1487],
        )
    im = src(f)
    if f < 1617:
        if f < 1553:
            p = detail(
                im, f, (1519, 0, 0, 1920), (1527, 306, 142, 1098), (1547, 342, 185, 803)
            )
        else:
            p = crop(im, 333, 163, 1077)
            y = path(
                f, [(1553, 120), (1576, 241), (1585, 309), (1594, 116), (1616, 126)]
            )[0]
            x = path(
                f, [(1553, 1600), (1566, 750), (1585, 750), (1594, 413), (1616, 442)]
            )[0]
            w = path(f, [(1553, 792), (1586, 792), (1594, 1120)])[0]
            overlay(p, excerpt(im, (1427, y, 1895, y + round(846 * 468 / w))), x, 23, w)
        return pointer(
            p,
            f,
            [
                (1519, 1131, 544),
                (1521, 467, 136),
                (1527, 255, 548),
                (1538, 436, 433),
                (1553, 449, 442),
                (1574, 1192, 473),
                (1584, 1002, 504),
                (1594, 579, 453),
                (1616, 821, 444),
            ],
            [1527, 1553, 1594],
        )
    if f < 1688:
        p = detail(
            im,
            f,
            (1617, 339, 123, 1076),
            (1632, 363, 159, 1044),
            (1664, 362, 264, 1046),
            (1687, 360, 207, 1042),
        )
        keys(p, f, 1617, 1637, "⌘ V")
        return pointer(
            p,
            f,
            [
                (1617, 834, 410),
                (1619, 386, 371),
                (1636, 376, 699),
                (1662, 835, 686),
                (1688, 1209, 640),
            ],
            [1619],
        )
    if f < 1800:
        p = crop(im, 295, 120, 1590)
        if f < 1772:
            y = path(
                f,
                [
                    (1688, 125),
                    (1697, 219),
                    (1706, 220),
                    (1716, 198),
                    (1729, 245),
                    (1744, 214),
                    (1760, 199),
                ],
            )[0]
            card = excerpt(im, (1427, y, 1895, y + 317))
            overlay(p, card, 365, 32, 1233)
            return pointer(
                p,
                f,
                [
                    (1688, 780, 199),
                    (1690, 1110, 170),
                    (1698, 449, 156),
                    (1706, 620, 147),
                    (1719, 812, 192),
                    (1724, 822, 181),
                    (1737, 1260, 726),
                    (1745, 990, 141),
                    (1760, 1151, 174),
                    (1772, 1490, 193),
                ],
                [1690, 1706, 1724, 1745, 1760],
            )
        card = excerpt(im, (1427, 213, 1895, 786))
        overlay(p, card, 863, 22, 700)
        return pointer(
            p,
            f,
            [(1772, 1471, 214), (1778, 1513, 87), (1795, 1095, 752), (1800, 1084, 751)],
            [1778],
        )
    if f < 1884:
        n = (f - 1800) % 28
        p = detail(
            im, n, (0, 338, 173, 1234), (11, 369, 247, 1036), (27, 365, 258, 1080)
        )
        return pointer(
            p,
            n,
            [(0, 972, 407), (6, 556, 183), (13, 476, 479), (27, 792, 644)],
            [6, 13],
        )
    if f < 1913:
        p = detail(im, f, (1884, 357, 198, 1281), (1912, 54, 0, 1865))
        return pointer(
            p, f, [(1884, 741, 553), (1898, 984, 394), (1913, 1473, 34)], [1891]
        )
    if f < 1941:
        p = crop(im, 0, 0, 1920)
        w = round(1048 * ease(f, 1912, 1919))
        overlay(p, excerpt(im, (1410, 306, 1868, 577)), 1533 - w, 135, w)
        return pointer(
            p,
            f,
            [(1913, 1473, 34), (1921, 1431, 493), (1930, 1431, 355), (1941, 952, 258)],
            [1914, 1921, 1930],
        )
    if f < 1969:
        p = detail(
            im,
            f,
            (1941, 374, 188, 1360),
            (1957, 535, 231, 1180),
            (1968, 471, 245, 1214),
        )
        return pointer(
            p,
            f,
            [(1941, 862, 329), (1952, 440, 523), (1962, 1301, 803), (1969, 1301, 666)],
            [1962],
        )
    if f < 2011:
        p = detail(
            im,
            f,
            (1969, 0, 0, 1920),
            (1986, 405, 136, 1238),
            (1993, 275, 158, 1474),
            (2004, 332, 167, 1393),
            (2011, 0, 0, 1920),
        )
        keys(p, f, 1969, 1987, "⇧ ⌘ N")
        return pointer(
            p,
            f,
            [
                (1969, 1406, 489),
                (1986, 702, 483),
                (1993, 577, 252),
                (2005, 1234, 372),
                (2011, 1421, 477),
            ],
            [1971, 1993, 2005],
        )
    if f < 2062:
        p = detail(
            im,
            f,
            (2011, 0, 0, 1920),
            (2023, 266, 124, 1654),
            (2047, 473, 177, 1447),
            (2062, 0, 0, 1920),
        )
        return pointer(
            p,
            f,
            [
                (2011, 1421, 477),
                (2023, 1124, 481),
                (2036, 1436, 122),
                (2047, 1062, 587),
                (2062, 952, 493),
            ],
            [2023, 2047],
        )
    p = detail(
        im,
        f,
        (2062, 0, 0, 1920),
        (2076, 277, 314, 1078),
        (2097, 282, 353, 1062),
        (2108, 0, 0, 1920),
    )
    keys(p, f, 2062, 2084, "⌘ T")
    return pointer(
        p,
        f,
        [(2062, 935, 341), (2077, 1162, 634), (2091, 1159, 439), (2109, 1412, 439)],
        [2062, 2077, 2091],
    )


if "last" in sys.argv:
    encode("reel1392", 1392, 2109, last)
