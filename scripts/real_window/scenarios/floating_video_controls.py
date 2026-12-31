# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Exercise the native floating controls through real mouse events (#4682)."""

from __future__ import annotations

import threading
import time
from pathlib import Path

from site_server import Handler

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until
from evidence import Evidence
from scenarios.windows import distinct_frames
from steps import Case, run_cases, use_language, with_new_profile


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


def seek(case: Case, page: str = "tracks") -> None:
    # Stop the clock so the video itself can confirm the destination of the drag.
    action(case, page, "play-pause", "pause")
    video = (case.site.state(page) or {}).get("video")
    if not video or not video["paused"] or not video["duration"]:
        raise BrowserError("The clip needs a duration and a paused position for the drag")
    frame = case.browser.control("Playback position")["frame"]
    fraction = video["time"] / video["duration"]
    target = 0.75 if fraction < 0.5 else 0.25
    y = center(frame)[1]
    width = frame["width"] - 16
    x = frame["x"] + 8
    started = time.monotonic()
    case.desktop.drag((x + width * fraction, y), (x + width * target, y), lambda: case.shoot("dragging"))
    event = case.site.wait(page, "seeked", since=started, timeout=5)
    after = event and event["state"]["video"]
    case.check("dragging seeks to the selected time",
               after and abs(after["time"] / after["duration"] - target) < 0.08, after)
    image = case.look("seek")
    if current := floating(case):
        check_overlay(case, "after drag", current, image)


@with_new_profile
def tracks(case: Case) -> None:
    original = start(case, "tracks")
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
        x, y = center(larger)
        screen = case.desktop.visible_area()
        dx = 90 if x < center(screen)[0] else -90
        case.desktop.drag((x, y), (x + dx, y))
        time.sleep(0.4)
        moved = floating(case)
        if not moved:
            raise BrowserError("The enlarged window disappeared after moving")
        case.check("the enlarged window moves", abs(moved["x"] - larger["x"]) > 20, moved)
        check_overlay(case, "moved", moved, case.look("moved"))
        case.browser.click_control("pip-enlarge")
        expected = {**original, "x": center(moved)[0] - original["width"] / 2,
                    "y": center(moved)[1] - original["height"] / 2}
        restored = wait_until(lambda: (frame := floating(case)) and same_frame(frame, expected), 5)
        case.check("restore keeps the new center", restored, [expected, floating(case)])
        case.desktop.move(*center(expected))
        case.look("restored-after-moving")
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
    action(case, "call", "microphone", "togglemicrophone")
    action(case, "call", "camera", "togglecamera")
    for label in ("Microphone muted. Unmute microphone", "Camera off. Turn on camera"):
        case.check(label, wait_until(lambda: case.browser.element(label), 5))
    case.look("devices-off")
    action(case, "call", "hangUp", "hangup")
    close(case, "call")


@with_new_profile
def plain(case: Case) -> None:
    start(case, "plain")
    missing = ["previous", "next", "camera", "microphone", "hangUp"]
    case.check("no controls without matching page actions",
               not any(case.browser.element("pip-" + name) for name in missing))
    seek(case, "plain")
    action(case, "plain", "back-to-tab", "leavepictureinpicture")
    case.check("back to tab closes the floating window", wait_until(lambda: not floating(case), 5))
    case.look("back-to-tab")


@with_new_profile
def live(case: Case) -> None:
    start(case, "live")
    hidden = ("Playback position", "pip-skip-forward", "pip-skip-back")
    case.check("no timeline or skips for live video", not any(case.browser.element(n) for n in hidden))
    close(case, "live")


@with_new_profile
def smallest(case: Case) -> None:
    frame = start(case, "smallest")
    x, y = frame["x"], frame["y"]
    case.desktop.drag((x + 2, y + 2), (x + frame["width"] - 40, y + frame["height"] - 40))
    time.sleep(0.6)
    small = floating(case)
    if not small:
        raise BrowserError("No floating window after resize")
    case.desktop.move(*center(small))
    time.sleep(0.3)
    case.look("smallest-size")
    case.check("the minimum width keeps play and the timeline",
               small["width"] <= 300 and case.browser.element("pip-play-pause")
               and case.browser.element("Playback position"), small)
    close(case, "smallest")


