# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Camera, microphone, location and notification prompts: allow, refuse, reload, and no second prompt."""

from __future__ import annotations

from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from desktop import PROMPT_OWNERS, center, static_text, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, keyboard_reaches, run_prompt_cases, texts
from scenarios.notifications import answer_macos, start_notification_center
from scenarios.session import close_settings, find, open_settings, press, press_in_settings


# The macOS processes that ask on behalf of an app.
ASKING = ("UserNotificationCenter", "CoreLocationAgent", "universalAccessAuthWarn")
PERMITS = ("Allow", "OK")
ALL_ASKING = tuple(dict.fromkeys((*ASKING, *PROMPT_OWNERS)))
TITLES = {"notifications": "Allow notifications?",
          "microphone": "Allow microphone?", "camera": "Allow camera?", "geolocation": "Allow location?"}


def system_prompts(case: PromptCase) -> list[dict]:
    return [item for item in case.desktop.windows() if item["owner"] in ASKING and item["alpha"] > 0]


def visible_prompt_texts(case: PromptCase) -> list[str]:
    """Text shown by any visible macOS permission prompt window (Bluetooth, microphone, camera, location)."""
    asking = {item["pid"] for item in case.desktop.windows() if item["owner"] in ALL_ASKING and item["alpha"] > 0}
    said = [static_text(case.desktop.tree(pid)).strip() for pid in asking]
    return [text for text in said if text]


def classify_unexpected_prompts(prompt_texts: list[str]) -> dict[str, list[str]]:
    """Classify unexpected macOS permission prompts observed during passive page load."""
    bluetooth = [text for text in prompt_texts if "bluetooth" in text.lower()]
    microphone = [text for text in prompt_texts if "microphone" in text.lower()]
    return {"bluetooth": bluetooth, "microphone": microphone, "all": list(prompt_texts)}


def no_prompt_on_page_load(case: PromptCase) -> None:
    """Loading ordinary pages must never trigger macOS Bluetooth or microphone prompts."""
    case.open(f"{case.site.origin}/plain.html?name=quiet-plain", "quiet-plain")
    time.sleep(2)
    case.open(f"{case.site.origin}/permissions.html?name=quiet-permissions", "quiet-permissions")
    time.sleep(2)
    case.shoot("page-load-no-macos-prompt")
    found = classify_unexpected_prompts(visible_prompt_texts(case))
    case.check("no macOS Bluetooth prompt appears while a page loads", not found["bluetooth"], found)
    case.check("no macOS microphone prompt appears while a page loads", not found["microphone"], found)
    case.check("no macOS permission prompt appears while a page loads", not found["all"], found)
    if found["all"]:
        case.refuse_system_prompts()


def save_system_state(case: PromptCase, name: str) -> None:
    """What macOS has decided for this app."""
    identifier = case.browser.info["CFBundleIdentifier"]
    rows = {}
    for label, path in (("user", Path.home() / "Library/Application Support/com.apple.TCC/TCC.db"),
                        ("system", Path("/Library/Application Support/com.apple.TCC/TCC.db"))):
        query = (f"select client, service, auth_value, auth_reason from access "
                 f"where client like 'com.arcusis.%' or client = '{identifier}'")
        done = subprocess.run(["sudo", "sqlite3", "-readonly", path, query], capture_output=True, text=True)
        rows[label] = done.stdout.split() or done.stderr.strip()
    case.save(f"{name}-macos-decisions.json", rows)


def allow_system_prompt(case: PromptCase, name: str, timeout: float = 4) -> str | None:
    return answer_system_prompt(case, name, PERMITS, timeout)


