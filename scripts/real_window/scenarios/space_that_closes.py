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
from scenarios.departures import VIDEO, Departure, another_space_that_closes, repeat_rounds


ROUNDS = 160


def run(browser: Browser, evidence: Evidence) -> None:
    def start() -> Departure:
        departure = Departure(browser, evidence, "another Space that closes, repeated", VIDEO, False)
        departure.start()
        return departure

    repeat_rounds(browser, evidence, start, ROUNDS, another_space_that_closes)
