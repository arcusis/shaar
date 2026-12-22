# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The macOS question about location, refused, and answered from another app (#4025).

A click on the question makes the macOS process that shows it the active app. After an answer from
Shaar the page has the keyboard again without a click. In 0.3.4 the keyboard is lost. A user who went
to another app first is not pulled back to Shaar; that round passes in 0.3.4 too, which never returns.
The permissions scenario has the round with Allow. macOS asks an app only once, so every round makes
macOS forget the answer first.
"""

from __future__ import annotations

import subprocess

from browser import Browser, BrowserError
from desktop import REFUSALS, require_hosted_runner, wait_until
from evidence import Evidence
from scenarios.dialogs import PromptCase, keyboard_reaches, run_prompt_cases
from scenarios.permissions import (TITLES, allow_system_prompt, answer_late_prompt, record_keyboard,
                                   switch_location_services_on, system_prompts)
from steps import another_app_active


PAGE = "location-answers"
RETURNED = "the page has the keyboard after the answer"


def forget_location_answers() -> None:
    require_hosted_runner()
    subprocess.run(["sudo", "rm", "-f", "/var/db/locationd/clients.plist"], check=True)
    switch_location_services_on()


def ask(case: PromptCase) -> None:
    """Allows the site in Shaar's sheet, so that macOS asks about the app."""
    if not case.browser.quit():
        raise BrowserError("The app did not quit")
    forget_location_answers()
    case.browser.start_clean()
    case.open(f"{case.site.origin}/permissions.html?name={PAGE}", PAGE)
    case.click_page(PAGE, "geolocation")
    case.expect_sheet("asked", TITLES["geolocation"])
    case.press("Allow")


def refused(case: PromptCase) -> None:
    ask(case)
    if not answer_late_prompt(case, "Don't Allow", REFUSALS):
        case.not_tested(RETURNED, "macOS did not show a location question")
        return
    case.shoot("refused")
    if not case.check(RETURNED, keyboard_reaches(case, PAGE)):
        case.browser.give_keyboard_back()


def answered_from_another_app(case: PromptCase) -> None:
    ask(case)
    stays = "Shaar does not come back by itself"
    if not wait_until(lambda: system_prompts(case), 10, 0.3):
        case.not_tested(stays, "macOS did not show a location question")
        return
    with another_app_active(case, "corner"):
        if not allow_system_prompt(case, "other-app"):
            case.not_tested(stays, "The question was gone behind the other app")
            return
        record_keyboard(case, "answered")
        case.shoot("answered")
        case.check(stays, not case.browser.keyboard_state()["active"])
    case.browser.give_keyboard_back()


def run(browser: Browser, evidence: Evidence) -> None:
    run_prompt_cases(browser, evidence, {"location refused": refused,
                                         "location answered from another app": answered_from_another_app})
