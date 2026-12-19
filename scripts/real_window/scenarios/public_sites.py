# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Fullscreen on public video sites, without signing in.

The sites are found through the accessibility tree, as a screen reader would. A consent dialog, a
bot check or a changed page is a limit of the test: the site is then recorded as not tested.
"""

from __future__ import annotations

from dataclasses import dataclass
import json
import re
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, same_frame, wait_until, walk
from evidence import Evidence


HOLD_SECONDS = 5
REFUSE = re.compile(r"^(reject|decline|refuse|deny)( all)?( cookies)?$|^(only|continue with) necessary|"
                    r"^continue without accepting", re.IGNORECASE)
PLAY = re.compile(r"^(play|play video|play clip|watch)\b", re.IGNORECASE)
PAUSE = re.compile(r"^pause\b", re.IGNORECASE)
UNMUTE = re.compile(r"^(unmute|tap to unmute|click to unmute|sound on)\b", re.IGNORECASE)
MUTE = re.compile(r"^(mute|volume)\b", re.IGNORECASE)
FULLSCREEN = re.compile(r"^(enter |toggle |view )?full ?-?screen\b", re.IGNORECASE)
PRESSABLE = {"AXButton", "AXCheckBox", "AXLink", "AXMenuButton", "AXPopUpButton", "AXRadioButton"}
CHROME = "browser.chrome.address"


@dataclass(frozen=True)
class VideoSite:
    name: str
    url: str


SITES = (
    VideoSite("YouTube", "https://www.youtube.com/watch?v=aqz-KE-bpKQ"),
    VideoSite("YouTube embedded", "{origin}/frame.html?src=https%3A%2F%2Fwww.youtube.com%2Fembed%2Faqz-KE-bpKQ"),
    VideoSite("Vimeo page", "https://vimeo.com/76979871"),
    VideoSite("Vimeo player", "https://player.vimeo.com/video/1084537"),
    VideoSite("Dailymotion", "https://www.dailymotion.com/video/x7tgad0"),
    VideoSite("Internet Archive", "https://archive.org/details/BigBuckBunny_124"),
    VideoSite("TED", "https://www.ted.com/talks/tim_urban_inside_the_mind_of_a_master_procrastinator"),
    VideoSite("Wikimedia Commons", "https://commons.wikimedia.org/wiki/File:Big_Buck_Bunny_4K.webm"),
    VideoSite("DW news", "https://www.dw.com/en/live-tv/channel-english"),
)


def text_of(node: dict) -> str:
    return (node.get("label") or node.get("title") or node.get("value") or "").strip()


class SiteCase:
    def __init__(self, browser: Browser, evidence: Evidence, site: VideoSite):
        self.browser, self.evidence, self.site = browser, evidence, site
        self.desktop = browser.desktop
        self.case = f"site {site.name}"
        self.screen = self.desktop.screen()
        self.before: dict = {}

    def shoot(self, name: str) -> None:
        self.desktop.screenshot(self.evidence.path(self.case, f"{name}.png"))

    def web_areas(self, tree: dict) -> list[dict]:
        areas = [node for node in walk(tree) if node.get("role") == "AXWebArea" and "frame" in node]
        return sorted(areas, key=lambda node: -node["frame"]["width"] * node["frame"]["height"])

    def button(self, pattern: re.Pattern) -> dict | None:
        """A button of the page, large enough and inside the visible part of the page."""
        areas = self.web_areas(self.desktop.tree(self.browser.pid))
        if not areas:
            return None
        page = areas[0]["frame"]
        for node in walk(areas[0]):
            if node.get("role") not in PRESSABLE or "frame" not in node or not pattern.search(text_of(node)):
                continue
            x, y = center(node["frame"])
            inside = (page["x"] < x < page["x"] + page["width"]) and (page["y"] < y < page["y"] + page["height"])
            if inside and min(node["frame"]["width"], node["frame"]["height"]) >= 8:
                return node
        return None

    def press(self, pattern: re.Pattern, wait: float = 1.5, timeout: float = 0) -> str | None:
        node = wait_until(lambda: self.button(pattern), timeout, interval=0.5)
        if not node:
            return None
        self.desktop.click(*center(node["frame"]))
        time.sleep(wait)
        return text_of(node)

    def player_frame(self) -> dict:
        """The video, or the whole page when the site does not mark its video."""
        areas = self.web_areas(self.desktop.tree(self.browser.pid))
        videos = [node for node in walk(areas[0]) if node.get("role") in ("AXVideo", "AXGroup")
                  and node.get("subrole") == "AXVideo" and "frame" in node] if areas else []
        return (videos or areas or [self.browser.window()])[0]["frame"]

    def picture_moves(self) -> bool:
        """Whether the player changes within a few seconds. Not every site labels its pause button."""
        frame = self.player_frame()
        points = [(frame["x"] + frame["width"] * column / 10, frame["y"] + frame["height"] * row / 10)
                  for column in range(1, 10) for row in range(1, 10)]
        image = self.evidence.path(self.case, "0-picture.png")

        def picture() -> list[list[int]]:
            self.desktop.screenshot(image)
            return self.desktop.pixels(image, points)

        def changed(before: list[list[int]]) -> bool:
            moved = [max(abs(a - b) for a, b in zip(old, new)) > 12 for old, new in zip(before, picture())]
            return sum(moved) >= 3

        first = picture()
        return bool(wait_until(lambda: changed(first), 6, interval=1))

    def hover_player(self) -> None:
        """Players hide their controls until the pointer moves over the picture."""
        x, y = center(self.player_frame())
        self.desktop.move(x - 30, y - 20)
        self.desktop.move(x, y)
        time.sleep(0.4)

    def run(self) -> None:
        self.browser.enter_address(self.site.url.format(origin=self.browser.site.origin), "t")
        time.sleep(10)
        self.shoot("0-loaded")
        prompt = self.desktop.dismiss_system_prompt()
        refused = self.press(REFUSE, wait=3)
        self.hover_player()
        played = None if self.button(PAUSE) else self.press(PLAY, wait=4)
        self.hover_player()
        unmuted = self.press(UNMUTE)
        self.before = self.browser.window()["frame"]
        if same_frame(self.before, self.screen):
            self.evidence.check(self.case, "the window is not already fullscreen before clicking", False, self.before)
            return
        self.hover_player()
        playing = bool(self.button(PAUSE)) or self.picture_moves()
        self.hover_player()
        control = wait_until(lambda: self.button(FULLSCREEN), 6, interval=0.5)
        self.shoot("1-before")
        sound = self.button(MUTE)
        steps = {"system prompt": prompt, "playing": playing, "sound": bool(sound), "consent": refused,
                 "play": played, "unmute": unmuted, "fullscreen": control and text_of(control)}
        self.evidence.save(self.case, "steps.json", steps)
        self.evidence.save(self.case, "tree.json", self.desktop.tree(self.browser.pid))
        if not control or not playing:
            self.evidence.not_tested(self.case, "fullscreen",
                                     f"no playing video with a fullscreen button was reachable; steps {steps}")
            return
        with self.desktop.watch(self.browser.pid, self.evidence.path(self.case, "system-events.jsonl")):
            self.fullscreen(control)

    def fills_screen(self) -> bool:
        window = self.browser.window()
        return bool(window and same_frame(window["frame"], self.screen))

    def filled_screen(self) -> bool:
        """Whether the browser window covered the screen at any moment, however short."""
        log = self.evidence.path(self.case, "system-events.jsonl").read_text().splitlines()
        events = [json.loads(line) for line in log]
        return any(item.get("title") and "frame" in item and same_frame(item["frame"], self.screen)
                   for item in events) or any(
            item.get("element", {}).get("fullScreen") for item in events)

    def fullscreen(self, control: dict) -> None:
        check = lambda name, passed, detail="": self.evidence.check(self.case, name, passed, detail)
        started = time.monotonic()
        self.desktop.click(*center(control["frame"]))
        self.shoot("2-entering")
        time.sleep(max(0, started + HOLD_SECONDS - time.monotonic()))
        self.shoot(f"3-after-{HOLD_SECONDS}s")
        window = self.browser.window()
        tree = self.desktop.tree(self.browser.pid)
        front = next((child for child in tree.get("children", [])
                      if child.get("role") == "AXWindow" and child.get("main")), None) or tree
        areas = self.web_areas(front)
        check("a real click enters fullscreen", self.filled_screen(), window and window["frame"])
        kept = self.fills_screen()
        check(f"still fullscreen after {HOLD_SECONDS} seconds", kept, window and window["frame"])
        extra = [item["frame"] for item in self.browser.floating_windows()]
        check("no floating window appears", not extra, extra)
        if not kept:
            self.evidence.not_tested(self.case, "the screen and the way out", "fullscreen had already ended")
            return
        check("the page fills the screen without browser controls",
              any(same_frame(area["frame"], self.screen) for area in areas)
              and not any(node.get("identifier") == CHROME for node in walk(front)),
              [area["frame"] for area in areas])
        self.desktop.key("escape")
        restored = wait_until(lambda: bool((w := self.browser.window()) and same_frame(w["frame"], self.before)),
                              8, interval=0.25)
        time.sleep(1)
        self.shoot("4-after-escape")
        check("Escape restores the window", bool(restored),
              {"before": self.before, "after": (self.browser.window() or {}).get("frame")})


def run(browser: Browser, evidence: Evidence) -> None:
    for site in SITES:
        case = SiteCase(browser, evidence, site)
        try:
            case.run()
        except (BrowserError, DesktopError) as error:
            case.shoot("9-stopped")
            evidence.not_tested(case.case, "fullscreen", f"the page could not be driven: {error}")
        browser.desktop.dismiss_system_prompt()
        browser.desktop.key("escape")
        time.sleep(1)
        browser.close_tab()
