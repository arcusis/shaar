# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Disposable hosted Macs only. No scripting or wake-ups of the WebKit view."""

from datetime import datetime
import json
import re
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


def trace(case, page, pid, start, click, end):
    """Preserve WebKit diagnostics for this app only. Strip URLs before writing."""
    predicate = (f'processID == {pid} AND subsystem BEGINSWITH "com.apple.WebKit" AND '
                 '(category == "Loading" OR category == "ProcessSuspension")')
    stamp = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(start))
    result = subprocess.run(["/usr/bin/log", "show", "--start", stamp, "--style", "compact",
                             "--info", "--debug", "--predicate", predicate],
                            capture_output=True, text=True, errors="replace", timeout=45)
    lines = re.sub(r'(?:blob:|https?://|file:)[^\s]+', '<url>', result.stdout + result.stderr)
    case.path(page + "-webkit.txt").write_text(lines)
    source = None
    suspended = []
    decisions = []
    for line in lines.splitlines():
        clock = re.match(r'(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+)', line)
        process = re.search(r'\bPID=(\d+)', line)
        if not clock or not process:
            continue
        at = datetime.strptime(clock[1], "%Y-%m-%d %H:%M:%S.%f").timestamp()
        proxy = re.search(r'pageProxyID=(\d+)', line)
        if start <= at < click and proxy and "didCommitLoadForFrame" in line:
            source = (proxy[1], process[1])
        if not source or at < click or at > end or process[1] != source[1]:
            continue
        if "didChangeThrottleState(Suspended)" in line:
            suspended.append(at)
        if proxy and proxy[1] == source[0] and "receivedNavigationActionPolicyDecision" in line:
            decisions.append(at)
    return {"source": source, "suspended": suspended, "decisions": decisions, "logStatus": result.returncode}


def modifier_control(case):
    """Measure the flags-only click on an ordinary field, without navigation or a process stop."""
    page = "modifier-control"
    open_player(case, page)
    position = center(case.browser.box(page, "field"))
    case.desktop.assert_no_modifiers("before unpaused flags-only control")
    before = case.desktop.modifiers()
    case.desktop.click_with(*position, "cmd")
    try:
        initial = case.desktop.modifiers()
        time.sleep(1)
        later = case.desktop.modifiers()
    finally:
        # Clear flags on the HID event source without sending a key or another click.
        case.desktop.move(*position)
    case.desktop.assert_no_modifiers("after unmodified move in control")
    seen = case.site.wait(page, "click", timeout=3)
    case.check("unpaused flags-only control delivered to field", seen and seen["data"]["trusted"],
               {"before": before, "after": initial, "oneSecond": later, "cleared": case.desktop.modifiers()})


def attempt(case, armed, away, command, delayed):
    hold = delayed == "server"
    page = ("away" if away else "front") + ("-cmd" if command else "-plain") + ("-http" if hold else "-8" if delayed else "-0")
    other = "other-" + page
    if away:
        open_ordinary(case, other)
    start = time.time()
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
        if hold:
            info["held"] = time.time()
            time.sleep(10)
        elif delayed:
            child = subprocess.Popen([sys.executable, "-c", PAUSE, str(pid)], stdout=subprocess.PIPE, text=True)
            children.append(child)
            first = child.stdout.readline().split()
            info.update(stopped=float(first[0]), state=first[1])
        info["response"] = time.time()

    armed["/clicked/" + page] = handle
    case.desktop.assert_no_modifiers("before " + page)
    if command:
        case.desktop.command_click(*position)
    else:
        case.desktop.click_with(*position)
    info["afterClick"] = case.desktop.modifiers()
    pressed = case.site.wait(page, "pressed", timeout=4)
    if not pressed or not wait_until(lambda: "response" in info, 18):
        case.not_tested(page, {"click": pressed, "timing": info})
        return False
    if children:
        child = children[0]
        info["resumed"] = float(child.stdout.readline())
        info["duration"] = info["resumed"] - info["stopped"]
        child.wait()
    info["afterResponse"] = case.desktop.modifiers()
    case.desktop.assert_no_modifiers("after response or resume " + page)
    if away:
        back = info["switch"] + 20 if hold else info["response"] + 15
        time.sleep(max(0, back - time.time()))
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
    if away:
        info["trace"] = trace(case, page, pid, start, pressed["at"], info["return"])
    case.save(page + ".json", info)
    title = "Result " + page
    labels = [r.get("label", "") for r in rows(case.browser)]
    case.look(page)
    info["finalModifiers"] = case.desktop.modifiers()
    case.desktop.assert_no_modifiers("after " + page)
    source = pressed["data"]
    released = next((e for e in events if e["event"] == "released"), None)
    hidden = [e["at"] for e in events if e["at"] >= pressed["at"] and
              (e["event"] == "visibilitychange" and e["state"]["hidden"] or
               e["event"] in ("released", "blob-visibility", "blob-load") and e["data"]["hidden"])]
    detail = {k: v for k, v in info.items() if k != "events"}
    detail.update(labels=labels, hidden=hidden, source=source, loaded=loaded and loaded["data"])
    detail["released"] = released and released["at"]
    valid = source == {"trusted": True, "command": command, "hidden": False, "engine": WEBKIT}
    if hold:
        valid = valid and info["response"] - info["held"] >= 9.9
    elif delayed:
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
    arrived = shown and visible_result and any(title in label for label in labels) and len(labels) == len(before)
    if away and arrived:
        record = info["trace"]
        limit = min(record["decisions"], default=info["return"])
        if not any(at < limit for at in record["suspended"]):
            case.not_tested(page, {"reason": "suspension before policy decision not reached", **detail})
            return False
    return case.check(page, arrived, detail)


def run_matrix(browser, evidence, away):
    if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_OS") != "macOS":
        raise BrowserError("Hosted macOS runners only")

    def probe(case):
        armed = {}
        install(case, armed)
        if not away:
            modifier_control(case)
        for delayed in ((False, True, "server") if away else (False, True)):
            for command in (False, True):
                case.desktop.assert_no_modifiers("before opening source")
                try:
                    if not attempt(case, armed, away, command, delayed) and not away:
                        return
                finally:
                    case.desktop.assert_no_modifiers("after individual link case")

    run_cases(browser, evidence, {"away" if away else "front": with_player_site(probe)})
