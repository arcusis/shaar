# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A window of its own, many times in a row. See `own_fullscreen_window`."""

from __future__ import annotations

import os
import subprocess

from browser import Browser
from evidence import Evidence
from scenarios.own_fullscreen_window import ROUND_CASES, run_own_window


def run(browser: Browser, evidence: Evidence) -> None:
    if os.environ.get("GITHUB_ACTIONS") != "true":
        run_own_window(browser, evidence, ROUND_CASES, "own window rounds")
        return
    try:
        run_own_window(browser, evidence, ROUND_CASES, "own window rounds")
    finally:
        deadlines = subprocess.run(
            ["/usr/bin/log", "show", "--style", "compact", "--last", "90m",
             "--predicate", 'eventMessage BEGINSWITH "Shaar visibility deadline"'],
            capture_output=True, text=True, timeout=90)
        lines = [line for line in deadlines.stdout.splitlines() if "Shaar visibility deadline" in line]
        evidence.save("own window rounds", "visibility-deadlines.json",
                      {"status": deadlines.returncode, "lines": lines, "error": deadlines.stderr[:500]})
        if deadlines.returncode:
            evidence.check("own window rounds", "the visibility log is readable", False, deadlines.stderr[:500])
