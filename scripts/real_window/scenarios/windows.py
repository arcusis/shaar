# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Popups, picture-in-picture and downloads: which windows reach the screen (#3947, #3948, #3949)."""

from __future__ import annotations

from pathlib import Path
import json
import time

from browser import Browser
from desktop import center, wait_until
from evidence import Evidence
from scenarios.fullscreen import is_clip
from scenarios.popup_blank_repeats import close_popup, observe_popup
from site_server import DOWNLOAD, DOWNLOAD_NAME
from steps import Case, run_cases


PAGE = "windows"
SETTLE_SECONDS = 3


class WindowCase(Case):
    """One click on the test page and the windows that follow."""

    def __init__(self, browser: Browser, evidence: Evidence, name: str):
        super().__init__(browser, evidence, name)
        self.existing = {item["id"] for item in browser.windows()}

    def begin(self) -> None:
        super().begin()
        self.browser.open(f"/windows.html?name={PAGE}", PAGE)
        self.existing = {item["id"] for item in self.browser.windows()}

    def end(self) -> None:
        self.save("page-events.json", [item for item in self.site.reports if item["event"] != "mousemove"])
        self.site.reports.clear()  # The next case uses the same page name.
        for extra in self.new_windows():
            if extra["layer"] == 0:
                self.browser.close_window(extra["id"])
        self.browser.give_keyboard_back()
        self.browser.close_tab()

    def new_windows(self) -> list[dict]:
        return [item for item in self.browser.windows() if item["id"] not in self.existing]

    def click(self, name: str) -> float:
        self.shoot("before")
        started = self.browser.click_page(PAGE, name)
        time.sleep(0.4)
        self.shoot("during")
        time.sleep(SETTLE_SECONDS)
        self.save("windows.json", self.browser.windows())
        return started

    def shows_colour(self, image: Path, window: dict | None) -> bool:
        """Whether the page is really drawn there: its colour is just above the bottom edge.

        Chromium shades the rest of a floating video while the pointer is near.
        """
        if not window:
            return False
        frame = window["frame"]
        point = (center(frame)[0], frame["y"] + frame["height"] * 0.95)
        return is_clip(self.desktop.pixels(image, [point])[0])


def distinct_frames(windows: list[dict]) -> list[dict]:
    """Picture-in-picture draws its controls in a second window exactly on top of the first."""
    frames: list[dict] = []
    for item in windows:
        if item["frame"] not in frames:
            frames.append(item["frame"])
    return frames


def sized_popup(case: WindowCase, button: str, size: tuple[int, int], corner: tuple[int, int] | None) -> None:
    page = f"{button}-popup"
    case.shoot("before")
    result = observe_popup(
        case.browser,
        case.evidence,
        case.name,
        button,
        page,
        case.existing,
        button,
        keep_shots=True,
        save_final_as="after.png",
    )
    case.save("windows.json", case.browser.windows())
    state = result["state"]
    case.check("the popup page loads", bool(state), state and [state["innerWidth"], state["innerHeight"]])
    case.check("the popup page has the size it asked for",
               bool(state and (state["innerWidth"], state["innerHeight"]) == size),
               {"asked": size, "got": state and [state["innerWidth"], state["innerHeight"]]})
    opened = result["windows"]
    window = opened[0] if len(opened) == 1 else None
    last_sample = result["samples"][-1] if result["samples"] else {}
    case.check("the popup is drawn in a window of its own",
               len(opened) == 1 and bool(last_sample.get("drawn")) and not bool(last_sample.get("white")),
               [item["frame"] for item in opened])
    case.check("the popup never becomes hidden while in front",
               bool(result["ever_visible"]) and not result["hidden_events"],
               {"ever_visible": result["ever_visible"],
                "hidden_events": result["hidden_events"],
                "first_hidden_at_s": result["first_hidden_at_s"]})
    case.check("the popup stays drawn at 0.5s, 2s and 4s after load",
               not result["any_white"] and not result["any_not_drawn"],
               [{key: item[key] for key in ("target_s", "elapsed_s", "pixels", "drawn", "white", "visibilityState")}
                for item in result["samples"]])
    if result["recovery"] is not None:
        case.save("recovery.json", result["recovery"])
    if corner:
        at = window and (window["frame"]["x"], window["frame"]["y"])
        case.check("the popup is where the page asked",
                   bool(at and max(abs(at[0] - corner[0]), abs(at[1] - corner[1])) <= 2),
                   {"asked": corner, "got": at})
    if state or opened:
        closed = close_popup(case.browser, page, case.existing)
        case.shoot("closed")
        case.check("closing the popup leaves no window behind", bool(state and closed) and not case.new_windows(),
                   [item["frame"] for item in case.new_windows()])
    else:
        case.check("closing the popup leaves no window behind", False, "popup did not open")


