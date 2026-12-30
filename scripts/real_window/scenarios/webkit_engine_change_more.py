# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Split View, restarts and settings for macOS web engine changes. See `webkit_engine_change`."""

from __future__ import annotations

from browser import Browser
from evidence import Evidence
from scenarios.webkit_engine_change import MORE, run_selected


def run(browser: Browser, evidence: Evidence) -> None:
    run_selected(browser, evidence, MORE)
