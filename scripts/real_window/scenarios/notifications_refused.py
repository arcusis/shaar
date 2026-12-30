# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What a website hears when macOS does not let Shaar show notifications: nobody answers macOS, or the user says no.

The user allows the site each time, so only macOS is against it. A site that hears yes would believe that its messages
arrive. macOS asks about an app only once, so this needs a Mac on which no other scenario has answered it.
"""

from __future__ import annotations

from browser import Browser, BrowserError
from desktop import wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases, texts
from scenarios.notifications import (alerts, answer_question, close_alerts, question_title, restart,
                                     start_notification_center, system_log)
from site_controls import click_entry, open_panel, shown_panel


APP = "Shaar"
BLOCKED = "macOS is blocking notifications from Shaar."
SETTINGS = "Open Notification Settings"
PATIENCE = 30  # So long the app waits for a yes of macOS.


def macos_asks(case: PromptCase, seconds: float) -> bool:
    return bool(wait_until(lambda: APP in map(question_title, alerts(case)), seconds, 0.5))


def allow_site(case: PromptCase, page: str) -> float:
    """The page asks and the user allows it. Gives the time of the click on the page."""
    case.open(f"{case.site.origin}/notifications.html?name={page}", page)
    started = case.click_page(page, "ask")
    case.expect_sheet(f"{page}-asked", "Allow notifications?")
    case.press("Allow")
    case.check(f"{page}: the sheet closes", case.gone())
    return started


def check_no_yes(case: PromptCase, page: str, started: float, seconds: float) -> None:
    heard = case.site.wait(page, "permission", since=started, timeout=seconds)
    case.look(f"{page}-heard")
    case.check(f"{page}: the site does not hear that it may send", heard and heard["data"]["permission"] != "granted",
               heard and {**heard["data"], "after seconds": round(heard["received"] - started, 1)})


def nobody_answers(case: PromptCase) -> None:
    case.browser.quit()
    start_notification_center(case)
    case.browser.launch()
    started = allow_site(case, "unanswered")
    case.check("control: macOS asks about the app", macos_asks(case, 10))
    early = case.site.wait("unanswered", "permission", since=started, timeout=PATIENCE / 2)
    case.check("unanswered: the site waits for macOS", not early, early and early["data"])
    case.check("an open question is not a refusal", not case.browser.element(BLOCKED))
    check_no_yes(case, "unanswered", started, PATIENCE)
    if not macos_asks(case, 1):
        system_log(case, "unanswered")
        raise BrowserError("The question of macOS is gone")


def clear_toolbar(case: PromptCase) -> None:
    """A Tips banner can cover Site Controls even while Shaar reports the button as enabled."""
    def banner_visible() -> bool:
        # Notification Center also owns the widgets behind the desktop.
        return any(item["owner"] == "Notification Center" and item["layer"] > 0 and item["alpha"] > 0
                   for item in case.desktop.windows())

    if banner_visible():
        case.shoot("banner-over-toolbar")
        close_alerts(case)
        if not wait_until(lambda: not banner_visible(), 5):
            raise BrowserError("Notification Center still covers the toolbar")
        case.browser.bring_to_front()


def user_says_no(case: PromptCase) -> None:
    if not macos_asks(case, 1):
        raise BrowserError("macOS does not ask any more")
    answer_question(case, APP, "Don\u2019t Allow")
    close_alerts(case)
    case.browser.give_keyboard_back()
    started = allow_site(case, "refused")
    case.check("Shaar explains the refusal and offers notification settings",
               wait_until(lambda: case.browser.element(BLOCKED) and case.browser.element(SETTINGS), 5))
    check_no_yes(case, "refused", started, PATIENCE + 5)
    restart(case)
    check_no_yes(case, "refused-after-restart", allow_site(case, "refused-after-restart"), PATIENCE + 5)
    case.check("macOS does not ask again", not macos_asks(case, 2))
    clear_toolbar(case)
    open_panel(case)
    target = ("site-permission-notifications"
              if any(node.get("identifier") == "site-permission-notifications" for node in walk(shown_panel(case)))
              else "Notifications")
    click_entry(case, target, "AXCheckBox", "AXSwitch")
    case.check("Site Controls explains why notifications from the allowed site cannot arrive",
               wait_until(lambda: {BLOCKED, SETTINGS}.issubset(texts(shown_panel(case))), 5))
    case.shoot("blocked-in-site-controls")
    case.desktop.key("escape")
    system_log(case, "refused", 3)


def refused_alerts_open_no_settings(case: PromptCase) -> None:
    case.open(f"{case.site.origin}/notifications.html?name=refused-alerts", "refused-alerts")
    case.click_page("refused-alerts", "alert")
    case.click_page("refused-alerts", "alert")
    opened_settings = wait_until(
        lambda: any(item["owner"] == "System Settings" for item in case.desktop.windows()), 10, 0.5)
    case.check("System Settings stays closed when a refused site sends alerts twice", not opened_settings)


def run(browser: Browser, evidence: Evidence) -> None:
    run_prompt_cases(browser, evidence, {
        "nobody answers macOS": nobody_answers,
        "the user says no to macOS": user_says_no,
        "refused site sending alerts does not open System Settings": refused_alerts_open_no_settings,
    })