def document_picture_in_picture(case: WindowCase) -> None:
    started = case.click("document-pip")
    image = case.shoot("after")
    sizes = case.site.events(PAGE, "document-pip", since=started)
    size = sizes[-1]["data"] if sizes else None
    case.check("the page receives its floating window", bool(size), size or "no window")
    floating = [item for item in case.new_windows() if item["layer"] > 0]
    case.check("a floating window shows the document",
               len(floating) == 1 and case.shows_colour(image, floating[0]), case.new_windows())
    case.check("the document has the size it asked for", size == {"width": 320, "height": 240}, size)
    case.check("Command-L still opens the address field", case.browser.address_field_opens())
    opener = case.site.state(PAGE)
    case.check("the page that asked stays on screen", bool(opener and not opener["hidden"]),
               opener and {"hidden": opener["hidden"]})
    if opener and not opener["hidden"]:
        case.browser.click_page(PAGE, "document-pip")
        closed = case.site.wait(PAGE, "document-pip-closed", since=started, timeout=5)
        time.sleep(1)
        case.shoot("closed")
        case.check("the page can close it", bool(closed) and not case.new_windows(), case.new_windows())
    else:
        case.check("the page can close it", False, "the page that asked did not stay on screen")


def video_picture_in_picture(case: WindowCase) -> None:
    play_started = case.browser.click_page(PAGE, "clip")
    playing = bool(case.site.wait(PAGE, "playing", since=play_started, timeout=5))
    case.check("the video plays before picture-in-picture", playing)
    started = case.click("video-pip")
    image = case.shoot("after")
    case.check("the page enters picture-in-picture",
               bool(case.site.events(PAGE, "enterpictureinpicture", since=started)))
    floating = [item for item in case.new_windows() if item["layer"] > 0]
    case.check("one floating window shows the video",
               len(distinct_frames(floating)) == 1 and case.shows_colour(image, floating[0]), case.new_windows())
    first = case.site.state(PAGE)

    def advanced() -> dict | None:
        if not first:
            return None
        current = case.site.state(PAGE)
        return current if current and current["video"]["time"] != first["video"]["time"] else None

    second = wait_until(advanced, 5, interval=0.25)
    case.check("the video keeps playing", bool(first and second), (second or first or {}).get("video"))
    if floating:
        case.desktop.click(*center(floating[0]["frame"]), count=1)
        time.sleep(0.5)
        case.check("Command-L still opens the address field after a click on the floating window",
                   case.browser.address_field_opens())
    else:
        case.check("Command-L still opens the address field after a click on the floating window",
                   False, "no floating window opened")
    case.browser.click_page(PAGE, "video-pip")
    closed = case.site.wait(PAGE, "leavepictureinpicture", since=started, timeout=5)
    time.sleep(1)
    case.shoot("closed")
    case.check("the page can close it", bool(closed) and not case.new_windows(), case.new_windows())


def download(case: WindowCase) -> None:
    target = Path.home() / "Downloads" / DOWNLOAD_NAME
    target.unlink(missing_ok=True)
    log = case.path("system-events.jsonl")
    with case.desktop.watch(case.browser.pid, log):
        case.click("download")
        saved = wait_until(lambda: target.is_file() and target.read_bytes() == DOWNLOAD, 15)
        time.sleep(SETTLE_SECONDS)
        case.shoot("after")
    case.check("the file is saved whole", bool(saved), target.name)
    events = [json.loads(line) for line in log.read_text().splitlines()]
    stray = [{key: item[key] for key in ("title", "frame", "layer", "alpha")} for item in events
             if item["event"] == "window on screen" and item["id"] not in case.existing]
    case.check("no extra window reaches the screen", not stray, stray)


CASES = {
    "popup with a position": lambda case: sized_popup(case, "placed", (360, 400), (140, 160)),
    "popup with a size": lambda case: sized_popup(case, "unplaced", (420, 300), None),
    "document picture-in-picture": document_picture_in_picture,
    "video picture-in-picture": video_picture_in_picture,
    "download": download,
}


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, CASES, WindowCase)
