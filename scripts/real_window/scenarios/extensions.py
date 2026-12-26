# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""An extension from the Chrome Web Store: consent, popup, private window, global, pin and removal.

Dark Reader needs no account and changes every page, so its effect is visible: a white page turns
dark. The store is a public site; when it cannot be driven, the case is recorded as not tested.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.private_windows import close_window, open_private_window, open_privately
from scenarios.profiles import SECOND_PROFILE, SECOND_SPACE, create_profile, create_space, switch_space
from scenarios.session import (Steps, close_settings, find, nodes, open_settings, press, press_in_settings,
                               reveal, text_of)
from tabs import tab_count


NAME = "Dark Reader"
STORE = "https://chromewebstore.google.com/detail/dark-reader/eimadpbcbfnmbkopoojfekhnkhdbieeh"
CONSENT = "Add extension"
REFUSALS = ("No thanks", "Don't use Chrome")  # They close the store's advert, which covers its own button.
MAX_REFUSALS = 4
PRIVATE_SWITCH = "settings.extensions.privateWindows"
REMOVE = "settings.extensions.remove"
WHITE = "rgb(255, 255, 255)"


class StoreUnavailable(BrowserError):
    """The store prevented the test from reaching the app's consent sheet."""


def page_colour(steps: Steps, page: str, settle: float = 3) -> dict | None:
    """The colour that the page computes, once the extension had time to act."""
    time.sleep(settle)
    found = steps.site.wait(page, "colour", since=time.monotonic(), timeout=5)
    return found and found["data"]


def is_dark(state: dict | None) -> bool:
    return state is not None and state["background"] != WHITE and state.get("scheme") == "dark"


def drawn_dark(steps: Steps, name: str) -> bool:
    """Whether the page is dark in the screenshot, near the lower right corner of the window."""
    frame = steps.browser.window()["frame"]
    point = (frame["x"] + frame["width"] - 60, frame["y"] + frame["height"] - 60)
    return sum(steps.desktop.pixels(steps.shoot(name), [point])[0]) < 300


def open_white_page(steps: Steps, page: str) -> dict | None:
    steps.browser.open(f"/darkened.html?name={page}", page)
    return page_colour(steps, page)


def extension_list(steps: Steps) -> None:
    """Opens the toolbar's list of extensions, or closes it."""
    press(steps.browser, "Extensions for ", "AXButton", prefix=True)


def accept_consent(steps: Steps) -> None:
    """Ticks the box that the sheet asks for, when it has one, and adds the extension."""
    browser = steps.browser
    consent = find(browser, CONSENT, "AXButton", timeout=30)
    if consent and not consent.get("enabled"):
        press(browser, "I understand and want to continue")
    steps.shoot("consent-ticked")
    press(browser, CONSENT, "AXButton")


def refuse_advert(browser: Browser, timeout: float) -> bool:
    """Return whether an advert was dismissed. A moving advert can take several clicks."""
    def shown() -> dict | None:
        return next((found for name in REFUSALS if (found := find(browser, name, "AXButton", timeout=0))), None)

    refusal = wait_until(shown, timeout, interval=0.5)
    if not refusal:
        return False
    tabs = tab_count(browser)
    closed_tab = False
    for _ in range(MAX_REFUSALS):
        browser.desktop.click(*center(refusal["frame"]))
        time.sleep(1)
        # A miss can hit the advert's link instead. Return to the store at most once.
        if tab_count(browser) > tabs:
            if closed_tab:
                raise StoreUnavailable("the store's advert opened another tab again")
            browser.close_tab()
            closed_tab = True
        refusal = wait_until(shown, 3, interval=0.5)
        if not refusal:
            return True
    raise StoreUnavailable(f"the store's advert is still visible after {MAX_REFUSALS} clicks")


def press_add(steps: Steps) -> dict | None:
    """Clicks the store's button. A second click only follows when the advert took the first one.

    The button can move while the page loads, so it is looked up right before each click.
    """
    browser = steps.browser
    for _ in range(2):
        browser.click_control("Add to Chrome")
        consent = find(browser, CONSENT, "AXButton", timeout=30)
        if consent or not refuse_advert(browser, 0):
            return consent
    raise StoreUnavailable("the store's advert returned on the second click on Add to Chrome")


def open_store(steps: Steps, shortcut: str = "t", address: str = STORE) -> dict:
    """Open the extension's page and find its Add button once the advert is gone."""
    browser = steps.browser
    browser.enter_address(address, shortcut)
    add = find(browser, "Add to Chrome", "AXButton", timeout=40)
    if refuse_advert(browser, 8):
        add = find(browser, "Add to Chrome", "AXButton")
    steps.shoot("store")
    if not add:
        raise StoreUnavailable("the store showed no Add button")
    return add


def install(steps: Steps) -> bool:
    try:
        return install_from_store(steps)
    except StoreUnavailable as error:
        steps.shoot("store-unavailable")
        steps.not_tested("install", str(error))
        return False


