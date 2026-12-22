# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What macOS did in one departure: the Spaces, and the window of the floating video (#4111).

A video whose window is shown before the other app's Space comes to the front is drawn there too. One that
is shown later stays on the desktop. Whether that Space exists already makes no difference.
"""

from __future__ import annotations

from collections.abc import Callable
import json


VIDEO_TITLE = "Picture in Picture"
APP_EVENTS = {"NSWorkspaceDidActivateApplicationNotification": "active",
              "NSWorkspaceDidDeactivateApplicationNotification": "no longer active",
              "NSWorkspaceDidTerminateApplicationNotification": "ended"}


def read_log(text: str) -> list[dict]:
    """The watcher still writes, so the last line can be incomplete."""
    return [json.loads(line) for line in text[:text.rfind("\n") + 1].splitlines()]


def app_times(log: list[dict], since: float) -> list[dict]:
    """Which app became active or ended, in milliseconds after this time."""
    return [{"ms": round((item["time"] - since) * 1000), "app": item["app"], "event": APP_EVENTS[item["event"]]}
            for item in log if item["event"] in APP_EVENTS and item["time"] >= since]


def fullscreen_spaces(item: dict) -> set[int]:
    return {space["id"] for space in item["spaces"] if space["fullscreen"]}


def space_in_front(item: dict) -> int | None:
    return next((space["id"] for space in item["spaces"] if space["inFront"]), None)


def space_times(log: list[dict], after: Callable[[dict], int]) -> dict:
    """When a fullscreen Space came into being, and when another Space came to the front."""
    reports = [item for item in log if item["event"] == "Spaces"]
    if not reports:
        return {"Space exists": None, "Space in front": None, "front Space": None}
    before, last = reports[0], reports[-1]
    created = next((after(item) for item in reports if fullscreen_spaces(item) - fullscreen_spaces(before)), None)
    if created is None and fullscreen_spaces(before):
        created = "before"
    changed = next((after(item) for item in reports if space_in_front(item) != space_in_front(before)), None)
    return {"Space exists": created, "Space in front": changed, "front Space": space_in_front(last)}


def is_shown(item: dict) -> bool:
    """The video fades in, also on a Space that is not in front. Its window is opaque while it waits."""
    return item["onScreen"] or item["alpha"] < 1


def video_times(log: list[dict], after: Callable[[dict], int], front: int | None) -> dict:
    """When the video's window came into being, was shown, and got the Space in front.

    The app keeps the window for the next video, so from the second round on it exists before the departure.
    """
    windows = {item["id"] for item in log if item.get("title") == VIDEO_TITLE}
    states = [item for item in log if item.get("id") in windows and "onScreen" in item]
    on_screen = [[after(item), item["onScreen"]] for index, item in enumerate(states)
                 if index == 0 or item["onScreen"] != states[index - 1]["onScreen"]]
    return {"video exists": next(map(after, states), None),
            "video shown": next((after(item) for item in states if after(item) >= 0 and is_shown(item)), None),
            "video joined": next((after(item) for item in states if front in item.get("spaces", [])), None),
            "video on screen": on_screen, "video Spaces": states[-1].get("spaces", []) if states else []}


def order(log: list[dict], left: float) -> dict:
    """What happened in milliseconds after the departure at the time `left`, and what that means."""
    def after(item: dict) -> int:
        return round((item["time"] - left) * 1000)

    spaces = space_times(log, after)
    times = {**spaces, **video_times(log, after, spaces["front Space"])}
    return {**times, "meaning": meaning(times)}


def meaning(times: dict) -> str:
    """Why the video is or is not on the Space in front."""
    if times["front Space"] is None:
        return "macOS did not say which Spaces there are"
    if times["video shown"] is None:
        return "the video's window was never shown"
    if times["front Space"] in times["video Spaces"]:
        return "the video is on the Space in front"
    if times["Space in front"] is None:
        return "no other Space came to the front, and the video is not on this one"
    if times["video shown"] < times["Space in front"]:
        return "the video was shown before the other Space came to the front, and did not get that Space"
    return "the video was shown after the other Space came to the front"


def off_screen(log: list[dict]) -> list[dict]:
    """The app's windows that exist at the end of the log and are not on the screen."""
    last: dict[int, dict] = {}
    for item in log:
        if item["event"] == "window closed":
            last.pop(item["id"], None)
        elif "onScreen" in item:
            last[item["id"]] = item
    return [item for item in last.values() if not item["onScreen"]]
