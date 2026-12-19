# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Every shortcut again with a Hebrew keyboard layout, where the same keys type other letters."""

from __future__ import annotations

from browser import Browser
from evidence import Evidence
from keyboard import HEBREW
from scenarios.shortcuts import run_layout


def run(browser: Browser, evidence: Evidence) -> None:
    run_layout(browser, evidence, "Hebrew", HEBREW)