def install_from_store(steps: Steps) -> bool:
    browser = steps.browser
    add = open_store(steps)
    consent = press_add(steps)
    steps.shoot("consent")
    if not steps.check("a click on the store's button shows the consent sheet", consent, text_of(add)):
        return False
    ack = find(browser, "I understand and want to continue", "AXCheckBox", timeout=1)
    if ack or not consent.get("enabled"):
        warning = find(browser, "Browser engine did not provide", "AXStaticText", prefix=True, timeout=1)
        if steps.check("the sheet shows its unknown-access warning", warning, ack and ack["frame"]):
            wframe = warning["frame"]
            steps.check("the sheet shows its warning in full", wframe["height"] >= 28, wframe)
            if ack:
                aframe = ack["frame"]
                steps.check("the warning does not overlap the confirmation checkbox",
                            wframe["y"] + wframe["height"] <= aframe["y"],
                            {"warning": wframe, "checkbox": aframe})
    press(browser, "Cancel", "AXButton")
    time.sleep(2)
    extension_list(steps)
    steps.shoot("after-cancel")
    steps.check("control: Cancel installs nothing", find(browser, "No Extensions", timeout=5))
    extension_list(steps)
    press_add(steps)
    accept_consent(steps)
    time.sleep(8)
    steps.shoot("installed")
    extension_list(steps)
    listed = find(browser, NAME, timeout=20)
    steps.shoot("extension-list")
    extension_list(steps)
    return steps.check("Add extension installs it", listed)


def popup_area(browser: Browser) -> dict | None:
    """The web page of the popup, in the drawer beside the active page."""
    return next((node for node in nodes(browser) if node.get("role") == "AXWebArea"
                 and NAME in text_of(node) and node["frame"]["width"] < 600), None)


def use_popup(steps: Steps) -> None:
    browser = steps.browser
    steps.check("the extension darkens the page", is_dark(open_white_page(steps, "popup-page")))
    steps.check("the page is dark on screen", drawn_dark(steps, "page-dark"))
    extension_list(steps)
    press(browser, NAME)
    area = wait_until(lambda: popup_area(browser), 10)
    time.sleep(2)
    steps.shoot("popup")
    closes = find(browser, f"Close {NAME} extension", "AXButton")
    if not steps.check("its popup opens in the drawer", area and closes, area and area["frame"]):
        return
    off = next((node for node in walk(area) if text_of(node).strip().lower() == "off" and "frame" in node), None)
    if not off:
        steps.not_tested("a click in the popup works", "the popup shows no Off control")
        return
    browser.desktop.click(*center(off["frame"]))
    state = page_colour(steps, "popup-page")
    steps.check("a click in the popup turns the page white again", not is_dark(state), state)
    steps.shoot("popup-off")
    on = next((node for node in walk(popup_area(browser) or {}) if text_of(node).strip().lower() == "on"
               and "frame" in node), None)
    if on:
        browser.desktop.click(*center(on["frame"]))
    state = page_colour(steps, "popup-page")
    steps.check("a click in the popup turns it on again", is_dark(state), state)
    press(browser, f"Close {NAME} extension", "AXButton")
    steps.check("the drawer closes", wait_until(lambda: not popup_area(browser), 5))


def press_either(browser: Browser, new: str, old: str) -> None:
    """The page has its buttons below the part that scrolls. Up to 0.3.5 they had other names, scrolled,
    and one of them was a link."""
    if find(browser, new, "AXButton", timeout=5):
        press(browser, new, "AXButton")
    else:
        press_in_settings(browser, old, "AXButton", "AXLink")


def open_details(steps: Steps) -> None:
    """The page shows the details of the only extension at once. Up to 0.3.5 it had a button for them."""
    open_settings(steps.browser, "extensions")
    if not find(steps.browser, REMOVE, "AXButton", timeout=5):
        press_in_settings(steps.browser, f"Details for {NAME}", "AXButton")


def private_use(steps: Steps) -> None:
    browser = steps.browser
    open_private_window(steps)
    open_privately(steps, "/darkened.html?name=private-before", "private-before")
    state = page_colour(steps, "private-before")
    steps.shoot("private-before")
    steps.check("it does not run in a private window", not is_dark(state), state)
    close_window(steps)

    open_details(steps)
    row = reveal(browser, PRIVATE_SWITCH)
    steps.shoot("private-settings")
    is_checkbox = row.get("role") == "AXCheckBox"
    label = " ".join(text_of(node) for node in walk(row) if text_of(node))
    steps.check("Settings shows that extensions are disabled in private windows instead of a toggle",
                not is_checkbox
                and "Extensions are disabled in private windows." in label
                and "Allow in private windows" not in label,
                {"role": row.get("role"), "text": label})
    close_settings(browser)


