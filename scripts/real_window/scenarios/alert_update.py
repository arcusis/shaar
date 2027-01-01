# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Exercise the old helper first, then update in place without resetting the profile."""

import plistlib
import time

from alert_delivery import HELPER
from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases
from scenarios.notifications import (
    ALERT_TITLE, allow, answer_question, banner, close_alerts, control, notify,
    system_log, wait_for_first_alert,
)
from scenarios.notifications_60s_proof import logged_persistence
from scenarios.upgrade_retention import inspect_ncprefs, swap_to_candidate
from toolchain import inspect_bundle


def record_bundle(case: PromptCase, stage: str) -> None:
    app = case.browser.app
    helpers = app / "Contents/Frameworks/Chromium Framework.framework/Versions/Current/Helpers"
    helper = helpers / "Shaar Helper (Aperitif Alerts).app"
    info = plistlib.loads((helper / "Contents/Info.plist").read_bytes())
    case.save(f"{stage}-bundle.json", {"app": str(app), "helper": str(helper.resolve()),
                                      "version": case.browser.info["CFBundleShortVersionString"],
                                      "toolchain": inspect_bundle(app)})
    case.check(f"{stage} helper identifier", info["CFBundleIdentifier"] == HELPER, info["CFBundleIdentifier"])


def prime(case: PromptCase) -> None:
    record_bundle(case, "old")
    if case.browser.info["CFBundleShortVersionString"] != "0.3.7":
        raise BrowserError("Expected 0.3.7 before replacing the app")
    page = "old-alert"
    case.browser.open(f"/notifications.html?name={page}", page)
    case.click_page(page, "alert")
    case.browser.open("/plain.html?name=old-other", "old-other")
    arrived = wait_for_first_alert(case, ALERT_TITLE)
    case.shoot("old-helper")
    if not arrived or arrived[0] != "helper":
        system_log(case, "old-no-question")
        raise BrowserError("Old helper did not request permission")
    answer_question(case, str(arrived[1]))
    # 0.3.7 can lose the request that triggered permission (#4440).
    shown = wait_until(lambda: banner(case, ALERT_TITLE), 12, 0.3)
    if not shown:
        page = "old-confirm"
        case.browser.open(f"/notifications.html?name={page}", page)
        case.click_page(page, "alert")
        case.browser.open("/plain.html?name=old-confirm-other", "old-confirm-other")
        shown = wait_until(lambda: banner(case, ALERT_TITLE), 25, 0.3)
    case.shoot("old-alert-visible")
    system_log(case, "old", minutes=2)
    case.save("old-ncprefs.json", inspect_ncprefs())
    if not case.check("old helper delivered a visible alert after Allow", shown, page):
        raise BrowserError("Missing old alert")
    close_alerts(case)
    case.browser.give_keyboard_back()


def run(browser: Browser, evidence: Evidence) -> None:
    run_prompt_cases(browser, evidence, {"notification control": control, "old permission": allow})
    prime(PromptCase(browser, evidence, "old helper"))
    swap_to_candidate(browser)
    browser.stderr_log = evidence.path("candidate", "shaar-stderr.log")
    browser.launch()
    time.sleep(2)

    def first(case: PromptCase) -> None:
        record_bundle(case, "candidate")
        case.shoot("candidate-start")
        case.save("candidate-ncprefs.json", inspect_ncprefs())
        notify(case, "new-alert", "alert", ALERT_TITLE, "note-show", ("new-alert", "note-click"),
               permission_retained=True)

    run_prompt_cases(browser, evidence, {"first persistent alert": first,
                                         "persistent alert stays after 60s": logged_persistence})