def answer_system_prompt(case: PromptCase, name: str, answers: tuple[str, ...], timeout: float = 4) -> str | None:
    """Clicks an answer in a macOS prompt, as a person does. Returns the prompt's text, or None without one."""
    def find() -> tuple[dict, dict] | None:
        for pid in {item["pid"] for item in system_prompts(case)}:
            tree = case.desktop.tree(pid)
            button = next((node for node in walk(tree) if node.get("role") == "AXButton" and "frame" in node
                           and {*answers} & {node.get("title"), node.get("label")}), None)
            if button:
                return tree, button
        return None

    if not wait_until(find, timeout, 0.3):
        return None
    time.sleep(1)
    case.shoot(f"{name}-macos-prompt")
    tree, button = find()
    said = static_text(tree)
    case.desktop.click(*center(button["frame"]))
    return said if wait_until(lambda: not find(), 5) else f"still open after a click on {answers[0]}: {said}"


def decision(case: PromptCase, page: str, name: str) -> str | None:
    """The permission state the page reads now."""
    fresh = case.site.wait(page, "permissions", since=time.monotonic(), timeout=5)
    return fresh and fresh["data"][name]


def expected_after_choice(button: str, buttons: list[str]) -> tuple[str, bool]:
    """Expected permission state and whether asking again after reload should show a second sheet.

    When the sheet offers a dedicated Block button (#4008), Not now dismisses once (stays prompt and
    re-prompts after reload) while Block persists denied. On older builds without Block, Not now was
    the only refusal button and was checked against denied.
    """
    if button == "Allow":
        return "granted", False
    if button == "Block":
        return "denied", False
    if "Block" in buttons:
        return "prompt", True
    return "denied", False


def record_keyboard(case: PromptCase, name: str, seconds: float = 3) -> None:
    """Notes twice a second who has the keyboard, to tell an inactive app from one without a window in use."""
    states = []
    started = time.monotonic()
    while time.monotonic() < started + seconds:
        states.append({"after": round(time.monotonic() - started, 2), **case.browser.keyboard_state()})
        time.sleep(0.5)
    case.save(f"{name}-keyboard.json", states)


def answer_late_prompt(case: PromptCase, button: str, answers: tuple[str, ...] = PERMITS) -> str | None:
    """Answers the question that macOS asks after the sheet, and records where the keyboard goes."""
    log = case.path(f"{button}-system-events.jsonl")
    with case.desktop.watch(case.browser.pid, log):
        if not wait_until(lambda: system_prompts(case), 10, 0.3):
            return None
        record_keyboard(case, f"{button}-question", 1)
        said = answer_system_prompt(case, f"{button}-late", answers)
        if said:
            record_keyboard(case, f"{button}-answered")
    return said


