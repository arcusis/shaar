# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Exercise the native floating controls through real mouse events (#4682)."""

from __future__ import annotations

import time
from pathlib import Path

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until
from evidence import Evidence
from scenarios.windows import distinct_frames
from steps import Case, run_cases, with_new_profile


def floating(case: Case) -> dict | None:
    frames = distinct_frames([item for item in case.browser.floating_windows()
                              if item["frame"]["width"] >= 150 and item["frame"]["height"] >= 90])
    return frames[0] if len(frames) == 1 else None


def check_overlay(case: Case, name: str, frame: dict, image: Path) -> None:
    # The fixture has a dark, empty strip between Back to Tab and the window buttons.
    strip = [(frame["x"] + x, frame["y"] + y)
             for x in range(40, 117, 2) for y in range(12, 24, 2)]
    x, y = center(frame)
    pixels = case.desktop.pixels(image, [*strip, (x - 15, y - 15)])
    white = sum(min(pixel) > 190 for pixel in pixels[:-1])
    case.check(f"{name} has no second title beside Back to Tab", white < 5, white)
    if name == "enlarged":
        # The paused clip is orange. A blue play circle belongs to Chromium.
        red, green, blue = pixels[-1]
        case.check("no second play button over the enlarged video",
                   red > green > blue, pixels[-1])


def start(case: Case, page: str) -> dict:
    case.browser.open(f"/floating-video.html?name={page}", page)
    if not case.site.wait(page, "registered", timeout=5):
        raise BrowserError("The page did not register its actions")
    started = case.browser.click_page(page, "clip")
    if not case.site.wait(page, "playing", since=started):
        raise BrowserError("The video did not start")
    started = case.browser.click_page(page, "float")
    entered = case.site.wait(page, "enterpictureinpicture", since=started)
    frame = wait_until(lambda: floating(case), 6)
    if not entered or not frame:
        raise BrowserError("The video did not float")
    case.desktop.move(*center(frame))
    case.browser.control("pip-close")
    time.sleep(0.4)
    image = case.look(page)
    if page in ("tracks", "call", "live"):
        check_overlay(case, page, frame, image)
    return frame


def action(case: Case, page: str, button: str, event: str) -> None:
    started = time.monotonic()
    case.browser.click_control("pip-" + button)
    received = case.site.wait(page, event, since=started, timeout=5)
    case.check(f"the page receives {event} once", received and len(case.site.events(page, event)) == 1)


def close(case: Case, page: str) -> None:
    action(case, page, "close", "leavepictureinpicture")
    case.check("the video window closes", wait_until(lambda: not floating(case), 5))
    case.look("closed")


def seek(case: Case) -> None:
    # Stop the clock so the video itself can confirm the destination of the drag.
    action(case, "tracks", "play-pause", "pause")
    video = (case.site.state("tracks") or {}).get("video")
    if not video or not video["paused"] or not video["duration"]:
        raise BrowserError("The clip needs a duration and a paused position for the drag")
    frame = case.browser.control("Playback position")["frame"]
    fraction = video["time"] / video["duration"]
    target = 0.75 if fraction < 0.5 else 0.25
    y = center(frame)[1]
    width = frame["width"] - 16
    x = frame["x"] + 8
    started = time.monotonic()
    case.desktop.drag((x + width * fraction, y), (x + width * target, y))
    event = case.site.wait("tracks", "seeked", since=started, timeout=5)
    after = event and event["state"]["video"]
    case.check("dragging seeks to the selected time",
               after and abs(after["time"] / after["duration"] - target) < 0.08, after)
    image = case.look("seek")
    if current := floating(case):
        check_overlay(case, "after drag", current, image)


@with_new_profile
def tracks(case: Case) -> None:
    original = start(case, "tracks")
    if not case.check("the player has a timeline", wait_until(lambda: case.browser.element("Playback position"), 5)):
        return
    seek(case)
    action(case, "tracks", "previous", "previoustrack")
    action(case, "tracks", "next", "nexttrack")
    case.browser.click_control("pip-enlarge")
    def enlarged() -> dict | None:
        frame = floating(case)
        return frame if frame and frame["width"] > original["width"] else None

    larger = wait_until(enlarged, 5)
    case.check("the window grows", larger, floating(case))
    if larger:
        case.desktop.move(*center(larger))
        check_overlay(case, "enlarged", larger, case.look("enlarged"))
        case.browser.click_control("pip-enlarge")
        restored = wait_until(lambda: (frame := floating(case)) and same_frame(frame, original), 5)
        case.check("the earlier size and location return", restored, [original, floating(case)])
        case.desktop.move(*center(original))
        case.look("restored")
    close(case, "tracks")


@with_new_profile
def keep_typing(case: Case) -> None:
    frame = start(case, "editor")
    with case.desktop.other_app("side") as other:
        def field() -> dict | None:
            return case.desktop.find(other.pid, identifier="other-app-field")

        editor = wait_until(field, 6)
        if not editor:
            raise BrowserError("The other app has no text field")
        case.desktop.click(*center(editor["frame"]))
        case.check("the editor starts in front", case.desktop.session()["frontmostPID"] == other.pid)
        case.desktop.move(*center(frame))
        action(case, "editor", "play-pause", "pause")
        text = "still typing"
        case.desktop.type("still")
        case.desktop.key("space")
        case.desktop.type("typing")
        received = wait_until(lambda: (field() or {}).get("value") == text, 5)
        case.look("typed-after-pause", other.pid)
        case.check("the editor keeps every character including the space",
                   received and case.desktop.session()["frontmostPID"] == other.pid, field())
        state = case.site.state("editor") or {}
        case.check("the space does not resume the floating video",
                   state.get("pictureInPicture") and state["video"]["paused"], state.get("video"))


@with_new_profile
def call(case: Case) -> None:
    start(case, "call")
    if not case.check("the call has a microphone button", wait_until(lambda: case.browser.element("pip-microphone"), 5)):
        return
    action(case, "call", "microphone", "togglemicrophone")
    action(case, "call", "camera", "togglecamera")
    for label in ("Microphone muted. Unmute microphone", "Camera off. Turn on camera"):
        case.check(label, wait_until(lambda: case.browser.element(label), 5))
    case.look("devices-off")
    action(case, "call", "hangUp", "hangup")
    close(case, "call")


@with_new_profile
def live(case: Case) -> None:
    start(case, "live")
    hidden = ("Playback position", "pip-skip-forward", "pip-skip-back")
    case.check("no timeline or skips for live video", not any(case.browser.element(n) for n in hidden))
    close(case, "live")


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "Floating player": tracks,
        "Floating call": call,
        "Live video": live,
        "Keep typing after pause": keep_typing,
    })
