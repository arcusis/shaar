# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How often a page is stuck in picture-in-picture after the app in another Space quits.

It is rare in 0.3.4 (#4039), so this repeats one departure. Each failure starts again with a new profile, because
the floating window that stays open would make the next round fail too.
"""

from __future__ import annotations

from browser import Browser
from evidence import Evidence
from scenarios.departures import VIDEO, Departure, another_space_that_closes, disturbs_the_next_round


ROUNDS = 160


def run(browser: Browser, evidence: Evidence) -> None:
    def start() -> Departure:
        departure = Departure(browser, evidence, "another Space that closes, repeated", VIDEO, False)
        departure.start()
        return departure

    departure = start()
    for number in range(1, ROUNDS + 1):
        browser.desktop.assert_no_modifiers(f"at the start of round {number} of space_that_closes")
        first = len(evidence.checks)
        departure.round(number, another_space_that_closes)
        browser.desktop.assert_no_modifiers(f"at the end of round {number} of space_that_closes")
        if disturbs_the_next_round(evidence.checks[first:]):
            browser.start_clean()
            departure = start()
