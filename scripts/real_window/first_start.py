#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The first start of a downloaded release: open the disk image, copy the app, start it and answer macOS.

Nothing on this Mac has started the app before. The disk image and the copy carry the mark of a download,
because macOS asks its question and looks for Apple's approval only then.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from browser import Browser, BrowserError
from crash_reports import CrashWatch
from desktop import Desktop, center, static_text, wait_until, walk
from evidence import Evidence, problems, write_report
from install_build import REQUIREMENT, designated_requirement, sha256
from signed_release import signed_config
from run import ROOT, require_screen
from scenarios.dialogs import PromptCase
from scenarios.permissions import ALL_ASKING, visible_prompt_texts
from scenarios.upgrade_retention import keychain_prompts
from site_server import Site
import toolchain


CASE = "first start of the download"
APP = Path("/Applications/Shaar.app")
QUARANTINE = "com.apple.quarantine"
# As Safari marks a download, and as Finder marks an app that a person has copied from it.
DOWNLOADED, COPIED = "0081", "0381"
QUESTION_SECONDS = 180  # macOS first reads the whole app.


def mark(path: Path, flags: str) -> None:
    value = f"{flags};{int(time.time()):08x};Safari;{str(uuid.uuid4()).upper()}"
    subprocess.run(["xattr", "-r", "-w", QUARANTINE, value, path], check=True)


def mount_point(images: dict, image: Path) -> Path | None:
    """Where macOS shows this disk image, from the output of `hdiutil info -plist`."""
    entities = [entity for item in images["images"] if Path(item["image-path"]).resolve() == image.resolve()
                for entity in item["system-entities"]]
    return next((Path(entity["mount-point"]) for entity in entities if "mount-point" in entity), None)


def mounted(image: Path) -> Path | None:
    listing = subprocess.run(["hdiutil", "info", "-plist"], check=True, capture_output=True).stdout
    return mount_point(plistlib.loads(listing), image)


def approved(evidence: Evidence, name: str, path: Path, *kind: str) -> None:
    """Apple's approval is inside the file, and Gatekeeper accepts it."""
    for check, command in (("the ticket of Apple is attached", ["xcrun", "stapler", "validate", path]),
                           ("Gatekeeper accepts it", ["spctl", "--assess", "-vv", *kind, path])):
        done = subprocess.run(command, capture_output=True, text=True)
        evidence.check(CASE, f"{name}: {check}", done.returncode == 0, (done.stdout + done.stderr).strip()[-300:])


def copy_from_image(evidence: Evidence, desktop: Desktop, image: Path) -> None:
    """As a person does after a download. The script copies instead of Finder, which would need a permission."""
    mark(image, DOWNLOADED)
    approved(evidence, "disk image", image, "--type", "open", "--context", "context:primary-signature")
    subprocess.run(["open", image], check=True)
    volume = wait_until(lambda: mounted(image), 120, 1)
    if not volume:
        raise BrowserError("macOS did not open the disk image")
    time.sleep(3)
    desktop.screenshot(evidence.path(CASE, "00-disk-image.png"))
    subprocess.run(["ditto", volume / APP.name, APP], check=True)
    subprocess.run(["hdiutil", "detach", "-quiet", volume], check=True)
    mark(APP, COPIED)
    approved(evidence, "app", APP, "--type", "execute")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", APP], check=True)
    evidence.check(CASE, "app: macOS takes it for the same app as the last release",
                   designated_requirement(APP) == REQUIREMENT.read_text().strip())


