# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.


"""One independent half of the normal typing rounds."""

from browser import Browser
from evidence import Evidence
from scenarios.late_results_typing import measure


def run(browser: Browser, evidence: Evidence) -> None:
    measure(browser, evidence, "normal", 11)
