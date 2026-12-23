# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Public test streams with FairPlay protection play in the macOS web engine, without an account (#4096).

This shows that Shaar's page gets a certificate, a licence and keys, and keeps playing. It says nothing about any
streaming service, which can ask for more. macOS leaves protected video out of pictures of the screen, so what
counts is the time of the clip that the page reports. The size of its picture and its decoded frames are recorded
beside it. The streams come from public servers that others run, so the scenario runs only when it is named.

Not every Mac can play them: a hosted one is a virtual machine. So each stream first plays in a small app that has
only a WebKit page. When it does not play there, the case says nothing about Shaar and counts as not tested.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser
from desktop import wait_until
from evidence import Evidence
from page_engine import (CHROMIUM, SETTLE_SECONDS, WEBKIT, check_engine, open_ordinary, open_url, page_url,
                         with_player_site)
from steps import Case, run_cases
import webkit_control


FILE, LIVE_FILE = "protected.html", "protected_live.html"
SHORT, FILM, LIVE = "short", "film", "live"
PLAYLIST = {"stream": FILM, "then": FILM, "last": "45"}
STREAM_SECONDS = 45  # The certificate, the licence and the first 4 MB come from a public server.
PLAYED_SECONDS = 3
NOTICED_SECONDS = 25  # Shaar waits 20 seconds for the first picture.
OPEN_IN_SAFARI = "Open in Safari"
FILM_SECONDS = 180  # Elsewhere protected films have stopped after one or two minutes.
LIVE_SECONDS = 60
LIVE_STARTS = 3
LAST_SECONDS = 45  # Of the first title of the playlist, which has to outlast the way to the other tab.
HIDDEN_AFTER = 20
LEAST_SPEED = 0.9  # Of real time. A public server may make the film wait for a moment.


def stages(case: Case, page: str, since: float = 0) -> list[dict]:
    """How far the protection came, in order."""
    return [item["data"] for item in case.site.events(page, "protection", since=since)]


def reached(case: Case, page: str, stage: str) -> bool:
    return any(item["stage"] == stage for item in stages(case, page))


def clip(case: Case, page: str, timeout: float = 5) -> dict | None:
    return (case.site.state(page, timeout=timeout) or {}).get("video")


def played(case: Case, page: str) -> dict | None:
    """The clip once it has run for a while. A clip without its key can report that it plays, but its time stays."""
    video = clip(case, page)
    plays = video and video["time"] >= PLAYED_SECONDS and video["readyState"] >= 3 and not video["paused"]
    return video if plays else None


def live_plays(case: Case, page: str) -> dict | None:
    """The clip once its time goes on. A live stream counts from the time of day and jumps there at its start, so one
    look at the time says nothing."""
    before = clip(case, page)
    time.sleep(PLAYED_SECONDS)
    after = clip(case, page)
    if not before or not after:
        return None
    went_on = 1 <= after["time"] - before["time"] <= 3 * PLAYED_SECONDS
    return after if went_on and after.get("frames") != 0 else None


def start(case: Case, page: str, origin: str, engine: str, file: str = FILE, **query: str) -> None:
    open_url(case, page_url(origin, page, file, **query), page)
    check_engine(case, f"the page is in {engine}", page, engine)
    case.browser.click_page(page, "play")


def plays_without_shaar(case: Case, stream: str) -> bool:
    """Whether this Mac plays the stream at all. The control page reports as any other page does."""
    starts = [plain_start(case, stream)]
    while stream == LIVE and not starts[-1]["plays"] and len(starts) < LIVE_STARTS:
        starts.append(plain_start(case, stream))
    case.save(f"control-{stream}.json", starts)
    if not starts[-1]["plays"]:
        case.not_tested("the protected stream plays",
                        {"a plain WebKit page does not play it on this Mac either": starts[-1]["stages"]})
        return False
    case.browser.bring_to_front()
    return True


def plain_start(case: Case, stream: str) -> dict:
    page = f"control-{stream}"
    file, query = (LIVE_FILE, {}) if stream == LIVE else (FILE, {"stream": stream})
    started = time.monotonic()
    with webkit_control.shown(case.desktop.helper.parent, page_url(case.site.origin, page, file, **query)):
        plays = wait_until(lambda: (live_plays if stream == LIVE else played)(case, page), STREAM_SECONDS, 1)
        case.shoot(page)
        video = plays or clip(case, page)
    return {"plays": bool(plays), "video": video, "stages": stages(case, page, started),
            "errors": [item["data"] for item in case.site.events(page, "error", since=started)]}


def check_starts(case: Case, page: str) -> bool:
    video = wait_until(lambda: played(case, page), STREAM_SECONDS, 1)
    return case.check("the protected stream plays", video,
                      {"stages": stages(case, page), "video": video or clip(case, page)})


