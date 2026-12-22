# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How often the click that closes the command panel gets lost (#4097). Runs only when it is named.

Each part makes the clicks of command_panel_clicks in a new profile, and then the same clicks without the
panel. If those get lost as well, the panel is not the cause.
"""

from __future__ import annotations

from browser import Browser
from desktop import center
from evidence import Evidence
from scenarios.command_panel_clicks import PAGE, check_rounds, open_page, press_with_panel, watched_click
from steps import Case, run_cases, with_new_profile


PARTS = 10


def count_clicks(case: Case) -> None:
    open_page(case)
    button = center(case.browser.box(PAGE, "press"))
    press_with_panel(case, button)
    check_rounds(case, "control: one click without the panel presses the button", "control-rounds",
                 lambda number: watched_click(case, button, "pressed", f"control-round-{number}"))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {f"part {number}": with_new_profile(count_clicks) for number in range(1, PARTS + 1)})
