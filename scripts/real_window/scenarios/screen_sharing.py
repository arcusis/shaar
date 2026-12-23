# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The screen sharing picker, and whether the shared picture really moves."""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, near_colour, require_hosted_runner, wait_until
from evidence import Evidence
from scenarios.dialogs import PromptCase, keyboard_reaches, run_prompt_cases, texts
from scenarios.permissions import allow_system_prompt, save_system_state


PAGE, MOVING = "sharing", "Moving"
PICKER = "Choose what to share"
SCREEN = "Entire Screen…"
PICKER_OF_MACOS = ("SharedContentPicker", "WindowHighlightOverlay")  # The titles of its windows start so.
# "Share Entire Screen" is not in the accessibility tree. This is its place from the top right, and its colour.
SCREEN_BUTTON_RIGHT, SCREEN_BUTTON_TOP, SCREEN_BUTTON_EDGE = 77, 30, 24
SCREEN_BUTTON_COLOUR = (117, 130, 250)
COLOURS = {"red": (220, 30, 30), "green": (30, 160, 30), "blue": (30, 30, 220)}


def colour_name(rgb: list[int]) -> str | None:
    """The moving page's colour. The tolerance covers display profiles and video compression."""
    return next((name for name, wanted in COLOURS.items() if near_colour(rgb, wanted, 60)), None)


def open_picker(case: PromptCase, shot: str) -> dict:
    case.click_page(PAGE, "share")
    sheet = case.expect_sheet(shot, PICKER)
    case.save(f"{shot}-picker.json", texts(sheet))
    return sheet


def screen_colours(case: PromptCase, count: int = 4) -> list[str | None]:
    """What a person sees in the middle of the video, over several screenshots."""
    middle = center(case.browser.box(PAGE, "shared"))
    found = []
    for _ in range(count):
        found.append(colour_name(case.desktop.pixels(case.shoot("shared-video"), [middle])[0]))
        time.sleep(1.1)
    return found


def expect_moving_frames(case: PromptCase, label: str, started: float) -> None:
    shared = case.site.wait(PAGE, "shared", since=started, timeout=8)
    refused = case.site.events(PAGE, "share-refused", since=started)
    case.check(f"{label}: the page receives a stream", shared,
               (shared or {}).get("data") or [item["data"] for item in refused])
    if not shared:
        raise BrowserError("The page received no stream")
    time.sleep(4)
    frames = [item["data"] for item in case.site.events(PAGE, "frame", since=started)]
    case.save(f"{label}-frames.json", frames)
    received = {colour_name(item["colour"]) for item in frames} - {None}
    case.check(f"{label}: the stream shows the page in all its colours", received == set(COLOURS),
               {"frames": len(frames), "colours": sorted(received), "last": frames[-1:]})
    seen = screen_colours(case)
    case.check(f"{label}: the video on screen changes", len(set(seen) - {None}) >= 2, seen)


def stop(case: PromptCase) -> None:
    started = case.click_page(PAGE, "stop")
    case.check("the page can stop sharing", case.site.wait(PAGE, "share-stopped", since=started, timeout=5))
    case.shoot("stopped")


def cancel(case: PromptCase) -> None:
    case.browser.open("/moving.html?name=moving", "moving")
    case.browser.open(f"/sharing.html?name={PAGE}", PAGE)
    started = time.monotonic()
    open_picker(case, "picker")
    case.save("macos.json", allow_system_prompt(case, "picker"))
    save_system_state(case, "picker")
    case.press("Cancel")
    case.check("the picker closes", case.gone())
    refused = case.site.wait(PAGE, "share-refused", since=started, timeout=5)
    case.check("Cancel refuses the request", refused and refused["data"]["error"] == "NotAllowedError",
               refused and refused["data"])


def share_tab(case: PromptCase) -> None:
    sheet = open_picker(case, "picker")
    case.check("the picker lists the other tab", f"Tab: {MOVING}" in texts(sheet), texts(sheet))
    started = case.press(f"Tab: {MOVING}")
    case.check("the picker closes", case.gone())
    expect_moving_frames(case, "other tab", started)
    stop(case)


def allow_screen_access(browser: Browser) -> str:
    """Test setup: macOS takes this permission only from System Settings with an administrator's password.

    The app must not run. Returns what went wrong, or nothing.
    """
    require_hosted_runner()
    identifier = browser.info["CFBundleIdentifier"]
    grant = ("insert or replace into access (service, client, client_type, auth_value, auth_reason, auth_version, "
             f"indirect_object_identifier) values ('kTCCServiceScreenCapture', '{identifier}', 0, 2, 4, 1, 'UNUSED')")
    done = subprocess.run(["sudo", "sqlite3", "/Library/Application Support/com.apple.TCC/TCC.db", grant],
                          capture_output=True, text=True)
    subprocess.run(["sudo", "launchctl", "kickstart", "-k", "system/com.apple.tccd"], capture_output=True)
    return "" if done.returncode == 0 else done.stderr.strip() or f"sqlite3 exit {done.returncode}"


def restart_with_screen_access(case: PromptCase) -> None:
    if not case.browser.quit():
        raise BrowserError("The app did not quit")
    if problem := allow_screen_access(case.browser):
        print(f"      note  screen access could not be granted: {problem}", flush=True)
    case.browser.launch()


# The picker of macOS

def windows_titled(case: PromptCase, start: str | tuple[str, ...]) -> set[int]:
    """The windows in view whose title starts so. Those of macOS have no other mark."""
    return {item["id"] for item in case.desktop.windows() if item["alpha"] > 0 and item["title"].startswith(start)}


