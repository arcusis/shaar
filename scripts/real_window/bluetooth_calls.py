# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Which page calls make macOS ask for Bluetooth, for any Chromium browser on the runner."""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
import subprocess
import time
from urllib.parse import quote

from desktop import PROMPT_OWNERS, Desktop, wait_until
from evidence import Evidence
from site_server import Site


# The quiet ones come first. A browser asks once in its life, so it starts again after a prompt.
CALLS = ("nothing", "platform authenticator", "serial ports", "known devices", "conditional sign-in",
         "passkey capabilities", "Bluetooth availability")
WAIT = 8


@dataclass
class Subject:
    """The browser under test. `restart` starts it with no answer to the Bluetooth question."""

    case: str
    restart: Callable[[], None]
    open: Callable[[str], None]


def forget_answer(bundle_identifier: str) -> None:
    subprocess.run(["tccutil", "reset", "BluetoothAlways", bundle_identifier], check=True, capture_output=True)


def prompt_window(desktop: Desktop) -> dict | None:
    return next((item for item in desktop.windows() if item["owner"] in PROMPT_OWNERS), None)


def slug(text: str) -> str:
    return text.lower().replace(" ", "-")


def check_call(subject: Subject, desktop: Desktop, site: Site, evidence: Evidence, call: str, turn: int) -> bool:
    """Opens a page that makes the call while it loads. Returns whether macOS asked."""
    page = f"{slug(call)}-{turn}"
    started = time.time()
    subject.open(f"{site.other_origin}/bluetooth.html?name={page}&call={quote(call)}")
    loaded = site.wait(page, "load", since=started, timeout=20)
    asked = wait_until(lambda: prompt_window(desktop), WAIT)
    desktop.screenshot(evidence.path(subject.case, f"{page}.png"))
    text = desktop.dismiss_system_prompt() if asked else None
    answer = site.wait(page, "answer", since=started, timeout=5)
    detail = {"prompt": text, "answer": answer and answer["data"]}
    name = f"macOS does not ask when a page calls {call} ({turn})"
    if loaded:
        evidence.check(subject.case, name, not asked, detail)
    else:
        evidence.not_tested(subject.case, name, "the page did not load")
    return bool(asked)


def check_page_loads(subject: Subject, desktop: Desktop, site: Site, evidence: Evidence, turns: int) -> None:
    for turn in range(1, turns + 1):
        subject.restart()
        for call in CALLS:
            if check_call(subject, desktop, site, evidence, call, turn):
                subject.restart()
