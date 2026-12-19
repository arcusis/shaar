# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The Bluetooth pages with the app's one early permission request left out.

It stands in for an engine that does not ask when it creates the Bluetooth adapter: no other part
of the app may make macOS ask while a page loads. It is not a test of the fixed engine.
"""

from __future__ import annotations

import bluetooth_calls
from browser import Browser
from evidence import Evidence
import observer
from scenarios import bluetooth_prompt


CASE = "bluetooth without the early request"
TURNS = 5


def run(browser: Browser, evidence: Evidence) -> None:
    browser.quit()
    log = evidence.path(CASE, "app-events.jsonl")
    library = observer.build(browser.desktop.helper.parent)
    browser.environment = observer.environment(library, log, SHAAR_HOLD_PAIRED_DEVICES="1")
    try:
        subject = bluetooth_calls.Subject(CASE, lambda: bluetooth_prompt.restart(browser), browser.enter_address)
        bluetooth_calls.check_page_loads(subject, browser.desktop, browser.site, evidence, TURNS)
        held = observer.events(log, "pairedDevices")
        evidence.check(CASE, "the early request was made and left out", any(item["held"] for item in held), held)
    finally:
        browser.quit()
        browser.environment = {}
