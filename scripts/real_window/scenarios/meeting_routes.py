# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Test the same shipping app with two route preferences in disposable profiles."""

from __future__ import annotations

import json
import os
import time

from agent_tool import SETTING
from browser import Browser
from desktop import wait_until
from evidence import Evidence
from scenarios.dialogs import PromptCase
from scenarios.local_program import (ProgramHandler, _find_text_with, _submit_console, open_console, open_public_page)
from scenarios.meeting_comparison import Candidate, measure, rounds
from site_server import Site


def policy(browser: Browser, value: str) -> Candidate:
    browser.bring_to_front()
    if not browser.quit():
        raise RuntimeError("Could not close the test profile")
    profiles = browser.data_directories()[0] / "Chromium"
    changed = 0
    for path in profiles.rglob("Preferences"):
        settings = json.loads(path.read_text())
        if "profile" not in settings:
            continue
        settings.setdefault("webrtc", {})["ip_handling_policy"] = value
        path.write_text(json.dumps(settings))
        changed += 1
    if not changed:
        raise RuntimeError("No test profile available")
    browser.launch()
    return Candidate(browser)


def prompt(client: Candidate, evidence: Evidence, origin: str) -> dict:
    case = PromptCase(client.browser, evidence, "meeting_routes")
    open_public_page(case, "https://example.com")
    mode = open_console(case)
    script = """(() => {
        const start = performance.now();
        fetch('%s/greeting').then(r => r.ok, () => false).then(ok => {
            document.body.innerText = 'MEET'+'TIME:'+JSON.stringify({ok, ms: performance.now() - start});
        });
    })()""" % origin

    def answer() -> dict:
        text = wait_until(lambda: _find_text_with(case, "MEETTIME:"), 12)
        return json.loads(text.split("MEETTIME:", 1)[1]) if text else {"error": "no reply"}

    start = _submit_console(case, mode, script)
    if not wait_until(case.sheet, 12):
        return {"error": "no sheet after twelve seconds"}
    shown = time.monotonic()
    case.shoot("question")
    time.sleep(0.6)
    clicked = case.press("Allow")
    result = answer()
    result.update(sheetObservedMs=(shown - start) * 1000, clickMs=(clicked - start) * 1000)
    _submit_console(case, mode, script.replace("MEET", "NEXT"))
    text = wait_until(lambda: _find_text_with(case, "NEXTTIME:"), 12)
    result["repeat"] = json.loads(text.split("NEXTTIME:", 1)[1]) if text else {"error": "no reply"}
    return result


def device_question(client: Candidate, evidence: Evidence, label: str) -> dict:
    case = PromptCase(client.browser, evidence, "meeting_routes")
    client.go(client.browser.site.origin + "/meeting.html?mode=" + label)
    client.click()
    start = time.monotonic()
    sheet = wait_until(case.sheet, 5)
    elapsed = (time.monotonic() - start) * 1000
    if sheet:
        case.shoot("media-" + label)
        time.sleep(0.65)
        case.press("Not now")
        case.gone()
    result = client.read("answer")
    result.update(shown=bool(sheet), observationMs=elapsed)
    return result


def run(browser: Browser, evidence: Evidence) -> None:
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise RuntimeError("Only run on a disposable desktop")
    client = Candidate(browser)
    for label in ("combined", "camera", "microphone"):
        measure(evidence, label, lambda: device_question(client, evidence, label))
    with Site(handler=ProgramHandler) as program:
        try:
            measure(evidence, "program", lambda: prompt(client, evidence, program.origin))
        finally:
            program.shutdown()
    browser.start_clean()
    for name, value in [("Standard", "default"), ("Public", "default_public_interface_only")]:
        client = policy(browser, value)
        rounds(browser, evidence, [(name, client)])