def decide(case: PromptCase, page: str, name: str, button: str, expected: str | None = None) -> dict | None:
    """Asks, answers in the sheet, then reloads and asks again."""
    started = case.click_page(page, name)
    # For the microphone macOS can ask before Shaar does. Without an answer the request stops there.
    early = None if case.wait_sheet(TITLES[name], 4) else allow_system_prompt(case, f"{button}-early")
    case.check(f"{button}: macOS does not ask before Shaar's sheet", early is None, early)
    sheet = case.expect_sheet(f"{button}, asked", TITLES[name])
    origin = case.site.origin if page.endswith("allowed") else case.site.other_origin
    sheet_texts = texts(sheet)
    case.check(f"{button}: the sheet names the site", case.names(sheet, origin), sheet_texts)
    if button == "Allow":
        ephemeral = [text for text in sheet_texts if "Allow this time" in text or "Only for this visit" in text]
        case.check("Allow: the sheet offers a persistent grant", not ephemeral, sheet_texts)
    buttons = [item.get("title") or item.get("label") for item in walk(sheet) if item.get("role") == "AXButton"]
    target_state, expects_second_sheet = expected_after_choice(button, buttons)
    if expected is not None and not (button == "Not now" and "Block" in buttons):
        target_state = expected
    case.press(next((item for item in buttons if item and item.startswith(button)), button))
    case.check(f"{button}: the sheet closes", case.gone())
    late = None
    if target_state == "granted" and name == "notifications":
        answer_macos(case)
    elif target_state == "granted":
        late = answer_late_prompt(case, button)
    outcome = case.site.wait(page, "outcome", since=started, timeout=17)
    case.shoot(f"{button}-answered")
    if late:
        keyboard = keyboard_reaches(case, page)
        case.check(f"{button}: the page has the keyboard after the macOS prompt", keyboard)
        if not keyboard:
            case.check(f"{button}: browser shortcuts work after the macOS prompt", case.browser.address_field_opens())
            case.browser.give_keyboard_back()
    elif name == "geolocation" and target_state == "granted":
        case.not_tested(f"{button}: the page has the keyboard after the macOS prompt",
                        "macOS did not show a location prompt")
    save_system_state(case, button.lower())
    state = decision(case, page, name)
    case.check(f"{button}: the site's permission is {target_state}", state == target_state, state)

    started = time.monotonic()
    case.desktop.key("r", "cmd")
    if not case.site.wait(page, "load", since=started, timeout=10):
        raise BrowserError("The page did not reload")
    time.sleep(1)
    state = decision(case, page, name)
    case.check(f"{button}: still {target_state} after a reload", state == target_state, state)
    started = case.click_page(page, name)
    if expects_second_sheet:
        second = case.wait_sheet(TITLES[name], 5)
        case.check(f"{button}: asking again after a reload shows a second sheet", bool(second))
        if second:
            case.shoot(f"{button}-second-sheet")
            case.press("Not now")
            case.gone()
    else:
        quiet = case.check(f"{button}: asking again after a reload shows no second sheet", case.no_sheet(5))
        if not quiet:
            case.shoot(f"{button}-second-sheet")
            case.press("Not now")
    again = case.site.wait(page, "outcome", since=started, timeout=17)
    case.shoot(f"{button}-asked-again")
    return {"first": outcome and outcome["data"], "again": again and again["data"],
            "macOS before the sheet": early, "macOS after the sheet": late, "buttons": buttons}


def worked(name: str, outcome: dict | None) -> bool:
    value = (outcome or {}).get("value") or {}
    return {"notifications": value.get("permission") == "granted", "geolocation": value.get("accuracy") is True,
            "microphone": value.get("state") == "live", "camera": value.get("state") == "live"}[name]


def permission_case(name: str):
    def action(case: PromptCase) -> None:
        if name == "geolocation":
            if not case.browser.quit():
                raise BrowserError("The app did not quit")
            switch_location_services_on()
            case.browser.launch()
        if name == "notifications":
            start_notification_center(case)
        refused = f"{name}-refused"
        case.open(f"{case.site.other_origin}/permissions.html?name={refused}", refused)
        if name == "camera" and not capture_devices()["SPCameraDataType"]:
            started = case.click_page(refused, name)
            outcome = case.site.wait(refused, "outcome", since=started, timeout=10)
            case.shoot("no-camera")
            case.not_tested("the camera prompt",
                            {"this Mac has no camera": outcome and outcome["data"]})
            return
        results = decide(case, refused, name, "Not now")
        case.check("Not now: the page is refused", results["first"] and not worked(name, results["first"]), results)
        if "Block" in (results.get("buttons") or []):
            if decision(case, refused, name) != "prompt":
                if not case.browser.quit():
                    raise BrowserError("The app did not quit")
                case.browser.reset_profile()
                case.browser.launch()
                case.browser.skip_first_run()
            blocked = f"{name}-blocked"
            case.open(f"{case.site.other_origin}/permissions.html?name={blocked}", blocked)
            block_results = decide(case, blocked, name, "Block")
            case.check("Block: the page is refused",
                       block_results["first"] and not worked(name, block_results["first"]), block_results)
        else:
            case.check("Block: the sheet offers a Block button", False, results.get("buttons"))
        allowed = f"{name}-allowed"
        case.open(f"{case.site.origin}/permissions.html?name={allowed}", allowed)
        results = decide(case, allowed, name, "Allow", "granted")
        case.save("results.json", results)
        if worked(name, results["first"]):
            case.check("Allow: the page can use it", worked(name, results["again"]), results)
        elif name == "geolocation":  # A hosted Mac has no way to find out where it is.
            case.not_tested("Allow: the page can use it", results)
        else:
            case.check("Allow: the page can use it", False, results)
        relaunch(case, name)
        if name == "notifications":
            reset_permissions(case, f"{name}-relaunched")
    return action


