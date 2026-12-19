# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A website notification reaches the screen, and a click on it brings back the tab that sent it."""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_cases, texts
from scenarios.permissions import answer_system_prompt, save_system_state


PAGE = "notifier"


def banner(case: PromptCase, title: str) -> dict | None:
    """The macOS banner with this title, from the accessibility tree of the process that draws it."""
    window = next((item for item in case.desktop.windows() if item["owner"] == "Notification Center"), None)
    if not window:
        return None
    found = [node for node in walk(case.desktop.tree(window["pid"]))
             if "frame" in node and node["frame"]["width"] < 600 and any(title in text for text in texts(node))]
    return found[-1] if found else None


def allow(case: PromptCase) -> None:
    case.browser.open(f"/notifications.html?name={PAGE}", PAGE)
    started = case.browser.click_page(PAGE, "ask")
    case.expect_sheet("asked", "Allow notifications?")
    case.press("Allow")
    system = answer_system_prompt(case, "allow")
    given = case.site.wait(PAGE, "permission", since=started, timeout=10)
    case.shoot("allowed")
    save_system_state(case, "allowed")
    case.check("the site may show notifications", given and given["data"]["permission"] == "granted",
               given and given["data"])
    case.evidence.save(case.case, "macos.json", system)


def notify(case: PromptCase, button: str, title: str, page: str, clicked_event: str) -> None:
    started = case.browser.click_page(PAGE, button)
    case.browser.open("/plain.html?name=other", "other")
    behind = case.site.state(PAGE, timeout=2)
    case.check("the sending tab is behind another one", not behind or behind["hidden"])
    shown = wait_until(lambda: banner(case, title), 10, 0.3)
    case.shoot("banner")
    save_system_state(case, "banner")
    sent = case.site.wait(PAGE, "note-show" if button == "from-page" else "worker-note-show", since=started, timeout=2)
    case.evidence.save(case.case, "sent.json", {"sent": bool(sent), "errors": case.site.events(PAGE, "note-error")})
    case.check("the banner is on screen", shown, texts(shown) if shown else "no banner")
    if not shown:
        raise BrowserError("There is no banner to click")
    case.desktop.click(*center(shown["frame"]))
    clicked = case.site.wait(page, clicked_event, since=started, timeout=8)
    time.sleep(1.5)
    case.shoot("clicked")
    case.check("the site learns of the click", clicked)
    state = case.site.state(PAGE, timeout=3)
    case.check("the click brings the sending tab to the front", state and not state["hidden"] and state["focused"],
               state and {"hidden": state["hidden"], "focused": state["focused"]})


def run(browser: Browser, evidence: Evidence) -> None:
    def from_page(case: PromptCase) -> None:
        notify(case, "from-page", "Real window page note", PAGE, "note-click")

    def from_worker(case: PromptCase) -> None:
        case.browser.open(f"/notifications.html?name={PAGE}", PAGE, shortcut="l")
        notify(case, "from-worker", "Real window worker note", "worker", "worker-note-click")

    run_cases(browser, evidence, {
        "notification permission": allow,
        "notification from a page": from_page,
        "notification from a worker": from_worker,
    })
