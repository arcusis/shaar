# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Website fullscreen with a playing, audible video (#3955)."""

from __future__ import annotations

from dataclasses import dataclass
import time
from urllib.parse import urlencode

from browser import Browser
from desktop import near_colour, same_frame, wait_until
from evidence import FAILED_FULLSCREEN, Evidence
from steps import Case, run_cases


HOLD_SECONDS = 5
# The test clip is one flat colour, so its pixels at the screen edges show who really owns them.
CLIP_COLOUR = (224, 96, 16)
COLOUR_TOLERANCE = 40
# Distance of the middle of the fullscreen button of Chromium's own controls from the video's bottom-right corner.
NATIVE_BUTTON = (72, 48)
# From this width on, as in fullscreen on a large screen, Chromium draws larger controls further from the edges.
LARGE_CONTROLS_WIDTH = 1441
LARGE_NATIVE_BUTTON = (112, 56)


@dataclass(frozen=True)
class Player:
    """One way a site offers fullscreen."""

    name: str
    target: str = "player"
    embedded: str = ""
    options: str = ""

    @property
    def page(self) -> str:
        return self.name

    @property
    def host(self) -> str | None:
        return f"{self.name}-host" if self.embedded else None

    def path(self, browser: Browser) -> str:
        if not self.embedded:
            return "/player.html?" + urlencode({"name": self.page, "target": self.target, "options": self.options})
        origin = browser.site.other_origin if self.embedded == "cross-origin" else ""
        return "/frame.html?" + urlencode({"name": self.host, "embed": self.page, "origin": origin})


PLAYERS = (
    Player("player-div"),
    Player("native-controls", target="video"),
    Player("whole-page", target="page"),
    Player("same-origin-iframe", embedded="same-origin"),
    Player("cross-origin-iframe", embedded="cross-origin"),
    # Controls: macOS does the same with these, but picture-in-picture cannot open.
    Player("control-picture-in-picture-disabled", options="no-picture-in-picture"),
    Player("control-muted", options="muted"),
    # The page asks to open picture-in-picture itself, so the app leaves it alone.
    Player("own-picture-in-picture-handler", options="own-handler"),
)


def is_clip(pixel: list[int]) -> bool:
    return near_colour(pixel, CLIP_COLOUR, COLOUR_TOLERANCE)


def is_shaded_clip(pixel: list[int]) -> bool:
    """The clip's colour, also under the shade that a floating video gets while the pointer is near."""
    brightness = pixel[0] / CLIP_COLOUR[0]
    red, green, blue = (value * brightness for value in CLIP_COLOUR)
    return brightness > 0.5 and near_colour(pixel, (red, green, blue), COLOUR_TOLERANCE / 2)


def native_fullscreen_button(clip: dict) -> tuple[float, float]:
    """The middle of the fullscreen button on a video with Chromium's own controls."""
    right, bottom = LARGE_NATIVE_BUTTON if clip["width"] >= LARGE_CONTROLS_WIDTH else NATIVE_BUTTON
    return clip["x"] + clip["width"] - right, clip["y"] + clip["height"] - bottom


