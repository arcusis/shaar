# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Somebody left the question of macOS about notifications open, and allows a website later.

macOS asks about an app only once, and reports a refusal from the moment its question appears. So its no is not the last
word: the user can still answer while the website waits. This needs a Mac on which nothing has asked before.
"""

from __future__ import annotations

from browser import Browser
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases
from scenarios.notifications import answer_question, close_alerts
from scenarios.notifications_refused import APP, PATIENCE, allow_site, macos_asks, nobody_answers


def answered_late(case: PromptCase) -> None:
    nobody_answers(case)
    started = allow_site(case, "late")
    early = case.site.wait("late", "permission", since=started, timeout=2)
    case.check("late: the site waits for the older question", not early, early and early["data"])
    case.check("control: the older question of macOS is still there", macos_asks(case, 1))
    answer_question(case, APP)
    heard = case.site.wait("late", "permission", since=started, timeout=PATIENCE)
    case.look("late-heard")
    case.check("late: the site hears yes on the first try", heard and heard["data"]["permission"] == "granted",
               heard and {**heard["data"], "after seconds": round(heard["received"] - started, 1)})
    close_alerts(case)
    case.browser.give_keyboard_back()


def run(browser: Browser, evidence: Evidence) -> None:
    run_prompt_cases(browser, evidence, {"an older question of macOS is answered late": answered_late})
