# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Temporary: what Google Chrome does with the same pages on the same runner."""

from pathlib import Path
import subprocess
import tempfile
import time

from browser import Browser
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_cases
from scenarios.payments import WalletHandler
from scenarios.permissions import system_prompts


def probe(page: str, button: str):
    def action(case: PromptCase) -> None:
        browser = case.browser
        name = f"chrome-{button}"
        data = tempfile.mkdtemp()
        print(f"      note  start {case.case}", flush=True)
        subprocess.Popen([browser.app / "Contents/MacOS/Google Chrome", f"--user-data-dir={data}", "--no-first-run",
                          "--no-default-browser-check", f"{case.site.origin}/{page}?name={name}"],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        case.site.wait(name, "load", timeout=30)
        browser.pid = wait_until(browser.running, 20)
        time.sleep(4)
        case.shoot("loaded")
        case.click_page(name, button)
        for step in range(8):
            time.sleep(1.5)
            case.shoot(f"step-{step}")
            print("prompts", [item["owner"] for item in system_prompts(case)], flush=True)
            nodes = [node for node in walk(case.desktop.tree(browser.pid)) if node.get("role") == "AXButton"]
            allow = next((node for node in nodes if "frame" in node and {"Allow while visiting the site", "Allow"}
                          & {node.get("title"), node.get("label")}), None)
            if step == 2 and allow:
                case.desktop.click(*center(allow["frame"]))
        case.evidence.save(case.case, "requests.json", WalletHandler.requests)
        case.refuse_system_prompts()
        case.desktop.key("q", "cmd")
        time.sleep(3)
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    chrome = Browser(Path("/Applications/Google Chrome.app"), browser.desktop, browser.site)
    browser.site.RequestHandlerClass = WalletHandler
    run_cases(chrome, evidence, {
        "chrome microphone": probe("permissions.html", "microphone"),
        "chrome location": probe("permissions.html", "geolocation"),
        "chrome notifications": probe("notifications.html", "ask"),
        "chrome wallet": probe("payments.html", "test-wallet"),
    })
