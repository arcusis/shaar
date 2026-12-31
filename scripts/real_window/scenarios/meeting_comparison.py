# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Compare browser features, a signed-out landing page and a synthetic call."""

from __future__ import annotations

import os
from pathlib import Path
import re
import tempfile
import time
from urllib.parse import urlsplit

from agent_tool import AgentTool, SETTING
from browser import Browser
from call_servers import CallServers
from evidence import Evidence
from meeting_control import standard_browser


NAME = "meeting_comparison"
PUBLIC = "https://teams.microsoft.com/"
TASKS = """new Promise(resolve => {
    const observer = new PerformanceObserver(list => {
        observer.disconnect();
        resolve({host: location.hostname, elapsed: performance.now(),
                 tasks: list.getEntries().map(item => [item.startTime, item.duration])});
    });
    observer.observe({type: 'longtask', buffered: true});
    setTimeout(() => { observer.disconnect(); resolve({host: location.hostname,
               elapsed: performance.now(), tasks: []}); }, 500);
})"""


class Candidate:
    """Agent-controlled tabs deliberately have different networking. Drive ordinary pages by hand."""

    def __init__(self, browser: Browser):
        self.browser = browser
        self.started = 0.0
        self.page = ""

    def go(self, url: str) -> None:
        self.browser.bring_to_front()
        self.started = time.monotonic()
        self.page = "probe" + str(time.monotonic_ns())
        separator = "&" if "?" in url else "?"
        self.browser.enter_address(url + separator + "name=" + self.page, "l")
        self.read("load")

    def read(self, event: str) -> dict:
        row = self.browser.site.wait(self.page, event, self.started, timeout=22)
        if not row:
            raise TimeoutError("Missing page event " + event)
        return row["data"]

    def click(self) -> None:
        self.browser.bring_to_front()
        self.browser.click_page(self.page, "join")

    def result(self) -> dict:
        return self.read("result")

    def popup(self) -> dict:
        self.click()
        return self.read("popup")


def ordinary_probe(client: Candidate, browser: Browser, evidence: Evidence) -> None:
    client.go(browser.site.other_origin + "/embedded-meeting.html")
    measure(evidence, "Shaar-seed", lambda: client.read("seed"))
    client.go(browser.site.origin + "/meeting.html?mode=checks")
    for event in ("effects", "capabilities", "renew"):
        measure(evidence, "Shaar-" + event, lambda: client.read(event))
    measure(evidence, "Shaar-popup", client.popup)


class PublicPage:
    """Read buffered entries only after the site has loaded in an ordinary tab."""

    def __init__(self, browser: Browser):
        browser.bring_to_front()
        browser.enter_address(PUBLIC)
        time.sleep(12)
        self.tool = AgentTool(browser)
        tab = next(row for row in self.tool.ask("tab", "list") if row["isSelected"])
        self.tab = tab["id"]

    def value(self, expression: str):
        return self.tool.value(self.tab, expression)

    def logs(self) -> tuple[list, list]:
        messages = self.tool.ask("console", "--tab", self.tab)["messages"]
        requests = self.tool.ask("network", "--tab", self.tab)["requests"]
        return messages, requests


def public_page(client) -> dict:
    if not isinstance(client, PublicPage):
        client.logs()
        client.go(PUBLIC)
        time.sleep(12)
    timing = client.value(TASKS)
    messages, requests = client.logs()
    failures = []
    for row in requests:
        if row.get("state") == "failed" or (row.get("status") or 0) >= 400:
            failures.append([urlsplit(row.get("url", "")).hostname, row.get("status"), row.get("state")])
    # Never store query strings, unique identifiers or redirect parameters.
    console = []
    for row in messages:
        text = re.sub(r"https?://[^\s]+", "[url]", row.get("text", ""))
        console.append([row.get("level"), re.sub(r"[\w.-]{20,}", "[id]", text[:240])])
    return {"timing": timing, "console": console, "requests": len(requests), "failed": failures}


def measure(evidence: Evidence, label: str, action) -> None:
    try:
        result = action()
        evidence.save(NAME, label + ".json", result)
        evidence.check(NAME, label, bool(result) and "error" not in result, result.get("error", ""))
    except Exception as error:
        evidence.check(NAME, label, False, type(error).__name__ + " " + str(error)[:160])


def call(client, url: str) -> dict:
    client.go(url)
    client.click()
    result = client.result()
    if not isinstance(result, dict) or "error" in result:
        return result or {"error": "no result"}
    route = result.get("pair", {})
    if not result.get("firstFrame") or not route.get("local"):
        result["error"] = "missing frame or selected pair"
    elif "&relay=" in url and (route["local"] != "relay" or route.get("protocol") != url.split("&relay=")[1]):
        result["error"] = "unexpected relay route"
    return result


def popup(client) -> dict:
    client.value("popupProbe()")
    client.click()
    return client.value("window.popupResult")


def probe(client, browser: Browser, evidence: Evidence, name: str) -> None:
    client.go(browser.site.other_origin + "/embedded-meeting.html")
    measure(evidence, name + "-seed", lambda: client.value("window.stored"))
    client.go(browser.site.origin + "/meeting.html")
    measure(evidence, name + "-effects", lambda: client.value("effects()"))
    measure(evidence, name + "-capabilities", lambda: client.value("capabilities()"))
    measure(evidence, name + "-renew", lambda: client.value("embedded()"))
    measure(evidence, name + "-popup", lambda: popup(client))
    measure(evidence, name + "-public", lambda: public_page(client))


def rounds(browser: Browser, evidence: Evidence, pair: list) -> None:
    for route in ("direct", "udp", "tcp"):
        for number in range(1, 6):
            for name, client in pair:
                with CallServers() as servers:
                    url = f"{browser.site.origin}/meeting.html?mode=call&port={servers.port}"
                    if route != "direct":
                        url += "&relay=" + route
                    label = f"{name}-{route}-{number}"
                    measure(evidence, label, lambda: call(client, url))
                    if route != "direct":
                        evidence.check(NAME, label + " relayed packets", servers.relayed > 0, servers.relayed)
            pair.reverse()


def compare(browser: Browser, evidence: Evidence, directory: Path) -> None:
    candidate = Candidate(browser)
    ordinary_probe(candidate, browser, evidence)
    with standard_browser(directory) as control:
        probe(control, browser, evidence, "Chrome")
        rounds(browser, evidence, [("Shaar", candidate), ("Chrome", control)])
    measure(evidence, "Shaar-public", lambda: public_page(PublicPage(browser)))


def run(browser: Browser, evidence: Evidence) -> None:
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise RuntimeError("Only run on a disposable desktop")
    browser.hidden_settings = (SETTING,)
    browser.start_clean()
    with tempfile.TemporaryDirectory() as directory:
        compare(browser, evidence, Path(directory))
