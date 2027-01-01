# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.


"""Keep Find through same-document navigation. Close it when the page actually reloads."""

from threading import Event
import time

from browser import Browser
from evidence import Evidence
from scenarios.panel_typing import FIND
from site_server import Handler
from steps import Case, run_cases


def navigation(case: Case, name: str, ready: Event) -> None:

    try:
        case.browser.open("/find-state.html?name=" + name, name, "l")
        case.desktop.key("f", "cmd")
        case.browser.control(FIND)
        case.desktop.key("a", "cmd")
        case.desktop.type("blue")
        before = case.browser.element(FIND) or {}
        case.check("Find has the first letters and the keyboard", holds(before, "blue"), before)
        start = time.monotonic()
        ready.set()
        event = "reloaded" if name == "reload" else "changed"
        changed = case.site.wait(name, event, since=start)
        if not case.check("the page confirms navigation", changed, changed):
            return
        time.sleep(0.5)
        case.look("after-navigation")
        if name == "reload":
            case.check("reloading the same URL closes Find", not case.browser.element(FIND))
            return
        data = changed["data"]
        case.check("the URL changed", data["before"] != data["url"], data)
        after = case.browser.element(FIND) or {}
        case.check("Find keeps the text and the keyboard", holds(after, "blue"), after)
        start = time.monotonic()
        case.desktop.type("berry")
        final = case.browser.element(FIND) or {}
        case.check("the next letters reach Find", holds(final, "blueberry"), final)
        time.sleep(0.3)
        keys = [item["data"]["key"] for item in case.site.events(name, "keydown", since=start)]
        case.check("the page receives none of the next letters", not keys, keys)
        case.look("after-typing")
    finally:
        ready.set()
        case.desktop.key("escape")


def holds(field: dict, expected: str) -> bool:
    return field.get("focused") is True and field.get("value") == expected


def run(browser: Browser, evidence: Evidence) -> None:
    names = ["pushState-query", "pushState-path", "replaceState-query", "replaceState-path", "reload"]
    gates = {name: Event() for name in names}

    class OnRequest(Handler):
        def do_GET(self) -> None:
            if self.path.startswith("/change?"):
                self.respond(b"go" if gates[self.query()["name"]].wait(30) else b"stop")
            else:
                super().do_GET()

    browser.site.RequestHandlerClass = OnRequest
    try:
        run_cases(browser, evidence, {name: lambda case, name=name: navigation(case, name, gates[name])
                                      for name in names})
    finally:
        browser.site.RequestHandlerClass = Handler
