# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Private windows: what a site stored is gone after the last private window closes."""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
import history_view
from site_server import Handler
from scenarios.session import (AccountHandler, Steps, account, close_settings, find, history_shows, is_on, is_user,
                               nodes, open_account, open_settings, press, press_in_settings, press_key, sign_in)
from tabs import ROW


MARKER = "browser.private.marker"
ALLOW_COOKIES = "Allow cookies for this site"
SITE_DATA = "settings.privateSiteData"


def private_windows(browser: Browser) -> int:
    return len(browser.elements(MARKER))


def open_private_window(steps: Steps) -> None:
    before = private_windows(steps.browser)
    press_key(steps.browser, "n", "cmd+shift")
    if not wait_until(lambda: private_windows(steps.browser) > before, 10):
        steps.shoot("no-private-window")
        raise BrowserError("Shift-Command-N opened no private window")
    time.sleep(1)


def close_window(steps: Steps) -> None:
    before = private_windows(steps.browser)
    steps.desktop.key("w", "cmd+shift")
    if not wait_until(lambda: private_windows(steps.browser) == before - 1, 10):
        steps.shoot("window-stays")
        raise BrowserError("Shift-Command-W did not close the private window")
    time.sleep(2)


def block_site_data(steps: Steps) -> bool:
    """Chooses that websites save nothing in private windows. An older app always blocks it and has no choice."""
    browser = steps.browser
    open_settings(browser, "privacy")
    offered = bool(find(browser, SITE_DATA, "AXPopUpButton", timeout=3))
    if offered:
        press_in_settings(browser, SITE_DATA, "AXPopUpButton")
        press(browser, "Block for every site", "AXMenuItem")
        steps.shoot("site-data-blocked")
    close_settings(browser)
    return offered


def open_privately(steps: Steps, path: str, page: str, shortcut: str = "l",
                   require_prompt: bool = False) -> None:
    """Opens a loopback page. A private window asks first, because the address is plain HTTP.

    The page replaces the one in the open tab (l). In a new tab (t) it covers the whole window.
    """
    browser = steps.browser
    started = time.monotonic()
    browser.enter_address(browser.site.origin + path, shortcut)
    proceed = find(browser, "Continue with HTTP", "AXButton", timeout=5)
    if require_prompt:
        steps.check(f"{page}: private window prompts before loading HTTP", proceed is not None)
    if proceed:
        steps.shoot("http-question")
        press(browser, "Continue with HTTP", "AXButton")
    if not browser.site.wait(page, "load", since=started, timeout=20):
        raise BrowserError(f"{page} did not load in the private window")
    time.sleep(1)


def target_window(browser: Browser, private: bool = True) -> dict | None:
    """The first AXWindow matching the private/regular kind."""
    for window in browser.desktop.tree(browser.pid).get("children", []):
        if window.get("role") != "AXWindow":
            continue
        is_private = any(node.get("identifier") == MARKER for node in walk(window))
        if is_private == private:
            return window
    return None


def page_is_in_place(browser: Browser, private: bool = True, expected_title: str | None = None) -> tuple[bool, dict]:
    """Whether the target window's page leaves its own tab rows and toolbar free."""
    window = target_window(browser, private=private)
    if not window:
        return False, {"window": None, "private": private}
    parts = [node for node in walk(window) if "frame" in node]
    web_areas = [node for node in parts if node.get("role") == "AXWebArea"]
    if expected_title:
        page_node = next((node for node in web_areas if expected_title in (node.get("title") or "")), None)
    else:
        page_node = web_areas[0] if web_areas else None
    address_node = next((node for node in parts if node.get("identifier") == "browser.chrome.address"), None)
    row_nodes = [node for node in parts if node.get("identifier", "").startswith(ROW)]
    if page_node and address_node and row_nodes:
        page, address, row = page_node["frame"], address_node["frame"], row_nodes[0]["frame"]
        free = (page["width"] > 0 and page["height"] > 0
                and page["x"] >= row["x"] + row["width"]
                and page["y"] >= address["y"] + address["height"])
        return free, {"page": page, "page title": page_node.get("title"),
                      "tab row": row, "address": address, "private": private}
    return False, {"page": page_node and page_node.get("frame"),
                   "web areas": [node.get("title") for node in web_areas],
                   "private": private}