def reset_permissions(case: PromptCase, page: str) -> None:
    """Read the origin inside the confirmation, independently of the row behind it (#4427)."""
    origin = case.site.origin
    open_settings(case.browser, "privacy")
    try:
        press_in_settings(case.browser, f"settings.permissionSite.{origin}")
        press_in_settings(case.browser, f"settings.resetPermissions.{origin}", "AXButton")
        sheet = case.expect_sheet("reset-site", "Reset Permissions")
        case.check("the reset question names the selected site", case.names(sheet, origin), texts(sheet))
        press(case.browser, "Reset Permissions", "AXButton")
        case.check("Settings reports the reset for that site",
                   find(case.browser, f"Site permissions for {origin} reset to defaults.", timeout=20))
    finally:
        if case.sheet():
            case.desktop.key("escape")
            case.gone()
        if case.browser.element("settings.section.general"):
            close_settings(case.browser)
    state = decision(case, page, "notifications")
    case.check("the site must ask again after the reset", state == "prompt", state)


def relaunch(case: PromptCase, name: str) -> None:
    """After a restart, a site that reads its permission as granted can use it without a new question."""
    if not case.browser.quit():
        raise BrowserError("The app did not quit")
    case.browser.launch()
    page = f"{name}-relaunched"
    case.open(f"{case.site.origin}/permissions.html?name={page}", page)
    state = decision(case, page, name)
    started = case.click_page(page, name)
    asked = case.wait_sheet(TITLES[name], 6)
    case.shoot("relaunched-asked")
    case.check("after a relaunch a granted permission is not asked for again", state == "granted" and not asked,
               {"the page reads": state, "sheet": asked and texts(asked)})
    if asked:
        case.press("Not now")
    outcome = case.site.wait(page, "outcome", since=started, timeout=17)
    if name != "geolocation":
        case.check("after a relaunch the page can still use it",
                   worked(name, outcome and outcome["data"]), outcome and outcome["data"])


def capture_devices() -> dict[str, str]:
    return {kind: subprocess.run(["system_profiler", kind], capture_output=True, text=True).stdout.strip()
            for kind in ("SPAudioDataType", "SPCameraDataType")}


def switch_location_services_on() -> None:
    """Runners have Location Services off for the whole Mac, which refuses every app."""
    settings = "/var/db/locationd/Library/Preferences/ByHost/com.apple.locationd"
    for command in (["sudo", "-u", "_locationd", "defaults", "-currentHost", "write", "com.apple.locationd",
                     "LocationServicesEnabled", "-int", "1"],
                    ["sudo", "defaults", "write", settings, "LocationServicesEnabled", "-int", "1"],
                    ["sudo", "launchctl", "kickstart", "-k", "system/com.apple.locationd"]):
        done = subprocess.run(command, capture_output=True, text=True, timeout=30)
        print(f"      note  {command[-4:]}: {done.returncode} {done.stderr.strip()}", flush=True)
    time.sleep(3)
    check = "import CoreLocation; print(CLLocationManager.locationServicesEnabled())"
    done = subprocess.run(["swift", "-e", check], capture_output=True, text=True, timeout=90)
    print(f"      note  Location Services are on: {done.stdout.strip() or done.stderr.strip()}", flush=True)


def run(browser: Browser, evidence: Evidence) -> None:
    evidence.save("permissions", "devices.json", capture_devices())
    cases = {"no macOS prompt on page load": no_prompt_on_page_load}
    cases.update({f"permission {name}": permission_case(name) for name in TITLES})
    run_prompt_cases(browser, evidence, cases)
