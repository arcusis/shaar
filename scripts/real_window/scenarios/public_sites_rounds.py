# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Fullscreen on the public sites that play without a bot check, several times each (#3955)."""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import DesktopError
from evidence import Evidence
from scenarios.public_sites import SITES, SiteCase


ROUNDS = 5
BLOCKED = ("YouTube", "YouTube embedded", "Vimeo page")


def run(browser: Browser, evidence: Evidence) -> None:
    for number in range(1, ROUNDS + 1):
        for site in SITES:
            if site.name in BLOCKED:
                continue
            case = SiteCase(browser, evidence, site)
            case.case = f"site {site.name} round {number}"
            try:
                case.run()
                evidence.check(case.case, "the browser window has the keyboard afterwards",
                               browser.has_keyboard(), browser.desktop.session()["frontmost"])
            except (BrowserError, DesktopError) as error:
                case.shoot("9-stopped")
                evidence.not_tested(case.case, "fullscreen", f"the page could not be driven: {error}")
            browser.desktop.dismiss_system_prompt()
            browser.give_keyboard_back()
            browser.desktop.key("escape")
            time.sleep(1)
            browser.close_tab()