def put_page_in_place(steps: Steps) -> str:
    """Tries what a person could do when the page covers the window, and names what helped."""
    def hide_and_show_sidebar() -> None:
        press_key(steps.browser, "s", "cmd")
        press_key(steps.browser, "s", "cmd")

    def next_and_previous_tab() -> None:
        steps.desktop.key("tab", "ctrl")
        time.sleep(1)
        steps.desktop.key("tab", "ctrl+shift")

    attempts = {"hiding and showing the sidebar": hide_and_show_sidebar,
                "switching tabs with Control-Tab": next_and_previous_tab,
                "zooming the window": lambda: press_key(steps.browser, "m", "cmd+ctrl")}
    for name, action in attempts.items():
        if page_is_in_place(steps.browser, private=True)[0]:
            break
        action()
        time.sleep(1.5)
        steps.shoot("after-" + name.replace(" ", "-"))
        if page_is_in_place(steps.browser, private=True)[0]:
            return name
    return "nothing"


def check_page_place(steps: Steps, name: str, expected_title: str | None = None,
                     expected_url: str | None = None) -> None:
    """A page over the toolbar also hides the private window's controls, so the rest needs a way back."""
    browser = steps.browser
    in_place, frames = page_is_in_place(browser, private=True, expected_title=expected_title)
    steps.shoot("page-place")
    steps.check(f"{name}: the page leaves the sidebar and toolbar visible", in_place, frames)
    if expected_url or expected_title:
        window = target_window(browser, private=True)
        parts = [node for node in walk(window) if "frame" in node] if window else []
        if expected_url:
            address_node = next((node for node in parts if node.get("identifier") == "browser.chrome.address"), None)
            addr_text = address_node and (address_node.get("label") or address_node.get("value") or "")
            steps.check(f"{name}: address bar shows the confirmed URL",
                        bool(addr_text and expected_url in addr_text),
                        {"expected": expected_url, "actual": addr_text})
        if expected_title:
            tab_labels = [node.get("label") or node.get("title") or ""
                          for node in parts if node.get("identifier", "").startswith(ROW)]
            steps.check(f"{name}: sidebar lists the tab",
                        any(expected_title in label for label in tab_labels),
                        {"expected": expected_title, "tabs": tab_labels})
    if not in_place:  # Last, because it can end on another tab, with another address.
        steps.save(f"{name}-recovery.json", put_page_in_place(steps))


def private_account(steps: Steps, page: str) -> dict | None:
    started = time.monotonic()
    open_privately(steps, f"/account.html?name={page}", page)
    return account(steps.browser, page, started)


def allow_cookies(steps: Steps, page: str) -> None:
    """Turns on the site's cookie switch and reloads, as the panel asks."""
    browser = steps.browser
    press(browser, "Site controls", "AXButton")
    label = find(browser, ALLOW_COOKIES, "AXStaticText")
    steps.shoot("site-controls")
    panel = next((node for node in nodes(browser) if node.get("role") == "AXPopover"), {})
    switch = next((node["frame"] for node in walk(panel) if node.get("role") == "AXCheckBox"), None)
    if not label or not switch:
        raise BrowserError("The private site controls show no cookie switch")
    browser.desktop.click(*center(switch))
    browser.desktop.move(switch["x"], switch["y"] - 20)
    time.sleep(1.5)
    steps.check(f"the cookie switch turns on ({page})", is_on(browser, steps.shoot("cookies-allowed"), switch))
    browser.desktop.key("escape")
    time.sleep(0.5)
    started = time.monotonic()
    press_key(browser, "r", "cmd")
    if not account(browser, page, started):
        raise BrowserError("The private page did not reload")


