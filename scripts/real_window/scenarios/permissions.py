# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Camera, microphone, location and notification prompts: allow, refuse, reload, and no second prompt."""

from __future__ import annotations

from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import KEY_R, PromptCase, keyboard_reaches, run_cases, texts


# The macOS processes that ask on behalf of an app.
ASKING = ("UserNotificationCenter", "CoreLocationAgent", "universalAccessAuthWarn")
TITLES = {"notifications": "Allow notifications?",
          "microphone": "Allow microphone?", "camera": "Allow camera?", "geolocation": "Allow location?"}


def system_prompts(case: PromptCase) -> list[dict]:
    return [item for item in case.desktop.windows() if item["owner"] in ASKING and item["alpha"] > 0]


def save_system_state(case: PromptCase, name: str) -> None:
    """What macOS has decided for this app."""
    identifier = case.browser.info["CFBundleIdentifier"]
    rows = {}
    for label, path in (("user", Path.home() / "Library/Application Support/com.apple.TCC/TCC.db"),
                        ("system", Path("/Library/Application Support/com.apple.TCC/TCC.db"))):
        query = f"select service, auth_value, auth_reason from access where client = '{identifier}'"
        done = subprocess.run(["sudo", "sqlite3", "-readonly", path, query], capture_output=True, text=True)
        rows[label] = done.stdout.split() or done.stderr.strip()
    case.evidence.save(case.case, f"{name}-macos-decisions.json", rows)


def allow_system_prompt(case: PromptCase, name: str, timeout: float = 4) -> str | None:
    """Clicks Allow in a macOS prompt, as a person does. Returns the prompt's text, or None without one."""
    def find() -> tuple[dict, dict] | None:
        for pid in {item["pid"] for item in system_prompts(case)}:
            tree = case.desktop.tree(pid)
            allow = next((node for node in walk(tree) if node.get("role") == "AXButton" and "frame" in node
                          and {"Allow", "OK"} & {node.get("title"), node.get("label")}), None)
            if allow:
                return tree, allow
        return None

    if not wait_until(find, timeout, 0.3):
        return None
    time.sleep(1)
    case.shoot(f"{name}-macos-prompt")
    tree, allow = find()
    said = " ".join(node["value"] for node in walk(tree) if node.get("role") == "AXStaticText" and "value" in node)
    case.desktop.click(*center(allow["frame"]))
    return said if wait_until(lambda: not find(), 5) else f"still open after a click on Allow: {said}"


def decision(case: PromptCase, page: str, name: str) -> str | None:
    """The permission state the page reads now."""
    fresh = case.site.wait(page, "permissions", since=time.monotonic(), timeout=5)
    return fresh and fresh["data"][name]


def decide(case: PromptCase, page: str, name: str, button: str, expected: str) -> dict | None:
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
    case.press(next((item for item in buttons if item and item.startswith(button)), button))
    case.check(f"{button}: the sheet closes", case.gone())
    late = allow_system_prompt(case, f"{button}-late", timeout=10) if expected == "granted" else None
    outcome = case.site.wait(page, "outcome", since=started, timeout=17)
    case.shoot(f"{button}-answered")
    if late:
        keyboard = keyboard_reaches(case, page)
        case.check(f"{button}: the page has the keyboard after the macOS prompt", keyboard)
        if not keyboard:
            case.check(f"{button}: browser shortcuts work after the macOS prompt", case.browser.address_field_opens())
            case.browser.give_keyboard_back()
    elif name == "geolocation" and expected == "granted":
        case.evidence.not_tested(case.case, f"{button}: the page has the keyboard after the macOS prompt",
                                 "macOS did not show a location prompt")
    save_system_state(case, button.lower())
    state = decision(case, page, name)
    case.check(f"{button}: the site's permission is {expected}", state == expected, state)

    started = time.monotonic()
    case.desktop.call("key", KEY_R, "cmd")
    if not case.site.wait(page, "load", since=started, timeout=10):
        raise BrowserError("The page did not reload")
    time.sleep(1)
    state = decision(case, page, name)
    case.check(f"{button}: still {expected} after a reload", state == expected, state)
    started = case.click_page(page, name)
    quiet = case.check(f"{button}: asking again after a reload shows no second sheet", case.no_sheet(5))
    if not quiet:
        case.shoot(f"{button}-second-sheet")
        case.press("Not now")
    again = case.site.wait(page, "outcome", since=started, timeout=17)
    case.shoot(f"{button}-asked-again")
    return {"first": outcome and outcome["data"], "again": again and again["data"],
            "macOS before the sheet": early, "macOS after the sheet": late}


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
        refused = f"{name}-refused"
        case.open(f"{case.site.other_origin}/permissions.html?name={refused}", refused)
        if name == "camera" and not capture_devices()["SPCameraDataType"]:
            started = case.click_page(refused, name)
            outcome = case.site.wait(refused, "outcome", since=started, timeout=10)
            case.shoot("no-camera")
            case.evidence.not_tested(case.case, "the camera prompt",
                                     {"this Mac has no camera": outcome and outcome["data"]})
            return
        results = decide(case, refused, name, "Not now", "denied")
        case.check("Not now: the page is refused", results["first"] and not worked(name, results["first"]), results)
        allowed = f"{name}-allowed"
        case.open(f"{case.site.origin}/permissions.html?name={allowed}", allowed)
        results = decide(case, allowed, name, "Allow", "granted")
        case.evidence.save(case.case, "results.json", results)
        if worked(name, results["first"]):
            case.check("Allow: the page can use it", worked(name, results["again"]), results)
        elif name == "geolocation":  # A hosted Mac has no way to find out where it is.
            case.evidence.not_tested(case.case, "Allow: the page can use it", results)
        else:
            case.check("Allow: the page can use it", False, results)
        relaunch(case, name)
    return action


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
    run_cases(browser, evidence, {f"permission {name}": permission_case(name) for name in TITLES})
