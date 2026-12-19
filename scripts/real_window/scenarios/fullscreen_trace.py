# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What macOS tells the app while a website enters and leaves fullscreen (#3955).

This records evidence. The tracer slows the app, so the verdict on fullscreen itself comes from
the "fullscreen" scenario, which runs without it.
"""

from __future__ import annotations

import json
import time

from appkit_trace import trace
from browser import Browser
from evidence import Evidence
from scenarios.fullscreen import FullscreenCase, Player


SECONDS = 6
PLAYERS = (Player("player-div"), Player("control-picture-in-picture-disabled", options="no-picture-in-picture"))
PAGE_EVENTS = ("click", "fullscreenchange", "visibilitychange", "enterpictureinpicture", "leavepictureinpicture",
               "resize")


def page_lines(events: list[dict]) -> list[str]:
    return [f"{int(item['at'] * 1000)} page {item['event']} " + json.dumps(
        {key: item["state"][key] for key in ("fullscreen", "hidden", "pictureInPicture", "innerHeight")})
        for item in events if item["event"] in PAGE_EVENTS]


def run(browser: Browser, evidence: Evidence) -> None:
    for player in PLAYERS:
        name = f"trace {player.name}"
        case = FullscreenCase(browser, evidence, player)
        case.case = name
        browser.open(player.path(browser), player.page)
        case.start_video()
        log = evidence.path(name, "appkit-events.txt")
        with trace(browser.pid, log):
            started = case.press_fullscreen_button()
            time.sleep(SECONDS)
            case.shoot("3-traced")
            browser.desktop.key("escape")
            time.sleep(3)
        events = browser.site.events(player.page, since=started)
        raw_lines = [line for line in log.read_text().splitlines() + page_lines(events) if line.strip()]
        lines = sorted(raw_lines, key=lambda line: int(line.split()[0]))
        evidence.path(name, "timeline.txt").write_text("\n".join(lines) + "\n")
        evidence.check(name, "the trace saw the native fullscreen transition",
                       any("NSWindowWillEnterFullScreen" in line for line in lines), f"{len(lines)} events")
        browser.close_tab()