def page_layout(steps: Steps) -> None:
    """An HTTPS page opens at once; an HTTP page opens after a question. Both belong in the page area."""
    browser = steps.browser
    browser.open("/titled.html?name=regular-place", "regular-place")
    in_place, frames = page_is_in_place(browser, private=False, expected_title="Page regular-place")
    steps.check("control: a regular window's page leaves the sidebar and toolbar visible", in_place, frames)
    open_private_window(steps)
    browser.enter_address("https://example.com/")
    if find(browser, "Example Domain", "AXWebArea", timeout=15):
        check_page_place(steps, "https page", expected_title="Example Domain")
    else:
        steps.not_tested("https page: the page leaves the sidebar and toolbar visible", "example.com did not load")
    same_path = "/titled.html?name=private-same-tab"
    open_privately(steps, same_path, "private-same-tab", require_prompt=True)
    check_page_place(steps, "http page in the open tab", expected_title="Page private-same-tab",
                     expected_url=browser.site.origin + same_path)
    new_path = "/titled.html?name=private-new-tab"
    open_privately(steps, new_path, "private-new-tab", "t", require_prompt=True)
    check_page_place(steps, "http page in a new tab", expected_title="Page private-new-tab",
                     expected_url=browser.site.origin + new_path)
    close_window(steps)


def http_prompt_open(browser: Browser) -> bool:
    """Whether the private-window HTTP warning sheet is currently visible."""
    return any(
        node.get("role") == "AXButton"
        and any(node.get(key, "") == "Continue with HTTP" for key in ("label", "title", "value", "identifier"))
        for node in nodes(browser)
    )


def dismiss_http_prompt(browser: Browser) -> bool:
    """Dismisses an open private-window HTTP warning sheet via Cancel; returns True when absent."""
    if not http_prompt_open(browser):
        return True
    if not find(browser, "Cancel", "AXButton", timeout=2):
        return False
    press(browser, "Cancel", "AXButton", timeout=2)
    return bool(wait_until(lambda: not http_prompt_open(browser), 5, interval=0.3))


def sibling_tab_survives_http_prompt(steps: Steps) -> None:
    """Opening an unconfirmed HTTP tab must not discard or reload an existing private sibling tab (#4029)."""
    browser = steps.browser
    sentinel = "keep-private-4029"
    open_private_window(steps)
    try:
        open_privately(steps, "/note.html?name=private-keep", "private-keep", require_prompt=True)
        loads_before = len(browser.site.events("private-keep", "load"))
        field = find(browser, "Note text", "AXTextArea", timeout=5)
        target = field["frame"] if field else browser.box("private-keep", "text")
        browser.desktop.click(*center(target))
        time.sleep(0.3)
        browser.desktop.type(sentinel)
        typed = wait_until(
            lambda: next((item for item in reversed(browser.site.events("private-keep", "text"))
                          if item["data"].get("value") == sentinel), None),
            5,
        )
        steps.check("control: typed text is in the first private tab", typed is not None, typed and typed["data"])

        # Open a second private tab to a distinct HTTP origin so the HTTP warning prompt is guaranteed to appear.
        browser.enter_address(browser.site.other_origin + "/titled.html?name=private-pending-http", "t")
        prompt = find(browser, "Continue with HTTP", "AXButton", timeout=5)
        steps.shoot("pending-http")
        pending_loads = browser.site.events("private-pending-http", "load")
        steps.check("second private tab shows the HTTP warning prompt",
                    prompt is not None and not pending_loads,
                    {"prompt": prompt is not None, "pending loads": len(pending_loads)})

        # While the window-modal HTTP sheet is open, AppKit blocks tab switching, so check retention in place.
        while_open = time.monotonic()
        bg = browser.site.wait("private-keep", "text", since=while_open, timeout=5)
        steps.check(
            "sibling private tab retains its typed text while HTTP prompt is open",
            bg is not None and bg["data"].get("value") == sentinel,
            bg and {"data": bg["data"], "hidden": bg["state"].get("hidden")},
        )
        loads_during = len(browser.site.events("private-keep", "load"))
        steps.check(
            "sibling private tab did not reload while HTTP prompt is open",
            loads_during == loads_before,
            {"before": loads_before, "during": loads_during},
        )

        # Dismiss the window-modal HTTP sheet, then switch back to the first private tab.
        dismissed = dismiss_http_prompt(browser) if prompt else True
        if prompt:
            steps.check("HTTP warning prompt closes on Cancel", dismissed)
        # A page over the sidebar (#3988) takes the click on the tab, and says nothing about a lost tab (#4029).
        in_place = page_is_in_place(browser, private=True)[0]
        if not in_place:
            put_page_in_place(steps)
            in_place = page_is_in_place(browser, private=True)[0]
        window = target_window(browser, private=True)
        parts = [node for node in walk(window) if "frame" in node] if window else []
        sibling = next(
            (node for node in parts
             if node.get("identifier", "").startswith(ROW)
             and "private-keep" in (node.get("label") or node.get("title") or "")),
            None,
        )
        if sibling and in_place:
            browser.desktop.click(*center(sibling["frame"]))
        else:
            steps.desktop.key("tab", "ctrl+shift")
        time.sleep(1)
        after_switch = time.monotonic()
        steps.shoot("sibling-kept")
        after = browser.site.wait("private-keep", "text", since=after_switch, timeout=5)
        steps.check(
            "sibling private tab keeps its typed text after dismissing HTTP prompt",
            after is not None and not after["state"].get("hidden") and after["data"].get("value") == sentinel,
            after and {"data": after["data"], "hidden": after["state"].get("hidden")},
        )
        loads_after = len(browser.site.events("private-keep", "load"))
        steps.check(
            "sibling private tab did not reload",
            loads_after == loads_before,
            {"before": loads_before, "after": loads_after},
        )
    finally:
        if private_windows(browser) > 0:
            dismiss_http_prompt(browser)
            close_window(steps)


