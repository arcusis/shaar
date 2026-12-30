# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A tab changes its engine when it goes to a site that the user opens in the macOS web engine (#4096).

0.3.4 has no such choice, so every case stops in Settings there. The ordinary site is the control:
it must stay in Chromium. page_engine.py explains how a local page belongs in the macOS web engine.
"""

from __future__ import annotations

from collections.abc import Callable
from pathlib import Path
import socket
import tempfile
import time
from urllib.parse import urlsplit

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from page_engine import (CHROMIUM, OFFER, SETTLE_SECONDS, SITE, USE_CHROMIUM, WEBKIT, Points, can_go_back, check_engine,
                         check_same_place, go_back, is_drawn, notice, open_ordinary, open_player, open_url, page_url,
                         pictured, reload, require_secure_connections, share, takes_player_sites,
                         with_player_site)
from scenarios.certificate_and_media import WARNING, SecureSite
from scenarios.dialogs import PromptCase, type_draft
from scenarios.session import (close_settings, find, nodes, open_settings, pin_tab, press, press_in_settings,
                               reveal, tabs)
from site_server import Handler
from steps import Case, run_cases, wait_for_control
from tabs import quit_app, row, rows, split_buttons


START, PLAYER = "start", "player"
LIST_SWITCH = "settings.protectedVideo"


class RedirectHandler(Handler):
    """Sends /redirect?to=<address> on to that address."""

    def do_GET(self) -> None:
        if urlsplit(self.path).path != "/redirect":
            return super().do_GET()
        self.send_response(302)
        self.send_header("Location", self.query()["to"].replace("\r", "").replace("\n", ""))
        self.send_header("Content-Length", "0")
        self.end_headers()


def player_url(case: Case) -> str:
    return page_url(case.site.origin, PLAYER)


def open_start(case: Case, to: str = "", shortcut: str = "l") -> None:
    open_ordinary(case, START, shortcut=shortcut, to=to or player_url(case))
    check_engine(case, "control: the ordinary site opens in Chromium", START, CHROMIUM)


def place(case: Case) -> dict:
    return {"window": (case.browser.window() or {}).get("id"), "tabs": len(tabs(case.browser))}


# Where the change begins

def typed_address(case: Case) -> None:
    open_start(case)
    case.check("control: the ordinary site shows no notice", not notice(case))
    before = place(case)
    open_player(case, PLAYER, shortcut="l")
    typed = time.monotonic()
    case.desktop.type("7")  # A letter opens the correction bubble of macOS, and that takes the next click.
    case.check("a key typed right away reaches the page", bool(case.site.wait(PLAYER, "typed", since=typed, timeout=3)))
    check_engine(case, "the chosen site opens in the macOS web engine", PLAYER, WEBKIT)
    case.look("changed")
    case.check("the window and its tabs stay", place(case) == before, {"before": before, "after": place(case)})
    case.check("the notice is shown", bool(notice(case)))

    case.check("Back can be used", can_go_back(case))
    go_back(case)
    check_engine(case, "Back returns to the page in Chromium", START, CHROMIUM)
    case.look("back")
    case.check("Back does not lead in a circle", not can_go_back(case))
    case.check("the notice is gone", not notice(case))

    open_player(case, PLAYER, shortcut="l")
    check_engine(case, "the second visit is in the macOS web engine too", PLAYER, WEBKIT)
    case.check("the second visit shows no notice", not notice(case))


def follows(control: str) -> Callable[[Case], None]:
    """The page itself goes to the chosen site, through this control of the page."""
    def action(case: Case) -> None:
        open_start(case)
        before = place(case)
        case.browser.click_page(START, control)
        check_engine(case, "the tab moves to the macOS web engine", PLAYER, WEBKIT)
        case.look("moved")
        case.check("the window and its tabs stay", place(case) == before, {"before": before, "after": place(case)})
        go_back(case)
        check_engine(case, "Back returns to the page in Chromium", START, CHROMIUM)
    return action


def link_in_new_tab(case: Case) -> None:
    open_start(case)
    count = len(tabs(case.browser))
    case.desktop.right_click(*center(case.browser.box(START, "link")))
    press(case.browser, "Open Link in New Tab", "AXMenuItem")
    case.check("one tab opens", bool(wait_until(lambda: len(tabs(case.browser)) == count + 1, 8)), tabs(case.browser))
    # The page moves to the other engine while its tab is hidden. Its row shows the address first, then the title.
    hidden = next(node for node in rows(case.browser) if f"Page {START}" not in node.get("label", ""))
    case.desktop.click(*center(hidden["frame"]))
    check_engine(case, "the new tab is in the macOS web engine once it is selected", PLAYER, WEBKIT)
    case.desktop.click(*center(row(case, START)["frame"]))
    check_engine(case, "the first tab stays in Chromium", START, CHROMIUM)


def popup_of_a_page(case: Case) -> None:
    """A sign-in window has to stay connected to the page that opened it, so only the user moves it."""
    open_start(case)
    case.browser.click_page(START, "popup")
    check_engine(case, "a page that another page opens stays in Chromium", PLAYER, CHROMIUM)
    case.look("popup")
    case.check("it does not say that it uses the macOS web engine", not notice(case))
    before = place(case)
    press(case.browser, OFFER, "AXButton")
    check_engine(case, "the button above the page opens it in the macOS web engine", PLAYER, WEBKIT)
    case.look("accepted")
    case.check("the offer is gone", not case.browser.element(OFFER))
    case.check("the window and its tabs stay", place(case) == before, {"before": before, "after": place(case)})


def leave_question(case: Case) -> None:
    """A page with unsaved text may keep the tab in Chromium."""
    page = case.name
    open_ordinary(case, page, "leave.html", "l")
    prompt = PromptCase(case.browser, case.evidence, page)
    type_draft(prompt)
    before = tabs(case.browser)
    left = time.monotonic()
    case.browser.enter_address(player_url(case), "l")
    prompt.expect_sheet("the first time", "Leave this page?")
    prompt.press("Cancel")
    case.check("Cancel closes the question", prompt.gone())
    check_engine(case, "Cancel keeps the page in Chromium", page, CHROMIUM)
    case.check("Cancel keeps the text and the tab",
               not case.site.events(page, "pagehide", since=left) and tabs(case.browser) == before,
               {"before": before, "after": tabs(case.browser)})
    case.browser.enter_address(player_url(case), "l")
    prompt.expect_sheet("the second time", "Leave this page?")
    prompt.press("Leave")
    check_engine(case, "Leave opens the address in the macOS web engine", PLAYER, WEBKIT)


# Where the tab is

def pinned_tab(case: Case) -> None:
    open_start(case)
    pin_tab(case, f"Page {START}")
    case.check("control: the tab is pinned", "Pinned" in tabs(case.browser)[0], tabs(case.browser))
    open_player(case, PLAYER, shortcut="l")
    check_engine(case, "the pinned tab changes to the macOS web engine", PLAYER, WEBKIT)
    shown = tabs(case.browser)
    case.check("it is the same tab, still pinned", len(shown) == 1 and "Pinned" in shown[0], shown)


def open_split_view(case: Case, left: str, right: str) -> dict[str, Points]:
    """The shortcut puts the tab that was used before on the right of the selected one."""
    case.desktop.key("=", "ctrl+shift")
    time.sleep(SETTLE_SECONDS)
    halves = pictured(case, "split-view", left, right)
    case.check("Split View draws both pages, side by side", is_beside(halves[left], halves[right], axis=0),
               {page: share(points) for page, points in halves.items()})
    return halves


def is_beside(first: Points, second: Points, axis: int) -> bool:
    """Both are drawn, the first one left of the second one (axis 0) or above it (axis 1)."""
    return (is_drawn(first) and is_drawn(second)
            and max(point[axis] for point in first) < min(point[axis] for point in second))


def select_half(case: Case, page: str, points: Points) -> None:
    """Clicks the empty lower part of the page."""
    if not points:
        raise BrowserError(f"The picture does not show {page}, so nothing can be clicked")
    case.desktop.click(*sorted(points, key=lambda point: (point[1], point[0]))[len(points) * 9 // 10])
    wait_until(lambda: bool(split_buttons(case.browser, page)[page].get("selected")), 1.0, 0.1)
    tab = split_buttons(case.browser, page)[page]
    case.check(f"a click selects the half with {page}", bool(tab.get("selected")), tab)


def change_one_half(changed: str) -> Callable[[Case], None]:
    """One half goes to the macOS web engine and back while Split View is open."""
    other = "left" if changed == "right" else "right"

    def action(case: Case) -> None:
        open_ordinary(case, "right", shortcut="l")
        open_ordinary(case, "left")
        halves = open_split_view(case, "left", "right")
        select_half(case, changed, halves[changed])
        for page, open_page, engine in ((PLAYER, open_player, WEBKIT), (START, open_ordinary, CHROMIUM)):
            open_page(case, page, shortcut="l")
            check_engine(case, f"the {changed} half changes to {engine}", page, engine)
            check_same_place(case, {f"{engine} draws in the {changed} half": (page, halves[changed]),
                                    f"the other half stays on screen beside {engine}": (other, halves[other])})
            check_engine(case, f"the other half stays in Chromium beside {engine}", other, CHROMIUM)
    return action


def split_with_webkit(left: str, right: str) -> Callable[[Case], None]:
    """Split View opens with a page that is in the macOS web engine already."""
    def action(case: Case) -> None:
        for page, shortcut in ((right, "l"), (left, "t")):
            (open_player if page == PLAYER else open_ordinary)(case, page, shortcut=shortcut)
        check_engine(case, "control: the selected page is on screen", left, WEBKIT if left == PLAYER else CHROMIUM)
        halves = open_split_view(case, left, right)

        def both_stay(when: str) -> None:
            check_same_place(case, {f"{page} stays on screen {when}": (page, halves[page]) for page in (left, right)})

        for page in (right, left):
            select_half(case, page, halves[page])
            both_stay(f"with {page} selected")
        for page in (right, left):
            open_ordinary(case, f"instead-of-{page}")
            check_engine(case, f"another tab takes the place of both, {page} next", f"instead-of-{page}", CHROMIUM)
            case.desktop.click(*center(split_buttons(case.browser, page)[page]["frame"]))
            time.sleep(SETTLE_SECONDS)
            both_stay(f"after another tab, with {page} selected")
        check_layouts(case, left, right, both_stay)
        close_half(case, left, right, halves)
    return action


def choose_layout(case: Case, layout: str) -> None:
    press(case.browser, "Split layout", "AXMenuButton")
    press(case.browser, layout, "AXMenuItem")
    time.sleep(SETTLE_SECONDS)


def check_layouts(case: Case, left: str, right: str, both_stay: Callable[[str], None]) -> None:
    choose_layout(case, "Stacked")
    halves = pictured(case, "stacked", left, right)
    case.check("both pages are drawn after one half moved below the other",
               is_beside(halves[left], halves[right], axis=1), {page: share(points) for page, points in halves.items()})
    choose_layout(case, "Side by Side")
    both_stay("after moving back")


def close_half(case: Case, closed: str, kept: str, halves: dict[str, Points]) -> None:
    select_half(case, closed, halves[closed])
    case.browser.close_tab()
    check_engine(case, f"{kept} stays after {closed} closed", kept, WEBKIT if kept == PLAYER else CHROMIUM)
    whole = pictured(case, "one-page", kept)[kept]
    case.check(f"{kept} fills the window once {closed} closed", share(whole) > 1.5 * share(halves[kept]),
               {"half": share(halves[kept]), "whole": share(whole)})


def copies(case: Case) -> list[str]:
    return [text for text in tabs(case.browser) if f"Page {PLAYER}" in text]


def without_sign(titles: list[str]) -> list[str]:
    """After a restart a tab has no engine, and so no sign for it, until its page is opened."""
    return [title.removesuffix(", macOS web engine") for title in titles]


def opened_again(case: Case) -> None:
    open_player(case, PLAYER, shortcut="l")
    check_engine(case, "the page is in the macOS web engine", PLAYER, WEBKIT)
    open_ordinary(case, START)

    case.desktop.click(*center(row(case, PLAYER)["frame"]))
    time.sleep(1)
    case.browser.close_tab()
    case.check("a closed tab stops", not case.site.state(PLAYER, timeout=3))
    case.desktop.key("t", "cmd+shift")
    check_engine(case, "a tab that is opened again is in the macOS web engine", PLAYER, WEBKIT)

    case.desktop.right_click(*center(row(case, PLAYER)["frame"]))
    press(case.browser, "Duplicate Tab", "AXMenuItem")
    case.check("Duplicate Tab makes one copy", bool(wait_until(lambda: len(copies(case)) == 2, 8)), copies(case))
    check_engine(case, "the page on screen is in the macOS web engine", PLAYER, WEBKIT)

    before = tabs(case.browser)
    quit_app(case)
    case.browser.launch()
    wait_until(lambda: without_sign(tabs(case.browser)) == without_sign(before), 3.0, 0.2)
    case.look("restarted")
    after = tabs(case.browser)
    case.check("a restart keeps the tabs", without_sign(after) == without_sign(before),
               {"before": before, "after": after})
    case.desktop.click(*center(row(case, PLAYER)["frame"]))
    check_engine(case, "after a restart the page is in the macOS web engine", PLAYER, WEBKIT)


# What the user chooses

def picker(case: Case) -> dict:
    """The menu of the site in Settings. The site's name is a text beside it."""
    _, line = center(reveal(case.browser, SITE, "AXStaticText")["frame"])
    found = next((node for node in nodes(case.browser) if node.get("role") == "AXPopUpButton"
                  and abs(center(node["frame"])[1] - line) < 10), None)
    if not found:
        raise BrowserError(f"Settings shows no menu beside {SITE}")
    return found


