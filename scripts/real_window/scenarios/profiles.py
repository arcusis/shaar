# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""First-run setup by mouse, then a second profile and Spaces that keep their sign-ins apart."""

from __future__ import annotations

import time

from browser import Browser
from desktop import wait_until
from evidence import Evidence
from site_server import Handler
from scenarios.session import (AccountHandler, Steps, close_settings, find, is_user, open_account, open_settings,
                               press, sign_in, text_of)


FIRST_SPACE, SECOND_SPACE, SHARED_SPACE = "Reading", "Office", "Errands"
SECOND_PROFILE = "Second person"
HEADER = "sidebar-space-header-menu"


def replace_text(browser: Browser, text: str) -> None:
    browser.desktop.key("a", "cmd")
    browser.desktop.type(text)
    time.sleep(0.5)


def header(browser: Browser) -> str:
    """The Space and profile that the sidebar names."""
    node = browser.element(HEADER)
    return text_of(node) if node else ""


def first_run(steps: Steps) -> None:
    browser = steps.browser
    browser.quit()
    browser.reset_profile()
    browser.launch()
    steps.shoot("welcome")
    for title in ("Bring your bookmarks", "Make Shaar your default", "Make your first Space yours"):
        press(browser, "Continue", "AXButton")
        steps.check(f"Continue shows \u201c{title}\u201d", find(browser, title))
        steps.shoot("step")
    press(browser, "Back", "AXButton")
    steps.check("Back returns to the step before", find(browser, "Make Shaar your default"))
    press(browser, "Continue", "AXButton")
    press(browser, "firstRun.spaceName")
    replace_text(browser, FIRST_SPACE)
    steps.shoot("space-named")
    for title in ("Your passwords stay protected", "Ready to browse"):
        press(browser, "Continue", "AXButton")
        steps.check(f"Continue shows \u201c{title}\u201d", find(browser, title))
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
    for _ in ("name", "icon", "color"):
        press(browser, "Continue", "AXButton")
    steps.shoot("profile-account")
    press(browser, "Skip", "AXButton")
    steps.shoot("profile-summary")
    press(browser, "Create Profile", "AXButton")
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


def switch_space(steps: Steps, name: str) -> None:
    browser = steps.browser
    press(browser, f"Switch to {name}")
    steps.check(f"a click switches to \u201c{name}\u201d", wait_until(lambda: header(browser).startswith(name), 5),
                header(browser))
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
