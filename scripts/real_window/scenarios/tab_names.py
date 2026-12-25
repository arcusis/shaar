# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A pinned tab gets a name of its own from its menu, and keeps it with another page and after a restart (#4348).

A row says its name first and then the title of the page, so both can be read from it.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from steps import Case, run_cases, with_new_profile
from tabs import click_tabs, open_tabs, quit_app, row, rows


PINNED, OTHER, LATER = "first", "second", "third"
NAME, UNUSED = "Mail", "Unused"
RENAME, FIELD = "Rename Tab…", "sidebar-name-field"


def label(case: Case, page: str) -> str:
    return row(case, page).get("label", "")


def is_named(case: Case, page: str) -> bool:
    return label(case, page).startswith(f"{NAME}, Page {page}")


def has_no_name(case: Case, page: str) -> bool:
    return label(case, page).startswith(f"Page {page}")


def choose(case: Case, page: str, item: str) -> None:
    case.desktop.right_click(*center(row(case, page)["frame"]))
    case.look("menu")
    case.browser.click_control(item)
    time.sleep(0.5)  # The menu closes first, and then the app acts.


def type_name(case: Case, page: str, name: str, key: str) -> None:
    """Types over the old name at once, as a person does. The field has to have the keyboard for that."""
    choose(case, page, RENAME)
    if not wait_until(lambda: case.browser.element(FIELD), 5, 0.2):
        raise BrowserError("The row shows no field for the name")
    case.desktop.type(name) if name else case.desktop.key("backspace")
    case.look("typed")
    case.desktop.key(key)
    case.check(f"the field closes after {key}", wait_until(lambda: not case.browser.element(FIELD), 5, 0.2))


def rename(case: Case) -> None:
    open_tabs(case, [PINNED, OTHER])
    choose(case, PINNED, "Pin tab")
    type_name(case, PINNED, UNUSED, "escape")
    case.check("Escape leaves the title of the page", has_no_name(case, PINNED), label(case, PINNED))
    type_name(case, PINNED, NAME, "return")
    case.look("named")
    case.check("the row says the name and then the title", is_named(case, PINNED), label(case, PINNED))
    case.check("control: the other tab has no name", has_no_name(case, OTHER), label(case, OTHER))

    click_tabs(case, PINNED)
    case.browser.open(f"/titled.html?name={LATER}", LATER, "l")
    case.check("the name stays when the page has another title", is_named(case, LATER), label(case, LATER))

    quit_app(case)
    case.browser.launch()
    if not wait_until(lambda: len(rows(case.browser)) == 2, 10):
        raise BrowserError("The two tabs did not return")
    case.look("started-again")
    case.check("the name is there after a restart", is_named(case, LATER), label(case, LATER))

    type_name(case, LATER, "", "return")
    case.check("an empty name brings back the title of the page", has_no_name(case, LATER), label(case, LATER))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"a pinned tab with a name": with_new_profile(rename)})
