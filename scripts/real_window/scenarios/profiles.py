# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""First-run setup by mouse, then a second profile and Spaces that keep their sign-ins apart.

At last a profile is deleted, with a page that would ask before it closes. A word that stands only in the addresses and
titles of its pages must be in no file afterwards. In 0.3.4 the older copies of the windows keep it, and an open Mini
window keeps the whole profile.
"""

from __future__ import annotations

from collections.abc import Callable
from pathlib import Path
import tempfile
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from saved_data import files_with, read_json
from site_server import Handler
from scenarios.ai_agents import page_texts
from scenarios.close_window_question import QUESTION, write
from scenarios.dialogs import PromptCase
from scenarios.links_and_mini_windows import open_link
from scenarios.open_from_other_apps import mini_windows
from scenarios.session import (AccountHandler, Steps, close_settings, find, is_user, open_account, open_settings,
                               press, press_in_settings, sign_in, text_of)
from steps import Case, run_cases, with_new_profile
from tabs import open_tabs, quit_app, titles


FIRST_SPACE, SECOND_SPACE, SHARED_SPACE = "Reading", "Office", "Errands"
# The button that leads to each step of setup, and the title of that step.
SETUP = (("Get Started", "Import from another browser"), ("Not Now", "Make it yours"),
         ("Continue", "Tools for builders"))
OLD_SETUP = tuple(("Continue", title) for title in (
    "Bring your bookmarks", "Make Shaar your default", "Make your first Space yours", "Your passwords stay protected",
    "Ready to browse"))
NAME_FIELDS = {"Make it yours": "firstRun.profileName", "Make your first Space yours": "firstRun.spaceName"}
SECOND_PROFILE = "Second person"
HEADER = "sidebar-space-header-menu"
REMOVE_SPACES = "Remove Spaces and close their tabs"  # Moved ones would open their pages again, in the other profile.
WORD = "marbletern"
# Where an app keeps its files. The rest of the Library belongs to others, and macOS asks before it lets anyone in.
LIBRARY = ("Application Support/Arcusis Browser", "Caches", "Cookies", "HTTPStorages", "Logs", "Preferences",
           "Saved Application State", "WebKit")


def replace_text(browser: Browser, text: str) -> None:
    browser.desktop.key("a", "cmd")
    browser.desktop.type(text)
    time.sleep(0.5)


def header(browser: Browser) -> str:
    """The Space and profile that the sidebar names."""
    node = browser.element(HEADER)
    return text_of(node) if node else ""


def walk_through_setup(steps: Steps) -> None:
    """Up to the last step, with a name for the first Space on the way, and once back and forth."""
    browser = steps.browser
    path, seen = OLD_SETUP if browser.has_old_setup else SETUP, []
    for button, title in path:
        press(browser, button, "AXButton")
        if find(browser, title):
            seen.append(title)
        steps.shoot("step")
        if field := NAME_FIELDS.get(title):
            press(browser, field)
            replace_text(browser, FIRST_SPACE)
            steps.shoot("named")
    steps.check("setup shows every step", seen == [title for _, title in path], seen)
    press(browser, "Back", "AXButton")
    steps.check("Back returns to the step before", find(browser, path[-2][1]))
    press(browser, path[-1][0], "AXButton")


def first_run(steps: Steps) -> None:
    browser = steps.browser
    browser.quit()
    browser.reset_profile()
    browser.launch()
    steps.shoot("welcome")
    walk_through_setup(steps)
    steps.shoot("ready")
    press(browser, "Start Browsing", "AXButton")
    steps.check("setup closes and the browser opens",
                wait_until(lambda: header(browser) and not browser.element("Start Browsing"), 10))
    steps.shoot("browser")
    steps.check("the Space has the name typed in setup", header(browser).startswith(FIRST_SPACE), header(browser))
    steps.check("the app quits", browser.quit())
    browser.launch()
    steps.shoot("second-launch")
    steps.check("the second launch skips setup",
                header(browser).startswith(FIRST_SPACE) and not browser.element("Skip Setup"), header(browser))


def create_profile(steps: Steps) -> None:
    browser = steps.browser
    open_settings(browser, "profiles")
    steps.check("control: the second profile does not exist yet", not browser.element(SECOND_PROFILE))
    press(browser, "settings.addProfile")
    press(browser, "onboarding.name")
    replace_text(browser, SECOND_PROFILE)
    steps.shoot("profile-name")
    buttons = ["Continue"] * 3 + ["Skip", "Create Profile"]
    for button in buttons if browser.has_old_setup else ("Continue", "Skip and Create Profile"):
        press(browser, button, "AXButton")
        steps.shoot("profile-step")
    time.sleep(2)
    steps.shoot("profile-created")
    steps.check("Settings lists the new profile", find(browser, SECOND_PROFILE))
    close_settings(browser)


def create_space(steps: Steps, name: str, profile: str) -> None:
    """New Space from the sidebar's plus button, with a profile chosen in the editor."""
    browser = steps.browser
    press(browser, "Add Folder or Space")
    press(browser, "New Space", "AXMenuItem")
    press(browser, "Space name", "AXTextField")
    replace_text(browser, name)
    press(browser, "New profile", "AXPopUpButton")
    steps.shoot("space-profiles")
    press(browser, profile, "AXMenuItem", prefix=True)
    steps.shoot("space-editor")
    press(browser, "Create", "AXButton")
    time.sleep(2)
    steps.shoot("space-created")
    steps.check(f"the new Space \u201c{name}\u201d opens with the chosen profile",
                header(browser).startswith(name) and profile in header(browser), header(browser))