def check_keeps_playing(case: Case, check: str, page: str, seconds: float) -> None:
    """The clip runs as fast as the clock. The samples show when and with which picture it stopped."""
    started, samples = time.monotonic(), []
    while (elapsed := time.monotonic() - started) < seconds or len(samples) < 2:
        if video := clip(case, page):
            samples.append({"after": round(elapsed), **{key: video.get(key) for key in
                                                        ("time", "width", "height", "frames", "error")}})
        time.sleep(min(10, seconds / 3))
    case.save(f"{check}.json", samples)
    first, last = samples[0], samples[-1]
    speed = (last["time"] - first["time"]) / max(1, last["after"] - first["after"])
    case.check(check, speed >= LEAST_SPEED, {"speed": round(speed, 2), "first": first, "last": last})


def with_licence(case: Case) -> None:
    page = "protected"
    if not plays_without_shaar(case, SHORT):
        return
    start(case, page, case.site.origin, WEBKIT)
    check_starts(case, page)
    case.look("with-licence")
    case.check("no other browser is offered", not case.browser.element(OPEN_IN_SAFARI))
    case.check("the page gets the licence", reached(case, page, "licence is accepted"), stages(case, page))


def without_licence(case: Case) -> None:
    """The stream is really protected: the same page does not play when it never asks for the licence."""
    page = "no-licence"
    if not plays_without_shaar(case, SHORT):
        return
    start(case, page, case.site.origin, WEBKIT, licence="refused")
    asked = wait_until(lambda: reached(case, page, "licence is requested"), STREAM_SECONDS, 1)
    time.sleep(3 * PLAYED_SECONDS)
    case.look("without-licence")
    case.check("control: the player asks for a licence", asked, stages(case, page))
    case.check("control: without the licence nothing plays", not played(case, page), stages(case, page))


def that_cannot_play(case: Case) -> None:
    """Needs no Mac that can play the stream: it fails without its licence or for want of the hardware."""
    page = "cannot-play"
    start(case, page, case.site.origin, WEBKIT, licence="refused")
    offered = wait_until(lambda: case.browser.element(OPEN_IN_SAFARI), STREAM_SECONDS + NOTICED_SECONDS)
    case.look("offers-safari")
    case.check("a video that cannot play offers to open the page in Safari", offered)


def in_chromium(case: Case) -> None:
    page = "protected-in-chromium"
    started = time.monotonic()
    open_url(case, page_url(case.site.other_origin, page, FILE), page)
    check_engine(case, "the page is in chromium", page, CHROMIUM)
    told = case.site.wait(page, "key-system", since=started, timeout=10)
    case.check("control: Chromium does not offer this protection", told and not told["data"]["offered"],
               told and told["data"])


def film(case: Case) -> None:
    """Three minutes of a film, a jump, fullscreen, and a while in the background."""
    page = FILM
    if not plays_without_shaar(case, FILM):
        return
    start(case, page, case.site.origin, WEBKIT, stream=FILM)
    if not check_starts(case, page):
        return
    check_keeps_playing(case, "the film plays for three minutes", page, FILM_SECONDS)
    case.check("the film has a picture", (clip(case, page) or {}).get("height"), clip(case, page))

    before = clip(case, page)
    case.browser.click_page(page, "jump")
    jumped = wait_until(lambda: (clip(case, page) or {}).get("time", 0) > before["time"] + 290, 15, 0.5)
    case.check("the film can jump ahead", jumped, {"before": before, "after": clip(case, page)})
    time.sleep(PLAYED_SECONDS)
    check_keeps_playing(case, "the film plays after the jump", page, 20)

    case.browser.click_page(page, "fill")
    time.sleep(3)
    state = case.site.state(page) or {}
    case.look("fullscreen")
    case.check("the film fills the screen", state.get("fullscreen") == "player", state.get("fullscreen"))
    check_keeps_playing(case, "the film plays in fullscreen", page, 20)
    case.desktop.key("escape")
    time.sleep(3)
    check_engine(case, "the page is back after fullscreen", page, WEBKIT)

    open_ordinary(case, "beside-the-film", "plain.html")
    check_keeps_playing(case, "the film plays in a background tab", page, 30)
    case.browser.close_tab()
    check_engine(case, "the page is back after the other tab", page, WEBKIT)
    check_keeps_playing(case, "the film plays on after the return", page, 10)


def live_start(case: Case, page: str) -> dict:
    """One start in a new page. Shaar pauses and plays a clip once that has data and stands still."""
    start(case, page, case.site.origin, WEBKIT, file=LIVE_FILE)
    plays = wait_until(lambda: live_plays(case, page), STREAM_SECONDS, 1)
    found = {"page": page, "plays": bool(plays), "restarted by Shaar": len(case.site.events(page, "pause")),
             "video": plays or clip(case, page), "stages": stages(case, page)}
    if not plays:
        found["offers Safari"] = bool(case.browser.element(OPEN_IN_SAFARI))
        case.check("a live stream that stands still offers to open the page in Safari", found["offers Safari"], found)
    return found


