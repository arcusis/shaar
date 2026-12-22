# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A popup that the user opened takes the typing at once, and the page behind it gets it back (#4063).

Nothing is clicked between the button and the typing. In 0.3.4 the popup is the window in use, but its
page does not have the keyboard and the letters go nowhere.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from steps import Case, run_cases, with_new_profile


OPENER, POPUP = "popup-opener", "popup-form"
CODE, REPLY = "code-123", "back-456"


def typed(case: Case, page: str, since: float) -> str:
    events = case.site.events(page, "typed", since=since)
    return events[-1]["data"]["value"] if events else ""


def type_and_check(case: Case, text: str, page: str, other: str, name: str) -> bool:
    """Types without a click first, and records where the letters went."""
    started = time.monotonic()
    case.desktop.type(text)
    wait_until(lambda: typed(case, page, started) == text, 4, 0.2)
    letters = {item: typed(case, item, started) for item in (page, other)}
    case.look(f"typed-{page}")
    return case.check(name, letters == {page: text, other: ""}, letters)


def popup_opened_by_a_click(case: Case) -> None:
    case.browser.open(f"/popup-opener.html?name={OPENER}", OPENER, "l")
    known = {item["id"] for item in case.browser.ordinary_windows()}

    def popups() -> list[dict]:
        return [item for item in case.browser.ordinary_windows() if item["id"] not in known]

    started = case.browser.click_page(OPENER, "open")
    if not case.site.wait(POPUP, "load", since=started, timeout=15) or not wait_until(popups, 10):
        raise BrowserError("The popup did not open")
    ready = wait_until(lambda: (case.site.state(POPUP) or {}).get("focused"), 5)
    case.look("popup")
    window = popups()[0]
    if not case.check("control: the popup is in front", case.browser.window_is_front(window["id"])):
        return
    case.check("the page of the popup has the keyboard", bool(ready), case.site.state(POPUP))
    if not type_and_check(case, CODE, POPUP, OPENER, "typing goes into the popup without a click"):
        case.browser.click_in(window, POPUP, "code")  # So the way back is tested in every build.
    case.desktop.key("return")
    if not wait_until(lambda: not popups(), 10):
        raise BrowserError("The popup did not close after Return")
    time.sleep(0.5)
    type_and_check(case, REPLY, OPENER, POPUP, "after the popup closes, typing goes into the page behind it")
    case.check("browser shortcuts work afterwards", case.browser.address_field_opens())


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"popup opened by a click": with_new_profile(popup_opened_by_a_click)})