def switch_space(steps: Steps, name: str, *, check_name: str | None = None) -> None:
    browser = steps.browser
    press(browser, f"Switch to {name}")
    label = check_name or f"a click switches to \u201c{name}\u201d"
    steps.check(label, wait_until(lambda: header(browser).startswith(name), 5), header(browser))
    time.sleep(1)
    steps.shoot(f"space-{name}")


def cookies_stay_apart(steps: Steps) -> None:
    browser = steps.browser
    first_profile = header(browser).partition("Profile: ")[2]
    steps.check("control: signed out at first", is_user(open_account(browser, "one"), None))
    steps.check("the first profile signs in", is_user(sign_in(browser, "one", "alice"), "alice"))
    steps.shoot("first-signed-in")

    create_space(steps, SECOND_SPACE, SECOND_PROFILE)
    state = open_account(browser, "two")
    steps.shoot("second-profile-page")
    steps.check("the second profile does not see the first one's cookie or storage",
                is_user(state, None) and state["stored"] is None, state)
    steps.check("the second profile signs in as someone else", is_user(sign_in(browser, "two", "bob"), "bob"))

    create_space(steps, SHARED_SPACE, first_profile)
    state = open_account(browser, "three")
    steps.shoot("shared-profile-page")
    steps.check("control: a Space that shares the first profile is signed in", is_user(state, "alice"), state)

    for space, page, user in ((SECOND_SPACE, "two-again", "bob"), (FIRST_SPACE, "one-again", "alice")):
        switch_space(steps, space)
        state = open_account(browser, page)
        steps.shoot(f"{page}-page")
        steps.check(f"\u201c{space}\u201d is still signed in as {user}", is_user(state, user), state)


def after_relaunch(steps: Steps) -> None:
    browser = steps.browser
    steps.check("the app quits", browser.quit())
    browser.launch()
    time.sleep(2)
    for space, page, user in ((SECOND_SPACE, "two-later", "bob"), (FIRST_SPACE, "one-later", "alice")):
        switch_space(steps, space)
        state = open_account(browser, page)
        steps.check(f"after a relaunch \u201c{space}\u201d is signed in as {user}", is_user(state, user), state)


# Deleting a profile

def delete_in_settings(case: Case, name: str = "") -> None:
    """Deletes the profile that Settings shows, with its Spaces, up to the last click. With a name, only this one."""
    press_in_settings(case.browser, "settings.deleteProfile")
    press(case.browser, "Move Spaces", "AXPopUpButton")
    press(case.browser, REMOVE_SPACES, "AXMenuItem")
    case.look("question")
    if name and f"Delete {name}?" not in page_texts(case):
        raise BrowserError(f"Settings would not delete {name}")
    press(case.browser, "Delete", "AXButton")


def files_of_pages(since: float) -> list[str]:
    places = [Path.home() / "Library" / name for name in LIBRARY] + [Path(tempfile.gettempdir())]
    return [str(path) for place in places for path in files_with(WORD, place, since)]


def fill_profile(case: PromptCase, mini: bool) -> None:
    """A closed tab, an open one, one that asks before it closes, and maybe a Mini window, all in the second profile."""
    closed, kept, draft = (f"{WORD}-{name}" for name in ("closed", "open", "draft"))
    case.browser.open(f"/titled.html?name={closed}", closed)
    case.browser.close_tab()
    case.browser.open(f"/titled.html?name={kept}", kept)
    time.sleep(3)  # A copy of the windows is saved when there are more tabs than two seconds ago.
    case.browser.open(f"/leave.html?name={draft}&title=Page%20{draft}", draft)
    write(case, draft)
    window = case.browser.window()["id"]
    if mini:
        started = open_link(case, f"{WORD}-mini")
        if not case.site.wait(f"{WORD}-mini", "load", since=started, timeout=20) or not wait_until(
                lambda: mini_windows(case), 10):
            raise BrowserError("The link opened no Mini window")
        case.browser.bring_window_forward(window)


