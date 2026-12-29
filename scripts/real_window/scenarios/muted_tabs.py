# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A tab that the user muted stays silent, also when Shaar opens its page again (#4155).

The page itself is never muted, so only macOS can tell: it says which programs send sound to a device, and a muted
tab sends none. Two controls belong to every case. The sound is heard before Mute, and again after Unmute.
"""

from __future__ import annotations

from collections.abc import Callable
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until
from evidence import Evidence
from scenarios.temporary_pages import LEFT, SLEEP_MINUTES, drag_to_window, is_beside, side_by_side
from site_controls import click_entry, open_panel
from steps import Case, run_cases, with_new_profile
from tabs import click_tabs, open_sleepable_page, quit_app, row


TUNE, NEXT, FRONT, TARGET = "tune", "next", "front", "target"
MUTE, VOLUME = "sidebar-media-mute", "sidebar-media-volume"
RESTART = "Reload this page in a new renderer process"  # What macOS calls the button Restart Page.
OPPOSITE = {"Mute": "Unmute", "Unmute": "Mute"}
SETTLE_SECONDS = 8  # The sound of a stopped page can last some seconds.
LISTEN_SECONDS = 5


def heard(case: Case) -> bool:
    return bool(wait_until(case.browser.is_heard, SETTLE_SECONDS, 0.2))


def goes_silent(case: Case) -> bool:
    return bool(wait_until(lambda: not case.browser.is_heard(), SETTLE_SECONDS, 0.2))


def times_heard(case: Case) -> int:
    """How often the app was heard during these seconds. A short sound is a fault too."""
    end, count = time.monotonic() + LISTEN_SECONDS, 0
    while time.monotonic() < end:
        count += case.browser.is_heard()
        time.sleep(0.1)
    return count


def video(case: Case, page: str) -> dict:
    latest = case.site.wait(page, "state", since=time.monotonic(), timeout=5)
    if not latest:
        raise BrowserError(f"{page} does not report")
    return latest["state"]["video"]


def start(case: Case, page: str) -> None:
    case.browser.click_page(page, "clip")
    if not wait_until(lambda: not video(case, page)["paused"], 5):
        raise BrowserError(f"{page} did not start to play: {video(case, page)}")


def player_button(case: Case) -> dict:
    """The player in the sidebar shows a tab only while another one is in front."""
    button = wait_until(lambda: case.browser.element(MUTE), 10, 0.3)
    if not button:
        raise BrowserError("The sidebar shows no player")
    return button


def steady_button(case: Case) -> dict:
    """The button once it has stopped to move."""
    seen = [player_button(case)]

    def rests() -> bool:
        seen.append(player_button(case))
        return same_frame(seen[-2]["frame"], seen[-1]["frame"], 0.5)

    if not wait_until(rests, 5, 0.5):
        raise BrowserError("The player's button keeps moving")
    return seen[-1]


def point_at_button(case: Case) -> dict:
    """Pointing at the button opens the volume below it, and the player grows upwards. The button moves with it, away
    from the pointer, so the pointer follows. Both frames are kept."""
    before = steady_button(case)
    case.desktop.move(*center(before["frame"]))
    time.sleep(1)
    after = steady_button(case)
    moved = {"before": before["frame"], "after": after["frame"], "below the pointer": case.browser.element(VOLUME)}
    case.save("button-under-the-pointer.json", moved)
    print(f"MEASURED {case.name}: the player's button under the pointer: {moved}", flush=True)
    case.desktop.move(*center(after["frame"]))
    return steady_button(case)


def press_in_player(case: Case, wanted: str, where: str = "") -> None:
    """Only a button that then offers the opposite was really pressed."""
    button = point_at_button(case)
    if button.get("label") != wanted:
        raise BrowserError(f"The player offers {button.get('label')!r} and not {wanted!r}")
    case.desktop.click(*center(button["frame"]))
    opposite = OPPOSITE[wanted]
    label = wait_until(lambda: player_button(case).get("label") == opposite, 5, 0.3) and opposite
    if not case.check(f"control: {wanted} is pressed, and the player offers {opposite}{where}", label == opposite,
                      player_button(case).get("label")):
        raise BrowserError(f"{wanted} was not pressed")


def play_and_mute(case: Case, *, sleepable: bool = False) -> None:
    if sleepable:
        open_sleepable_page(case, TUNE, "l", with_tune=True)
    else:
        case.browser.open(f"/tune.html?name={TUNE}", TUNE, "l")
    start(case, TUNE)
    case.check("control: the sound is heard before Mute", heard(case), case.desktop.sounding())
    case.browser.open(f"/titled.html?name={FRONT}", FRONT)
    press_in_player(case, "Mute")
    silent = goes_silent(case)
    case.look("muted")
    if not case.check("Mute in the sidebar's player silences the tab", silent, case.desktop.sounding()):
        raise BrowserError("Without a muted tab there is nothing more to test")


def stays_silent(case: Case, page: str) -> None:
    """The page plays in front. Decides only when its video really runs."""
    before = video(case, page)
    count = times_heard(case)
    after = video(case, page)
    case.look("plays-again")
    runs = after["audioBytes"] > before["audioBytes"] and not after["paused"] and not after["muted"]
    case.check("control: the page plays, and has not muted itself", runs, [before, after])
    case.check("the tab stays silent", count == 0, {"times heard": count, "programs": case.desktop.sounding()})


def unmute(case: Case, other_tab: str) -> None:
    click_tabs(case, other_tab)
    label = player_button(case).get("label")
    if not case.check("the player still says that the tab is muted", label == "Unmute", label):
        return
    press_in_player(case, "Unmute")
    case.check("control: the sound is heard again after Unmute", heard(case), case.desktop.sounding())


def wait_for_page(case: Case, page: str, since: float) -> None:
    if not case.site.wait(page, "load", since=since, timeout=20):
        raise BrowserError(f"{page} did not load again")
    time.sleep(1)


def another_site(case: Case) -> None:
    play_and_mute(case)
    click_tabs(case, TUNE)
    started = time.monotonic()
    case.browser.enter_address(f"{case.site.other_origin}/tune.html?name={NEXT}", "l")
    wait_for_page(case, NEXT, started)
    start(case, NEXT)
    stays_silent(case, NEXT)
    unmute(case, FRONT)


def press_restart_page(case: Case) -> None:
    """On a low screen the panel has to scroll first, and 0.3.4 cuts off the lower part of the button."""
    open_panel(case)
    case.look("site-controls")
    click_entry(case, RESTART)


def restart_page(case: Case) -> None:
    play_and_mute(case)
    click_tabs(case, TUNE)
    started = time.monotonic()
    press_restart_page(case)
    wait_for_page(case, TUNE, started)
    start(case, TUNE)
    stays_silent(case, TUNE)
    unmute(case, FRONT)


def show_whole_window(case: Case) -> None:
    """The right one of two windows reaches over the edge of the screen, and its video with it."""
    case.desktop.place_window(case.browser.pid, case.browser.window()["frame"], LEFT)
    if not wait_until(lambda: same_frame(case.browser.window()["frame"], LEFT), 5):
        raise BrowserError("The window did not come into view")
    time.sleep(1)


def another_window(case: Case) -> None:
    play_and_mute(case)
    first = case.browser.window()["id"]
    case.browser.open_window("cmd")
    case.browser.open(f"/titled.html?name={TARGET}", TARGET, "l")
    if not side_by_side(case, first, case.browser.window_id):
        raise BrowserError("The two windows did not go side by side")
    started = time.monotonic()
    drag_to_window(case, TUNE, TARGET)
    if not is_beside(case, TUNE, TARGET):
        raise BrowserError("The tab did not move to the other window")
    click_tabs(case, TUNE)
    wait_for_page(case, TUNE, started)
    show_whole_window(case)
    start(case, TUNE)
    stays_silent(case, TUNE)
    unmute(case, TARGET)


def sleeping_tab(case: Case) -> None:
    """A tab that plays never goes to sleep, so the page is stopped first. The sidebar says when the tab sleeps."""
    quit_app(case)
    subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"],
                    "settingsSleepTimeoutMinutes", "-int", str(SLEEP_MINUTES)], check=True)
    case.browser.launch()
    play_and_mute(case, sleepable=True)
    click_tabs(case, TUNE)
    case.browser.click_page(TUNE, "clip")
    if not wait_until(lambda: video(case, TUNE)["paused"], 5):
        raise BrowserError("The page did not stop")
    click_tabs(case, FRONT)
    if not wait_until(lambda: "Sleeping" in row(case, TUNE)["label"], (SLEEP_MINUTES + 4) * 60, 5):
        case.not_tested("the tab stays silent", "the tab did not go to sleep")
        return
    case.look("asleep")
    started = time.monotonic()
    click_tabs(case, TUNE)
    wait_for_page(case, TUNE, started)
    start(case, TUNE)
    stays_silent(case, TUNE)
    unmute(case, FRONT)


def run(browser: Browser, evidence: Evidence) -> None:
    cases: dict[str, Callable[[Case], None]] = {
        "a page of another site": another_site,
        "Restart Page": restart_page,
        "a move to another window": another_window,
        "a tab that slept": sleeping_tab,
    }
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