class FullscreenCase(Case):
    def __init__(self, browser: Browser, evidence: Evidence, player: Player, name: str = ""):
        super().__init__(browser, evidence, name or f"fullscreen {player.name}")
        self.player = player
        self.before: dict = {}
        self.screen = self.desktop.screen()

    def run(self) -> None:
        self.browser.open(self.player.path(self.browser), self.player.host or self.player.page)
        with self.desktop.watch(self.browser.pid, self.path("system-events.jsonl")):
            if self.start_video():
                if self.enter("escape"):
                    self.leave("Escape", lambda: self.desktop.key("escape"))
                if wait_until(self.restored, 5, interval=0.25) and self.enter("site button"):
                    self.leave("the site's button", self.press_fullscreen_button)
        self.save("page-events.json", self.page_events())
        self.check("Command-L opens the address field afterwards", self.browser.address_field_opens(),
                   self.desktop.session()["frontmost"])

    def end(self) -> None:
        self.browser.give_keyboard_back()
        self.browser.close_tab()  # A playing tab left behind would open picture-in-picture.

    def page_events(self) -> list[dict]:
        pages = {self.player.page, self.player.host}
        return [item for item in self.site.reports if item["page"] in pages
                and item["event"] not in ("state", "mousemove")]

    def start_video(self) -> bool:
        self.browser.click_page(self.player.page, "clip", self.player.host)
        playing = wait_until(self.playing, 10)
        self.before = self.browser.window()["frame"]
        self.shoot("before")
        return self.check("the video plays before fullscreen", bool(playing), self.video())

    def video(self) -> dict | None:
        state = self.site.state(self.player.page)
        return state and state["video"]

    def playing(self) -> bool:
        first, second = self.video(), self.video()
        return bool(first and second and second["time"] != first["time"]
                    and not second["paused"] and second["muted"] == (self.player.options == "muted"))

    def press_fullscreen_button(self) -> float:
        """A real click on the control that the site, or Chromium's video controls, shows."""
        if self.player.target != "video":
            return self.browser.click_page(self.player.page, "toggle", self.player.host)
        clip = self.browser.box(self.player.page, "clip", self.player.host)
        x, y = native_fullscreen_button(clip)
        self.desktop.move(x, y)
        time.sleep(0.5)
        started = time.monotonic()
        self.desktop.click(x, y)
        return started

    def enter(self, label: str) -> bool:
        """Enters fullscreen and reports whether it was still on after five seconds."""
        started = self.press_fullscreen_button()
        self.shoot(f"{label}-entering")
        entered = self.site.wait(self.player.page, "fullscreenchange", since=started, timeout=5)
        self.check(f"a real click enters fullscreen ({label})",
                   bool(entered and entered["state"]["fullscreen"]),
                   entered["state"]["fullscreen"] if entered else self.refusal(started))
        if not entered or not entered["state"]["fullscreen"]:
            return False
        time.sleep(max(0, started + HOLD_SECONDS - time.monotonic()))
        image = self.shoot(f"{label}-after-{HOLD_SECONDS}s")
        state = self.site.state(self.player.page)
        changes = self.site.events(self.player.page, "fullscreenchange", since=started)
        kept = bool(state and state["fullscreen"]) and len(changes) == 1
        self.check(f"still fullscreen after {HOLD_SECONDS} seconds ({label})", kept,
                   {"fullscreen": state and state["fullscreen"], "changes": len(changes)})
        if kept:
            self.check_presentation(label, image, state)
        else:
            self.not_tested(f"the screen and the way out ({label})", "fullscreen had already ended")
            extra = [item["frame"] for item in self.browser.floating_windows()]
            self.check(f"{FAILED_FULLSCREEN} ({label})", not extra, extra)
        return kept

    def refusal(self, since: float) -> list[str]:
        events = self.site.events(self.player.page, since=since)
        return sorted({f"{item['event']} {item['data'].get('message', '')}".strip() for item in events
                       if item["event"] not in ("state", "mousemove")})

    def check_presentation(self, label: str, image, state: dict | None) -> None:
        width, height = self.screen["width"], self.screen["height"]
        windows = self.browser.windows()
        self.save(f"windows-{label}.json", windows)
        window = self.browser.window()
        self.check(f"the window fills the screen ({label})",
                   bool(window and same_frame(window["frame"], self.screen)), window and window["frame"])
        self.check(f"the page has the whole screen ({label})",
                   bool(state and (state["innerWidth"], state["innerHeight"]) == (width, height)),
                   state and [state["innerWidth"], state["innerHeight"]])
        edges = self.desktop.pixels(image, [(3, height / 2), (width - 4, height / 2)])
        self.check(f"the video reaches both screen edges, no browser controls ({label})",
                   all(map(is_clip, edges)), edges)
        self.check(f"the video keeps playing ({label})", self.playing(), self.video())
        extra = [item["frame"] for item in windows if item["id"] != (window or {}).get("id")]
        self.check(f"no other window of the app appears ({label})", not extra, extra)

    def leave(self, label: str, action) -> None:
        started = time.monotonic()
        action()
        left = wait_until(lambda: (self.site.state(self.player.page) or {"fullscreen": "?"})["fullscreen"] is None, 5)
        restored = wait_until(self.restored, 6, interval=0.25)
        self.shoot(f"after-{label}")
        self.check(f"{label} leaves fullscreen", bool(left),
                   [item["state"]["fullscreen"] for item in
                    self.site.events(self.player.page, "fullscreenchange", since=started)])
        self.check(f"{label} restores the window", bool(restored),
                   {"before": self.before, "after": (self.browser.window() or {}).get("frame")})
        extra = [item["frame"] for item in self.browser.floating_windows()]
        self.check(f"{label} leaves no floating window", not extra, extra)

    def restored(self) -> bool:
        window = self.browser.window()
        return bool(window and same_frame(window["frame"], self.before))


def run(browser: Browser, evidence: Evidence) -> None:
    players = {f"fullscreen {player.name}": player for player in PLAYERS}
    run_cases(browser, evidence, dict.fromkeys(players, FullscreenCase.run),
              lambda browser, evidence, name: FullscreenCase(browser, evidence, players[name]))
