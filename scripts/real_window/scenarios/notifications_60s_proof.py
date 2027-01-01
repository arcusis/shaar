# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Proof for #4663 / #4627: a persistent alert stays on screen after 60s, while a normal banner auto-dismisses."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import time

from alert_delivery import CLICK_CHECKS, DURATION, alert_evidence
from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases, texts
from scenarios.notifications import (
    ALERT_TITLE,
    allow,
    banner,
    check_shown_once,
    control,
    dismiss_tips_banners,
    keyboard_after_click,
    notify,
    system_log,
)

NORMAL_TITLE = "Real window page note"
PERSISTENT_WAIT_SECONDS = 60
NORMAL_DISMISS_TIMEOUT_SECONDS = 20


def normal_banner_auto_dismisses(case: PromptCase) -> None:
    """Sends a normal notification (no requireInteraction) and verifies it disappears by itself."""
    page = "normal-auto"
    case.browser.open(f"/notifications.html?name={page}", page)
    started = case.click_page(page, "from-page")
    case.browser.open("/plain.html?name=other", "other")
    behind = case.site.state(page, timeout=2)
    case.check("the sending tab is behind another one", behind is not None and behind["hidden"], behind)

    def wait_normal() -> dict | None:
        dismiss_tips_banners(case)
        return banner(case, NORMAL_TITLE)

    shown = wait_until(wait_normal, 15, 0.3)
    appeared_at = time.monotonic()
    case.shoot("normal-appeared")
    case.check("the normal banner appears on screen", shown, texts(shown) if shown else "no banner")
    if not shown:
        system_log(case, "normal-auto")
        raise BrowserError("Normal banner never appeared")

    gone = wait_until(lambda: banner(case, NORMAL_TITLE) is None, NORMAL_DISMISS_TIMEOUT_SECONDS, 0.5)
    elapsed = round(time.monotonic() - appeared_at, 1)
    case.shoot("normal-after-wait")
    case.check(
        "the normal banner goes away by itself",
        gone,
        {"dismissed_after_seconds": elapsed, "timeout_seconds": NORMAL_DISMISS_TIMEOUT_SECONDS},
    )
    check_shown_once(case, page, "note-show", started)
    system_log(case, "normal-auto")


def logged_persistence(case: PromptCase) -> None:
    try:
        persistent_alert_stays_60s(case)
    finally:
        system_log(case, "persistence", minutes=3)


def persistent_alert_stays_60s(case: PromptCase) -> None:
    """Sends a persistent alert (requireInteraction: true) and verifies it is still on screen after 60 seconds."""
    page = "alert-60s"
    case.browser.open(f"/notifications.html?name={page}", page)
    dismiss_tips_banners(case)
    if not wait_until(lambda: banner(case, ALERT_TITLE) is None, 5):
        raise BrowserError("The previous persistent alert is still visible")

    def observe_alert() -> tuple[dict | None, float, datetime]:
        shown = wait_until(lambda: banner(case, ALERT_TITLE), 30, 0.3)
        return shown, time.monotonic(), datetime.now()

    # The fixture sends eight seconds after the click. A temporary fallback can
    # disappear while the other tab opens. Only the main thread drives the UI.
    sent = datetime.now()
    started = case.click_page(page, "alert")
    with ThreadPoolExecutor(max_workers=1) as observer:
        observation = observer.submit(observe_alert)
        case.browser.open("/plain.html?name=other", "other")
        behind = case.site.state(page, timeout=2)
        case.check("the sending tab is behind another one", behind is not None and behind["hidden"], behind)
        shown, appeared_at, observed = observation.result()

    case.shoot("alert-appeared")
    case.check("the persistent alert appears on screen", shown, texts(shown) if shown else "no banner")
    if not shown:
        system_log(case, "alert-60s")
        check_shown_once(case, page, "note-show", started)
        raise BrowserError("No persistent alert observed on screen")

    rejected = alert_evidence(case, sent, observed)
    time.sleep(max(0, appeared_at + PERSISTENT_WAIT_SECONDS - time.monotonic()))
    waited = round(time.monotonic() - appeared_at, 1)
    still_shown = banner(case, ALERT_TITLE)
    case.shoot("alert-after-60s")
    if not still_shown and rejected:
        case.check("helper validation succeeded", False, rejected)
        count = check_shown_once(case, page, "note-show", started)
        if count != 1:
            case.check(DURATION, False, "The site did not receive exactly one delivery event")
            return
        for name in (DURATION, *CLICK_CHECKS):
            case.not_tested(name, {**rejected, "shown": count})
        return
    case.check(
        DURATION,
        still_shown,
        {"waited_seconds": waited, "texts": texts(still_shown) if still_shown else None},
    )
    if not still_shown:
        check_shown_once(case, page, "note-show", started)
        system_log(case, "alert-60s")
        return

    case.desktop.click(*center(still_shown["frame"]))
    clicked = case.site.wait(page, "note-click", since=started, timeout=8)
    time.sleep(1.5)
    case.shoot("alert-clicked")
    case.check("the site learns of the click", clicked)
    state = case.site.state(page, timeout=3)
    case.check("the click brings the sending tab to the front", state and not state["hidden"])
    check_shown_once(case, page, "note-show", started)
    keyboard = keyboard_after_click(case, page, ALERT_TITLE)
    case.check("the tab has the keyboard once the banner is gone", keyboard["banner gone"], keyboard)
    system_log(case, "alert-60s")


def run(browser: Browser, evidence: Evidence) -> None:
    def first_alert(case: PromptCase) -> None:
        notify(case, "first-alert", "alert", ALERT_TITLE, "note-show", ("first-alert", "note-click"))

    run_prompt_cases(browser, evidence, {
        "notification control": control,
        "notification permission": allow,
        "normal banner auto-dismisses": normal_banner_auto_dismisses,
        "first persistent alert": first_alert,
        "persistent alert stays after 60s": logged_persistence,
    })
