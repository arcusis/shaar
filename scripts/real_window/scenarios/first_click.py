# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Whether the first click in the first-run window works, and who lost it if it does not."""

from __future__ import annotations

import contextlib
import json
from pathlib import Path
import subprocess
import time

from browser import Browser
from desktop import center, wait_until
from evidence import Evidence
import observer


CASE = "first click"
# The first start is cold because nothing ran before it on this machine.
CONDITIONS = ("cold", "busy", "early", "purged", "busy", "early", "purged", "busy")
OWN_LAUNCH = True


@contextlib.contextmanager
def load(condition: str):
    """A slow machine: no cached files, and for `busy` also no free processor."""
    workers = []
    if condition in ("busy", "purged"):
        subprocess.run(["sudo", "-n", "purge"], check=False)
    if condition == "busy":
        workers = [subprocess.Popen(["yes"], stdout=subprocess.DEVNULL) for _ in range(6)]
    try:
        yield
    finally:
        for worker in workers:
            worker.terminate()
            worker.wait(10)


@contextlib.contextmanager
def mouse_log(helper: Path, output: Path):
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("w") as lines:
        logger = subprocess.Popen([helper], stdout=lines)
        try:
            wait_until(lambda: output.stat().st_size > 0, 10)
            yield
        finally:
            logger.terminate()
            logger.wait(10)


def click_once(browser: Browser, evidence: Evidence, name: str, condition: str) -> None:
    browser.environment = observer.environment(
        browser.desktop.helper.parent / "app_observer.dylib", evidence.path(CASE, f"{name}-app.jsonl"))
    browser.launch(settle=0 if condition == "early" else 2)
    browser.desktop.screenshot(evidence.path(CASE, f"{name}-before.png"))
    button = wait_until(lambda: browser.element("Skip Setup"), 10)
    state = {"frontmost": browser.desktop.session()["frontmost"], "button": button,
             "windows": browser.desktop.windows(browser.pid), "time": time.time()}
    browser.desktop.click(*center(button["frame"]))
    closed = bool(wait_until(lambda: not browser.element("Skip Setup"), 5))
    if not closed:
        browser.desktop.screenshot(evidence.path(CASE, f"{name}-ignored.png"))
        evidence.save(CASE, f"{name}-tree.json", browser.desktop.tree(browser.pid))
    evidence.save(CASE, f"{name}-state.json", state)
    evidence.check(CASE, f"the first click closes setup ({name})", closed, json.dumps(button.get("frame")))
    if not closed:
        browser.skip_first_run()


def run(browser: Browser, evidence: Evidence) -> None:
    tools = browser.desktop.helper.parent
    logger = tools / "mouse_log"
    subprocess.run(["swiftc", "-O", "-swift-version", "5", "-o", logger,
                    Path(__file__).parents[1] / "mouse_log.swift"], check=True)
    observer.build(tools)
    try:
        for number, condition in enumerate(CONDITIONS, 1):
            name = f"{number}-{condition}"
            browser.reset_profile()
            with mouse_log(logger, evidence.path(CASE, f"{name}-mouse.jsonl")), load(condition):
                click_once(browser, evidence, name, condition)
            time.sleep(1)
            browser.quit()
    finally:
        browser.environment = {}