def wait_for_deletion(case: Case, seconds: float = 30) -> tuple[bool, bool]:
    """Whether the sheet in Settings closes, and whether a page asks meanwhile or shortly after."""
    asked = False

    def ended() -> bool:
        nonlocal asked
        texts = page_texts(case)
        asked = asked or QUESTION in texts
        return not texts & {"Delete", "Deleting\u2026"}

    done = bool(wait_until(ended, seconds, 0.2))
    return done, asked or bool(wait_until(lambda: QUESTION in page_texts(case), 3, 0.2))


def profile_names(case: Case) -> list[str]:
    workspace = read_json(case.browser.data_directories()[0] / "workspace.json")
    return [profile["name"] for profile in workspace["catalog"]["profiles"]]


def deleted_profile(mini: bool) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        since = time.time()
        case.browser.start_clean()
        create_profile(case)
        create_space(case, SECOND_SPACE, SECOND_PROFILE)
        fill_profile(case, mini)
        case.look("before")
        before = files_of_pages(since)
        case.save("files-before.json", before)
        if not case.check("control: older copies of the windows and the engine have pages of the profile",
                          all(any(part in path for path in before) for part in ("/workspace-backups/", "/Chromium/")),
                          before):
            return
        open_settings(case.browser, "profiles")
        press(case.browser, SECOND_PROFILE)
        delete_in_settings(case, SECOND_PROFILE)
        done, asked = wait_for_deletion(case)
        case.look("deleted")
        case.check("no page asks whether to leave", not asked)
        names = profile_names(case)
        if not case.check("the profile is gone", done and SECOND_PROFILE not in names,
                          {"the sheet closed": done, "profiles": names}):
            return
        if mini:
            case.check("its Mini window closes", wait_until(lambda: not mini_windows(case), 5))
        close_settings(case.browser)
        time.sleep(12)  # For ten seconds Shaar deletes what the engine writes once more.
        while_running = files_of_pages(since)
        quit_app(case)
        left = files_of_pages(since)
        case.check("no file has anything of its pages", not while_running and not left,
                   {"while Shaar runs": while_running, "after it quit": left})
    return action


def account_window(case: PromptCase) -> None:
    """Command-W in the window for connecting an account (#4289). Nobody signs in, and it need not load its page."""
    open_tabs(case, ("Lake", "Mill"))
    before, tabs = {item["id"] for item in case.browser.large_windows()}, titles(case.browser)
    browser_window = case.browser.window()["id"]
    for name, modifiers in {"Command-W": "cmd", "Shift-Command-W": "cmd+shift"}.items():
        open_settings(case.browser, "profiles")
        settings = {item["id"] for item in case.browser.large_windows()} - before
        press_in_settings(case.browser, "settings.connect.apple")
        opened = lambda: {item["id"] for item in case.browser.large_windows()} - before - settings
        if not wait_until(opened, 10):
            raise BrowserError("The window for connecting an account did not open")
        has_keyboard = wait_until(lambda: (case.browser.keyboard_window() or {}).get("title") == "Apple sign-in", 5)
        case.look(f"{name}-before")
        if not case.check(f"control: the window for the account has the keyboard before {name}", has_keyboard):
            return
        case.desktop.key("w", modifiers)
        closed = wait_until(lambda: not opened(), 5)
        case.look(f"{name}-after")
        left = {item["id"] for item in case.browser.large_windows()}
        case.check(f"{name} closes the window for the account", closed, {"windows": sorted(left)})
        case.check(f"{name} there leaves the browser window and its tabs", browser_window in left
                   and titles(case.browser) == tabs, titles(case.browser))
        if not closed:
            return
        if case.browser.element("settings.section.general"):
            close_settings(case.browser)


def run(browser: Browser, evidence: Evidence) -> None:
    browser.site.RequestHandlerClass = AccountHandler
    try:
        first_run(Steps(browser, evidence, "first run"))
        steps = Steps(browser, evidence, "profiles and Spaces")
        create_profile(steps)
        cookies_stay_apart(steps)
        after_relaunch(steps)
    finally:
        browser.site.RequestHandlerClass = Handler
    run_cases(browser, evidence, {"a deleted profile": deleted_profile(mini=False),
                                  "a deleted profile with a Mini window": deleted_profile(mini=True),
                                  "the window for an account": with_new_profile(account_window)}, PromptCase)