def picker_value(case: Case) -> str:
    return picker(case).get("value", "")


def choose_in_settings(case: Case, engine: str) -> None:
    case.desktop.click(*center(picker(case)["frame"]))
    press(case.browser, engine, "AXMenuItem")
    case.check(f"Settings shows {engine} for the site", picker_value(case) == engine, picker_value(case))


def use_chromium(case: Case) -> None:
    open_player(case, PLAYER, shortcut="l")
    check_engine(case, "the page is in the macOS web engine", PLAYER, WEBKIT)
    case.browser.click_control(USE_CHROMIUM)
    check_engine(case, "Use Chromium moves the page to Chromium", PLAYER, CHROMIUM)
    case.look("chromium")
    case.check("the notice is gone", not notice(case))
    case.check("the page loads again", reload(case, PLAYER))
    check_engine(case, "it stays in Chromium after a reload", PLAYER, CHROMIUM)

    quit_app(case)
    case.browser.launch()
    open_player(case, "after-restart")
    check_engine(case, "after a restart the site opens in Chromium", "after-restart", CHROMIUM)

    open_settings(case.browser, "privacy")
    case.check("Settings lists the site with Chromium", picker_value(case) == "Chromium", picker_value(case))
    choose_in_settings(case, "macOS web engine")
    close_settings(case.browser)
    open_player(case, "chosen-again")
    check_engine(case, "the site opens in the macOS web engine again", "chosen-again", WEBKIT)


