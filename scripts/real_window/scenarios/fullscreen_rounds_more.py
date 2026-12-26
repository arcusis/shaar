# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The other places of `fullscreen_rounds`."""

from __future__ import annotations

from browser import Browser
from evidence import Evidence
from scenarios.fullscreen_rounds import HERE, PLACES, run_places


def run(browser: Browser, evidence: Evidence) -> None:
    run_places(browser, evidence, PLACES[HERE:])