def live_stream(case: Case) -> None:
    """About every tenth start stands still in a plain WebKit page too, so one of them is no fault of Shaar."""
    if not plays_without_shaar(case, LIVE):
        return
    starts = []
    for page in (f"{LIVE}-{number}" for number in range(1, LIVE_STARTS + 1)):
        starts.append(live_start(case, page))
        if [item["plays"] for item in starts].count(True) == 1 and starts[-1]["plays"]:
            check_keeps_playing(case, "the live stream plays for a minute", page, LIVE_SECONDS)
        case.browser.close_tab()
    case.save("live-starts.json", starts)
    case.check("the live stream plays", any(item["plays"] for item in starts), starts)


def beside_one_tab(case: Case) -> None:
    open_ordinary(case, "beside", "plain.html")


def beside_a_split(case: Case) -> None:
    """Split View has a view of its own for each half, so the page that plays may be in no window now."""
    open_ordinary(case, "beside", "plain.html")
    open_ordinary(case, "beside-too")
    case.desktop.key("=", "ctrl+shift")
    time.sleep(SETTLE_SECONDS)


def next_title_plays(case: Case, page: str) -> dict | None:
    """The second title, not the first one that stands still. The page reports the end of the first title and the start
    of the second in the same moment, so either can arrive first."""
    names = [item["stage"] for item in stages(case, page)]
    return played(case, page) if "ended" in names and names.count("stream") > 1 else None


def control_goes_on(case: Case, keys: str, hidden: bool) -> bool:
    """The two titles in a plain WebKit page, on the screen or with its window away."""
    page = f"control-{keys}-keys-{'hidden' if hidden else 'shown'}"
    with webkit_control.shown(case.desktop.helper.parent,
                              page_url(case.site.origin, page, FILE, **PLAYLIST, keys=keys),
                              hides_after=HIDDEN_AFTER if hidden else None):
        wait_until(lambda: next_title_plays(case, page) or reached(case, page, "failed"),
                   LAST_SECONDS + 2 * STREAM_SECONDS, 1)
        plays = next_title_plays(case, page)
        state = case.site.state(page, timeout=5) or {}
    case.save(f"{page}.json", {"goes on": bool(plays), "state": state, "stages": stages(case, page)})
    return bool(plays) and state.get("hidden") == hidden


def way_without_shaar(case: Case) -> str | None:
    """The way to change the title that works in plain WebKit in the background. WebKit has rules of its own there."""
    ways = ("new", "kept")
    way = next((keys for keys in ways if control_goes_on(case, keys, hidden=True)), None)
    if not way:
        shown = [keys for keys in ways if control_goes_on(case, keys, hidden=False)]
        case.not_tested("the next title plays in the background",
                        {"a plain WebKit page goes on in the background": False, "on the screen, with keys": shown})
    case.browser.bring_to_front()
    return way


def next_title_in_background(leave: Callable[[Case], None]) -> Callable[[Case], None]:
    """The first title ends while its tab is hidden, and the page then asks for the key of the next one."""
    def action(case: Case) -> None:
        page = "playlist"
        way = way_without_shaar(case)
        if not way:
            return
        start(case, page, case.site.origin, WEBKIT, **PLAYLIST, keys=way)
        if not check_starts(case, page):
            return
        leave(case)
        case.look("away")
        ended = wait_until(lambda: reached(case, page, "ended"), LAST_SECONDS + 20, 1)
        case.check("the first title plays to its end in the background", ended,
                   {"stages": stages(case, page), "video": clip(case, page)})
        followed = ended and wait_until(lambda: next_title_plays(case, page), STREAM_SECONDS, 1)
        state = case.site.state(page, timeout=5) or {}
        case.check("control: the page is still hidden", state.get("hidden"), state.get("hidden"))
        case.check("the next title plays in the background", followed,
                   {"stages": stages(case, page), "video": state.get("video")})
        if followed:
            check_keeps_playing(case, "the next title keeps playing in the background", page, 30)
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {name: with_player_site(action) for name, action in {
        "protected stream": with_licence,
        "protected stream without a licence": without_licence,
        "protected stream that cannot play": that_cannot_play,
        "protected stream in Chromium": in_chromium,
        "protected film": film,
        "protected live stream in another player": live_stream,
        "next title behind another tab": next_title_in_background(beside_one_tab),
        "next title behind Split View": next_title_in_background(beside_a_split),
    }.items()})
