# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
"""Full-size frame audit, including adjacent cuts. All units are 8-bit luma."""

import csv
import sys
from pathlib import Path

import cv2
import numpy as np


def read(path):
    video = cv2.VideoCapture(str(path))
    if not video.isOpened():
        raise OSError(path)
    try:
        while True:
            ok, bgr = video.read()
            if not ok:
                break
            # Encoded Rec.709 primaries, full-range luma for a 0..255 metric.
            yield cv2.transform(bgr, np.float32([[0.0722, 0.7152, 0.2126]]))
    finally:
        video.release()


def delta(a, b):
    return float(cv2.mean(cv2.absdiff(a, b))[0])


def audit(path, out, expected):
    rows = []
    flags = []
    prev = prev2 = None
    for i, image in enumerate(read(path)):
        level = cv2.mean(image)[0]
        diff = 0 if i == 0 else delta(image, prev)
        if i > 1:
            bridge = delta(image, prev2)
            left = rows[-1][2]
            l1 = rows[-1][1] - rows[-2][1]
            l2 = rows[-1][1] - level
            spike = min(left, diff) > 2 * bridge + 1.25
            flash = (
                l1 * l2 > 0
                and min(abs(l1), abs(l2)) > 3
                and abs(l1 - l2) < min(abs(l1), abs(l2)) * 0.5
            )
            rows[-1][3:] = [diff, bridge, int(spike or flash)]
            if spike or flash:
                flags.append(i - 1)
        rows.append([i, level, diff, 0, 0, 0])
        prev2, prev = prev, image
    assert len(rows) == expected, (path, len(rows), expected)
    with out.open("w") as f:
        writer = csv.writer(f)
        writer.writerow(
            ["frame", "mean_y", "mad_prev", "mad_next", "mad_bridge", "spike"]
        )
        writer.writerows(rows)
    print(
        path,
        len(rows),
        "spikes",
        flags,
        "duplicates",
        [r[0] for r in rows[1:] if r[2] < 0.01],
        flush=True,
    )
    return flags


if __name__ == "__main__":
    path = Path(sys.argv[1])
    flags = audit(path, path.with_suffix(".csv"), int(sys.argv[2]))
    if flags:
        raise SystemExit(1)