def sign_in_privately(steps: Steps) -> None:
    browser = steps.browser
    open_private_window(steps)
    steps.shoot("private-window")
    state = private_account(steps, "private")
    put_page_in_place(steps)
    steps.check("a private window does not see the regular sign-in", is_user(state, None), state)
    blocked = sign_in(browser, "private", "carol")
    steps.shoot("cookies-blocked")
    steps.check("a private window blocks cookies until they are allowed", is_user(blocked, None), blocked)
    allow_cookies(steps, "private")
    state = sign_in(browser, "private", "carol")
    steps.shoot("private-signed-in")
    steps.check("once cookies are allowed the sign-in works", is_user(state, "carol"), state)
    steps.check("once cookies are allowed the page can store data", state and state["stored"] == "carol", state)


def closing_one_window(steps: Steps) -> None:
    """The data lives as long as any private window does. The cookie switch covers both windows."""
    open_private_window(steps)
    state = private_account(steps, "other-window")
    steps.shoot("second-private-window")
    steps.check("control: a second private window sees the data", is_user(state, "carol"), state)
    close_window(steps)
    close_window(steps)
    steps.shoot("private-windows-closed")


def data_is_gone(steps: Steps) -> None:
    browser = steps.browser
    open_private_window(steps)
    private_account(steps, "later")
    allow_cookies(steps, "later")
    state = browser.site.events("later", "account")[-1]["data"]
    steps.shoot("new-private-window")
    steps.check("a new private window has neither the cookie nor the stored data",
                is_user(state, None) and state["stored"] is None, state)
    close_window(steps)


def regular_window_is_untouched(steps: Steps) -> None:
    browser = steps.browser
    state = open_account(browser, "regular-again")
    steps.shoot("regular-window")
    steps.check("the regular window keeps its own sign-in", is_user(state, "alice"), state)
    browser.open("/titled.html?name=regular-visit", "regular-visit")
    history_view.open_history(browser)
    history_view.wait_for(browser, lambda shown: "Page regular-visit" in shown)
    steps.shoot("history")
    steps.check("control: history lists the regular page", history_shows(browser, "Page regular-visit"))
    steps.check("history does not list the private page", not history_shows(browser, "Page private-visit"))
    history_view.close_history(browser)


def run(browser: Browser, evidence: Evidence) -> None:
    browser.site.RequestHandlerClass = AccountHandler
    try:
        page_layout(Steps(browser, evidence, "private page layout"))
        sibling_tab_survives_http_prompt(Steps(browser, evidence, "private sibling tab retention"))
        steps = Steps(browser, evidence, "private windows")
        open_account(browser, "regular")
        steps.check("the regular window signs in", is_user(sign_in(browser, "regular", "alice"), "alice"))
        block_site_data(steps)
        sign_in_privately(steps)
        open_privately(steps, "/titled.html?name=private-visit", "private-visit")
        closing_one_window(steps)
        data_is_gone(steps)
        regular_window_is_untouched(steps)
    finally:
        browser.site.RequestHandlerClass = Handler
