# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The screen sharing picker, and whether the shared picture really moves."""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import center
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_cases, texts
from scenarios.permissions import allow_system_prompt, save_system_state


PAGE, MOVING = "sharing", "Moving"
PICKER = "Choose what to share"
COLOURS = {"red": (220, 30, 30), "green": (30, 160, 30), "blue": (30, 30, 220)}


def colour_name(rgb: list[int]) -> str | None:
    """The moving page's colour. The tolerance covers display profiles and video compression."""
    return next((name for name, wanted in COLOURS.items()
                 if max(abs(a - b) for a, b in zip(rgb, wanted)) <= 60), None)


def open_picker(case: PromptCase, shot: str) -> dict:
    case.click_page(PAGE, "share")
    sheet = case.expect_sheet(shot, PICKER)
    case.evidence.save(case.case, f"{shot}-picker.json", texts(sheet))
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
    case.evidence.save(case.case, f"{label}-frames.json", frames)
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
    started = time.time()
    open_picker(case, "picker")
    case.evidence.save(case.case, "macos.json", allow_system_prompt(case, "picker"))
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


def grant_screen_access(case: PromptCase) -> None:
    """Test setup: macOS takes this permission only from System Settings with an administrator's password."""
    identifier = case.browser.info["CFBundleIdentifier"]
    grant = ("insert or replace into access (service, client, client_type, auth_value, auth_reason, auth_version, "
             f"indirect_object_identifier) values ('kTCCServiceScreenCapture', '{identifier}', 0, 2, 4, 1, 'UNUSED')")
    if not case.browser.quit():
        raise BrowserError("The app did not quit")
    done = subprocess.run(["sudo", "sqlite3", "/Library/Application Support/com.apple.TCC/TCC.db", grant],
                          capture_output=True, text=True)
    subprocess.run(["sudo", "launchctl", "kickstart", "-k", "system/com.apple.tccd"], capture_output=True)
    print(f"      note  screen access granted for the test: {done.returncode} {done.stderr.strip()}", flush=True)
    case.browser.launch()


def share_screen(case: PromptCase) -> None:
    """The video shows the screen that holds the video, so the moving page is put in front of it."""
    grant_screen_access(case)
    save_system_state(case, "granted")
    case.browser.open(f"/sharing.html?name={PAGE}", PAGE)
    sheet = open_picker(case, "picker")
    screens = [item for item in texts(sheet) if item.startswith("Screen: ")]
    if not screens:
        case.evidence.not_tested(case.case, "sharing the screen",
                                 {"macOS gives the app no screen access": texts(sheet)})
        case.press("Cancel")
        return
    started = case.press(screens[0])
    case.evidence.save(case.case, "macos.json", allow_system_prompt(case, "screen", 8))
    shared = case.site.wait(PAGE, "shared", since=started, timeout=8)
    case.shoot("shared")
    case.check("the page receives a stream", shared, (shared or {}).get("data"))
    case.browser.open("/moving.html?name=front", "front")
    started = time.time()
    time.sleep(5)
    frames = [item["data"] for item in case.site.events(PAGE, "frame", since=started)]
    case.shoot("moving-page-in-front")
    received = {colour_name(item["colour"]) for item in frames} - {None}
    case.check("the stream shows the screen in all its colours", received == set(COLOURS),
               {"frames": len(frames), "colours": sorted(received), "last": frames[-1:]})


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "screen sharing cancelled": cancel,
        "screen sharing of a tab": share_tab,
        "screen sharing of the screen": share_screen,
    })