def click_screen_button(case: PromptCase, label: str) -> None:
    area = case.desktop.visible_area()
    x = area["x"] + area["width"] - SCREEN_BUTTON_RIGHT
    picture = case.look(f"{label}, picker of macOS")
    colour = case.desktop.pixels(picture, [(x, SCREEN_BUTTON_EDGE)])[0]
    if not near_colour(colour, SCREEN_BUTTON_COLOUR, 25):
        raise BrowserError(f"No button of the picker at {x}, {SCREEN_BUTTON_EDGE}, but the colour {colour}")
    case.desktop.click(x, SCREEN_BUTTON_TOP)


def rest_pointer(case: PromptCase) -> None:
    """The shared picture contains the pointer, so it must not stand where the colour is read."""
    area = case.desktop.visible_area()
    case.desktop.move(area["x"] + area["width"] - 20, area["y"] + area["height"] - 20)


def open_picker_of_macos(case: PromptCase, label: str, entry: str) -> float:
    started = case.press(entry)
    case.check(f"{label}: the sheet closes", case.gone())
    opened = wait_until(lambda: windows_titled(case, PICKER_OF_MACOS), 8, 0.3)
    case.check(f"{label}: macOS shows its picker", opened)
    if not opened:
        raise BrowserError("The picker of macOS did not open")
    time.sleep(1.5)
    return started


def check_keyboard_is_back(case: PromptCase, label: str) -> None:
    """The picker of macOS takes the keyboard. Without it the next click in the page only wakes the app."""
    back = wait_until(case.browser.has_keyboard, 3, 0.2)
    case.check(f"{label}: the window has the keyboard again", back, case.browser.keyboard_state())


# The whole screen

def choose_whole_screen(case: PromptCase, label: str, sheet: dict) -> float | None:
    """Chooses the screen in the sheet, or in the picker of macOS that newer builds open. Returns when, or None when
    the sheet offers no screen."""
    offered = texts(sheet)
    if SCREEN in offered:
        started = open_picker_of_macos(case, label, SCREEN)
        click_screen_button(case, label)
        rest_pointer(case)
        check_keyboard_is_back(case, label)
        return started
    screen = next((item for item in offered if item.startswith("Screen: ")), None)
    return case.press(screen) if screen else None


def share_whole_screen(case: PromptCase, label: str) -> float | None:
    """Shares the screen and answers macOS. Returns the time of the click."""
    sheet = open_picker(case, f"{label}, picker")
    started = choose_whole_screen(case, label, sheet)
    if started is None:
        case.not_tested("sharing the screen", {"macOS gives the app no screen access": texts(sheet)})
        case.press("Cancel")
        return None
    if SCREEN not in texts(sheet):  # The picker of macOS needs no permission.
        print(f"      note  {label}: macOS asked: {allow_system_prompt(case, label, 8)}", flush=True)
    shared = case.site.wait(PAGE, "shared", since=started, timeout=8)
    case.shoot(f"{label}, shared")
    case.check(f"{label}: the page receives a stream", shared, (shared or {}).get("data"))
    return started


def keyboard_while_sharing(case: PromptCase, label: str, page: str = PAGE) -> None:
    """Someone in a call goes on typing in the page and opening tabs."""
    case.check(f"{label}: browser shortcuts work", case.browser.address_field_opens())
    case.browser.give_keyboard_back()  # A click on the page.
    case.check(f"{label}: typed keys reach the page after a click on it", keyboard_reaches(case, page))
    case.check(f"{label}: browser shortcuts work after a click on the page", case.browser.address_field_opens())


def stop_from_the_bar(case: PromptCase, label: str, page: str = PAGE) -> None:
    """The bar at the bottom of the screen belongs to the browser, so the page must be told."""
    started = time.monotonic()
    case.browser.click_control("Stop sharing")
    ended = case.site.wait(page, "share-ended", since=started, timeout=5)
    case.shoot(f"{label}, stopped from the bar")
    case.check(f"{label}: Stop sharing in the bar ends the stream", ended)
    case.check(f"{label}: browser shortcuts work after sharing", case.browser.address_field_opens())
    case.browser.give_keyboard_back()


def share_screen(case: PromptCase) -> None:
    restart_with_screen_access(case)
    save_system_state(case, "granted")
    case.browser.open(f"/sharing.html?name={PAGE}", PAGE)
    if not share_whole_screen(case, "first time"):
        return
    keyboard_while_sharing(case, "first time")
    started = time.monotonic()
    time.sleep(6)
    frames = [item["data"] for item in case.site.events(PAGE, "frame", since=started)]
    received = {colour_name(item["colour"]) for item in frames} - {None}
    case.check("the stream shows the screen in all its colours", received == set(COLOURS),
               {"frames": len(frames), "colours": sorted(received), "last": frames[-1:]})
    stop_from_the_bar(case, "first time")
    # Once more, because macOS no longer asks: its question can take the keyboard too.
    case.browser.open(f"/sharing.html?name={PAGE}", PAGE)
    if share_whole_screen(case, "second time"):
        keyboard_while_sharing(case, "second time")
        stop_from_the_bar(case, "second time")


def run(browser: Browser, evidence: Evidence) -> None:
    run_prompt_cases(browser, evidence, {
        "screen sharing cancelled": cancel,
        "screen sharing of a tab": share_tab,
        "screen sharing of the screen": share_screen,
    })