def make_global(steps: Steps) -> None:
    browser = steps.browser
    create_profile(steps)
    create_space(steps, SECOND_SPACE, SECOND_PROFILE)
    state = open_white_page(steps, "second-before")
    steps.shoot("second-profile-before")
    steps.check("control: another profile does not have it", not is_dark(state), state)
    switch_space(steps, "Personal")
    open_settings(browser, "extensions")
    steps.shoot("settings-extensions")
    press_either(browser, "settings.extensions.useInAll", f"Make {NAME} global")
    time.sleep(15)
    steps.shoot("made-global")
    steps.check("Settings shows it as global", find(browser, "settings.extensions.useInSome")
                or find(browser, f"Make {NAME} profile-only", timeout=1))
    close_settings(browser)
    switch_space(steps, SECOND_SPACE)
    state = open_white_page(steps, "second-after")
    steps.shoot("second-profile-after")
    steps.check("the global extension runs in the other profile", is_dark(state), state)


def pinned_icon(browser: Browser, timeout: float = 10) -> dict | None:
    """The icon of the extension in the toolbar. Tabs in the sidebar can have the same name."""
    def beside_the_extensions_button() -> dict | None:
        found = nodes(browser)
        button = next((node for node in found if text_of(node).startswith("Extensions for ")), None)
        return button and next(
            (node for node in found if node.get("role") == "AXButton" and text_of(node).startswith(NAME)
             and abs(center(node["frame"])[1] - center(button["frame"])[1]) < 10), None)
    return wait_until(beside_the_extensions_button, timeout, interval=0.3)


def pin_in_list(browser: Browser) -> None:
    """The menu of the icon has the pin. Up to 0.3.5 every line of the list had a button for it."""
    if find(browser, f"Pin {NAME}", "AXButton", timeout=3):
        press(browser, f"Pin {NAME}", "AXButton")
        return
    browser.desktop.right_click(*center(find(browser, NAME, "AXButton")["frame"]))
    press(browser, "Pin to toolbar", "AXMenuItem")


def pin(steps: Steps) -> None:
    browser = steps.browser
    switch_space(steps, "Personal")
    open_white_page(steps, "pin-page")
    steps.check("control: the toolbar has no icon before the pin", not pinned_icon(browser, timeout=1))
    extension_list(steps)
    pin_in_list(browser)
    extension_list(steps)
    icon = pinned_icon(browser)
    steps.shoot("pinned")
    if not steps.check("the pinned extension has an icon in the toolbar", icon):
        return
    row = [find(browser, "Show site controls for this page", "AXButton"), icon,
           find(browser, "Extensions for ", "AXButton", prefix=True)]
    frames = [node and node["frame"] for node in row]
    steps.check("the icon stands between the site controls and the Extensions button",
                all(frames) and all(left["x"] + left["width"] <= right["x"]
                                    for left, right in zip(frames, frames[1:])), frames)
    steps.check("the app quits", browser.quit())
    browser.launch()
    switch_space(steps, "Personal")
    open_white_page(steps, "pinned-later")
    steps.shoot("pinned-after-relaunch")
    steps.check("the icon is there after a relaunch, before the list was opened", pinned_icon(browser))


def remove(steps: Steps) -> None:
    browser = steps.browser
    switch_space(steps, "Personal")
    before = open_white_page(steps, "before-remove")
    active_before = steps.check("control: the extension still darkens Personal before removal",
                                is_dark(before), before)
    open_settings(browser, "extensions")
    press_either(browser, REMOVE, f"Remove {NAME} from all profiles")
    steps.shoot("remove-question")
    press(browser, "Remove from All Profiles", "AXButton")
    time.sleep(4)
    steps.shoot("removed")
    steps.check("Settings no longer lists it", not browser.element(REMOVE)
                and not browser.element(f"Details for {NAME}")
                and not browser.element(f"Make {NAME} profile-only"))
    close_settings(browser)
    for space, page in (("Personal", "first-removed"), (SECOND_SPACE, "second-removed")):
        switch_space(steps, space)
        state = open_white_page(steps, page)
        steps.shoot(page)
        if space == "Personal" and not active_before:
            steps.not_tested(f"it no longer runs in \u201c{space}\u201d",
                             "extension was not darkening pages before removal")
        else:
            steps.check(f"it no longer runs in \u201c{space}\u201d", not is_dark(state), state)
    steps.check("the app quits", browser.quit())
    browser.launch()
    state = open_white_page(steps, "removed-later")
    steps.shoot("removed-after-relaunch")
    steps.check("it stays removed after a relaunch", not is_dark(state), state)


def run(browser: Browser, evidence: Evidence) -> None:
    steps = Steps(browser, evidence, "extension install")
    state = open_white_page(steps, "before")
    steps.check("control: the page is white without the extension", not is_dark(state), state)
    steps.check("control: the page is white on screen without it", not drawn_dark(steps, "page-white"))
    if not install(steps):
        return
    for case, action in (("extension popup", use_popup), ("extension in a private window", private_use),
                         ("global extension", make_global), ("pinned extension", pin),
                         ("extension removal", remove)):
        steps = Steps(browser, evidence, case)
        try:
            action(steps)
        except BrowserError as error:
            steps.shoot("stopped")
            steps.check("the case runs to its end", False, str(error))
            browser.desktop.key("escape")
