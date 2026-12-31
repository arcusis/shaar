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


def preserve_log(browser: Browser, evidence: Evidence) -> None:
    def checkbox():
        return next((node for node in walk(browser.desktop.tree(browser.pid))
                     if node.get("role") == "AXCheckBox" and node.get("frame")
                     and any("preserve log" in str(node.get(key, "")).lower()
                             for key in ("label", "title", "description", "help"))), None)

    before = checkbox()
    if before and str(before.get("value")) in ("0", "False"):
        browser.desktop.click(*center(before["frame"]))
        time.sleep(0.5)
    evidence.save(NAME, "preserve.json", {"before": (before or {}).get("value"),
                                         "after": (checkbox() or {}).get("value")})


def run(browser: Browser, evidence: Evidence) -> None:
    for title in ("Network", "Console"):
        if title == "Console":
            browser.start_clean()
        case = PromptCase(browser, evidence, NAME)
        browser.open("/plain.html?name=start", "start")
        open_devtools_console(case)
        opened = panel(browser, title)
        evidence.check(NAME, title + " available before navigation", opened)
        if not opened:
            continue
        if title == "Network":
            preserve_log(browser, evidence)
        browser.enter_address(PUBLIC, "l")
        rows = observe(browser, 18)
        evidence.save(NAME, title.lower() + ".json", rows)
        if title == "Network":
            evidence.check(NAME, "network summary was observed",
                           any(re.search(r"\d+ requests", item["message"]) for item in rows))
        else:
            evidence.check(NAME, "site console messages were observed",
                           any("ExpLoader" in item["message"] or "Manifest:" in item["message"] for item in rows))
