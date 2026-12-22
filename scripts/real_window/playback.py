# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Whether a video went on all the time, from what its page reported four times a second.

The page tells the position in the video and how much sound and picture were decoded. Nobody listens or looks:
sound that is decoded and then lost on the way to the speakers is not noticed.
"""

from __future__ import annotations


SPAN = 3.0  # Seconds that are compared at once. The clocks of the sound and of the Mac can drift apart over more.
LIMITS = {"time lost": 0.5, "longest without sound": 1.0, "longest without picture": 1.0}


def time_lost(samples: list[dict]) -> float:
    """The most seconds by which the video fell behind the clock. The clip starts again at its end."""
    worst = 0.0
    for index, first in enumerate(samples):
        for later in samples[index + 1:]:
            passed = later["at"] - first["at"]
            if passed > SPAN or later["time"] < first["time"]:
                break
            worst = max(worst, passed - (later["time"] - first["time"]))
    return round(worst, 2)


def longest_pause(samples: list[dict], counter: str) -> float:
    """The most seconds in which the page saw nothing new decoded."""
    worst, last = 0.0, samples[0]
    for sample in samples[1:]:
        worst = max(worst, sample["at"] - last["at"])
        if sample.get(counter) != last.get(counter):
            last = sample
    return round(worst, 2)


def measure(reports: list[dict]) -> dict:
    videos = [{"at": item["at"], **item["state"]["video"]} for item in reports if item["state"].get("video")]
    samples = sorted(videos, key=lambda item: item["at"])
    if len(samples) < 2:
        return {"samples": len(samples)}
    return {"samples": len(samples), "seconds": round(samples[-1]["at"] - samples[0]["at"], 2),
            "paused": sum(item["paused"] for item in samples), "time lost": time_lost(samples),
            "longest without sound": longest_pause(samples, "audioBytes"),
            "longest without picture": longest_pause(samples, "frames")}


def goes_on(found: dict) -> bool:
    return found["samples"] > 1 and not found["paused"] and all(found[name] <= most for name, most in LIMITS.items())