def switch_and_own_sites(case: Case) -> None:
    """The switch is for the built-in list only. A site that the user added needs it not."""
    open_settings(case.browser, "privacy")
    press_in_settings(case.browser, LIST_SWITCH)
    close_settings(case.browser)
    open_player(case, "list-off", shortcut="l")
    check_engine(case, "with the switch off, the user's own site is in the macOS web engine", "list-off", WEBKIT)

    open_settings(case.browser, "privacy")
    press_in_settings(case.browser, f"Remove {SITE}", "AXButton")
    case.check("Remove takes the site off the list", not find(case.browser, f"Remove {SITE}", "AXButton", timeout=1))
    close_settings(case.browser)
    open_player(case, "removed")
    check_engine(case, "a removed site opens in Chromium", "removed", CHROMIUM)


# Addresses that do not open

def change_secure_connections(case: Case, required: bool) -> None:
    open_settings(case.browser, "privacy")
    require_secure_connections(case, required)
    close_settings(case.browser)


def plain_http(case: Case) -> None:
    """While secure connections are required, only Chromium opens plain http. It has the question about an insecure
    page, and asks nothing about 127.0.0.1, so here the page simply loads there."""
    origin = case.site.origin
    open_url(case, page_url(origin, PLAYER, to=page_url(origin, "linked")), PLAYER, "l")
    check_engine(case, "control: plain http opens in the macOS web engine while it is allowed", PLAYER, WEBKIT)
    before = place(case)
    change_secure_connections(case, True)
    case.browser.click_page(PLAYER, "link")
    check_engine(case, "a plain link moves the tab to Chromium", "linked", CHROMIUM)
    case.look("linked")
    case.check("the window and its tabs stay", place(case) == before, {"before": before, "after": place(case)})
    case.check("the notice is gone", not notice(case))
    go_back(case)
    check_engine(case, "Back opens the page before, in Chromium too", PLAYER, CHROMIUM)

    open_player(case, "typed", shortcut="l")
    check_engine(case, "a typed plain address stays in Chromium", "typed", CHROMIUM)
    open_player(case, "new-tab")
    check_engine(case, "a new tab with a plain address opens in Chromium", "new-tab", CHROMIUM)

    change_secure_connections(case, False)
    open_player(case, "allowed-again", shortcut="l")
    check_engine(case, "the macOS web engine opens it again once it is allowed", "allowed-again", WEBKIT)


