# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from blob_probe import run_matrix
from browser import Browser
from evidence import Evidence


def run(browser: Browser, evidence: Evidence) -> None:
    run_matrix(browser, evidence, False)