def program_of(pid: int) -> str:
    return subprocess.run(["ps", "-ww", "-o", "comm=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()


def open_question(case: PromptCase) -> tuple[int, str, dict] | None:
    """Which process of macOS asks, what it says, and its button Open. A refusal has no such button."""
    for pid in {item["pid"] for item in case.desktop.windows() if item["owner"] in ALL_ASKING and item["alpha"] > 0}:
        tree = case.desktop.tree(pid)
        button = next((node for node in walk(tree) if node.get("role") == "AXButton" and "frame" in node
                       and "Open" in (node.get("title"), node.get("label"))), None)
        if button:
            return pid, static_text(tree), button
    return None


def wait_for_question(case: PromptCase) -> tuple[int, str, dict] | None:
    """The app has a process while macOS still asks, so only a window says that nobody asked."""
    browser = case.browser

    def seen() -> bool:
        browser.pid = browser.running()
        return bool(open_question(case) or browser.pid and browser.window())

    wait_until(seen, QUESTION_SECONDS, 0.5)
    time.sleep(1)  # The question grows while it appears.
    return open_question(case)


def start_and_answer(case: PromptCase) -> None:
    """`open` can wait for the answer, so it must not hold up this script."""
    browser = case.browser
    subprocess.Popen(["open", "-a", APP])
    asking, said, button = wait_for_question(case) or (None, "", None)
    case.look("question", asking)
    case.check("macOS asks about Shaar as a download from the Internet", "Shaar" in said and "Internet" in said,
               said or visible_prompt_texts(case))
    if button:
        case.desktop.click(*center(button["frame"]))
    browser.pid = wait_until(browser.running, 60) or 0
    shown = bool(browser.pid and wait_until(browser.window, 60))
    case.look("first-window")
    case.check("the first window opens", shown, visible_prompt_texts(case))
    if not shown:
        raise BrowserError("The app showed no window")


def asks_nothing(case: PromptCase, name: str) -> None:
    time.sleep(10)  # A question can come a moment after the window.
    found = {"Keychain": keychain_prompts(case), "other": visible_prompt_texts(case)}
    case.check(name, not any(found.values()), found)


def look_around(case: PromptCase) -> None:
    browser = case.browser
    program = program_of(browser.pid)
    case.check("it runs from Applications", program.startswith(f"{APP}/"), program)
    asks_nothing(case, "macOS asks nothing more")
    browser.skip_first_run()
    case.open(f"{case.site.origin}/plain.html?name=first", "first")
    case.look("first-page")
    case.check("a page loads", case.site.state("first", timeout=3))
    case.check("Command-Q quits", browser.quit())


def start_again(case: PromptCase) -> None:
    case.browser.launch()
    asks_nothing(case, "macOS asks nothing at the second start")
    case.look("second-start")
    case.check("Command-Q quits after the second start", case.browser.quit())


def first_start(case: PromptCase) -> None:
    try:
        for step in (start_and_answer, look_around, start_again):
            step(case)
    except BrowserError as error:
        case.look("stopped")
        case.stopped(error)
    finally:
        if case.browser.running():
            case.browser.stop()


def watched_start(case: PromptCase) -> None:
    """The first start, and afterwards whether macOS wrote a report about any program of the app."""
    crashes = CrashWatch(APP, case.browser.info)
    try:
        with crashes.scenario(CASE):
            first_start(case)
    finally:
        crashes.judge(case.evidence)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, required=True, help="the folder with the disk image")
    parser.add_argument("--output", type=Path, default=ROOT / "build/real-window")
    options = parser.parse_args()
    if os.environ.get("GITHUB_ACTIONS") != "true":
        parser.error("this installs into Applications; it runs on GitHub Actions only")
    if APP.exists():
        parser.error(f"{APP} already exists")
    config, desktop, evidence = signed_config(), Desktop(ROOT / "build/real-window-tools"), Evidence(options.output)
    evidence.save("session", "session.json", require_screen(desktop))
    image = options.directory / config.dmg_name
    copy_from_image(evidence, desktop, image)
    browser = Browser(APP, desktop, Site())
    watched_start(PromptCase(browser, evidence, CASE))
    build = {"name": "candidate", "version": browser.info["CFBundleShortVersionString"],
             "number": browser.info["CFBundleVersion"], "toolchain": toolchain.inspect_bundle(APP),
             "install": {"source": f"signed release {config.tag}", "sha256": sha256(image)}}
    write_report(options.output, build, evidence.checks, desktop.lost_clicks, desktop.typing)
    found = problems(evidence.checks, {})
    print("\n".join(["Problems:", *found] if found else ["All checks passed."]))
    return bool(found)


if __name__ == "__main__":
    raise SystemExit(main())
