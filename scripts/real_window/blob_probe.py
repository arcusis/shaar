# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Disposable hosted Macs only. No scripting or wake-ups of the WebKit view."""

import json
import os
import subprocess
import sys
import time

from browser import BrowserError
from desktop import center, wait_until
from page_engine import WEBKIT, open_ordinary, open_player, shown_engine, with_player_site
from site_server import Handler
from steps import Case, run_cases
from tabs import rows

# A separate process owns the entire pause, even if the HTTP client or the test goes away.
PAUSE = """
import os, signal, subprocess, sys, time
pid = int(sys.argv[1])
if pid <= 1:
    raise ValueError(pid)
try:
    os.kill(pid, signal.SIGSTOP)
    state = subprocess.check_output(["ps", "-p", str(pid), "-o", "state="], text=True).strip()
    print(time.time(), state, flush=True)
    time.sleep(8)
finally:
    os.kill(pid, signal.SIGCONT)
    print(time.time(), flush=True)
"""


def install(case: Case, armed: dict) -> None:
    class ClickHandler(Handler):
        def do_POST(self):
            if not self.path.startswith("/clicked/"):
                return super().do_POST()
            data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            handle = armed.pop(self.path, None)
            if not handle:
                self.send_error(409)
                return
            self.server.receive(data)
            handle()
            self.respond(b"")

    case.site.RequestHandlerClass = ClickHandler


def visible(case, page):
    return case.site.state(page, timeout=1) or {}


def attempt(case, armed, away, command, delayed):
    page = ("away" if away else "front") + ("-cmd" if command else "-plain") + ("-8" if delayed else "-0")
    other = "other-" + page
    if away:
        open_ordinary(case, other)
    open_player(case, page, "blob-probe.html")
    if shown_engine(case, page) != WEBKIT:
        raise BrowserError("The source is not visible in WebKit")
    position = center(case.browser.box(page, "link"))
    pid = case.browser.pid
    if pid <= 1 or case.browser.pids() != [pid] or case.desktop.session()["frontmostPID"] != pid:
        raise BrowserError("Expected one foreground Shaar process")
    print(f"{page}: Shaar PID {pid}", flush=True)
    before = rows(case.browser)
    info = {"pid": pid, "tabs": len(before), "command": command, "delay": delayed}
    children = []

    def handle():
        if away:
            info["switch"] = time.time()
            case.desktop.key("[", "cmd+shift")
            info["awayBeforeResponse"] = wait_until(lambda: visible(case, other).get("hidden") is False, 3)
        if delayed:
            child = subprocess.Popen([sys.executable, "-c", PAUSE, str(pid)], stdout=subprocess.PIPE, text=True)
            children.append(child)
            first = child.stdout.readline().split()
            info.update(stopped=float(first[0]), state=first[1])
        info["response"] = time.time()

    armed["/clicked/" + page] = handle
    case.desktop.click_with(*position, "cmd" if command else "")
    pressed = case.site.wait(page, "pressed", timeout=4)
    if not pressed or not wait_until(lambda: "response" in info, 7):
        case.not_tested(page, {"click": pressed, "timing": info})
        return False
    if children:
        child = children[0]
        info["resumed"] = float(child.stdout.readline())
        info["duration"] = info["resumed"] - info["stopped"]
        child.wait()
    if away:
        time.sleep(max(0, info["response"] + 15 - time.time()))
        info["otherVisible"] = visible(case, other).get("hidden") is False
        info["return"] = time.time()
        case.desktop.key("]", "cmd+shift")
    loaded = case.site.wait(page, "blob-load", timeout=15)
    if loaded:
        info["clickToLoad"] = round(loaded["at"] - pressed["at"], 3)
    if away and loaded:
        wait_until(lambda: any(not e["data"]["hidden"] for e in case.site.events(page, "blob-visibility")), 3)
    time.sleep(1)
    events = [e for e in case.site.events(page) if e["event"] in
              ("pressed", "released", "visibilitychange", "pagehide", "blob-load", "blob-visibility")]
    info["events"] = events
    case.save(page + ".json", info)
    title = "Result " + page
    labels = [r.get("label", "") for r in rows(case.browser)]
    case.look(page)
    source = pressed["data"]
    released = next((e for e in events if e["event"] == "released"), None)
    hidden = [e["at"] for e in events if e["at"] >= pressed["at"] and
              (e["event"] == "visibilitychange" and e["state"]["hidden"] or
               e["event"] in ("released", "blob-visibility", "blob-load") and e["data"]["hidden"])]
    detail = {k: v for k, v in info.items() if k != "events"}
    detail.update(labels=labels, hidden=hidden, source=source, loaded=loaded and loaded["data"])
    detail["released"] = released and released["at"]
    valid = source == {"trusted": True, "command": command, "hidden": False, "engine": WEBKIT}
    if delayed:
        valid = valid and "T" in info["state"] and info["duration"] >= 7.9
        if loaded:
            valid = valid and info["clickToLoad"] >= 7.9
    if away:
        valid = valid and info["otherVisible"] and bool(hidden) and min(hidden) < info["return"]
    else:
        valid = valid and not hidden
    if not valid or not released or released["data"]["status"] != 200:
        case.not_tested(page, detail)
        return False
    shown = loaded and loaded["data"]["protocol"] == "blob:" and loaded["data"]["title"] == title
    visible_result = any(e["event"] in ("blob-load", "blob-visibility") and not e["data"]["hidden"] for e in events)
    return case.check(page, shown and visible_result and any(title in label for label in labels) and len(labels) == len(before), detail)


def run_matrix(browser, evidence, away):
    if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_OS") != "macOS":
        raise BrowserError("Hosted macOS runners only")

    def probe(case):
        armed = {}
        install(case, armed)
        for delayed in (False, True):
            for command in (False, True):
                if not attempt(case, armed, away, command, delayed) and not away:
                    return

    run_cases(browser, evidence, {"away" if away else "front": with_player_site(probe)})
