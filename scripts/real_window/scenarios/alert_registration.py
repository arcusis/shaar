# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.


"""Compare helper registration, relaunch and elapsed time on independent signed installations."""

import os
import subprocess
import time

from browser import Browser, BrowserError
from desktop import require_hosted_runner
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases
from scenarios.notifications import (
    ALERT_TITLE, OUTCOME_HELPER_FALLBACK, allow, control, notify, restart, system_log,
)
from scenarios.notifications_60s_proof import normal_banner_auto_dismisses, persistent_alert_stays_60s

LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"


def register(case: PromptCase) -> None:
    helpers = case.browser.app / "Contents/Frameworks/Chromium Framework.framework/Versions/Current/Helpers"
    app = (helpers / "Shaar Helper (Aperitif Alerts).app").resolve(strict=True)
    result = subprocess.run([LSREGISTER, "-f", str(app)], capture_output=True, text=True, timeout=30)
    case.check("lsregister accepted the helper", result.returncode == 0,
               {"path": str(app), "code": result.returncode, "stdout": result.stdout, "stderr": result.stderr})
    result.check_returncode()


def run(browser: Browser, evidence: Evidence) -> None:
    require_hosted_runner()
    arm = os.environ["ALERT_ARM"]
    if arm not in ("registered", "restart", "wait"):
        raise BrowserError("Missing alert experiment arm")
    outcomes: list[str] = []
    started = time.monotonic()

    def attempt(case: PromptCase, page: str) -> None:
        case.save("attempt.json", {"arm": arm, "pid": browser.pid, "elapsed": time.monotonic() - started})
        notify(case, page, "alert", ALERT_TITLE, "note-show", (page, "note-click"), outcomes)

    def first(case: PromptCase) -> None:
        if arm == "registered":
            register(case)
        attempt(case, "first-alert")

    def retry(case: PromptCase) -> None:
        if outcomes != [OUTCOME_HELPER_FALLBACK]:
            return
        if arm == "restart":
            browser.bring_to_front()
            restart(case)
        elif arm == "wait":
            time.sleep(180)
        attempt(case, "retry-alert")

    def persistence(case: PromptCase) -> None:
        try:
            persistent_alert_stays_60s(case)
        finally:
            system_log(case, "persistence", minutes=3)

    run_prompt_cases(browser, evidence, {
        "notification control": control,
        "notification permission": allow,
        "normal banner auto-dismisses": normal_banner_auto_dismisses,
        "first persistent alert": first,
        "retry on fallback": retry,
        "persistent alert stays after 60s": persistence,
    })
