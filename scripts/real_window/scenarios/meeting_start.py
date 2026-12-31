# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Observe a signed-out page in native Developer Tools from before navigation."""

from __future__ import annotations

import re
import time

from browser import Browser
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase
from scenarios.local_program import open_devtools_console
from scenarios.meeting_comparison import PUBLIC


NAME = "meeting_start"
INTEREST = re.compile(
    r"error|failed|exception|denied|warning|violation|not allowed|unhandled|rejection|service.?worker|"
    r"manifest:|auth_cache|ExpLoader|request[s]?\b|transferred|DOMContentLoaded|\b[45]\d\d\b|net::", re.I)
URL = re.compile(r"https?://([^/?#\s]+)\S+")


def observe(browser: Browser, seconds: float) -> list[dict]:
    start = time.monotonic()
    seen = set()
    entries = []
    while time.monotonic() - start < seconds:
        for node in walk(browser.desktop.tree(browser.pid)):
            for key in ("value", "title", "label"):
                value = node.get(key)
                if not isinstance(value, str) or not INTEREST.search(value):
                    continue
                message = URL.sub(r"\1", value)
                message = re.sub(r"\?\S+|[\w.-]{20,}", "[redacted]", message)[:260]
                if message in seen:
                    continue
                seen.add(message)
                entries.append({"seconds": round(time.monotonic() - start, 2), "message": message})
        time.sleep(0.35)
    return entries


def panel(browser: Browser, title: str) -> bool:
    tab = wait_until(lambda: browser.element(title), 5)
    if not tab:
        return False
    browser.desktop.click(*center(tab["frame"]))
    time.sleep(0.5)
    return True


def run(browser: Browser, evidence: Evidence) -> None:
    case = PromptCase(browser, evidence, NAME)
    browser.open("/plain.html?name=start", "start")
    open_devtools_console(case)
    opened = panel(browser, "Network")
    evidence.check(NAME, "network panel available before navigation", opened)
    if opened:
        preserve = browser.element("Preserve log")
        if preserve and str(preserve.get("value")) in ("0", "False"):
            browser.desktop.click(*center(preserve["frame"]))
        evidence.save(NAME, "preserve.json", {"value": (browser.element("Preserve log") or {}).get("value")})
    panel(browser, "Console")
    browser.enter_address(PUBLIC, "l")
    messages = observe(browser, 16)
    evidence.save(NAME, "console.json", messages)
    evidence.check(NAME, "console messages were observed", bool(messages))
    if panel(browser, "Network"):
        rows = observe(browser, 4)
        evidence.save(NAME, "network.json", rows)
        evidence.check(NAME, "network summary was observed",
                       any("requests" in item["message"] for item in rows))
    else:
        evidence.check(NAME, "network panel after navigation", False)