@with_new_profile
def navigate(case: Case) -> None:
    release = threading.Event()

    class Navigation(Handler):
        def do_GET(self) -> None:
            if self.path == "/navigate-on-drag":
                release.wait(30)
                self.respond(b"go")
            else:
                super().do_GET()

    case.site.RequestHandlerClass = Navigation
    try:
        start(case, "navigate")
        frame = case.browser.control("Playback position")["frame"]
        x, y = center(frame)

        def while_held() -> None:
            case.shoot("drag-before-navigation")
            release.set()
            loaded = case.site.wait("after-drag", "load", timeout=6)
            case.check("the new page loads during the drag", loaded)
            case.shoot("drag-after-navigation")

        case.desktop.drag((x, y), (x + frame["width"] * 0.3, y), while_held)
        case.check("navigation removes the panel", wait_until(lambda: not floating(case), 6))
        case.check("the browser stays open", case.browser.running() == case.browser.pid)
        case.look("navigated")
    finally:
        release.set()
        case.site.RequestHandlerClass = Handler


def front_space(case: Case) -> dict:
    return next((s for s in case.desktop.call("spaces") if s["inFront"]), {})


def check_first_click(case: Case, page: str, pid: int) -> None:
    frame = wait_until(lambda: floating(case), 8)
    if not frame:
        raise BrowserError("The video did not follow to the new Space")
    case.desktop.move(*center(frame))
    time.sleep(0.4)
    case.look("before-first-click")
    case.check("the other app starts in front", case.desktop.session()["frontmostPID"] == pid)
    seek(case, page)
    case.check("the other app stays in front after the pause and drag",
               case.desktop.session()["frontmostPID"] == pid)
    case.look("after-first-drag")


@with_new_profile
def over_fullscreen(case: Case) -> None:
    start(case, "fullscreen")
    with case.desktop.other_app("space") as app:
        case.check("the other app is fullscreen", wait_until(lambda: front_space(case).get("fullscreen"), 6))
        check_first_click(case, "fullscreen", app.pid)


@with_new_profile
def over_desktop(case: Case) -> None:
    with case.desktop.other_app("side") as app:
        desktop = front_space(case)
        case.browser.bring_to_front()
        case.desktop.key("f", "cmd+ctrl")
        if not wait_until(lambda: front_space(case).get("fullscreen"), 8):
            raise BrowserError("The browser did not enter fullscreen")
        time.sleep(1)
        start(case, "desktop")
        case.desktop.key("left", "ctrl+fn")
        if not wait_until(lambda: front_space(case).get("id") == desktop.get("id"), 8):
            raise BrowserError("The other desktop did not return")
        time.sleep(1)
        check_first_click(case, "desktop", app.pid)


@with_new_profile
def hebrew(case: Case) -> None:
    if not case.browser.quit():
        raise BrowserError("Could not restart in Hebrew")
    use_language(case.browser, "he")
    case.browser.launch()
    start(case, "hebrew")
    x = lambda name: case.browser.control("pip-" + name)["frame"]["x"]
    case.check("Hebrew mirrors the top corners", x("back-to-tab") > x("close"))
    case.check("track order stays left to right", x("previous") < x("next"))
    close(case, "hebrew")


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {
        "Floating player": tracks, "Floating call": call, "Keep typing after pause": keep_typing,
        "No handlers": plain, "Live video": live, "Smallest size": smallest,
        "Navigate during drag": navigate, "Fullscreen app": over_fullscreen,
        "Desktop beside fullscreen": over_desktop, "Hebrew controls": hebrew,
    }
    for number in range(4, 6):
        for name, action_fn in cases.items():
            browser.site.reset()
            run_cases(browser, evidence, {f"{name} round {number}": action_fn})
