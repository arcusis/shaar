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
from scenarios.local_program import ProgramHandler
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
    return Candidate(browser, browser.site.origin + "/meeting.html")


def prompt(client: Candidate, evidence: Evidence, origin: str, button: str) -> dict:
    case = PromptCase(client.browser, evidence, "meeting_routes")
    client.go("https://example.com/")
    script = """(() => {
        const start = performance.now();
        window.reply = fetch('%s/greeting').then(r => r.ok, () => false)
            .then(ok => ({ok, ms: performance.now() - start}));
        return true;
    })()""" % origin
    start = time.monotonic()
    client.value(script)
    if not wait_until(case.sheet, 12):
        return {"error": "no sheet after twelve seconds"}
    shown = time.monotonic()
    case.shoot("question")
    time.sleep(0.6)
    clicked = case.press(button)
    result = client.value("window.reply")
    result.update(sheetObservedMs=(shown - start) * 1000, clickMs=(clicked - start) * 1000)
    client.value(script)
    result["repeat"] = client.value("window.reply")
    return result


def run(browser: Browser, evidence: Evidence) -> None:
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise RuntimeError("Only run on a disposable desktop")
    browser.hidden_settings = (SETTING,)
    browser.start_clean()
    client = Candidate(browser, browser.site.origin + "/meeting.html")
    for label, constraints in [("combined", "{video:true,audio:true}"), ("camera", "{video:true}"),
                               ("microphone", "{audio:true}")]:
        measure(evidence, label, lambda: device_question(client, evidence, label, constraints))
    with Site(handler=ProgramHandler) as program:
        try:
            measure(evidence, "program", lambda: prompt(client, evidence, program.origin, "Allow"))
        finally:
            program.shutdown()
    browser.start_clean()
    for name, value in [("Standard", "default"), ("Public", "default_public_interface_only")]:
        client = policy(browser, value)
        rounds(browser, evidence, [(name, client)])


def device_question(client: Candidate, evidence: Evidence, label: str, constraint: str) -> dict:
    case = PromptCase(client.browser, evidence, "meeting_routes")
    client.go(client.browser.site.origin + "/meeting.html")
    client.value("""document.querySelector('button').onclick = () => {
        const start = performance.now();
        window.reply = navigator.mediaDevices.getUserMedia(%s)
            .then(stream => {
                stream.getTracks().forEach(track => track.stop());
                return {unexpectedGrant: true};
            }, error => ({answer: error.name, ms: performance.now() - start}));
    }; true""" % constraint)
    start = time.monotonic()
    client.click()
    sheet = wait_until(case.sheet, 8)
    elapsed = (time.monotonic() - start) * 1000
    if sheet:
        case.shoot("media-" + label)
        time.sleep(0.65)
        case.press("Not now")
        case.gone()
    result = client.value("window.reply")
    if result.get("unexpectedGrant"):
        result["error"] = "unexpected permission grant"
    result.update(shown=bool(sheet), observationMs=elapsed)
    return result
