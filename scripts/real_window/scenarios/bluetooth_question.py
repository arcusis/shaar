# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page that only asks what the Mac can do must not make macOS ask for Bluetooth (#3983).

The issue names no call for certain. It suspects the checks for passkeys and security keys, so one
case makes those and one asks for Bluetooth itself. In 0.3.4 macOS must ask in at least one of them,
or this scenario proves nothing. The page in the issue is a public site, so it is not opened here.
"""

from __future__ import annotations

from collections.abc import Callable
import subprocess
import time

from browser import Browser
from desktop import require_hosted_runner, wait_until
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases
from scenarios.payments import asked_for_bluetooth
from scenarios.permissions import classify_unexpected_prompts, visible_prompt_texts


NAME = "macOS does not ask for Bluetooth while the page loads"
QUESTION_SECONDS = 15


def forget_the_answer(browser: Browser) -> bool:
    """macOS asks once per app. Gives whether it would ask this app again now."""
    require_hosted_runner()
    app = browser.info["CFBundleIdentifier"]
    subprocess.run(["tccutil", "reset", "BluetoothAlways", app], capture_output=True)
    return app not in asked_for_bluetooth()


def bluetooth_questions(case: PromptCase) -> list[str]:
    return classify_unexpected_prompts(visible_prompt_texts(case))["bluetooth"]


def page_that_asks(kind: str) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        case.browser.stop()
        forgotten = forget_the_answer(case.browser)
        case.browser.start_clean()
        if not forgotten:
            case.not_tested(NAME, "macOS kept an earlier answer for this app")
            return
        page = f"looks-for-{kind}"
        started = time.monotonic()
        case.open(f"{case.site.origin}/bluetooth.html?name={page}&ask={kind}", page)
        asked = wait_until(lambda: bluetooth_questions(case), QUESTION_SECONDS, 0.5)
        case.shoot("after-loading")
        case.check(NAME, not asked, asked)
        case.refuse_system_prompts()
        report = case.site.wait(page, "answers", since=started, timeout=10)
        answers = report["data"] if report else []
        case.check("control: the page got every answer",
                   answers and all(item["status"] == "fulfilled" for item in answers), answers)
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    run_prompt_cases(browser, evidence, {f"page that asks about {kind}": page_that_asks(kind)
                                         for kind in ("bluetooth", "passkeys")})
