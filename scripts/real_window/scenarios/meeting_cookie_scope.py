# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Check startup policy separately from the local frame experiment on a disposable desktop."""

import json
import os
from pathlib import Path
import re
import time

from browser import Browser
from evidence import Evidence

NAME = "meeting_cookie_scope"
TOPS = {"teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"}


def probe(browser: Browser, evidence: Evidence, label: str, host: str, expected: bool) -> None:
    name = "scope" + str(time.monotonic_ns())
    start = time.monotonic()
    seed = "&seed=1" if host == "127.0.0.1" else ""
    browser.bring_to_front()
    browser.enter_address(f"http://{host}:{browser.site.server_port}/cookie-frame.html?name={name}{seed}", "l")
    event = browser.site.wait(name, "cookie", start, timeout=18)
    result = event["data"].get("allowed") if event else None
    evidence.check(NAME, label, result is expected, {"expected": expected, "observed": result})


def stop(browser: Browser) -> None:
    browser.bring_to_front()
    if not browser.quit() or browser.running():
        raise RuntimeError("Could not close the disposable browser")


def rules(data: dict) -> dict:
    return data.get("profile", {}).get("content_settings", {}).get("exceptions", {}).get("cookies", {})


def sign_in_frame(key: str) -> bool:
    # Chromium stores a primary frame pattern and a secondary top-level pattern.
    primary = key.partition(",")[0]
    pattern = r"(?:(?:https?|\*)://)?(?:\[\*\.\])?([a-z0-9-]+(?:\.[a-z0-9-]+)*)(?::(?:[0-9]+|\*))?"
    match = re.fullmatch(pattern, primary, re.IGNORECASE)
    if not match:
        return False
    host = match[1].lower()
    return host == "microsoftonline.com" or host.endswith(".microsoftonline.com")


def installed(browser: Browser, evidence: Evidence) -> Path | None:
    for path in browser.data_directories()[0].rglob("Preferences"):
        if not path.is_file() or path.is_symlink():
            continue
        try:
            cookies = rules(json.loads(path.read_text()))
        except (ValueError, UnicodeError):
            continue
        pairs = [key for key, value in cookies.items()
                 if sign_in_frame(key) and value.get("setting") == 1]
        if not pairs:
            continue
        tops = {key.split(",")[-1].removesuffix(":443") for key in pairs}
        evidence.check(NAME, "Sign-in frames are allowed only under the three HTTPS Teams origins",
                       tops == {"https://" + host for host in TOPS} and len(pairs) == 3, sorted(tops))
        return path
    return None


def local_pair(browser: Browser, path: Path, enable: bool) -> None:
    # Two synthetic loopback origins only. Never change any shipped rule or browser cookie.
    if browser.running() or not path.resolve().is_relative_to(browser.data_directories()[0].resolve()):
        raise RuntimeError("Expected a closed disposable profile")
    port = browser.site.server_port
    key = f"http://127.0.0.1:{port},http://a.localhost:{port}"
    data = json.loads(path.read_text())
    cookies = rules(data)
    if enable:
        if key in cookies:
            raise RuntimeError("Unexpected existing loopback setting")
        cookies[key] = {"setting": 1}
    else:
        del cookies[key]
    path.write_text(json.dumps(data))


def run(browser: Browser, evidence: Evidence) -> None:
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise RuntimeError("Only run on a disposable desktop")
    browser.start_clean()
    probe(browser, evidence, "First-party seed", "127.0.0.1", True)
    probe(browser, evidence, "Unlisted frame blocked at startup", "a.localhost", False)
    stop(browser)
    path = installed(browser, evidence)
    if not evidence.check(NAME, "the profile includes Teams sign-in rules", path is not None):
        return
    local_pair(browser, path, True)
    browser.launch()
    probe(browser, evidence, "First-party seed with local rule", "127.0.0.1", True)
    probe(browser, evidence, "Local pair allows the frame", "a.localhost", True)
    probe(browser, evidence, "Another top page remains blocked", "c.localhost", False)
    stop(browser)
    local_pair(browser, path, False)
    browser.launch()
    probe(browser, evidence, "First-party seed after removal", "127.0.0.1", True)
    probe(browser, evidence, "Removing the local rule blocks the frame again", "a.localhost", False)
