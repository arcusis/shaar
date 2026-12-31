# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run MotionMark separately so a slow test cannot delay Speedometer."""

from browser import Browser
from evidence import Evidence
from scenarios.a1_graphite_ab_bench import MOTIONMARK_URL, compare, run_motionmark


def run(browser: Browser, evidence: Evidence) -> None:
    compare(browser, evidence, [("MotionMark 10s", MOTIONMARK_URL, run_motionmark)])