def closed_port() -> int:
    with socket.socket() as probe:
        probe.bind((SITE, 0))
        return probe.getsockname()[1]


def failed_link(case: Case) -> None:
    """No page arrives, so the tab has no reason to move: Chromium shows why the link failed."""
    open_start(case, f"http://{SITE}:{closed_port()}/")
    case.browser.click_page(START, "link")
    time.sleep(4)
    case.look("refused")
    case.check("a refused connection does not change the engine", not notice(case))
    case.check("the page is gone", not case.site.state(START, timeout=2))
    go_back(case)
    check_engine(case, "Back returns to the page before", START, CHROMIUM)


def untrusted_link(case: Case) -> None:
    with tempfile.TemporaryDirectory() as directory:
        secure = SecureSite(Path(directory))
        open_start(case, f"https://{SITE}:{secure.server_port}/engine.html?name=untrusted")
        case.browser.click_page(START, "link")
        wait_for_control(case, WARNING)
        time.sleep(3)
        case.look("warning")
        case.check("Chromium's certificate warning stays", bool(case.browser.element(WARNING)) and not notice(case))
        case.check("the untrusted page was never loaded", not secure.events("untrusted"))


CASES = {
    "engine change by a typed address": typed_address,
    "engine change by a link": follows("link"),
    "engine change by a redirect": follows("redirect"),
    "engine of a link in a new tab": link_in_new_tab,
    "engine of a popup": popup_of_a_page,
    "engine change with unsaved text": leave_question,
    "engine change in a pinned tab": pinned_tab,
    "engine change in the left half": change_one_half("left"),
    "engine change in the right half": change_one_half("right"),
    "Split View with WebKit on the left": split_with_webkit(PLAYER, START),
    "Split View with WebKit on the right": split_with_webkit(START, PLAYER),
    "engine of a tab that opens again": opened_again,
    "Use Chromium for a site": use_chromium,
    "engine switch and own sites": switch_and_own_sites,
    "engine after a refused link": failed_link,
    "engine after an untrusted link": untrusted_link,
    "plain http with secure connections on": plain_http,
}


MORE = (
    "engine change in the left half",
    "engine change in the right half",
    "Split View with WebKit on the left",
    "Split View with WebKit on the right",
    "engine of a tab that opens again",
    "Use Chromium for a site",
    "engine switch and own sites",
    "plain http with secure connections on",
)


def run_selected(browser: Browser, evidence: Evidence, names: tuple[str, ...]) -> None:
    if not takes_player_sites(browser, evidence):
        return
    # Set before the first page opens, so every connection gets this handler.
    browser.site.RequestHandlerClass = RedirectHandler
    try:
        run_cases(browser, evidence, {name: with_player_site(CASES[name]) for name in names})
    finally:
        browser.site.RequestHandlerClass = Handler


def run(browser: Browser, evidence: Evidence) -> None:
    run_selected(browser, evidence, tuple(name for name in CASES if name not in MORE))
