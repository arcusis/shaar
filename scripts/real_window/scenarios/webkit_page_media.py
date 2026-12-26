# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Players, new tabs and quitting with pages in the macOS web engine. See `webkit_pages`."""

from __future__ import annotations

from browser import Browser
from evidence import Evidence
from scenarios.webkit_pages import MEDIA, run_site_cases


def run(browser: Browser, evidence: Evidence) -> None:
    run_site_cases(browser, evidence, MEDIA)
