# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Open 500 cross-origin sign-in windows in a row without clicking in any of them (#4476)."""

import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.signin_popups import SignInCase
from steps import run_cases


ROUNDS = 500


def repeat_sign_in(case: SignInCase) -> None:
    opener, popup = "signin-opener", "signin-popup"
    case.open_page(opener)
    rounds = []
    try:
        for number in range(1, ROUNDS + 1):
            started = case.browser.click_page(opener, "open-signin")
            ready = case.site.wait(popup, "popup-ready", since=started, timeout=15)
            if not ready or ready["data"]["origin"] != case.site.other_origin:
                raise BrowserError(f"No cross-origin sign-in page in round {number}")
            time.sleep(1)
            window = case.popup()
            if not window or not case.browser.window_is_front(window["id"]):
                raise BrowserError(f"No sign-in window in front in round {number}")
            state = case.site.state(popup) or {}
            code = f"test-{number}"
            typed = case.typed(popup, "code-input", code)
            result = {"round": number, "focused": state.get("focused"),
                      "field": state.get("focus"), "typed": typed}
            rounds.append(result)
            if not (result["focused"] and result["field"] == "code" and typed):
                case.look(f"missed-{number}")
                case.check(f"sign-in window {number} takes typing without a click", False, result)
                return
            case.desktop.key("w", "cmd")
            if not wait_until(lambda: not case.popup(), 10):
                raise BrowserError(f"The sign-in window stayed open in round {number}")
    finally:
        case.save("sign-in-rounds.json", rounds)
    case.check(f"all {ROUNDS} sign-in windows take typing without a click", len(rounds) == ROUNDS, len(rounds))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"repeated sign-in": repeat_sign_in}, SignInCase)
