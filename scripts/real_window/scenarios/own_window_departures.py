# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Ways away from a page that has a window of its own, and back. See `own_fullscreen_window`."""

from __future__ import annotations

from browser import Browser
from evidence import Evidence
from scenarios.own_fullscreen_window import DEPARTURES, run_own_window


def run(browser: Browser, evidence: Evidence) -> None:
    run_own_window(browser, evidence, DEPARTURES, "own window departures")
